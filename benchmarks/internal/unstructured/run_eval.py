#!/usr/bin/env python3
"""
UDA-QA Feta Evaluation: compare three approaches on the same questions.

  1) RAG              — BM25 retrieval from local wiki markdown files + Claude API
  2) Claude Code      — full Claude Code agent (no access to wiki files or CE)
  3) Claude Code + CE — Claude Code agent with Context Engine MCP tools

Measures token usage and accuracy (LLM judge) per question.

Usage:
    python run_eval.py                          # run all 100 questions, all 3 approaches
    python run_eval.py --limit 10               # first 10 questions only
    python run_eval.py --approaches rag cc      # only run RAG and Claude Code
    python run_eval.py --skip-judge             # generate answers but skip accuracy judging
    python run_eval.py --judge-only             # re-judge existing results without regenerating
"""

import argparse
import json
import math
import os
import re
import subprocess
import sys
import tempfile
import threading
import time
from collections import Counter
from concurrent.futures import ThreadPoolExecutor, as_completed
from pathlib import Path

import anthropic

# ── Load .env if present ────────────────────────────────────────────────────

def load_dotenv(path: Path):
    """Load key=value pairs from a .env file into os.environ."""
    if not path.exists():
        return
    for line in path.read_text().splitlines():
        line = line.strip()
        if not line or line.startswith("#"):
            continue
        if line.startswith("export "):
            line = line[7:]
        key, _, value = line.partition("=")
        if key and value:
            val = value.strip()
            if (val.startswith('"') and val.endswith('"')) or (val.startswith("'") and val.endswith("'")):
                val = val[1:-1]
            os.environ.setdefault(key.strip(), val)

SCRIPT_DIR = Path(__file__).parent
load_dotenv(SCRIPT_DIR / ".env")

# ── Config ──────────────────────────────────────────────────────────────────

RESULTS_DIR = SCRIPT_DIR / "results"
MCP_CONFIG = SCRIPT_DIR.parent.parent.parent / "poc" / ".mcp.json"
CE_BASE_URL = os.environ.get("CE_BASE_URL", "http://localhost:9090")

DATASETS = {
    "feta": {
        "context": SCRIPT_DIR / "datasets" / "feta" / "context",
        "validation": SCRIPT_DIR / "datasets" / "feta" / "validation.jsonl",
    },
    "squad": {
        "context": SCRIPT_DIR / "datasets" / "squad" / "context",
        "validation": SCRIPT_DIR / "datasets" / "squad" / "validation.jsonl",
    },
    "herb": {
        "context": SCRIPT_DIR / "datasets" / "herb" / "context",
        "validation": SCRIPT_DIR / "datasets" / "herb" / "validation.jsonl",
    },
    "herb500": {
        "context": SCRIPT_DIR / "datasets" / "herb500" / "context",
        "validation": SCRIPT_DIR / "datasets" / "herb500" / "all_questions.jsonl",
    },
    "herb3000": {
        "context": SCRIPT_DIR / "datasets" / "herb3000" / "context",
        "validation": SCRIPT_DIR / "datasets" / "herb3000" / "all_questions.jsonl",
    },
}

# Defaults — overridden by --dataset flag in main
CONTEXT_DIR = DATASETS["feta"]["context"]
VALIDATION_FILE = DATASETS["feta"]["validation"]

MODEL = "claude-sonnet-4-20250514"
JUDGE_MODEL = "claude-sonnet-4-20250514"

APPROACH_KEYS = ["rag", "rag5", "rag_oracle", "cc", "ce", "ce_hybrid", "ce_facts", "ce_prove", "ce_routed", "ce_sparql", "ce_graph"]
APPROACH_LABELS = {
    "rag": "RAG (top-3)",
    "rag5": "RAG (top-5)",
    "rag_oracle": "RAG (oracle-doc)",
    "cc": "Claude Code",
    "ce": "Claude Code + CE",
    "ce_hybrid": "CE + chunks",
    "ce_facts": "CE (facts-only)",
    "ce_prove": "CE + proveIt",
    "ce_routed": "CE routed",
    "ce_sparql": "CE SPARQL",
    "ce_graph": "CE Graph",
}

# Max turns Claude Code can use per question (controls agent reasoning depth)
CC_MAX_TURNS = 10
CC_MAX_TURNS_CE = 15  # CE needs extra turns for ToolSearch + MCP resolve/get + answering
CC_MAX_BUDGET = 0.50  # USD per question

# Per-question turn limits based on answerability (set via --answerable-turns / --unanswerable-turns)
ANSWERABLE_TURNS: int | None = None    # None = use CC_MAX_TURNS / CC_MAX_TURNS_CE
UNANSWERABLE_TURNS: int | None = None  # None = use CC_MAX_TURNS / CC_MAX_TURNS_CE
UNANSWERABLE_MARKER = "- NONE FOUND"


# ── BM25 retriever ──────────────────────────────────────────────────────────

def tokenize(text: str) -> list[str]:
    return [t for t in re.split(r"[^a-z0-9]+", text.lower()) if len(t) > 1]


class BM25:
    def __init__(self, k1: float = 1.5, b: float = 0.75):
        self.k1, self.b = k1, b
        self.docs: list[dict] = []
        self.df: Counter = Counter()
        self.avgdl = 0.0
        self.N = 0

    def index(self, docs: list[dict]):
        self.docs, self.df = [], Counter()
        for doc in docs:
            tokens = tokenize(doc["text"])
            self.docs.append({**doc, "tokens": tokens, "tf": Counter(tokens)})
            for t in set(tokens):
                self.df[t] += 1
        self.N = len(self.docs)
        self.avgdl = sum(len(d["tokens"]) for d in self.docs) / max(self.N, 1)

    def query(self, q: str, top_k: int = 3) -> list[dict]:
        qtokens = tokenize(q)
        scores = []
        for doc in self.docs:
            score, dl = 0.0, len(doc["tokens"])
            for qt in qtokens:
                tf = doc["tf"].get(qt, 0)
                df = self.df.get(qt, 0)
                if df == 0:
                    continue
                idf = math.log((self.N - df + 0.5) / (df + 0.5) + 1)
                tf_norm = (tf * (self.k1 + 1)) / (tf + self.k1 * (1 - self.b + self.b * dl / self.avgdl))
                score += idf * tf_norm
            scores.append((score, doc))
        scores.sort(key=lambda x: -x[0])
        return [d for _, d in scores[:top_k]]


def load_wiki_chunks(chunk_size: int = 800) -> list[dict]:
    chunks = []
    for md_file in sorted(CONTEXT_DIR.glob("*.md")):
        text = md_file.read_text()
        title = text.split("\n")[0].lstrip("# ").strip() if text.startswith("#") else md_file.stem
        paragraphs = [p.strip() for p in re.split(r"\n{2,}", text) if p.strip()]
        current, chunk_idx = "", 0
        for para in paragraphs:
            if len(current) + len(para) > chunk_size and current:
                chunks.append({"id": f"{md_file.stem}:{chunk_idx}", "title": title, "text": current})
                chunk_idx += 1
                current = para
            else:
                current = f"{current}\n\n{para}" if current else para
        if current:
            chunks.append({"id": f"{md_file.stem}:{chunk_idx}", "title": title, "text": current})
    return chunks


# ── Claude API (for RAG + judge) ───────────────────────────────────────────

client = anthropic.Anthropic()


def call_claude(system: str, user_msg: str, model: str = MODEL, max_tokens: int = 300, temperature: float | None = None):
    kwargs = dict(model=model, max_tokens=max_tokens, system=system,
                  messages=[{"role": "user", "content": user_msg}])
    if temperature is not None:
        kwargs["temperature"] = temperature
    resp = client.messages.create(**kwargs)
    answer = resp.content[0].text if resp.content else ""
    return answer, resp.usage.input_tokens, resp.usage.output_tokens


# ── Claude Code CLI runner ──────────────────────────────────────────────────

def run_claude_code(prompt: str, mcp_config: Path | None = None, add_dir: Path | None = None,
                    max_turns: int | None = None, system_prompt: str | None = None,
                    allowed_tools: list[str] | None = None) -> dict:
    """
    Invoke Claude Code CLI in print mode and return structured results.
    Returns {answer, input_tokens, output_tokens, cost_usd, num_turns}.
    """
    cmd = [
        "claude",
        "-p", prompt,
        "--output-format", "stream-json",
        "--verbose",
        "--dangerously-skip-permissions",
        "--bare",
        "--max-turns", str(max_turns or CC_MAX_TURNS),
        "--max-budget-usd", str(CC_MAX_BUDGET),
        "--no-session-persistence",
        # Block web tools — agent must use only the provided docs
        "--disallowedTools", "WebSearch,WebFetch",
    ]
    if allowed_tools:
        cmd += ["--allowedTools", ",".join(allowed_tools)]
    if system_prompt:
        cmd += ["--system-prompt", system_prompt]
    if mcp_config and mcp_config.exists():
        cmd += ["--mcp-config", str(mcp_config)]
    if add_dir and add_dir.exists():
        cmd += ["--add-dir", str(add_dir)]

    result = subprocess.run(
        cmd,
        capture_output=True, text=True,
        timeout=600,
        cwd=str(add_dir) if add_dir else "/tmp",
    )

    # Parse stream-json output (one JSON object per line)
    stdout = result.stdout.strip()
    if not stdout:
        return {
            "answer": f"ERROR: no output (stderr: {result.stderr[:200]})",
            "input_tokens": 0, "output_tokens": 0,
            "cost_usd": 0, "num_turns": 0, "tool_calls": [], "error": True,
        }

    tool_calls: list[str] = []
    final_result = ""
    last_assistant_text = ""
    usage = {}
    cost = 0.0
    num_turns = 0

    for line in stdout.splitlines():
        line = line.strip()
        if not line:
            continue
        try:
            obj = json.loads(line)
        except json.JSONDecodeError:
            continue

        msg_type = obj.get("type")
        if msg_type == "assistant":
            for block in obj.get("message", {}).get("content", []):
                if block.get("type") == "tool_use":
                    tool_calls.append(block.get("name", "unknown"))
                elif block.get("type") == "text" and block.get("text", "").strip():
                    last_assistant_text = block["text"].strip()
        elif msg_type == "result":
            final_result = obj.get("result", "")
            usage = obj.get("usage", {})
            cost = obj.get("total_cost_usd", 0)
            num_turns = obj.get("num_turns", 0)

    # When max-turns cuts the agent off mid-tool-use, result is empty.
    # Fall back to the last assistant text block as the answer.
    answer = final_result or last_assistant_text

    return {
        "answer": answer,
        "input_tokens": usage.get("input_tokens", 0),
        "output_tokens": usage.get("output_tokens", 0),
        "cost_usd": cost,
        "num_turns": num_turns,
        "tool_calls": tool_calls,
    }


# Patterns that indicate MCP tool connection failed (not a real answer).
_MCP_FAILURE_PATTERNS = [
    "tools aren't available",
    "tools are not available",
    "mcp tools aren't",
    "mcp tools are not",
    "ce tools aren't",
    "ce tools are not",
    "couldn't connect",
    "could not connect",
    "server is not running",
    "failed to start mcp",
    "mcp server failed",
]


def _is_mcp_failure(result: dict) -> bool:
    """Detect when a CE run failed due to MCP connection issues, not real inability."""
    answer = result.get("answer", "").lower()
    tools = result.get("tool_calls", [])
    has_mcp = any("mcp" in t for t in tools)
    # If the agent used MCP tools successfully, it's not a connection failure.
    if has_mcp:
        return False
    # Check answer text for failure patterns.
    return any(pat in answer for pat in _MCP_FAILURE_PATTERNS)


# ── Approach runners ────────────────────────────────────────────────────────

def run_rag(question: str, retriever: BM25) -> dict:
    """BM25 retrieval from local wiki files + Claude API."""
    hits = retriever.query(question, top_k=3)
    context = "\n\n---\n\n".join(f"### {h['title']}\n{h['text']}" for h in hits)
    system = (
        "Answer the question using ONLY the provided context. "
        "Be concise and accurate. If the context doesn't contain the answer, say so."
    )
    user_msg = f"Context:\n{context}\n\n---\n\nQuestion: {question}"
    answer, in_tok, out_tok = call_claude(system, user_msg)
    return {
        "answer": answer,
        "input_tokens": in_tok,
        "output_tokens": out_tok,
        "context_chars": len(context),
        "retrieved_docs": [h["id"] for h in hits],
    }


def run_rag5(question: str, retriever: BM25) -> dict:
    """BM25 retrieval with top-5 chunks (more raw context)."""
    hits = retriever.query(question, top_k=5)
    context = "\n\n---\n\n".join(f"### {h['title']}\n{h['text']}" for h in hits)
    system = (
        "Answer the question using ONLY the provided context. "
        "Be concise and accurate. If the context doesn't contain the answer, say so."
    )
    user_msg = f"Context:\n{context}\n\n---\n\nQuestion: {question}"
    answer, in_tok, out_tok = call_claude(system, user_msg)
    return {
        "answer": answer,
        "input_tokens": in_tok,
        "output_tokens": out_tok,
        "context_chars": len(context),
        "retrieved_docs": [h["id"] for h in hits],
    }


# Per-document BM25 indices for oracle-routed retrieval.
_doc_retrievers: dict[str, BM25] = {}


def _get_doc_retriever(doc_name: str) -> BM25 | None:
    """Return a BM25 index containing only chunks from the given document."""
    if doc_name in _doc_retrievers:
        return _doc_retrievers[doc_name]
    # Find matching markdown file (doc_name may differ slightly from filename).
    slug = re.sub(r"[^a-z0-9]+", "_", doc_name.lower()).strip("_")
    candidates = list(CONTEXT_DIR.glob("*.md"))
    match = None
    for md in candidates:
        stem_slug = re.sub(r"[^a-z0-9]+", "_", md.stem.lower()).strip("_")
        if stem_slug == slug or slug in stem_slug or stem_slug in slug:
            match = md
            break
    if match is None:
        # Fuzzy fallback: find best token overlap.
        doc_tokens = set(slug.split("_"))
        best, best_score = None, 0
        for md in candidates:
            stem_tokens = set(re.sub(r"[^a-z0-9]+", "_", md.stem.lower()).split("_"))
            overlap = len(doc_tokens & stem_tokens)
            if overlap > best_score:
                best, best_score = md, overlap
        if best_score >= 1:
            match = best
    if match is None:
        _doc_retrievers[doc_name] = None
        return None
    # Build single-doc index.
    text = match.read_text()
    title = text.split("\n")[0].lstrip("# ").strip() if text.startswith("#") else match.stem
    paragraphs = [p.strip() for p in re.split(r"\n{2,}", text) if p.strip()]
    chunks, current, idx = [], "", 0
    for para in paragraphs:
        if len(current) + len(para) > 800 and current:
            chunks.append({"id": f"{match.stem}:{idx}", "title": title, "text": current})
            idx += 1
            current = para
        else:
            current = f"{current}\n\n{para}" if current else para
    if current:
        chunks.append({"id": f"{match.stem}:{idx}", "title": title, "text": current})
    if not chunks:
        _doc_retrievers[doc_name] = None
        return None
    r = BM25()
    r.index(chunks)
    _doc_retrievers[doc_name] = r
    return r


def run_rag_oracle(question: str, doc_name: str, fallback_retriever: BM25) -> dict:
    """BM25 top-5 from the correct document only (simulates CE routing + chunk retrieval)."""
    doc_retriever = _get_doc_retriever(doc_name)
    if doc_retriever is not None:
        hits = doc_retriever.query(question, top_k=5)
    else:
        # Fallback to global if document not found.
        hits = fallback_retriever.query(question, top_k=5)
    context = "\n\n---\n\n".join(f"### {h['title']}\n{h['text']}" for h in hits)
    system = (
        "Answer the question using ONLY the provided context. "
        "Be concise and accurate. If the context doesn't contain the answer, say so."
    )
    user_msg = f"Context:\n{context}\n\n---\n\nQuestion: {question}"
    answer, in_tok, out_tok = call_claude(system, user_msg)
    return {
        "answer": answer,
        "input_tokens": in_tok,
        "output_tokens": out_tok,
        "context_chars": len(context),
        "retrieved_docs": [h["id"] for h in hits],
    }


CC_SYSTEM_PROMPT = (
    "You are a research assistant. Answer the question by searching the files in the current directory. "
    "The directory contains markdown files with Slack messages, documents, meeting transcripts, "
    "pull requests, and JSON metadata files. Use grep and read to find information. "
    "Do NOT use any knowledge graph, context engine, or MCP tools — they are not available. "
    "Be efficient: search for key terms, read relevant files, answer. "
    "Answer concisely with ONLY the specific items requested — a short list, not an essay."
)

CE_SYSTEM_PROMPT = (
    "You are a research assistant. You have MCP tools for a knowledge graph AND local files.\n\n"
    "MCP tools available (use them by name — they are already loaded, no ToolSearch needed):\n"
    "- 'mcp__octopodus__search': Full-text search across the knowledge graph. Returns matching concepts "
    "AND a 'Top sources' list of file paths ranked by relevance. USE THE SOURCE FILE PATHS to decide which files to read.\n\n"
    "Strategy — be efficient, you have limited turns:\n"
    "1. Call 'mcp__octopodus__search' ONCE with a targeted query. This returns:\n"
    "   - Matching concepts/facts (summaries of what the graph knows)\n"
    "   - 'Top sources' with ranked file paths — these are the files most likely to contain the answer\n"
    "2. Read the top-ranked source files directly (use Read tool). The source paths like "
    "'slack/20261101-1-88fd7.md' are relative to the current directory.\n"
    "3. Use grep on local files only if the source files didn't have the answer.\n"
    "4. ANSWER IMMEDIATELY once you have enough information. Do not keep searching.\n\n"
    "IMPORTANT: Do NOT call both 'resolve' and 'search' — one search call is enough. "
    "Spend your turns reading files, not querying the graph repeatedly.\n\n"
    "The local files contain Slack messages, documents, meeting transcripts, PRs, and JSON metadata.\n"
    "Answer with ONLY the specific items requested. Short list, no explanation.\n"
    "If nothing is found, answer: - NONE FOUND"
)

CE_PROVE_SYSTEM_PROMPT = (
    "You are a research assistant. You have MCP tools for a knowledge graph, a 'proveit' verification tool, AND local files.\n"
    "CRITICAL: Answer within 12 tool calls. Do NOT keep searching after you have a candidate answer.\n\n"
    "Tools:\n"
    "- 'resolve': Search the knowledge graph for concepts, facts, and documents by keyword. Returns slugs with summaries.\n"
    "- 'get': Full detail for a slug — definition, facts, source text, related entities. Use after resolve finds a hit.\n"
    "- 'proveit': Formally verify a conclusion against facts using Datalog reasoning.\n\n"
    "Strategy:\n"
    "1. 'resolve' the key entities from the question.\n"
    "2. 'get' the top result slugs for full detail and source text.\n"
    "3. 'proveit' to verify your candidate answer if needed.\n"
    "4. ANSWER. Do not do more searches after you have a candidate.\n\n"
    "The files contain Slack messages, documents, meeting transcripts, PRs, and JSON metadata.\n"
    "Answer with ONLY the specific items requested. Short list, no explanation."
)


def run_claude_code_bare(question: str, max_turns: int | None = None) -> dict:
    """Claude Code agent with access to local wiki files only."""
    return run_claude_code(question, add_dir=CONTEXT_DIR, max_turns=max_turns or CC_MAX_TURNS,
                          system_prompt=CC_SYSTEM_PROMPT)


def make_ce_mcp_config(layer: int = 0, search_types: str = "") -> Path:
    """Create a temporary MCP config with CE search parameters set."""
    base = json.loads(MCP_CONFIG.read_text())
    server = base["mcpServers"]["octopodus"]
    # Make binary path absolute so it works from any cwd.
    cmd = server["command"]
    if not os.path.isabs(cmd):
        server["command"] = str((MCP_CONFIG.parent / cmd).resolve())
    env = server["env"]
    # Remove ${ANTHROPIC_API_KEY} placeholder — server works without LLM key for search/resolve.
    # Claude Code expands ${...} internally but subprocess.run() does not.
    for k, v in list(env.items()):
        if isinstance(v, str) and "${" in v:
            actual = os.environ.get(v.strip("${}"), "")
            if actual:
                env[k] = actual
            else:
                del env[k]
    # Always pass content directory so search can return raw source chunks.
    env["OCTOPODUS_CONTENT_DIR"] = str(CONTEXT_DIR)
    if layer > 0:
        env["OCTOPODUS_SEARCH_LAYER"] = str(layer)
    if search_types:
        env["OCTOPODUS_SEARCH_TYPES"] = search_types
    fd, tmp_path = tempfile.mkstemp(suffix=".json", prefix="mcp_ce_")
    tmp = Path(tmp_path)
    os.close(fd)
    tmp.write_text(json.dumps(base, indent=2))
    import atexit
    atexit.register(lambda p=tmp: p.unlink(missing_ok=True))
    return tmp


# Will be set from args; 0 = no layer filter.
EVAL_LAYER = 0
EVAL_SEARCH_TYPES = ""  # comma-separated: "concept", "fact", "domain", "all"
_ce_mcp_config: Path | None = None
_ce_mcp_config_lock = threading.Lock()


def run_claude_code_ce(question: str, max_turns: int | None = None) -> dict:
    """Claude Code agent with local wiki files + Context Engine knowledge graph."""
    global _ce_mcp_config
    # Always use a temp config to ensure OCTOPODUS_CONTENT_DIR is set.
    with _ce_mcp_config_lock:
        if _ce_mcp_config is None:
            _ce_mcp_config = make_ce_mcp_config(EVAL_LAYER, EVAL_SEARCH_TYPES)
    cfg = _ce_mcp_config

    return run_claude_code(question, mcp_config=cfg, add_dir=CONTEXT_DIR,
                          max_turns=max_turns or CC_MAX_TURNS_CE, system_prompt=CE_SYSTEM_PROMPT)


# ── CE facts-only approach ─────────────────────────────────────────────────
_ce_facts_mcp_config: Path | None = None
_ce_facts_mcp_config_lock = threading.Lock()


def run_claude_code_ce_facts(question: str, max_turns: int | None = None) -> dict:
    """CE agent restricted to fact nodes only — no concepts or domains."""
    global _ce_facts_mcp_config
    with _ce_facts_mcp_config_lock:
        if _ce_facts_mcp_config is None:
            _ce_facts_mcp_config = make_ce_mcp_config(EVAL_LAYER, "fact")
    return run_claude_code(question, mcp_config=_ce_facts_mcp_config, add_dir=CONTEXT_DIR,
                          max_turns=max_turns or CC_MAX_TURNS_CE, system_prompt=CE_SYSTEM_PROMPT)


# ── CE + proveIt approach ──────────────────────────────────────────────────
_ce_prove_mcp_config: Path | None = None
_ce_prove_mcp_config_lock = threading.Lock()


def run_claude_code_ce_prove(question: str, max_turns: int | None = None) -> dict:
    """CE agent with proveIt — search graph, then verify conclusions with Datalog prover."""
    global _ce_prove_mcp_config
    with _ce_prove_mcp_config_lock:
        if _ce_prove_mcp_config is None:
            _ce_prove_mcp_config = make_ce_mcp_config(EVAL_LAYER, EVAL_SEARCH_TYPES)
    # Give extra turns for the prove step
    turns = max_turns or CC_MAX_TURNS_CE + 4
    return run_claude_code(question, mcp_config=_ce_prove_mcp_config, add_dir=CONTEXT_DIR,
                          max_turns=turns, system_prompt=CE_PROVE_SYSTEM_PROMPT)


def run_claude_code_ce_hybrid(question: str, retriever: BM25) -> dict:
    """CE agent with pre-loaded BM25 chunks — combines graph routing with raw text."""
    global _ce_mcp_config
    cfg = MCP_CONFIG
    if EVAL_LAYER > 0 or EVAL_SEARCH_TYPES:
        with _ce_mcp_config_lock:
            if _ce_mcp_config is None:
                _ce_mcp_config = make_ce_mcp_config(EVAL_LAYER, EVAL_SEARCH_TYPES)
        cfg = _ce_mcp_config

    # Pre-load top-5 BM25 chunks into the prompt.
    hits = retriever.query(question, top_k=5)
    chunk_block = "\n\n---\n\n".join(f"[{h['id']}] {h['text']}" for h in hits)

    prompt = (
        f"{question}\n\n"
        "## Relevant text passages (from wiki files)\n\n"
        f"{chunk_block}\n\n"
        "## Instructions\n"
        "1. If the passages above answer the question, answer directly.\n"
        "2. Otherwise, use MCP search/get to find more context, or read the source .md file.\n"
        "Answer concisely."
    )
    return run_claude_code(prompt, mcp_config=cfg, add_dir=CONTEXT_DIR, max_turns=CC_MAX_TURNS_CE)


# ── CE routed approach ────────────────────────────────────────────────────

def _ce_search(query: str, limit: int = 10) -> dict:
    """Call CE search API directly (no MCP overhead)."""
    import requests
    try:
        resp = requests.get(
            f"{CE_BASE_URL}/api/v1/search",
            params={"q": query, "limit": limit},
            timeout=10,
        )
        resp.raise_for_status()
        return resp.json()
    except Exception:
        return {"results": []}


def _ce_traverse(slug: str, depth: int = 2, direction: str = "both", limit: int = 50) -> dict:
    """Traverse the graph from a starting node."""
    import requests
    try:
        resp = requests.get(
            f"{CE_BASE_URL}/api/v1/graph",
            params={"traverse": slug, "depth": depth, "direction": direction, "limit": limit},
            timeout=10,
        )
        resp.raise_for_status()
        return resp.json()
    except Exception:
        return {}


def _ce_get(slug: str) -> dict:
    """Get full details for a concept slug."""
    import requests
    try:
        resp = requests.get(f"{CE_BASE_URL}/api/v1/concepts/{slug}", timeout=10)
        resp.raise_for_status()
        return resp.json()
    except Exception:
        return {}


CE_ROUTED_SYSTEM_PROMPT = (
    "You are a research assistant. Answer the question using the knowledge graph context "
    "AND the files in the current directory.\n\n"
    "The knowledge graph context below shows entities, their relationships, and facts "
    "discovered by traversing the knowledge graph. This is structured data extracted from "
    "the source files — use it to answer directly when possible.\n\n"
    "Strategy:\n"
    "1. Check if the graph context already answers the question directly.\n"
    "2. If not, read the recommended source files for detailed information.\n"
    "3. Use grep/read on other local files only if needed.\n"
    "4. ANSWER IMMEDIATELY once you have the information. Do not keep searching.\n\n"
    "The local files contain Slack messages, documents, meeting transcripts, PRs, and JSON metadata.\n"
    "Answer with ONLY the specific items requested. Short list, no explanation.\n"
    "If nothing is found, answer: - NONE FOUND"
)


def _extract_entity_names(question: str) -> list[str]:
    """Extract likely entity names (capitalized phrases) from a question."""
    import re
    # PascalCase / camelCase words (e.g. CloudSync, FeedbackForce)
    pascal = re.findall(r'\b[A-Z][a-zA-Z]+\b', question)
    # Multi-word capitalized phrases (e.g. "Market Research Report")
    multi = re.findall(r'[A-Z][a-z]+(?:\s+[A-Z][a-z]+)+', question)
    combined = multi + pascal
    seen = set()
    unique = []
    for t in combined:
        key = t.lower()
        # Skip common words
        if key in ("find", "what", "the", "all", "due", "not"):
            continue
        if key not in seen and len(t) > 2:
            seen.add(key)
            unique.append(t)
    return unique


_slug_to_filename: dict[str, str] | None = None

def _get_slug_to_filename() -> dict[str, str]:
    """Build a mapping from doc slugs to actual filenames in CONTEXT_DIR."""
    global _slug_to_filename
    if _slug_to_filename is not None:
        return _slug_to_filename
    import re as _re
    mapping: dict[str, str] = {}
    for fname in os.listdir(CONTEXT_DIR):
        path = fname.replace("__", "/")
        slug = "doc-" + _re.sub(r'[^a-z0-9]+', '-', path.lower()).strip('-')
        mapping[slug] = fname
    _slug_to_filename = mapping
    return mapping


def run_claude_code_ce_routed(question: str, max_turns: int | None = None) -> dict:
    """CE-routed: extract entities → search → traverse → return source docs → run CC."""
    import requests

    slug_map = _get_slug_to_filename()

    # Step 1: Extract entity names from the question.
    entities = _extract_entity_names(question)

    # Step 2: Search for each entity separately (short queries = better BM25 matches).
    concept_slugs = []
    seen = set()
    for entity in entities[:5]:
        data = _ce_search(entity, limit=5)
        for r in data.get("results", []):
            slug = r.get("slug", "")
            rtype = r.get("type", "")
            if rtype == "Concept" and slug not in seen and not slug.startswith("doc-") and not slug.startswith("fact:"):
                concept_slugs.append(slug)
                seen.add(slug)
                break  # Take best concept match per entity

    # Step 3: Resolve each concept — collect source documents and entity context.
    source_files: set[str] = set()  # actual filenames
    entity_summary: list[str] = []

    MAX_SOURCE_LINKS = 30  # skip hub nodes with too many sources

    def _collect_source_files(links: list[dict]) -> None:
        src_links = [l for l in links if l.get("rel") == "source"]
        if len(src_links) > MAX_SOURCE_LINKS:
            return  # hub node — sources too broad to be useful
        for link in src_links:
            doc_slug = link.get("href", "")
            if not doc_slug:
                doc_slug = link.get("title", "")
            fname = slug_map.get(doc_slug)
            if fname:
                source_files.add(fname)

    for slug in concept_slugs[:5]:
        try:
            detail = requests.get(f"{CE_BASE_URL}/api/v1/concepts/{slug}", timeout=5).json()
        except Exception:
            continue

        props = detail.get("properties", {})
        name = props.get("name", slug)
        defn = props.get("definition", "")
        cls = props.get("entity_class", "")
        label = f"[{cls}] " if cls else ""
        entity_summary.append(f"- {label}{name}: {defn[:150]}")

        all_links = detail.get("links", [])
        _collect_source_files(all_links)

        # Also traverse related concepts to get their source docs
        related_links = [l for l in all_links if l.get("rel") == "related"]
        for link in related_links[:10]:  # cap traversals
            href = link.get("href", "")
            target_slug = href.split("/")[-1] if "/" in href else href
            if target_slug.startswith("fact:") or target_slug.startswith("doc-") or target_slug.startswith("class:"):
                continue
            try:
                linked = requests.get(f"{CE_BASE_URL}/api/v1/concepts/{target_slug}", timeout=3).json()
                _collect_source_files(linked.get("links", []))
                lprops = linked.get("properties", {})
                lname = lprops.get("name", target_slug)
                ldefn = lprops.get("definition", "")
                lcls = lprops.get("entity_class", "")
                llabel = f"[{lcls}] " if lcls else ""
                entity_summary.append(f"  → {llabel}{lname}: {ldefn[:120]}")
            except Exception:
                pass

    entity_ctx = "\n".join(entity_summary[:20]) if entity_summary else "(no entities found)"

    doc_list = sorted(source_files)[:15]
    doc_ctx = "\n".join(f"- {d}" for d in doc_list) if doc_list else "(none)"

    prompt = (
        f"{question}\n\n"
        "## Entities found in graph\n"
        f"{entity_ctx}\n\n"
        "## Source files to read (most relevant based on knowledge graph)\n"
        f"{doc_ctx}\n\n"
        "Read the source files listed above to find the answer. "
        "If they don't have the answer, search more broadly."
    )

    return run_claude_code(prompt, add_dir=CONTEXT_DIR,
                          max_turns=max_turns or CC_MAX_TURNS,
                          system_prompt=CE_ROUTED_SYSTEM_PROMPT)


OXIGRAPH_URL = os.environ.get("OXIGRAPH_URL", "http://localhost:7878")


def _sparql_source_docs(concept_slug: str, max_docs: int = 30) -> list[str]:
    """SPARQL query: concept → (direct + 1-hop related) → sourceDocument → path.
    Returns filenames (path with / replaced by __). Skips hub nodes via LIMIT."""
    import requests
    query = f"""
PREFIX oct: <https://collibra.com/octopodus/>
PREFIX rdf: <http://www.w3.org/1999/02/22-rdf-syntax-ns#>

SELECT DISTINCT ?path WHERE {{
  {{
    ?e1 rdf:type oct:Edge ;
        oct:from <https://collibra.com/octopodus/{concept_slug}> ;
        oct:edgeType 'sourceDocument' ;
        oct:to ?doc .
    ?doc oct:path ?path .
  }}
  UNION
  {{
    ?e1 rdf:type oct:Edge ;
        oct:from <https://collibra.com/octopodus/{concept_slug}> ;
        oct:edgeType ?etype ;
        oct:to ?related .
    FILTER(?etype NOT IN ('sourceDocument', 'hasFact', 'instanceOf', 'memberOf'))
    ?related rdf:type oct:Concept .
    ?e2 rdf:type oct:Edge ;
        oct:from ?related ;
        oct:edgeType 'sourceDocument' ;
        oct:to ?doc .
    ?doc oct:path ?path .
  }}
}}
LIMIT {max_docs}
"""
    try:
        resp = requests.post(
            f"{OXIGRAPH_URL}/query",
            data=query,
            headers={"Content-Type": "application/sparql-query", "Accept": "application/json"},
            timeout=10,
        )
        resp.raise_for_status()
        bindings = resp.json().get("results", {}).get("bindings", [])
        return list({b["path"]["value"].replace("/", "__") for b in bindings if "path" in b})
    except Exception:
        return []


def _sparql_entity_info(concept_slug: str) -> dict:
    """SPARQL: get name, definition, entity_class for a concept."""
    import requests
    query = f"""
PREFIX oct: <https://collibra.com/octopodus/>
PREFIX rdf: <http://www.w3.org/1999/02/22-rdf-syntax-ns#>

SELECT ?name ?definition ?entity_class WHERE {{
  <https://collibra.com/octopodus/{concept_slug}> oct:name ?name .
  OPTIONAL {{ <https://collibra.com/octopodus/{concept_slug}> oct:definition ?definition . }}
  OPTIONAL {{ <https://collibra.com/octopodus/{concept_slug}> oct:entity_class ?entity_class . }}
}}
LIMIT 1
"""
    try:
        resp = requests.post(
            f"{OXIGRAPH_URL}/query",
            data=query,
            headers={"Content-Type": "application/sparql-query", "Accept": "application/json"},
            timeout=5,
        )
        resp.raise_for_status()
        bindings = resp.json().get("results", {}).get("bindings", [])
        if bindings:
            b = bindings[0]
            return {
                "name": b.get("name", {}).get("value", concept_slug),
                "definition": b.get("definition", {}).get("value", ""),
                "entity_class": b.get("entity_class", {}).get("value", ""),
            }
    except Exception:
        pass
    return {"name": concept_slug, "definition": "", "entity_class": ""}


def run_claude_code_ce_sparql(question: str, max_turns: int | None = None) -> dict:
    """CE SPARQL: extract entities → BM25 slug lookup → SPARQL traverse → source docs → CC."""
    entities = _extract_entity_names(question)

    # BM25 search for concept slugs
    concept_slugs = []
    seen: set[str] = set()
    for entity in entities[:5]:
        data = _ce_search(entity, limit=5)
        for r in data.get("results", []):
            slug = r.get("slug", "")
            rtype = r.get("type", "")
            if rtype == "Concept" and slug not in seen and not slug.startswith("doc-") and not slug.startswith("fact:"):
                concept_slugs.append(slug)
                seen.add(slug)
                break

    # SPARQL: get entity info + source docs for each concept
    all_files: set[str] = set()
    entity_summary: list[str] = []
    for slug in concept_slugs[:5]:
        info = _sparql_entity_info(slug)
        cls = info["entity_class"]
        label = f"[{cls}] " if cls else ""
        entity_summary.append(f"- {label}{info['name']}: {info['definition'][:150]}")
        docs = _sparql_source_docs(slug, max_docs=30)
        all_files.update(docs)

    entity_ctx = "\n".join(entity_summary[:20]) if entity_summary else "(no entities found)"
    doc_list = sorted(all_files)[:15]
    doc_ctx = "\n".join(f"- {d}" for d in doc_list) if doc_list else "(none)"

    prompt = (
        f"{question}\n\n"
        "## Entities found in graph\n"
        f"{entity_ctx}\n\n"
        "## Source files to read (most relevant based on knowledge graph)\n"
        f"{doc_ctx}\n\n"
        "Read the source files listed above to find the answer. "
        "If they don't have the answer, search more broadly."
    )

    return run_claude_code(prompt, add_dir=CONTEXT_DIR,
                          max_turns=max_turns or CC_MAX_TURNS,
                          system_prompt=CE_ROUTED_SYSTEM_PROMPT)


def _sparql_neighbourhood(concept_slug: str) -> list[dict]:
    """SPARQL: return semantically useful edges from a concept with target info.
    Excludes infrastructure edges (sourceDocument, hasFact, instanceOf, memberOf)
    and noise edges (headquartered-in, provided-by, discusses) that dilute signal.
    Each result: {edge_type, target_slug, target_name, target_class, target_def}."""
    import requests
    query = f"""
PREFIX oct: <https://collibra.com/octopodus/>
PREFIX rdf: <http://www.w3.org/1999/02/22-rdf-syntax-ns#>

SELECT ?edgeType ?targetSlug ?targetName ?targetClass ?targetDef WHERE {{
  ?edge rdf:type oct:Edge ;
        oct:from <https://collibra.com/octopodus/{concept_slug}> ;
        oct:edgeType ?edgeType ;
        oct:to ?target .
  BIND(REPLACE(STR(?target), "https://collibra.com/octopodus/", "") AS ?targetSlug)
  ?target oct:name ?targetName .
  OPTIONAL {{ ?target oct:entity_class ?targetClass . }}
  OPTIONAL {{ ?target oct:definition ?targetDef . }}
  FILTER(?edgeType NOT IN (
    'sourceDocument', 'hasFact', 'instanceOf', 'memberOf',
    'headquartered-in', 'provided-by', 'discusses'
  ))
}}
"""
    try:
        resp = requests.post(
            f"{OXIGRAPH_URL}/query",
            data=query,
            headers={"Content-Type": "application/sparql-query", "Accept": "application/json"},
            timeout=10,
        )
        resp.raise_for_status()
        results = []
        seen = set()
        for b in resp.json().get("results", {}).get("bindings", []):
            target_slug = b.get("targetSlug", {}).get("value", "")
            edge_type = b.get("edgeType", {}).get("value", "")
            key = (edge_type, target_slug)
            if key in seen:
                continue
            seen.add(key)
            results.append({
                "edge_type": edge_type,
                "target_slug": target_slug,
                "target_name": b.get("targetName", {}).get("value", ""),
                "target_class": b.get("targetClass", {}).get("value", ""),
                "target_def": b.get("targetDef", {}).get("value", "")[:200],
            })
        return results
    except Exception:
        return []


def run_claude_code_ce_graph(question: str, max_turns: int | None = None) -> dict:
    """CE Graph: extract entities → BM25 slug lookup → SPARQL neighbourhood → answer from graph data."""
    entities = _extract_entity_names(question)

    # BM25 search for concept slugs — skip doc/fact/bug-channel slugs
    concept_slugs = []
    seen: set[str] = set()
    for entity in entities[:5]:
        data = _ce_search(entity, limit=5)
        for r in data.get("results", []):
            slug = r.get("slug", "")
            rtype = r.get("type", "")
            if rtype == "Concept" and slug not in seen and not slug.startswith("doc-") and not slug.startswith("fact:") and not slug.startswith("bug-"):
                concept_slugs.append(slug)
                seen.add(slug)
                break

    # SPARQL: get entity info + full neighbourhood for each concept
    graph_context: list[str] = []
    source_files: set[str] = set()
    for slug in concept_slugs[:5]:
        info = _sparql_entity_info(slug)
        cls = info["entity_class"]
        label = f"[{cls}] " if cls else ""
        graph_context.append(f"### {label}{info['name']}")
        if info["definition"]:
            graph_context.append(f"Definition: {info['definition'][:200]}")

        # Get all typed edges (the actual graph relations)
        neighbours = _sparql_neighbourhood(slug)
        if neighbours:
            graph_context.append("Relations:")
            for n in neighbours[:20]:
                cls_tag = f"[{n['target_class']}] " if n["target_class"] else ""
                graph_context.append(f"  --[{n['edge_type']}]--> {cls_tag}{n['target_name']}")
                if n["target_def"]:
                    graph_context.append(f"     {n['target_def'][:150]}")

        # Get source docs for provenance
        docs = _sparql_source_docs(slug, max_docs=10)
        source_files.update(docs)
        graph_context.append("")

    graph_ctx = "\n".join(graph_context) if graph_context else "(no graph data found)"
    doc_list = sorted(source_files)[:10]
    doc_ctx = "\n".join(f"- {d}" for d in doc_list) if doc_list else "(none)"

    # Phase 1: Direct LLM call — answer from graph data alone (no tools).
    client = anthropic.Anthropic()
    graph_prompt = (
        f"Question: {question}\n\n"
        "## Knowledge graph data\n"
        f"{graph_ctx}\n\n"
        "Answer the question using ONLY the knowledge graph data above. "
        "The graph shows entities and their typed relationships (reported, affects, authored, etc.) "
        "extracted from source documents.\n\n"
        "If the graph data answers the question, respond with just the answer as a short list.\n"
        "If the graph data is clearly insufficient, respond with exactly: INSUFFICIENT"
    )
    try:
        llm_resp = client.messages.create(
            model=MODEL,
            max_tokens=1024,
            messages=[{"role": "user", "content": graph_prompt}],
        )
        llm_answer = llm_resp.content[0].text.strip()
        llm_in = llm_resp.usage.input_tokens
        llm_out = llm_resp.usage.output_tokens
    except Exception as e:
        llm_answer = "INSUFFICIENT"
        llm_in = llm_out = 0

    # If graph answered directly, return immediately.
    if "INSUFFICIENT" not in llm_answer.upper():
        return {
            "answer": llm_answer,
            "input_tokens": llm_in,
            "output_tokens": llm_out,
            "cost_usd": llm_in * 3e-6 + llm_out * 15e-6,
            "num_turns": 0,
            "tool_calls": [],
        }

    # Phase 2: Fall back to Claude Code agent with source files.
    prompt = (
        f"{question}\n\n"
        "## Knowledge graph context\n"
        f"{graph_ctx}\n\n"
        "## Source files to check\n"
        f"{doc_ctx}\n\n"
        "The graph data above was insufficient. Read the source files to find the answer."
    )

    return run_claude_code(prompt, add_dir=CONTEXT_DIR,
                          max_turns=max_turns or CC_MAX_TURNS,
                          system_prompt=CE_ROUTED_SYSTEM_PROMPT)


# ── Judge ───────────────────────────────────────────────────────────────────

def judge_answer(question: str, reference: str, candidate: str) -> tuple[dict, int, int]:
    """Judge a candidate answer against a reference. Returns (scores_dict, in_tok, out_tok).
    scores_dict has keys: correct (bool), found (int), total_ref (int), total_cand (int),
    recall (float), precision (float), f1 (float).
    """
    if isinstance(reference, list):
        reference = "\n".join(f"- {item}" for item in reference)
    is_unanswerable = reference.strip() == UNANSWERABLE_MARKER

    if is_unanswerable:
        # For unanswerable questions, check if candidate correctly says "none found" / "no results"
        system = (
            "You are a strict evaluator. The reference answer is 'NONE FOUND', meaning the "
            "question has no valid answer in the data. Determine if the candidate answer correctly "
            "identifies that there is no answer (e.g., 'none found', 'no results', 'could not find any', "
            "'there are no...', etc.) vs. providing a fabricated answer.\n"
            "Respond with exactly: CORRECT or INCORRECT"
        )
        user_msg = (
            f"Question: {question}\n\n"
            f"Reference answer: {reference}\n\n"
            f"Candidate answer: {candidate}"
        )
        verdict, in_tok, out_tok = call_claude(system, user_msg, model=JUDGE_MODEL, max_tokens=20, temperature=0)
        correct = "correct" in verdict.strip().lower()
        return {
            "correct": correct,
            "found": 1 if correct else 0, "total_ref": 1, "total_cand": 1,
            "recall": 1.0 if correct else 0.0,
            "precision": 1.0 if correct else 0.0,
            "f1": 1.0 if correct else 0.0,
        }, in_tok, out_tok

    # Answerable: count how many reference items the candidate found
    system = (
        "You are a strict evaluator. The reference answer contains a list of items (IDs, names, "
        "descriptions). Count how many of the reference items appear in the candidate answer "
        "(minor wording differences are OK, but the core factual content must match).\n"
        "Also count how many total items the candidate claims.\n\n"
        "Respond with EXACTLY this format, nothing else:\n"
        "FOUND: <number of reference items found in candidate>\n"
        "TOTAL_REF: <total reference items>\n"
        "TOTAL_CAND: <total candidate items>"
    )
    user_msg = (
        f"Question: {question}\n\n"
        f"Reference answer: {reference}\n\n"
        f"Candidate answer: {candidate}"
    )
    verdict, in_tok, out_tok = call_claude(system, user_msg, model=JUDGE_MODEL, max_tokens=60, temperature=0)

    # Parse FOUND / TOTAL_REF / TOTAL_CAND
    found, total_ref, total_cand = 0, 1, 1
    for line in verdict.strip().splitlines():
        line = line.strip()
        if line.upper().startswith("FOUND:"):
            try: found = int(re.search(r"\d+", line.split(":", 1)[1]).group())
            except: pass
        elif line.upper().startswith("TOTAL_REF:"):
            try: total_ref = int(re.search(r"\d+", line.split(":", 1)[1]).group())
            except: pass
        elif line.upper().startswith("TOTAL_CAND:"):
            try: total_cand = int(re.search(r"\d+", line.split(":", 1)[1]).group())
            except: pass

    total_ref = max(total_ref, 1)
    total_cand = max(total_cand, 1)
    recall = min(found / total_ref, 1.0)
    precision = min(found / total_cand, 1.0)
    f1 = 2 * precision * recall / (precision + recall) if (precision + recall) > 0 else 0.0

    return {
        "correct": found == total_ref,
        "found": found, "total_ref": total_ref, "total_cand": total_cand,
        "recall": round(recall, 4), "precision": round(precision, 4), "f1": round(f1, 4),
    }, in_tok, out_tok


# ── Output ──────────────────────────────────────────────────────────────────

def load_validation(limit: int | None = None) -> list[dict]:
    rows = []
    with open(VALIDATION_FILE) as f:
        for line in f:
            row = json.loads(line)
            # Normalize list answers to newline-separated string.
            if isinstance(row.get("answer"), list):
                row["answer"] = "\n".join(str(x) for x in row["answer"])
            rows.append(row)
            if limit and len(rows) >= limit:
                break
    return rows


def print_summary(results: list[dict], approaches: list[str]):
    print("\n" + "=" * 90)
    print("EVALUATION SUMMARY")
    print("=" * 90)

    header = f"{'Metric':<25}"
    for a in approaches:
        header += f"  {APPROACH_LABELS[a]:>20}"
    print(header)
    print("-" * (25 + 22 * len(approaches)))

    metrics = [
        ("accuracy", "Accuracy"),
        ("recall", "Recall"),
        ("precision", "Precision"),
        ("f1", "F1"),
        ("avg_elapsed", "Avg time (s)"),
        ("avg_cost", "Avg cost/Q (USD)"),
        ("total_cost", "Total cost (USD)"),
    ]
    for metric_key, metric_label in metrics:
        row = f"{metric_label:<25}"
        for a in approaches:
            vals = [r[a] for r in results if a in r and not r[a].get("error")]
            if not vals:
                row += f"  {'n/a':>20}"
                continue
            if metric_key == "accuracy":
                correct = sum(1 for v in vals if v.get("correct"))
                total = sum(1 for v in vals if "correct" in v)
                pct = f"{100*correct/total:.0f}%" if total else "?"
                row += f"  {correct}/{total} ({pct})" if total else f"  {'not judged':>20}"
            elif metric_key in ("recall", "precision", "f1"):
                scored = [v for v in vals if metric_key in v]
                if scored:
                    avg = sum(v[metric_key] for v in scored) / len(scored)
                    row += f"  {avg:>19.0%}"
                else:
                    row += f"  {'not judged':>20}"
            elif metric_key == "total_cost":
                cost = sum(v.get("cost_usd", 0) for v in vals)
                row += f"  ${cost:>19.4f}"
            elif metric_key == "avg_cost":
                costs = [v.get("cost_usd", 0) for v in vals]
                avg = sum(costs) / len(costs) if costs else 0
                row += f"  ${avg:>19.4f}"
            elif metric_key == "avg_elapsed":
                avg = sum(v.get("elapsed_s", 0) for v in vals) / len(vals)
                row += f"  {avg:>20.1f}"
        print(row)

    print("=" * (25 + 22 * len(approaches)))
    layer_info = f"  |  CE Layer: {EVAL_LAYER}" if EVAL_LAYER > 0 else ""
    types_info = f"  |  Search Types: {EVAL_SEARCH_TYPES}" if EVAL_SEARCH_TYPES else ""
    print(f"\nModel: {MODEL}  |  Judge: {JUDGE_MODEL}  |  Questions: {len(results)}{types_info}{layer_info}")

    # Graph stats from CE health endpoint
    if any(a in approaches for a in ("ce", "ce_hybrid")):
        try:
            import urllib.request
            resp = urllib.request.urlopen(f"{CE_BASE_URL}/healthz", timeout=3)
            health = json.loads(resp.read())
            parts = [f"{k}: {v}" for k, v in health.items() if k != "status"]
            if parts:
                print(f"Graph: {' | '.join(parts)}")
        except Exception:
            pass


# ── Report generator ───────────────────────────────────────────────────────

def generate_report(results: list[dict], approaches: list[str], results_file: Path, graph_stats: dict):
    """Generate a markdown report matching the herb500 eval report format."""
    from datetime import date

    report_file = results_file.with_suffix(".md")
    lines = []

    def w(s=""): lines.append(s)

    def _ref_str(r):
        ref = r.get("reference", "")
        return "\n".join(ref) if isinstance(ref, list) else ref

    n_answerable = sum(1 for r in results if r and _ref_str(r).strip() != UNANSWERABLE_MARKER)
    n_unanswerable = sum(1 for r in results if r and _ref_str(r).strip() == UNANSWERABLE_MARKER)

    # Helper: compute aggregate metrics for an approach
    def agg(a: str) -> dict:
        vals = [r[a] for r in results if r and a in r and not r[a].get("error")]
        if not vals:
            return {}
        scored = [v for v in vals if "recall" in v]
        n = len(vals)
        accuracy = sum(1 for v in vals if v.get("correct")) / max(sum(1 for v in vals if "correct" in v), 1)
        recall = sum(v.get("recall", 0) for v in scored) / len(scored) if scored else 0
        precision = sum(v.get("precision", 0) for v in scored) / len(scored) if scored else 0
        f1 = sum(v.get("f1", 0) for v in scored) / len(scored) if scored else 0
        avg_cost = sum(v.get("cost_usd", 0) for v in vals) / n if n else 0
        avg_elapsed = sum(v.get("elapsed_s", 0) for v in vals) / n if n else 0
        errors = sum(1 for r in results if r and a in r and r[a].get("error"))
        return {
            "n": n, "errors": errors,
            "accuracy": accuracy, "recall": recall, "precision": precision, "f1": f1,
            "avg_cost": avg_cost, "avg_elapsed": avg_elapsed,
        }

    # ── Header ──
    w("# Herb 500 Evaluation Report")
    w(f"**Claude Code vs. Claude Code + Context Engine**")
    w(f"Enterprise Knowledge Retrieval Benchmark — {date.today().strftime('%B %Y')}")
    w()
    w(f"Model: `{MODEL}` | Judge: `{JUDGE_MODEL}` | Dataset: Herb 500")
    w(f"Questions: {len(results)} ({n_answerable} answerable, {n_unanswerable} unanswerable)")
    if ANSWERABLE_TURNS:
        w(f"Turns: {ANSWERABLE_TURNS} (answerable), {UNANSWERABLE_TURNS} (unanswerable)")
    w()

    # ── 1. Executive Summary ──
    w("## 1. Executive Summary")
    w()
    summaries = []
    for a in approaches:
        m = agg(a)
        if not m:
            continue
        summaries.append(
            f"- **{APPROACH_LABELS[a]}**: {m['recall']:.0%} recall, {m['precision']:.0%} precision, "
            f"{m['f1']:.0%} F1, {m['accuracy']:.0%} exact-match accuracy, ${m['avg_cost']:.2f}/question"
        )
    w("\n".join(summaries))
    w()

    # ── 2. Methodology ──
    w("## 2. Methodology")
    w()
    w("### Approaches")
    for a in approaches:
        w(f"- **{APPROACH_LABELS[a]}** (`{a}`)")
    w()
    w("### Configuration")
    w(f"- Agent model: `{MODEL}`")
    w(f"- Judge model: `{JUDGE_MODEL}`")
    if ANSWERABLE_TURNS:
        w(f"- Max turns (answerable): {ANSWERABLE_TURNS}")
    if UNANSWERABLE_TURNS:
        w(f"- Max turns (unanswerable): {UNANSWERABLE_TURNS}")
    w(f"- Budget per question: ${CC_MAX_BUDGET:.2f}")
    w()
    if graph_stats:
        parts = [f"{k}: {v}" for k, v in graph_stats.items() if k != "status"]
        w(f"### Graph State")
        w(f"- {' | '.join(parts)}")
        w()

    # ── 3. Results Table ──
    w("## 3. Results — Task Completion Metrics")
    w()
    header = "| Approach | N | Accuracy | Recall | Precision | F1 | Cost/Q |"
    sep =    "|----------|---|----------|--------|-----------|-------|--------|"
    w(header)
    w(sep)
    for a in approaches:
        m = agg(a)
        if not m:
            continue
        w(f"| {APPROACH_LABELS[a]} | {m['n']} | {m['accuracy']:.0%} | {m['recall']:.0%} | "
          f"{m['precision']:.0%} | {m['f1']:.0%} | ${m['avg_cost']:.2f} |")
    w()

    # ── 4. Per-Question Analysis ──
    w("## 4. Per-Question Analysis")
    w()
    # Build per-question recall table
    q_header = "| Q# | Description |"
    q_sep = "|-----|-------------|"
    for a in approaches:
        q_header += f" {APPROACH_LABELS[a]} |"
        q_sep += "------|"
    w(q_header)
    w(q_sep)

    for i, r in enumerate(results):
        if r is None:
            continue
        q_num = r.get("q_uid", f"Q{i+1}")
        desc = r["question"][:60] + "..." if len(r["question"]) > 60 else r["question"]
        row = f"| {q_num} | {desc} |"
        for a in approaches:
            if a in r and not r[a].get("error"):
                rec = r[a].get("recall", 0)
                row += f" {rec:.0%} |"
            elif a in r and r[a].get("error"):
                row += " error |"
            else:
                row += " — |"
        w(row)
    w()

    # ── 5. Answerable vs Unanswerable breakdown ──
    w("## 5. Answerable vs Unanswerable Breakdown")
    w()
    for category, marker_check in [("Answerable", False), ("Unanswerable", True)]:
        w(f"### {category}")
        cat_header = "| Approach | N | Accuracy | Recall | Precision | F1 |"
        cat_sep = "|----------|---|----------|--------|-----------|-------|"
        w(cat_header)
        w(cat_sep)
        for a in approaches:
            cat_results = [
                r[a] for r in results if r and a in r and not r[a].get("error")
                and (_ref_str(r).strip() == UNANSWERABLE_MARKER) == marker_check
            ]
            if not cat_results:
                continue
            n = len(cat_results)
            scored = [v for v in cat_results if "recall" in v]
            acc = sum(1 for v in cat_results if v.get("correct")) / max(sum(1 for v in cat_results if "correct" in v), 1)
            rec = sum(v.get("recall", 0) for v in scored) / len(scored) if scored else 0
            prec = sum(v.get("precision", 0) for v in scored) / len(scored) if scored else 0
            f1 = sum(v.get("f1", 0) for v in scored) / len(scored) if scored else 0
            w(f"| {APPROACH_LABELS[a]} | {n} | {acc:.0%} | {rec:.0%} | {prec:.0%} | {f1:.0%} |")
        w()

    # ── 6. Tool Usage ──
    w("## 6. Tool Usage")
    w()
    for a in approaches:
        all_tools: list[str] = []
        for r in results:
            if r is None or a not in r or r[a].get("error"):
                continue
            all_tools.extend(r[a].get("tool_calls", []))
        if all_tools:
            counts = Counter(all_tools)
            total = len(all_tools)
            w(f"### {APPROACH_LABELS[a]} ({total} total calls)")
            w("| Tool | Count | % |")
            w("|------|-------|---|")
            for tool, cnt in counts.most_common():
                w(f"| {tool} | {cnt} | {cnt*100//total}% |")
            w()

    # ── 7. Failure Analysis ──
    w("## 7. Failure Analysis")
    w()
    for a in approaches:
        failures = []
        for r in results:
            if r is None or a not in r or r[a].get("error"):
                continue
            if r[a].get("recall", 1) < 0.5:
                failures.append(r)
        if failures:
            w(f"### {APPROACH_LABELS[a]} — low recall questions ({len(failures)})")
            for r in failures:
                rec = r[a].get("recall", 0)
                w(f"- **{r.get('q_uid', '?')}** ({r['question'][:80]}): recall={rec:.0%}")
            w()

    # ── 8. Post-processing Decision ──
    w("## 8. Post-processing Decision")
    w()
    best_a = max(approaches, key=lambda a: agg(a).get("f1", 0))
    best = agg(best_a)
    baseline_a = "cc" if "cc" in approaches else approaches[0]
    baseline = agg(baseline_a)
    if best and baseline:
        delta_recall = best.get("recall", 0) - baseline.get("recall", 0)
        delta_f1 = best.get("f1", 0) - baseline.get("f1", 0)
        w(f"**Best approach**: {APPROACH_LABELS[best_a]} (F1={best['f1']:.0%})")
        w(f"**vs baseline** ({APPROACH_LABELS[baseline_a]}): recall delta = {delta_recall:+.0%}, F1 delta = {delta_f1:+.0%}")
        w()
        if best["f1"] >= 0.6:
            w("**Recommendation**: Results are strong enough to consolidate and ship.")
        elif best["f1"] >= 0.4:
            w("**Recommendation**: Moderate results. Consider iterating on extraction quality "
              "or graph coverage before consolidating.")
        else:
            w("**Recommendation**: Results are weak. Iterate on the graph (fact extraction, "
              "domain coverage) and rerun before consolidating.")
    w()

    report_text = "\n".join(lines)
    report_file.write_text(report_text)
    print(f"\nReport saved to: {report_file}")
    return report_file


# ── Main ────────────────────────────────────────────────────────────────────

def run_eval(args):
    RESULTS_DIR.mkdir(exist_ok=True)
    layer_suffix = f"_layer{EVAL_LAYER}" if EVAL_LAYER > 0 else ""
    types_suffix = f"_types_{EVAL_SEARCH_TYPES.replace(',', '_')}" if EVAL_SEARCH_TYPES else ""
    dataset_tag = f"_{args.dataset}" if args.dataset != "feta" else ""
    extra_tag = f"_{args.tag}" if args.tag else ""
    results_file = RESULTS_DIR / f"eval_results{dataset_tag}{types_suffix}{layer_suffix}{extra_tag}.jsonl"

    approaches = args.approaches if args.approaches else APPROACH_KEYS
    validation = load_validation(args.limit)
    print(f"Loaded {len(validation)} questions from {VALIDATION_FILE}")

    # ── Judge-only mode ──
    if args.judge_only:
        if not results_file.exists():
            print("No existing results file found. Run eval first.", file=sys.stderr)
            sys.exit(1)
        existing = []
        with open(results_file) as f:
            for line in f:
                existing.append(json.loads(line))
        print(f"Loaded {len(existing)} existing results for re-judging")
        judge_tokens = {"input": 0, "output": 0}
        for i, row in enumerate(existing):
            for a in approaches:
                if a not in row or row[a].get("error"):
                    continue
                if "correct" in row[a] and not args.force:
                    continue
                scores, jt_in, jt_out = judge_answer(row["question"], row["reference"], row[a]["answer"])
                row[a].update(scores)
                judge_tokens["input"] += jt_in
                judge_tokens["output"] += jt_out
                label = "correct" if scores["correct"] else "INCORRECT"
                rec = f" R={scores['recall']:.0%}" if "recall" in scores else ""
                print(f"  [{i+1}/{len(existing)}] {APPROACH_LABELS[a]}: {label}{rec}")
                time.sleep(0.1)
        with open(results_file, "w") as f:
            for row in existing:
                f.write(json.dumps(row, ensure_ascii=False) + "\n")
        print(f"\nJudge tokens: {judge_tokens['input']:,} in / {judge_tokens['output']:,} out")
        print_summary(existing, approaches)
        generate_report(existing, approaches, results_file, {})
        return

    # ── Setup ──
    if EVAL_LAYER > 0 and "ce" in approaches:
        print(f"CE layer filter: layer {EVAL_LAYER} (most-connected nodes)")

    rag_approaches = {"rag", "rag5", "rag_oracle", "ce_hybrid"}
    retriever = None
    if rag_approaches & set(approaches):
        print("Indexing wiki pages for RAG retriever...")
        chunks = load_wiki_chunks()
        retriever = BM25()
        retriever.index(chunks)
        print(f"  Indexed {len(chunks)} chunks from {len(list(CONTEXT_DIR.glob('*.md')))} files")

    graph_stats = {}
    ce_approaches = {"ce", "ce_hybrid", "ce_facts", "ce_prove"}
    if ce_approaches & set(approaches):
        if MCP_CONFIG.exists():
            print(f"Context Engine MCP config: {MCP_CONFIG}")
        else:
            print(f"WARNING: MCP config not found at {MCP_CONFIG} — CE approaches may fail")
        try:
            import urllib.request
            resp = urllib.request.urlopen(f"{CE_BASE_URL}/healthz", timeout=3)
            graph_stats = json.loads(resp.read())
            parts = [f"{k}: {v}" for k, v in graph_stats.items() if k != "status"]
            print(f"Graph nodes: {' | '.join(parts)}")
        except Exception:
            print("WARNING: Could not reach CE health endpoint — graph stats unavailable")

    # ── Run ──
    import threading
    results_lock = threading.Lock()
    results = [None] * len(validation)
    totals = {"input": 0, "output": 0}
    judge_totals = {"input": 0, "output": 0}

    PARALLEL_QUESTIONS = 6  # run N questions at once

    def _turns_for(a: str, reference: str) -> int | None:
        """Resolve per-question turn limit based on answerability."""
        ref_str = "\n".join(f"- {item}" for item in reference) if isinstance(reference, list) else reference
        is_unanswerable = ref_str.strip() == UNANSWERABLE_MARKER
        if is_unanswerable and UNANSWERABLE_TURNS is not None:
            return UNANSWERABLE_TURNS
        if not is_unanswerable and ANSWERABLE_TURNS is not None:
            return ANSWERABLE_TURNS
        return None  # fall back to approach default

    CE_MAX_RETRIES = 2  # retry CE approaches up to N times on MCP failure

    def run_single_approach(a, question, retriever_ref, doc_name="", reference=""):
        try:
            turns = _turns_for(a, reference)
            is_ce = a.startswith("ce")
            max_attempts = CE_MAX_RETRIES + 1 if is_ce else 1

            for attempt in range(max_attempts):
                t0 = time.time()
                if a == "rag":
                    out = run_rag(question, retriever_ref)
                elif a == "rag5":
                    out = run_rag5(question, retriever_ref)
                elif a == "rag_oracle":
                    out = run_rag_oracle(question, doc_name, retriever_ref)
                elif a == "cc":
                    out = run_claude_code_bare(question, max_turns=turns)
                elif a == "ce":
                    out = run_claude_code_ce(question, max_turns=turns)
                elif a == "ce_hybrid":
                    out = run_claude_code_ce_hybrid(question, retriever_ref)
                elif a == "ce_facts":
                    out = run_claude_code_ce_facts(question, max_turns=turns)
                elif a == "ce_prove":
                    out = run_claude_code_ce_prove(question, max_turns=turns)
                elif a == "ce_routed":
                    out = run_claude_code_ce_routed(question, max_turns=turns)
                elif a == "ce_sparql":
                    out = run_claude_code_ce_sparql(question, max_turns=turns)
                elif a == "ce_graph":
                    out = run_claude_code_ce_graph(question, max_turns=turns)
                else:
                    return a, None
                out["elapsed_s"] = round(time.time() - t0, 2)

                if is_ce and _is_mcp_failure(out) and attempt < max_attempts - 1:
                    print(f"    ⟳ {a} MCP failure detected, retrying ({attempt + 1}/{CE_MAX_RETRIES})...")
                    out["mcp_retry"] = attempt + 1
                    continue
                if is_ce and attempt > 0:
                    out["mcp_retries"] = attempt
                return a, out

            return a, out
        except Exception as e:
            return a, {"answer": f"ERROR: {e}", "input_tokens": 0, "output_tokens": 0, "elapsed_s": 0, "error": True}

    def run_question(i, row):
        question = row["question"]
        raw_ref = row["answer"]
        reference = "\n".join(f"- {item}" for item in raw_ref) if isinstance(raw_ref, list) else raw_ref
        doc_name = row["doc_name"]

        result = {
            "q_uid": row.get("q_uid"),
            "doc_name": doc_name,
            "question": question,
            "reference": reference,
        }

        # Run all approaches in parallel
        with ThreadPoolExecutor(max_workers=len(approaches)) as executor:
            futures = {executor.submit(run_single_approach, a, question, retriever, doc_name, reference): a for a in approaches}
            for future in as_completed(futures):
                a, out = future.result()
                if out is None:
                    continue

                with results_lock:
                    totals["input"] += out.get("input_tokens", 0)
                    totals["output"] += out.get("output_tokens", 0)

                if not args.skip_judge and not out.get("error"):
                    scores, jt_in, jt_out = judge_answer(question, reference, out["answer"])
                    out.update(scores)
                    with results_lock:
                        judge_totals["input"] += jt_in
                        judge_totals["output"] += jt_out
                    verdict = "correct" if scores["correct"] else "INCORRECT"
                    if "recall" in scores:
                        verdict += f" R={scores['recall']:.0%}"
                else:
                    verdict = "error" if out.get("error") else "skipped"

                result[a] = out
                in_t = out.get("input_tokens", 0)
                out_t = out.get("output_tokens", 0)
                cost = out.get("cost_usd", 0)
                elapsed = out.get("elapsed_s", 0)
                tools = out.get("tool_calls", [])
                cost_str = f"  ${cost:.4f}" if cost else ""
                tools_str = f"  tools={Counter(tools).most_common()}" if tools else ""
                print(f"  [{i+1}/{len(validation)}] {APPROACH_LABELS[a]:>15}: {in_t:>6} in / {out_t:>4} out  {elapsed:>5.1f}s{cost_str}  [{verdict}]{tools_str}")

        results[i] = result

        # Write completed results so far
        with results_lock:
            done = [r for r in results if r is not None]
            with open(results_file, "w") as f:
                for r in done:
                    f.write(json.dumps(r, ensure_ascii=False) + "\n")

            counts = {a: sum(1 for r in done if r.get(a, {}).get("correct")) for a in approaches}
            score_str = "  ".join(f"{APPROACH_LABELS.get(a, a)} {counts[a]}" for a in approaches)
            print(f"  >> {len(done)}/{len(validation)} done — {score_str}")

    # Run questions in batches of PARALLEL_QUESTIONS
    for batch_start in range(0, len(validation), PARALLEL_QUESTIONS):
        batch = list(enumerate(validation[batch_start:batch_start + PARALLEL_QUESTIONS], batch_start))
        print(f"\n--- Batch {batch_start//PARALLEL_QUESTIONS + 1}: questions {batch_start+1}-{min(batch_start+PARALLEL_QUESTIONS, len(validation))} ---")
        with ThreadPoolExecutor(max_workers=PARALLEL_QUESTIONS) as executor:
            futures = [executor.submit(run_question, i, row) for i, row in batch]
            for f in futures:
                f.result()  # wait for batch to complete

    print(f"\n\nGeneration tokens: {totals['input']:,} in / {totals['output']:,} out")
    if not args.skip_judge:
        print(f"Judge tokens:      {judge_totals['input']:,} in / {judge_totals['output']:,} out")
    print(f"Results saved to: {results_file}")
    print_summary(results, approaches)

    # Generate markdown report
    if not args.skip_judge:
        generate_report(results, approaches, results_file, graph_stats)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description="UDA-QA Feta evaluation")
    parser.add_argument("--dataset", choices=list(DATASETS.keys()), default="feta",
                        help="Eval dataset (default: feta)")
    parser.add_argument("--limit", type=int, default=None, help="Max questions to evaluate")
    parser.add_argument("--approaches", nargs="+", choices=APPROACH_KEYS, default=None,
                        help="Which approaches to run (default: all three)")
    parser.add_argument("--skip-judge", action="store_true", help="Skip accuracy judging")
    parser.add_argument("--judge-only", action="store_true", help="Re-judge existing results")
    parser.add_argument("--force", action="store_true", help="Re-judge even already-judged results")
    parser.add_argument("--model", default=None, help=f"Override generation model (default: {MODEL})")
    parser.add_argument("--max-turns", type=int, default=None, help=f"Max Claude Code turns (default: {CC_MAX_TURNS})")
    # TODO: extend layer support to run across all 3 layers and compare results
    parser.add_argument("--layer", type=int, default=0,
                        help="Graph layer filter for CE approach (0=no filter, 1=most-connected, 2=mid, 3=least-connected; default: 0)")
    parser.add_argument("--search-types", default="",
                        help="Node types to search for CE approach: concept, fact, domain, all (default: concept only)")
    parser.add_argument("--validation-file", default=None,
                        help="Override validation JSONL file (default: dataset's validation.jsonl)")
    parser.add_argument("--tag", default="",
                        help="Extra tag appended to results filename (e.g. 'failures')")
    parser.add_argument("--answerable-turns", type=int, default=None,
                        help="Max turns for answerable questions (overrides --max-turns for answerable)")
    parser.add_argument("--unanswerable-turns", type=int, default=None,
                        help="Max turns for unanswerable questions (overrides --max-turns for unanswerable)")
    args = parser.parse_args()

    # Update paths based on dataset selection
    ds = DATASETS[args.dataset]
    CONTEXT_DIR = ds["context"]
    VALIDATION_FILE = Path(args.validation_file) if args.validation_file else ds["validation"]

    if not CONTEXT_DIR.exists():
        print(f"ERROR: context dir not found: {CONTEXT_DIR}", file=sys.stderr)
        print(f"Run the download script first. See eval/unstructured/RUNBOOK.md", file=sys.stderr)
        sys.exit(1)
    if not VALIDATION_FILE.exists():
        print(f"ERROR: validation file not found: {VALIDATION_FILE}", file=sys.stderr)
        print(f"Run the download script first. See eval/unstructured/RUNBOOK.md", file=sys.stderr)
        sys.exit(1)

    if args.model:
        MODEL = args.model
    if args.max_turns:
        CC_MAX_TURNS = args.max_turns
        CC_MAX_TURNS_CE = args.max_turns
    EVAL_LAYER = args.layer
    EVAL_SEARCH_TYPES = args.search_types
    ANSWERABLE_TURNS = args.answerable_turns
    UNANSWERABLE_TURNS = args.unanswerable_turns

    run_eval(args)
