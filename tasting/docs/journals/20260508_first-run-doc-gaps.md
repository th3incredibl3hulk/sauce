# First-run doc gaps — bird-interact solar_panel (2026-05-08)

Running: bash-agentic + brain-agentic, --limit 3, solar_panel slice.

---

## 2026-05-08 _brain_seed.py — wrong API paths + wrong field name (code bugs)
- where: `tasting/harness/setup/_brain_seed.py` lines 72, 79, 100, 105, 111
- expected: seed script creates Brain project and seeds notes successfully
- actual (bug 1): all project requests 404 — script calls `/api/projects`; Brain router mounts at `/v1/projects`. Fixed: s|/api/projects|/v1/projects|g.
- actual (bug 2): all note creation requests 400 — script sends `{"title":..., "content":...}`; Brain note schema field is `"body"` not `"content"`, and uses `DisallowUnknownFields()`. Fixed: `"content"` → `"body"`.
- actual (bug 3): MCP URL built as `/mcp/{pid}` but Brain router has `/mcp/explore/{pid}`. Fixed: s|/mcp/{pid}|/mcp/explore/{pid}|.
- **All three fixed before running.**

---

## 2026-05-08 tasting[sdk] extra misleads first-time users (doc gap)
- where: `tasting/README.md` §3.1 install command; `pyproject.toml` `[project.optional-dependencies]`
- expected: `pip install tasting[sdk]` installs the runner dependency
- actual: `[sdk]` extra installs `anthropic>=0.40` which no current runner uses; the runner needs `[agent-sdk]` (`claude-agent-sdk>=0.1`). `[sdk]` installs silently but the run would fail at import time.
- fix: README quick-start install command should use `tasting[agent-sdk]` (or the broader `tasting[dev,ingest,agent-sdk,vector,db]`).

---

## 2026-05-08 Stale runner names in docs (doc gap)
- where: `tasting/docs/bird_interact_eval.md` §1, §2, §7 (cell schema example uses `adapter: anthropic-sdk`)
- expected: doc references a working runner name
- actual: `anthropic-sdk` and `claude-code-cli` runner files were deleted; only `claude-agent-sdk` exists in `harness/runners/`.
- fix: s|anthropic-sdk|claude-agent-sdk|g and s|claude-code-cli|claude-agent-sdk|g throughout that doc.

---

## 2026-05-08 "Ship at localhost:3000" ≠ Brain MCP URL (conceptual gap)
- where: no README section addresses this
- expected: user thinks "ship is at :3000, so I point tasting at :3000"
- actual: :3000 is Bird (Rails control plane). Brain (Go MCP engine) is at 127.0.0.1:8080 per `ship/.envrc.example`. Brain's MCP endpoint is `/mcp/explore/{project-id}`. No `--ship-url` flag exists.
- fix: Add a "Pointing tasting at your local ship" section to either `tasting/README.md` or `ship/README.md` documenting `TASTING_ENGINE_BRAIN_URL=http://127.0.0.1:8080/mcp/explore/{project-id}`.

---

## 2026-05-08 ship/.envrc.example doesn't cross-reference tasting/.env.example (doc gap)
- where: `ship/.envrc.example`
- expected: ship newcomer running tasting knows which TASTING_* vars to set
- actual: `ship/.envrc.example` has zero `TASTING_*` entries. User must find `tasting/.env.example` separately.
- fix: Add a comment block at the bottom of `ship/.envrc.example`: "# ── tasting eval harness ───" pointing to `tasting/.env.example` for required `TASTING_ENGINE_BRAIN_*` vars.

---

## 2026-05-08 _brain_seed.py doesn't activate MCP server for the project (code bug)
- where: `tasting/harness/setup/_brain_seed.py` — no PATCH to `/v1/projects/{pid}/mcp-servers/explore`
- expected: after `tasting setup --engine brain`, the MCP probe in `tasting validate` passes
- actual: `tasting validate` fails with HTTP 404 on the MCP probe — Brain returns `not_found` because `mcp_servers.active=false` by default; the seed never calls `PATCH /v1/projects/{pid}/mcp-servers/explore` with `{"active":true}`.
- fix: Add a PATCH call after seeding notes in `_brain_seed.py`:
  `requests.patch(f"{brain_url}/v1/projects/{project_id}/mcp-servers/explore", headers=headers, json={"active":True}, timeout=30).raise_for_status()`

---

## 2026-05-08 setup default DSN credentials wrong (doc gap confirmed)
- where: `tasting/harness/setup/bird_interact.py:112` (`env_exports`) and docker-compose.yml comment
- expected: `tasting setup bird-interact --print-env` exports a working DSN
- actual: exports `postgresql://postgres:postgres@localhost:55432/postgres`; Postgres container uses `POSTGRES_USER=root / POSTGRES_PASSWORD=root` — connection fails silently (sql-exec scores -1 with `CONNECT_FAILED`). Also `localhost` on macOS resolves to `::1` which causes intermittent failures; `127.0.0.1` is reliable.
- fix: Change `bird_interact.py:112` default to `postgresql://root:root@127.0.0.1:55432/postgres`.

---

## 2026-05-08 ontology_rag system prompt — agent doesn't reformulate queries or commit (behavior gap)
- where: `tasting/harness/system_prompts/ontology_rag.md`
- expected: agent tries synonyms/rephrasing when initial queries return empty; commits to best-effort SQL after search limit
- actual: brain agent task solar_panel_1 searched "downtime score solar plant", "Solar Plant West Davidport", "downtime score", "solar plant facility table schema" (all empty) then asked the user for help instead of committing to a SQL query. Note for "System Unavailability" exists and is findable with "system unavailability" or "MTTR" queries. Agent violated "SEARCH LIMIT: after 3 searches...STOP...commit to best-effort SQL" rule.
- fix: Add explicit reformulation guidance to ontology_rag.md: "If a domain term returns no results, try: (a) component words, (b) related concepts (operational → availability, downtime → unavailability, repair), (c) acronyms like MTTR/MTBF. Never ask the user for schema info — commit to best-effort SQL."

## 2026-05-08 Smoke run results (official, n=3, solar_panel slice)

| cell | correct/n | accuracy | $/task | mean_turns | retrieval_sufficient |
|------|-----------|----------|--------|------------|---------------------|
| bash-agentic | 3/3 | 100% | $0.17 | 12.3 | 0/3 (lucky guess — found via grep, not gold path) |
| brain-agentic | 0/3 | 0% | $0.06 | 9.0 | 0/3 (pure retrieval failure) |

Brain failure mode: agent searched for literal terms from the question ("downtime score") but the Knowledge Base uses canonical names ("System Unavailability"). The `retrieval_sufficient` flag on bash also shows bash found the schema directly from files, not from the expected gold notes — so even bash's 3/3 is "lucky guess" retrieval.

---

*More entries appended as they're hit during the run.*

---

## Resolution status (verified 2026-05-08)

| Entry | Status | Fix location |
|---|---|---|
| `_brain_seed.py` 3 API bugs | **Fixed in-flight** — code already correct at HEAD | `tasting/harness/setup/_brain_seed.py` |
| `tasting[sdk]` extra / stale runner name | **Fixed** | `tasting/pyproject.toml` (removed `sdk` extra); `tasting/docs/bird_interact_eval.md` lines 160, 191, 206, 575, 796 |
| Stale `anthropic-sdk` / `claude-code-cli` runner names | **Fixed** | `tasting/docs/bird_interact_eval.md` |
| No "Pointing Tasting at ship" docs | **Fixed** | `tasting/README.md` new section |
| `ship/.envrc.example` missing TASTING_* xref | **Fixed** | `ship/.envrc.example` appended cross-ref block |
| `_brain_seed.py` missing MCP activation PATCH | **Fixed in-flight** — PATCH present at lines 107-112 at HEAD | `tasting/harness/setup/_brain_seed.py` |
| Default DSN `postgres:postgres` wrong | **Fixed in-flight** — default is `root:root@127.0.0.1:55432` at HEAD | `tasting/harness/setup/bird_interact.py` |
| `ontology_rag.md` missing reformulation guidance | **Fixed** | `tasting/harness/system_prompts/ontology_rag.md` |
