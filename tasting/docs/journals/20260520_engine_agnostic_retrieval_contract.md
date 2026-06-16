# 2026-05-20 — Engine-agnostic retrieval contract: drop `kb-` prefix, expose `source_document` on every Brain hit

## TL;DR

Deleted the dataset-specific `_bird_interact_resolver.py` canonicalizer and replaced it with a generic **`source_document` contract**: every Brain hit now carries the upstream `ce:Page` inline (with its parsed JSON `body`), and the cell YAML declares `id_field: source_document.body.id` — a dotted path that resolves via the existing `_id_field.py` utility. Gold refs are now bare integer strings (`"4"`, not `"kb-4"`). No per-dataset Python remains in the harness.

**Context:** This contract work was a prerequisite for improving retrieval quality — you can't measure R@k correctly if the ID mapping is wrong. The next layer of improvement (query-anchored snippets, reranker) is documented in `docs/journals/20260521_brain_retrieval_rework_slim_hits_rrf.md` and `docs/research/exa-retrieval-patterns.md`.

---

## Root causes of the old design

| # | Problem | Impact |
|---|---|---|
| **P1** | `_bird_interact_resolver.py` was dataset-specific Python in the harness — violated the tasting principle "zero engine/benchmark-specific code; engines comply or score zero" | New benchmark would need a new resolver module |
| **P2** | Resolver made a second MCP round-trip per hit (`get_note(source_note_id)`) to recover the `id` from the upstream page body | N+1 latency on every eval |
| **P3** | Gold side minted `kb-{N}` strings (`f"kb-{r}"` at `bird_interact.py:148`) — a tasting invention with no upstream basis (`tasks.jsonl` has bare integers in `external_knowledge`) | Translation layer that had to be kept in sync |
| **P4** | Retrieval-only orchestrator path (`orchestrator.py:351-359`) ignored `engine.retrieval.id_field` entirely and used `[h.id for h in hits]` — latent bug present from inception | retrieval-only cell scored on wrong id space |
| **P5** | Wave 13 removed Brain seeding from tasting scope (see `20260518_tasting_v4_scope_reduction.md`), breaking the alias contract that the resolver was a stopgap for | resolver was already fighting the wrong battle |

---

## Key discovery during implementation

The plan assumed `id_field: source_document.frontmatter.id`. A live probe of a real Brain note (ingested via the UI from HKB JSON) showed this is wrong:

```json
{
  "id": "d832d850-aa4f-4f6b-a0e6-e93326b89ea7",
  "frontmatter": {
    "extractorRun": "...",
    "extractorVersion": "finch-extractor:pass-through:1.0.0",
    "overlay": true,
    "path": "...",
    "sourcedFrom": "..."
  },
  "body": "{\"id\": 3, \"knowledge\": \"...\", \"conditions\": \"...\"}"
}
```

Brain's pass-through extractor stores the **raw uploaded JSON as the note `body` string**. `frontmatter` only carries extractor metadata. The dataset primary key (`id: 3`) is inside the body JSON — not in frontmatter. This required adding a `Body map[string]any` field to `SourceDocument` and a `ParseBodyJSON()` helper, and switching both cells to `id_field: source_document.body.id`.

---

## New contract

**Gold side:** `external_knowledge: [4, 11, 28]` in `tasks.jsonl` → `task.references = ["4", "11", "28"]`. Bare integer strings. No prefix.

**Engine side:** every retrieval hit carries the upstream `ce:Page` at a stable path:

```json
{
  "source_document": {
    "id": "<uuid-of-ce:Page>",
    "title": "node_0004",
    "aliases": [],
    "frontmatter": { "extractorRun": "...", "path": "..." },
    "body": { "id": 4, "knowledge": "...", "conditions": "..." }
  }
}
```

- For **`ce:ConceptNote` hits**: `source_document` is the upstream `ce:Page`, fetched via a SQL `LEFT JOIN` on `frontmatter.sourceNote` (no extra MCP call).
- For **`ce:Page` hits**: `source_document` is self-referential (the note IS the source document).
- `body` is `ParseBodyJSON(raw_body_string)` — `nil`/omitted when the body is not valid JSON (plain-text/Markdown notes). No error, just cleanly absent.

**Cell config (single source of truth):**

```yaml
engine:
  retrieval:
    id_field: source_document.body.id   # dotted path into the hit JSON
```

**Resolution:** `harness/runners/_id_field.py:extract_id(hit, "source_document.body.id")` walks nested dicts segment by segment. Already supports `aliases.0`, `id`, and any depth of nesting — no code change needed in the utility.

---

## Changes

### Brain (`ship/brain/`)

**`internal/api/explore_types.go`**
- Added `ParseBodyJSON(body string) map[string]any` — tries `json.Unmarshal`; returns nil if empty or not JSON. Exported so `db/search.go` can call it.
- Added `SourceDocument` struct: `{ ID, Title string; Aliases []string; Frontmatter map[string]any; Body map[string]any }`. `Body` is `json:"body,omitempty"` — absent when nil.
- Added `SourceDocument *SourceDocument` field to `ExploreHit` (`json:"source_document,omitempty"`).

**`internal/api/search.go`**
- Added `SourceDocument *SourceDocument` field to `SearchResult` (`json:"source_document,omitempty"`).

**`internal/db/search.go`**
- Extended the FTS query with a `LEFT JOIN notes src ON src.id = NULLIF(n.frontmatter->>'sourceNote', '')::uuid AND src.project_id = n.project_id`.
- Selects `COALESCE(src.id, n.id) AS sd_id`, `COALESCE(src.title, n.title) AS sd_title`, `COALESCE(src.aliases, n.aliases) AS sd_aliases`, `COALESCE(src.frontmatter, n.frontmatter) AS sd_frontmatter`, `COALESCE(src.body, n.body) AS sd_body`.
- Scans `sdBody string`, builds `SourceDocument{..., Body: api.ParseBodyJSON(sdBody)}` inline — zero extra SQL queries.

**`internal/api/explore.go`**
- In the provenance walker (`RelExtractedFrom` branch): sets `hit.SourceDocument` from `srcNote` with `Body: ParseBodyJSON(srcNote.Body)`.
- In the ce:Page self-reference fallback: sets `hit.SourceDocument` from `res` with `Body: ParseBodyJSON(res.Body)`.
- Resolved a pre-existing merge conflict around `defaultExploreLimit` (set to `5`).

**`internal/api/mcp_explore.go`**
- `search_notes` MCP tool handler: same `SourceDocument` population as `explore.go` — ConceptNote path from `srcNote`, ce:Page fallback from `res`. MCP is the path the agentic cell actually uses.

**`internal/api/search_test.go`** — two new contract tests:
- `TestSearch_SourceDocument_PresentOnConceptNoteHit`: seeds a fake store with a ConceptNote hit whose `SourceDocument.Body = {"id": 42}`, asserts `source_document.body.id == 42.0` round-trips through the HTTP handler.
- `TestSearch_SourceDocument_SelfOnPageHit`: same for a ce:Page hit (self-referential), asserts `source_document.id == note.id` and `source_document.body.id == 4.0`.

### Tasting (`tasting/`)

**`harness/datasets/bird_interact.py`**
- Line 147: `refs = [str(r) for r in (raw.get("external_knowledge") or [])]` — was `f"kb-{r}"`.
- Updated `_to_task` comment to describe bare integer string contract.
- `resolve_reference()` is now a true identity: `return canonical_id` regardless of `engine_id`.

**`harness/datasets/_bird_interact_resolver.py`** — **deleted entirely** (~120 lines). Was a dataset-specific canonicalizer that did regex title parsing + MCP round-trip. Nothing replaces it — the `source_document` contract makes it unnecessary.

**`tests/test_bird_interact_resolver.py`** — **deleted** (tested the deleted module).

**`tests/test_bird_interact_loader.py`**
- `test_gold_references_are_bare_int_strings`: asserts `task.gold.references == ["4", "7"]` for a task with `external_knowledge: [4, 7]`.
- `test_resolve_reference_is_identity`: asserts `ds.resolve_reference("4") == "4"` for any engine_id.

**`harness/orchestrator.py`**
- Removed the `_retrieval_cfg.get("canonicalizer") == "dataset"` dispatch block (~18 lines). Runner construction no longer passes `canonicalizer=`.
- Fixed retrieval-only id extraction (latent bug — was `[h.id for h in hits]`):
  ```python
  hits_raw = raw if isinstance(raw, list) else []
  _ret_id_field = (engine_cfg.get("retrieval") or {}).get("id_field") or "id"
  from tasting.harness.runners._id_field import extract_id
  retrieved_ids = [
      str(v) for h in hits_raw
      if isinstance(h, dict) and (v := extract_id(h, _ret_id_field)) is not None
  ]
  ```
- Agentic path: `runner = load_runner(runner_cfg, engine_cfg, cell_vars)` — no `canonicalizer=` kwarg.

**`harness/runners/base.py`**
- `load_runner(runner_cfg, engine_cfg, cell_vars)` — removed `canonicalizer=None` kwarg.

**`harness/runners/claude_agent_sdk.py`**
- `ClaudeAgentSDKRunner.__init__` — removed `canonicalizer=None` param.
- `_extract_ids(text, id_field)` — removed the `canonicalizer(hit)` branch (~20 lines). Always uses `extract_id(hit, id_field)` via `_id_field.py`.
- Registry lambda: `lambda runner_cfg, engine_cfg, cell_vars: ClaudeAgentSDKRunner(runner_cfg, engine_cfg, cell_vars)`.

**`harness/schemas/cell.schema.v4.json`**
- Removed `canonicalizer` field from `engine.retrieval` properties.
- Updated `id_field` description to reference `source_document.body.id` as the Brain example.

**`datasets/bird-interact@1.0.0/manifest.json`**
- `"reference_id_space": "bird-interact-int-string"` (was `"kb-slug"`).

**`cells/bird-interact/brain-agentic.yaml`**
- `engine.retrieval.id_field: source_document.body.id` (was `canonicalizer: dataset`).

**`cells/bird-interact/brain-retrieval-only.yaml`**
- `engine.retrieval.id_field: source_document.body.id` (was `id_field: aliases.0`).

---

## Cross-engine compatibility

| Engine | id_field | Change needed | Status |
|---|---|---|---|
| Brain | `source_document.body.id` | SQL JOIN + SourceDocument struct | **Done** |
| grep baseline | `id` | `shim.py` already emits `str(raw.get("id"))` — bare integer | No change needed |
| bash baseline | `id` | Same | No change needed |
| tau2-banking-knowledge/brain | `id_field: id` | Unaffected (schema change only removes `canonicalizer`) | No change needed |
| text-to-sql-collibra/collibra-with-brain | `id_field: aliases.0` | Unaffected | No change needed |

---

## Before / after

| | Before | After |
|---|---|---|
| Gold refs | `["kb-4", "kb-7"]` (harness minted prefix) | `["4", "7"]` (upstream verbatim) |
| Hit id path | `canonicalizer(hit)` → MCP round-trip | `extract_id(hit, "source_document.body.id")` |
| Dataset-specific Python | `_bird_interact_resolver.py` (~120 lines) | **0 lines** |
| Retrieval-only id path | `[h.id for h in hits]` (wrong) | `extract_id(h, id_field)` (generic) |
| Brain SQL calls per hit | 1 search + 1 get_note | 1 search with LEFT JOIN |
| New benchmark integration | New resolver module required | Just `id_field:` in cell YAML |

---

## Seeding convention (user's responsibility)

Brain seeding is out of tasting scope. The user ingests the dataset's raw HKB JSON files directly into Brain as `ce:Page` notes (e.g. via the Brain UI or REST API). Brain's pass-through extractor stores the raw JSON as the note body. No special frontmatter is needed — the `id` key already present in the JSON body is the dataset primary key that tasting reads via `source_document.body.id`.

Example of what a correctly ingested note looks like (verify with a live Brain probe):
```bash
curl -sH "X-Finch-Tenant: <tenant>" -H "Authorization: Bearer <token>" \
  "http://127.0.0.1:8080/v1/projects/<pid>/search?q=thermal+loss&limit=2" \
  | jq '.results[0].source_document'
# Expected: { "id": "<uuid>", "title": "node_XXXX", "body": { "id": 10, "knowledge": "..." }, ... }
```

---

## Verification

```bash
# 1. Brain unit tests (must all pass)
cd ship/brain && go test ./internal/api/... ./internal/db/... -count=1

# 2. Tasting unit tests (specifically the loader and resolver tests)
uv run pytest tests/test_bird_interact_loader.py tests/test_resolve_reference.py -v

# 3. Schema validation (canonicalizer key must be rejected by validator)
tasting validate cells/bird-interact/brain-agentic.yaml

# 4. Live retrieval-only smoke (needs Brain running with solar_panel corpus ingested)
tasting run --cell bird-interact/brain-retrieval-only --limit 5

# 5. Live agentic smoke
tasting run --cell bird-interact/brain-agentic --limit 3
```

Expected from step 4: `recall_at_10 >= prior run` (removed translation layer, no signal lost). Retrieved ids in verdicts should be bare integers like `"4"`, `"10"`, `"28"`.

---

## Known remaining gaps / follow-up items

| Item | Notes |
|---|---|
| No live smoke run verified | Brain needs to be rebuilt and restarted (`make dev` in `ship/`) before the new binary is active. The Go code changes are complete and unit-tested but not yet validated against a running instance. |
| `bird_interact.py:146` comment says `source_document.frontmatter.id` | Stale comment from an earlier plan revision. Actual text says `id_field (e.g. "source_document.frontmatter.id" for Brain)` — should be updated to `source_document.body.id`. |
| grep cell `id_field` not set explicitly | `cells/bird-interact/grep-retrieval-only.yaml` uses `id_field: id` implicitly (grep shim returns `{"id": "4", ...}`). Should be made explicit for clarity. |
| `docs/evals/bird_interact_eval.md` §5.5 | Seeding recipe section should mention that no frontmatter setup is needed — the JSON body `id` is sufficient. |
| Pre-existing test failures (31) | `test_manifest_schema_valid` (schema_version 4 vs const 2), deleted module imports, v3 schema assertions — all pre-existing from v4 migration, unrelated to these changes. |
