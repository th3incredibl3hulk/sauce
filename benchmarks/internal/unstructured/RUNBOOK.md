# Unstructured Eval Runbook

Two Wikipedia QA datasets for evaluating the Context Engine against RAG and plain Claude Code baselines.

## Datasets

| Dataset | Articles | Questions | Source | License |
|---------|----------|-----------|--------|---------|
| **feta** | 89 markdown files | 100 | [UDA-QA feta](https://huggingface.co/datasets/qinchuanhui/UDA-QA) rows 700-799 | — |
| **squad** | 536 Wikipedia articles (markdown + PDF) | ~1,072 | [SQuAD 2.0](https://rajpurkar.github.io/SQuAD-explorer/) | CC BY-SA 4.0 |

Both datasets live under `eval/unstructured/datasets/<name>/` with this structure:

```
datasets/<name>/
├── context/          # markdown files (gitignored — download on demand)
├── pdfs/             # PDF files, squad only (gitignored)
├── validation.jsonl  # Q&A pairs in shared format
└── download.py       # dataset-specific download script (squad)
```

Context directories are **gitignored**. They're large and regeneratable. Download once locally and they'll persist across branches.

## Setup

### 1. Download feta (existing dataset, 89 articles)

```bash
cd eval/unstructured
python3 fetch_wiki_pages.py
```

This fetches 100 Q&A rows from the UDA-QA HuggingFace dataset and downloads the corresponding Wikipedia articles as markdown into `datasets/feta/context/`.

### 2. Download SQuAD (536 articles, ~1K questions)

```bash
cd eval/unstructured/datasets/squad
pip install fpdf2 requests
python3 download.py
```

This:
1. Downloads SQuAD 2.0 train + dev JSON (~50 MB) from the official source
2. Extracts 536 unique Wikipedia article titles
3. Fetches full article text from the Wikipedia API
4. Converts each article to both markdown (`context/`) and PDF (`pdfs/`)
5. Samples 2 questions per article → `validation.jsonl` (~1,072 questions)

Options:
- `--skip-pdf` — skip PDF generation (markdown only)
- `--questions N` — change questions per article (default: 2)

### 3. Ingest into Context Engine (for CE approach)

```bash
# feta (default)
cd eval/unstructured
./ingest_batch.sh

# squad
EVAL_CONTEXT_DIR=eval/unstructured/datasets/squad/context ./ingest_batch.sh
```

## Running evals

### Via `/eval` skill (recommended)

```
/eval              # feta, 5 questions (fast)
/eval full         # feta, all 100 questions
/eval squad        # squad, 5 questions (fast)
/eval squad full   # squad, all questions (~1072)
```

### Via CLI directly

```bash
cd eval/unstructured

# feta (default)
python3 run_eval.py --limit 10
python3 run_eval.py --limit 100 --approaches rag cc ce

# squad
python3 run_eval.py --dataset squad --limit 20
python3 run_eval.py --dataset squad --approaches ce --limit 50

# re-judge existing results
python3 run_eval.py --dataset squad --judge-only
```

### Key flags

| Flag | Description |
|------|-------------|
| `--dataset feta\|squad` | Which dataset (default: feta) |
| `--limit N` | Max questions to evaluate |
| `--approaches rag cc ce` | Which approaches to run |
| `--skip-judge` | Generate answers without judging |
| `--judge-only` | Re-judge existing results |
| `--layer 1\|2\|3` | Graph layer filter for CE (experimental) |

## Results

Results are saved to `eval/unstructured/results/`:
- `eval_results.jsonl` — feta results
- `eval_results_squad.jsonl` — squad results

Each line is a JSON object with the question, reference answer, and results per approach:

```json
{
  "q_uid": "squad-56ddde6b9a695914005b9628",
  "doc_name": "Normans",
  "question": "In what country is Normandy located?",
  "reference": "France",
  "rag": {"answer": "...", "correct": true, "input_tokens": 1234, ...},
  "cc": {"answer": "...", "correct": true, ...},
  "ce": {"answer": "...", "correct": true, ...}
}
```

## Comparison notes

**feta** questions are full-sentence answers from obscure Wikipedia articles (actors, sports events, geography). Good for testing retrieval from niche domains.

**SQuAD** questions are span-extracted answers from well-known Wikipedia articles (history, science, literature). The gold standard NLP benchmark — results are directly comparable to published research. Questions are more factoid-style ("In what country...", "How many...").
