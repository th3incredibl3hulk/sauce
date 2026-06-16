# Onboarding Papercuts — Working Plan (resumable)

**Status:** in progress. **Branch:** `fix/sauce-afgd-postgres-port`. **PR:** #163 (DRAFT).
**Last updated:** 2026-06-02.

This is a rolling effort to fix every undocumented prerequisite blocking a new
engineer from going **fresh clone → working local dev env → green
`bundle exec rspec`**, for **Bird and Brain**. Fixes stack onto PR #163.

---

## How to resume (read this first)

1. `cd /Users/savageco/collibra/sauce` and `git checkout fix/sauce-afgd-postgres-port`.
2. Read PR #163 body: `gh pr view 163`. It lists landed + planned items.
3. Tracking beads: `mise exec -- bd show sauce-ujra` and `mise exec -- bd show sauce-afgd`
   (a parent `onboarding-papercuts` tracker bead may exist — check `bd list`).
4. Re-read the **Environment gotchas** below before running anything — they
   are the difference between commands working and failing cryptically.

---

## Environment gotchas (the agent's shell is NOT your shell)

These bit us repeatedly. The Claude Code Bash tool runs a **non-interactive
shell that does NOT load direnv**, so `.envrc` env vars are absent unless
sourced manually.

- **Source `.envrc` in every command that needs DB/env.** From `ship/bird`:
  ```bash
  set -a && source ../.envrc >/dev/null 2>&1 && set +a && <your command>
  ```
  From `ship/`: `set -a && source .envrc && set +a`.
  (Investigating/fixing this is **Step 2** below — it should become unnecessary.)
- **Postgres runs on host port 5432** (after the port fix on this branch; the
  container is `ship-postgres-1`, published `5432:5432`). Earlier it was a
  stray `5435` — already reverted here.
- **Colima** must be running (`colima status`). Boot-on-login is configured via
  `brew services start colima`. Docker daemon = Colima VM.
- **`docker compose`** plugin discovery was fixed in `~/boot_strop`
  (`scripts/link-docker-plugins.sh`, wired into `bootstrap-stage1`) — adds
  `cliPluginsExtraDirs` to `~/.docker/config.json`. Already committed+pushed.
- **beads CLI:** not on PATH; run `mise exec -- bd ...` from the sauce repo root.
  `bd` writes emit a harmless `.beads` gitignore warning — ignore it.
- **rtk wraps rspec.** When build/coverage output hits stdout, rtk's JSON parse
  fails and shows a text fallback. The real result is in the tee log:
  `tail "$(ls -t "$HOME/Library/Application Support/rtk/tee/"*_rspec.log | head -1)"`.

### Test DB setup (the working incantation)

`bird_test` must be created/migrated by the **admin** user, then the runtime
role granted. Run rspec as the normal (`bird_app`) user. From `ship/bird`:
```bash
set -a && source ../.envrc >/dev/null 2>&1 && set +a
env -u TEST_ENV_NUMBER BIRD_DB_USER="$BIRD_DB_ADMIN_USER" BIRD_DB_PASSWORD="$BIRD_DB_ADMIN_PASSWORD" \
  RAILS_ENV=test bundle exec rails db:test:prepare
env -u TEST_ENV_NUMBER BIRD_DB_USER="$BIRD_DB_ADMIN_USER" BIRD_DB_PASSWORD="$BIRD_DB_ADMIN_PASSWORD" \
  RAILS_ENV=test bundle exec rails db:grant_app_role
bundle exec rspec spec/requests/auth_change_password_spec.rb   # smoke: expect 9/9
```
The fact that this is **not a single documented command** is itself papercut #6.

---

## Definition of done

A new engineer clones sauce and reaches a working dev env + green local
`bundle exec rspec` (Bird) and green Brain tests via a **documented sequence**
with no tribal knowledge. Ideally a single target (e.g. `make test-prepare`)
owns test-env DB create + migrate + `grant_app_role` + asset build, and
`make test` depends on it.

---

## Decisions (from the planning discussion)

- **PR scope:** broaden #163 into THE onboarding-papercuts PR. All fixes stack
  on its branch. Re-title/draft already done.
- **Investigation depth:** systematic *sequential* walk (stay in the loop),
  **not limited to Bird — include Brain**, and include the **direnv × Claude
  Code** failure.
- **Verification:** reproduce against a **clean `git worktree` off
  `origin/main`** so a warm machine doesn't mask gaps. NOTE: a worktree shares
  the one Postgres cluster, so for *test-DB* cold-start also drop `bird_test`
  to simulate fresh DB state.

---

## Ordered walk

1. **Harness.** File a parent `onboarding-papercuts` tracker bead; link
   `sauce-afgd` + `sauce-ujra` (and future beads) under it. Create a fresh
   worktree off `origin/main` at a temp path (no `.envrc`, no built assets —
   true cold start).
2. **direnv × Claude Code (do first — unblocks the agent).** Root-cause why
   `.envrc` doesn't load in the non-interactive Bash-tool shell. Hypothesis:
   `eval "$(direnv hook zsh)"` in `~/.zshrc:122` only runs in interactive zsh;
   the tool shell never activates the hook, so env is absent. Likely fix: a
   `settings.json` PreToolUse hook that runs `direnv export bash` (or sources
   `.envrc`), or a project `.claude/settings.json` `env` block. This is
   `update-config` skill territory. Goal: agents see `.envrc` env automatically.
3. **Walk Bird cold** in the worktree: `make install` → `make up` →
   `bundle exec rspec`. Catalog every gap. Expected to confirm: test-DB grant
   sequence (#5), `maintain_test_schema!` purging as non-owner →
   `PG::InsufficientPrivilege` cryptic error (#7), and the missing
   `make test-prepare` (#6).
4. **Walk Brain cold:** `brain/bin/brain migrate up`, Brain setup, Brain tests.
   Catalog gaps. (Brain is Go, in `ship/brain/`.)
5. **Fix in priority order**, each verified cold, stacking onto #163:
   doc fixes → `.envrc.example`/compose → `make test-prepare` →
   clearer fragile-failure messages.
6. **Final parity pass:** fresh-worktree reproduction end-to-end, both services.

Each discovered gap → its own bead under the tracker. Each fix → a commit on
#163 with cold-repro evidence.

---

## Papercut inventory (evidence-backed)

| # | Papercut | Layer | Status |
|---|---|---|---|
| 1 | Colima not running / no boot-on-login; not documented | env/docs | fixed in `boot_strop` |
| 2 | `docker compose` plugin not on CLI search path (brew docker formula) | env | fixed in `boot_strop` |
| 3 | `.envrc.example` port 5432 vs compose 5435 → connection refused | repo config | **landed on #163** (sauce-afgd) |
| 4 | `tailwind.css` missing → ~734 spec failures (Propshaft, no JIT compile) | test bootstrap | **landed on #163** (sauce-ujra) |
| 5 | Test DB grants: admin-prepare THEN `grant_app_role`; not one command | test bootstrap | open |
| 6 | No `make` target: clone → green `bundle exec rspec` | automation | open |
| 7 | `maintain_test_schema!` purges as non-owner on schema drift → cryptic `InsufficientPrivilege` | test bootstrap | open |
| 8 | direnv-dependent env; raw `rails`/`rspec` outside hooked shell fails confusingly — incl. under Claude Code | env/tooling | open (Step 2) |

(Items 5–8 likely have siblings in Brain/finch-up/demo paths — find them in the walk.)

---

## Landed on #163 so far

- **sauce-afgd** — `ship/docker-compose.yaml`: `5435:5432` → `5432:5432`
  (revert of stray change from `270ce74c`; original was `5432:5432` in `2b7a6147`).
  Commit `dec9d2e7`.
- **sauce-ujra** — `ship/bird/spec/rails_helper.rb`: `before(:suite)` guard
  builds `app/assets/builds/tailwind.css` if missing, flock-serialized for
  parallel_tests, mirroring CI's explicit "Build Tailwind CSS" step
  (`.github/workflows/ci.yml`). Verified `auth_change_password_spec` 5-fail → 9/9.

---

## Loose ends / parking lot

- Uncommitted **onboarding-docs WIP** (`.gitignore`, `.mcp.json`, `AGENTS.md`)
  is **stashed** (`git stash list` — message "onboarding-docs WIP ... parked
  during papercuts work"). Restore on the `onboarding-docs` branch later.
- Local branch `fix/papercuts-reconcile-main-v2` was fast-forwarded to
  `origin/main` locally (it had 0 unique commits — 579 behind, fully merged).
  It is NOT the branch for this work. Ignore/delete it; remote is untouched.
- This plan file is currently untracked — decide whether to commit it to #163
  or keep it as a scratch handoff.
