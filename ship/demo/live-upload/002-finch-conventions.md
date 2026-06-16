# ADR-002: Finch conventions — layout, module path, proxy, secret, dev bootstrap

## Status
Accepted — 2026-04-24

## Context

Finch Scope 0 scaffolding is about to start across parallel work sessions (sauce-gfz, sauce-gp7, sauce-h6s.2, sauce-h6s.5, sauce-ork). Without a ratified set of naming and structural conventions, those sessions will silently diverge on directory layout, Go module path, the Rails proxy implementation, env var names, and how dev secrets are bootstrapped — producing rework and merge pain.

This ADR pins those decisions. It is referenced by `docs/20260424-finch-architecture.md` and is load-bearing for all Scope 0 scaffolding beads.

Product naming:

- **Finch** — the product (Rails + Go, deployed together).
- **Bird** — the Rails control plane (was "control plane" / "Rails app").
- **Brain** — the Go engine (was "the Brain").

## Decision

### 1. Repository layout

A new top-level `ship/` directory in the sauce repo holds all production-intended Finch code and deployment artifacts:

```
ship/
  README.md                    # product-level overview, how to run Finch end-to-end
  Makefile                     # composes bird + brain (up, down, dev, build, test)
  bird/                        # Rails control plane
  brain/                       # Go engine
  # (future) compose.yaml, deploy/, config/ live here
```

`ship/` is segregated from `poc/` because everything under it is intended to graduate to production, not to be thrown away after a demo. The `ship/Makefile` is the top-level entry point — it delegates to `ship/bird/` and `ship/brain/` sub-Makefiles for language-specific work.

**Rejected:** `poc/finch/` (signals throwaway), new top-level `finch/` (we want the product name to stay product-level and the implementation directory to say what it's *for*, i.e. shipping).

### 2. Go module path

Brain's `go.mod` declares:

```
module github.com/collibra/finch
```

Even though the code currently lives at `github.com/collibra/sauce/ship/brain/`, the module path reflects the eventual home. When the code moves to its own repo there is no import rewrite.

Sauce's own `go.mod` (at the repo root, if any) remains `github.com/collibra/sauce`. The Brain module is self-contained under `ship/brain/` with its own `go.mod`.

**Rejected:** `github.com/collibra/sauce/ship/brain` (truth-in-path, but guarantees a rewrite on repo move).

### 3. Rails MCP proxy implementation

Bird uses the **`rack-proxy`** gem for the MCP reverse proxy:

- Mounted at `POST /mcp/:server/:project_id` via a `RackProxy` subclass in `config/routes.rb`.
- Auth (OAuth bearer validation → project + role resolution) runs in a controller *before* dispatch; the proxy action is authenticated before it streams.
- Streamable-HTTP JSON-RPC frames pass through verbatim; Rails does not buffer or inspect the body.
- Outbound header rewrite: replace the client `Authorization` with `Authorization: Bearer $BIRD_BRAIN_SHARED_SECRET`, add `X-Finch-Principal: <subject>`.

**Rejected:** `ActionController::Live` + `response.stream` — works but is fiddly under Rack 3 with long-lived chunked bodies and varies across Puma/Falcon. `rack-proxy` is ~60 LOC and keeps streaming semantics in one well-trodden library.

**Validation status:** sauce-h6s.13 spike (2026-04-25, see `docs/spike-reports/20260425-h6s13-mcp-stack.md`) confirms the stack composes end-to-end: rack-proxy preserves chunked streaming under Puma with no buffering; Puma holds 30+ second JSON-RPC POSTs without dropping; rodauth-oauth tokens validate before proxy dispatch (bogus tokens never reach Brain); mcp-go's stateless streamable-HTTP works through the proxy. Four prerequisites the spike surfaced:

1. **Use `rodauth.require_oauth_authorization("scope")` in the controller**, not custom token-lookup SQL — rodauth-oauth stores access tokens as bcrypt hashes, so direct `WHERE token = ?` queries silently fail.
2. **Configure rodauth with `prefix "/oauth"`** so the token endpoint is `/oauth/token` (RFC 8414 convention), not the rodauth default `/token`.
3. **Initialize mcp-go with `server.WithStateLess(true)`** for the request/response MCP pattern Scope 0 needs. Stateful mode (with `Mcp-Session-Id` headers) is a separate architectural requirement deferred to whichever bead first ships server-to-client notifications.
4. **Set Puma's `persistent_timeout`** to at least 120s (default 20s would terminate long MCP sessions). Tune `first_data_timeout` similarly.

The SSE `GET /mcp` notification pattern (server-to-client streams) is **not** spiked — POST request/response only. A separate validation bead (see follow-ups) should test SSE through rack-proxy before any feature relies on it.

### 4. Shared-secret env var name

Brain-side env var: **`BIRD_BRAIN_SHARED_SECRET`**.

- Names both participants explicitly (Bird → Brain).
- Prefix is the *caller* (Bird), making it unambiguous when we add other Brain-side secrets later (e.g. `BRAIN_DATABASE_URL`).
- Bird side reads the same value from `Rails.application.credentials.bird_brain_shared_secret` in production (via `config/credentials.yml.enc`), or from `BIRD_BRAIN_SHARED_SECRET` in dev (via `.finch.env`, see §5).

The Brain's middleware rejects any request whose `Authorization: Bearer <token>` does not match this secret constant-time-compared.

**Rejected:** `FINCH_SHARED_SECRET` (ambiguous when more secrets land), `FINCH_BRAIN_SHARED_SECRET` (doesn't name the caller).

### 5. Dev shared-secret bootstrap

**direnv** is the dev-environment loader for Finch — consistent with the existing sauce convention (`poc/graph/.envrc.example` checked in, `.envrc` gitignored, secrets live directly in `.envrc`). Secrets never enter the process environment via Makefile hacks or Rails-specific loaders.

**Layout:**

```
ship/
  .envrc.example           # checked in — documents every variable with placeholders
  .envrc                   # gitignored — real values; generated/patched by `make install`
```

**`ship/.envrc.example` (checked in):**

```bash
# Finch dev environment — copy to .envrc, then run `direnv allow`.
# `make install` will do this automatically on first run.

# ── Secrets (required) ────────────────────────────────────────────────────────
export BIRD_BRAIN_SHARED_SECRET=""   # 32-byte hex — generate with `openssl rand -hex 32`

# ── Defaults (override as needed) ─────────────────────────────────────────────
export FINCH_BRAIN_ADDR="127.0.0.1:8080"
export FINCH_DATABASE_URL="postgres://finch@localhost:5432/finch_dev"
```

**`make install` (and transitively `make up`)** at `ship/Makefile` bootstraps the real file once:

```make
install: .envrc
	# ... other install steps (toolchain, deps, DB) ...

.envrc:
	@cp .envrc.example .envrc
	@secret=$$(openssl rand -hex 32); \
		sed -i.bak 's|BIRD_BRAIN_SHARED_SECRET=""|BIRD_BRAIN_SHARED_SECRET="'$$secret'"|' .envrc; \
		rm .envrc.bak
	@echo "wrote ship/.envrc — run 'direnv allow' to activate"
```

- Idempotent via Make's file-existence check (`.envrc` is the target; Make skips if it already exists).
- `make up` depends on `install`, so the first `make up` creates `.envrc`.
- Both services pick up values from the shell env after `direnv allow`:
  - **Brain** — viper's `AutomaticEnv()` reads `BIRD_BRAIN_SHARED_SECRET` from the inherited env.
  - **Bird** — Rails reads `ENV["BIRD_BRAIN_SHARED_SECRET"]` directly. No `dotenv-rails` gem required; direnv has already populated the shell.
- Production uses real secrets management (Rails credentials on Bird; orchestrator-injected env on Brain). `.envrc` and the `install` bootstrap are dev-only.

**Rejected:** checked-in `.envrc` + gitignored `.finch.env` split (three files, inconsistent with `poc/graph/`); a hardcoded `dev-secret-do-not-use-in-prod` string (teaches the wrong habit); `dotenv-rails` (duplicates direnv's job and creates two places where Rails reads env).

## Consequences

**Easier:**
- Scaffolding beads (sauce-gfz, sauce-gp7, sauce-ork) can proceed without coordination on paths or names.
- Import paths survive the eventual repo move without rewrites.
- New contributors encounter `ship/README.md` and `ship/Makefile` as the single product entry point.
- "Bird" and "Brain" are short, unambiguous nouns that land better in code and conversation than "control plane" and "the Go service."

**Harder / tradeoffs:**
- The `github.com/collibra/finch` module path doesn't match its on-disk repo path. Tooling (gopls, `go install`) works fine, but anyone reading `go.mod` has to know about the pending move. Mitigated by `ship/brain/README.md` noting this.
- `rack-proxy` adds a dependency. If it proves insufficient for streamable-HTTP edge cases, we fall back to `ActionController::Live` — the controller-before-proxy auth split already written makes that swap local.
- `ship/` parallel to `poc/` creates a second place to look for code. Acceptable: `poc/` is explicitly throwaway, `ship/` is explicitly not.

## Follow-ups

- Update `docs/20260424-finch-architecture.md` §5.5 and §6.3 to replace `FINCH_BRAIN_SHARED_SECRET` with `BIRD_BRAIN_SHARED_SECRET` and introduce Bird/Brain naming globally (v0.6.0 bump).
- Create `ship/README.md` and `ship/Makefile` skeletons as part of sauce-gp7.
- Add `/ship/.envrc` to `.gitignore` (following `poc/graph/.gitignore`'s pattern). `.envrc.example` stays checked in.
