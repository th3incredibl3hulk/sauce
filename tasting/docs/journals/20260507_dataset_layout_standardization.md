# Dataset layout standardization — `_sources/` convention / 2026-05-07

## Why this change

Two benchmarks shipped with incompatible storage conventions:

| Benchmark | Raw artefact location | Canonical dataset location |
|---|---|---|
| BIRD-Interact | `bird-interact@1.0.0/_raw/` (HF) + `_inbox/` (GT) + `databases/` (Postgres) — three names, **inside** the dataset dir | `bird-interact@1.0.0/` (tasks, corpus, manifest) |
| τ²-bench | `datasets/_raw/tau2-bench/` — a full repo clone, **top-level** | `tau2-<domain>@<sha>/` per domain |

Anyone plugging in a third benchmark had no rule for where upstream artefacts
should live or what a canonical dataset dir should contain.

## Decision: `_sources/` at top level, canonical dirs contain only transformer output

```
tasting/datasets/
├── _sources/                                    (gitignored)
│   ├── tau2-bench@v1.0.0/                       (full clone + .venv ~2.9 GB)
│   ├── bird-interact-full/                      (HF snapshot)
│   ├── bird-interact-gt/                        (vendor email GT JSONL)
│   └── bird-interact-postgres/                  (Google Drive dump zip + SQL)
├── bird-interact@1.0.0/                         (tasks.jsonl, corpus/, manifest.json only)
├── tau2-mock@<sha>/
├── tau2-banking_knowledge@<sha>/
└── transformers/
```

Rule:
> A *source* is any upstream artefact that the transformer reads but does not
> author. Sources live under `_sources/<name>/` and are gitignored.
>
> A *canonical dataset* at `<id>@<version>/` contains only deterministic
> transformer output and is regeneratable from source + code.

Full convention: `tasting/datasets/_sources/README.md`.

## Files changed

### Code
- `tasting/datasets/transformers/tau2.py` — `DEFAULT_RAW` → `DEFAULT_SOURCE` pointing to `_sources/tau2-bench@v1.0.0/`; `--raw` flag renamed `--source` (dest=raw kept for compat); docstring updated with dual-role explanation
- `tasting/datasets/transformers/bird_interact.py` — added `SOURCES_DIR`, `HF_SOURCE_DIR`, `GT_INBOX_DIR`, `DB_SOURCE_DIR` constants; all fetch stages now write to `_sources/`; `ingest()` fallback paths updated
- `tasting/datasets/transformers/base.py` — docstring adds the sources/canonical convention
- `tasting/baselines/tau2/env.py` — error message and docstring updated to cite new default path
- `tasting/baselines/tau2/{bash_shim,brain_shim,_runner}.py` — docstring examples updated

### Scripts
- `tasting/scripts/download_tau2.sh` — `RAW_DIR` → `SOURCES_DIR`, `CLONE_DIR` → `_sources/tau2-bench@v1.0.0`

### Gitignore
- `/.gitignore` — `/tasting/datasets/_raw/` → `/tasting/datasets/_sources/`
- `tasting/datasets/bird-interact@1.0.0/.gitignore` — removed obsolete `_raw/`, `_inbox/*`, `databases/` entries

### Docs
- `tasting/datasets/_sources/README.md` (new) — convention + inventory table
- `tasting/docs/bird_interact_eval.md` — §0 "What gets produced" tree updated; §12.4 layout tree updated; GT inbox path updated
- `tasting/docs/20260507_smoke_tau2_bash_brain.md` — Step 1 clone path updated
- `tasting/docs/status.md` — Wave 10 W10a path updated

### Tests
- `tasting/tests/test_dataset_layout.py` (new) — regression guards for the convention

## One-time migration (existing checkouts)

```bash
# From sauce/ root
mkdir -p tasting/datasets/_sources

# τ²-bench: move existing clone (the venv inside remains intact)
mv tasting/datasets/_raw/tau2-bench tasting/datasets/_sources/tau2-bench@v1.0.0
rmdir tasting/datasets/_raw

# BIRD-Interact: move the three source buckets
mv tasting/datasets/bird-interact@1.0.0/_raw      tasting/datasets/_sources/bird-interact-full
mv tasting/datasets/bird-interact@1.0.0/_inbox    tasting/datasets/_sources/bird-interact-gt
mv tasting/datasets/bird-interact@1.0.0/databases tasting/datasets/_sources/bird-interact-postgres

# Re-export the tau2 repo path
export TASTING_TAU2_REPO="$(pwd)/tasting/datasets/_sources/tau2-bench@v1.0.0"
```

After the migration, run the verification steps below to confirm nothing broke.

## Why cloning the entire τ²-bench repo is necessary

The user asked: "isn't `data/` and the task files enough?"

No — τ²-bench is a **stateful-environment benchmark** with no PyPI package.
The cloned repo is dual-purpose:

1. **Ingest time**: `data/tau2/domains/<domain>/` holds tasks, policy docs, and
   banking_knowledge documents read by `transformers/tau2.py`.
2. **Eval time**: `src/tau2/environment/` (via the cloned `.venv`) is imported by
   `baselines/tau2/_runner.py` at runtime via `uv run --project <clone>`.

The `.venv/` (~2.5 GB) is the bulk of the ~2.9 GB footprint; the repo proper is
~50 MB. A sparse-checkout would save ~50 MB — not worth the complexity. The
runtime dep is what differentiates this from BIRD-Interact (which only executes
SQL against a static Postgres dump — no Python runtime dep from the upstream repo).

## Out of scope

**Legacy `tau-bench-banking@1.0.0/`**: Wave 10 shipped τ²-banking_knowledge as
its replacement, but the old surface (`cells/tau-bench-banking-agentic.yaml`,
`harness/datasets/tau_bench_banking.py`, `baselines/tau_bench_banking/shim.py`,
`tests/test_tau_bench_banking.py`) is still live-wired. A follow-up PR should
delete it end-to-end after confirming no active cells reference it.

## Verification

```bash
# 1. Grep guard — no remaining _raw references (journal entry excluded)
grep -rn 'datasets/_raw\b' tasting/ | grep -v '20260507_dataset_layout_standardization'

# 2. Test suite
pytest tasting/tests/test_dataset_layout.py -v

# 3. Cold-clone simulation (destructive — only on a throwaway clone):
#    rm -rf tasting/datasets/_sources tasting/datasets/bird-interact@1.0.0
#    bash tasting/scripts/download_tau2.sh
#    tasting ingest tau2 --domain mock
#    tasting ingest bird-interact --no-merge-gt

# 4. Smoke runs
TASTING_TAU2_MOCK_ENV=1 tasting validate cells/tau2-mock-bash.yaml
TASTING_TAU2_USERSIM_MOCK=1 tasting run --cell tau2-mock-bash --limit 2
```
