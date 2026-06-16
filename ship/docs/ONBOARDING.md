# Finch onboarding — `ship/`

Welcome. This is the front door for engineers joining the Finch effort. It gives
you the high-level model, the canonical docs to read (in order), and how to see
the work that's teed up. It **links** the source-of-truth docs rather than
restating them, so it won't rot — when something here disagrees with the code,
the code wins.

> Two services, one product. **Finch = Brain + Bird.** Read this page, then work
> the reading order in §7.

---

## 1. The 60-second model

```
  browser / CLI / MCP agent
            │
            ▼
        ┌────────┐     shared-secret HTTP (loopback)
        │  Bird  │ ───────────────────────────────────►  ┌─────────┐
        │ Rails  │     Authorization: Bearer <secret>     │  Brain  │
        │        │     X-Finch-Tenant: <tenant-uuid>      │   Go    │
        │        │     X-Finch-Principal: <user/agent>    │         │
        └────────┘ ◄───────────────────────────────────  └─────────┘
        sole external          processed representation:
        surface                notes · edges · indexes · MCP call log
```

- **Brain** (`ship/brain/`, Go) — the engine. The authoritative store of the
  *processed representation*: parsed notes, graph edges, full-text indexes, and
  the MCP call log. HTTP-only, binds **loopback** (`127.0.0.1:8080`), and trusts
  its one caller (Bird) via a shared secret. It has **no externally reachable
  listener**.

- **Bird** (`ship/bird/`, Rails) — the control plane and the **sole external
  surface**. Owns the human UI (Phlex + Hotwire), auth/SSO, OAuth issuance,
  billing, user/tenant/project management, and the MCP reverse proxy. It owns
  governance state (tenants, users, OAuth clients) but **never persists Finch's
  processed representation** — that lives in Brain.

Everything external — browsers, the CLI, MCP agents — reaches Finch *through
Bird*. Bird authenticates the caller, then forwards to Brain over loopback with
the shared secret plus `X-Finch-Tenant` (which tenant) and `X-Finch-Principal`
(who, for Brain's audit log).

> Where this page and the architecture doc disagree about *current* behavior, the
> code wins — see §10 for the known design-intent-vs-reality deltas.

---

## 2. Both services are multi-tenant

This trips people up, so it's called out on its own.

- **Bird** is multi-tenant the usual Rails way: `acts_as_tenant` for
  application-level scoping, Postgres **RLS** as defense-in-depth on tenant-scoped
  tables, and `SET LOCAL app.tenant_id` in per-request middleware. The app DB role
  is non-superuser and non-`BYPASSRLS`.

- **Brain is also multi-tenant.** Its `projects` table carries
  `tenant_id UUID NOT NULL`; every downstream table (`notes`, `edges`, `sources`,
  `mcp_servers`, `mcp_call_log`) scopes through `projects.tenant_id`. Every store
  method takes an explicit `tenantID`, and the `RequireTenant` middleware enforces
  the `X-Finch-Tenant` header on every authenticated request.

  **"Per-customer" ≠ "single-tenant."** You'll see Brain described as a
  "per-customer" engine — that's the **Phase 2+ speculative deployment topology** (one Brain
  deployed inside each customer's VPC). *Within* any Brain, tenancy is the
  load-bearing invariant, exactly as in Bird. In Phase 0 (today) a single Brain
  serves all tenants.

See architecture §1.2 and §5.2 for the authoritative statement.

---

## 3. How Bird talks to Brain

All Bird→Brain traffic goes through one client:
[`ship/bird/app/services/brain_client.rb`](../bird/app/services/brain_client.rb).
It attaches `Authorization: Bearer $BIRD_BRAIN_SHARED_SECRET`, `X-Finch-Tenant`,
and `X-Finch-Principal` to every request, raises **typed exceptions**
(`NotFound`, `ValidationError`, `Unauthorized`, `Conflict`, `ServerError`, …),
and checks Brain's resolved-tenant echo header to catch tenant-routing bugs
before parsing a response body.

**Data boundaries (ADR-003):** Bird and Brain own **separate logical Postgres
databases** (`bird_<env>` and `brain`) on a shared cluster. Cross-DB joins are
*physically impossible* — `brain.projects.tenant_id` holds a Bird-minted opaque
UUID with **no foreign key** back to Bird's `tenants` table. This is what makes
the Phase 2+ split (Brain → customer VPC) a connection-string change, not data
surgery.

---

## 4. Local dev — two paths

Full detail in [`ship/README.md`](../README.md) and the project `CLAUDE.md`.

| | `make dev` (inner loop) | `make finch-up` (appliance) |
|---|---|---|
| Brain + Bird | host processes via overmind | one s6-overlay container |
| Postgres | Docker | Docker |
| Rebuild | seconds | minutes |
| Use for | day-to-day coding | integration tests, demos, boot-clean parity |

First run:

```bash
cd ship/
make install      # mise toolchain, generates .envrc + BIRD_BRAIN_SHARED_SECRET
direnv allow      # load the env
make dev          # Postgres + Brain + Bird via overmind
make doctor       # verify roles, RLS, Brain reachable, migrations applied
```

Default to `make dev`. Reach for `make finch-up` only when you need appliance
parity. Bird's dev URLs follow `ENV["PORT"]` (default 3000) — `PORT=4000 make dev`
shifts invite/mailer links too.

---

## 5. The ontology

Finch's domain model (Notes, ConceptNotes, Facts, Sources, Authors, and their
properties) is defined as an OWL/SHACL ontology:
[`docs/research/finchive/ce-ontology-minimal-v0.1.ttl`](../../docs/research/finchive/ce-ontology-minimal-v0.1.ttl).

How faithfully each concept is mastered in the implementation is tracked in
[`ship/docs/ontology-adherence.md`](ontology-adherence.md) with status codes
(🟢 honored end-to-end · 🟡 intentional divergence · 🔴 silent drop / bug ·
⚪ not implemented). **Any PR that touches the .ttl, Brain migrations, the
notes/edges/sources API, or Bird's source-minting surfaces must update that file**
and bump its "Last reviewed" date.

---

## 6. Testing & TDD

- **Bird:** `make spec-quality` (or `bin/spec-quality`) is the canonical gate —
  RSpec + rubocop + reek + brakeman + rubycritic + coverage, emitting a structured
  JSON verdict. `make fmt` to auto-format.
- **Brain:** Go stdlib `testing` + `httptest`; mutation testing via `gremlins`.
- **TDD agents:** each service has a RED → GREEN → REFACTOR trio (write failing
  test → minimal pass → improve). RED touches only tests; GREEN only
  implementation.
- **QA harness** (`ship/bird/qa/harness/`) — plain Ruby + Ferrum drives a live
  Bird for visual UI checks. Sibling to `spec/system/`, *not* part of `rspec`.
  See `ship/README.md` "QA Harness".

---

## 7. Reading order

1. [`ship/README.md`](../README.md) — dev quickstart, the two paths, health probes.
2. [`finch-architecture.md`](finch-architecture.md)
   — the full system design. Read §1 (what Finch is), §1.2 (ownership), §2
   (topology), §3 (communication), §5.2 (multi-tenancy), §7 (schema + DB
   boundaries). **It's a draft — see §10 below.**
3. [`adr/002-finch-conventions.md`](adr/002-finch-conventions.md)
   and [`adr/003-bird-brain-databases.md`](adr/003-bird-brain-databases.md)
   — naming/layout and the database-per-service decision.
4. [`ship/docs/ontology-adherence.md`](ontology-adherence.md) — the live map of
   design-vs-reality for the domain model. This is the *model* of "tracked truth."
5. [`ship/bird/app/services/brain_client.rb`](../bird/app/services/brain_client.rb)
   — read one real seam end-to-end.

---

## 8. The work, at altitude

The active streams, so you can place any task in context:

- **PR-127 architectural cleanup** (epic `sauce-lzpi`) — moving off the Python
  embedding sidecar toward the Anthropic Ruby SDK / in-process informers; tenant-
  context plumbing; a cluster of security + validation hardening tasks.
- **Brain transport: HTTP → gRPC** (epic `sauce-7xmw`) — swap the hand-written
  HTTP API for protobuf + gRPC with a gRPC-Gateway facade for back-compat.
  **In-flight, not done** (see §10).
- **Tenant management & cross-tenant isolation hardening** — team settings UI,
  provisioning flows, and QA backfill proving tenant isolation.
- **Spec-suite stabilization** (`sauce-ujra`) — chasing a large request/system
  failure count on main back to green.
- **Infra / ops & auth-security epics** (`sauce-51g`, `sauce-e5k`, `sauce-17o`) —
  worktree isolation, CI required-checks, audit-write decoupling, rack-attack
  hardening, etc.

---

## 9. Seeing the backlog without beads

Task tracking lives in **pesto** (`pseto`), which is not yet hosted. A point-in-time
**JSONL export of the entire backlog** in a **beads compatible format** is published on the dedicated
**`beads-snapshot`** branch — one JSON object per line (issue + labels +
dependencies + comments), plus a README with copy-paste `jq`/`python` filters for
"open", "ready" (no open blockers), and "by label".

```bash
git fetch origin beads-snapshot
git show origin/beads-snapshot:beads-export.jsonl | head -1   # peek
# or check out the branch and read beads-export.jsonl + its README
```

It's a snapshot — regenerated with `bd export` and force-pushed; the README
carries the export date.

---

## 10. Design intent vs. current state

The architecture doc (`finch-architecture.md`) is marked
**"Draft — not authoritative,"** so where it disagrees with the code, treat
**code + `ontology-adherence.md` as ground truth** and the architecture doc as
the *why*. The notable places the two differ today (all human-reviewed):

- **Brain is multi-tenant** (`projects.tenant_id` + `RequireTenant` enforcing
  `X-Finch-Tenant`); "per-customer" is the Phase 2+ deployment shape only.
- **Bird↔Brain transport is HTTP today.** The gRPC dispatcher described in
  architecture §4 is **not implemented** — no `grpc` gem in Bird's Gemfile, no
  `ship/brain/proto/`. The HTTP→gRPC migration (`sauce-7xmw`) is a planned,
  in-flight effort, not current state.
- **Background jobs run on Solid Queue** — now committed for the foreseeable
  future (architecture §5.1 and the §9 deferred-decision were updated to match).
- **Authorization uses `action_policy`** (not Pundit).
