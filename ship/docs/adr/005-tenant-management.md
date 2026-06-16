# ADR-005: Tenant management for Bird (Account ↔ Tenant, scoping, onboarding, routing)

## Status
Accepted — 2026-05-07

## Context

Finch ships a single hardcoded `Tenant` row (slug `finch`, UUID
`5e2ef45a-d581-49d4-8c0c-9b8abd5ef784`) seeded in `ship/bird/db/seeds.rb:12`
and resolved per-request from
`ENV["FINCH_TENANT_SLUG"]` in
`ship/bird/app/controllers/application_controller.rb:73`. This was
deliberate for the demo (sauce-5ba, sauce-uhvo) but several adjacent
surfaces are now load-bearing on assumptions that the *real* multi-tenant
model has not yet made:

1. **`Account` is unconnected to `Tenant`.** The accounts table
   (`ship/bird/db/migrate/20260425041100_create_rodauth_base.rb:5`,
   reflected in `ship/bird/db/schema.rb:30`) has no `tenant_id` column.
   The model file (`ship/bird/app/models/account.rb`) is 12 lines and has
   no `belongs_to :tenant`. Any human user belongs to "the tenant resolved
   from ENV," which is the same tenant for everyone.
2. **Public signup is gated off (`BIRD_OPEN_SIGNUP=0`) precisely because
   of #1.** Allowing `/create-account` while `Account#tenant_id` is
   nullable would mint orphan accounts with no scoping target — see the
   note on `ship/bird/app/misc/rodauth_browser.rb:81-83` and the
   sauce-5ba bead's resolution to defer this gate to sauce-91b.
3. **`acts_as_tenant` is in the Gemfile (`ship/bird/Gemfile:30`) but no
   model uses it.** The seeded `Tenant` model
   (`ship/bird/app/models/tenant.rb`) has no `has_many` associations.
   `SourceDocument` carries a denormalized `tenant_id` column
   (`ship/bird/db/schema.rb:191`,
   `ship/bird/app/models/source_document.rb:54` —
   `belongs_to :tenant, optional: true`) populated from
   `current_tenant_id` at upload time, but no `default_scope`, no
   project ownership check, no RLS.
4. **Brain trusts the `X-Finch-Tenant` header unconditionally.**
   `ship/brain/internal/api/tenant.go:45-60` parses the header into a
   UUID, rejects empty/malformed/zero values, and forwards it on
   the request context. There is no Brain-side `tenants` table. The
   trust contract is documented in
   `ship/brain/internal/api/tenant.go:30-44` and
   `finch-architecture.md:655-660` (§9 "Tenant-credential
   binding"): "trusted because Bird is the sole caller and authenticates
   via shared secret."
5. **The denormalized `tenant_id` on `source_documents` was a partial
   fix.** sauce-uhvo (PR #78) migration
   `20260428032358_add_tenant_id_to_source_documents.rb:17` left the
   column nullable with no FK. The file's own header annotation says
   "sauce-ey9d promotes to NOT NULL after backfill"; sauce-ey9d's
   description (3D) explicitly waits on this ADR.
6. **Cross-tenant project access is currently impossible because there
   is only one tenant**, but it is not *prevented*: the upload path at
   `ship/bird/app/controllers/source_documents_controller.rb:38` reads
   `tenant_id = current_tenant_id` and trusts the user-supplied
   `params[:project_id]` without verifying the project belongs to that
   tenant. sauce-ey9d Section B captures this; it depends on this ADR
   for the model decisions.

This ADR makes the load-bearing decisions that sauce-ey9d, sauce-91b's
follow-up beads, and the next signup-flow bead all wait on. The
architecture doc (`finch-architecture.md:233`) already
records the strategic intent — "`acts_as_tenant` + Postgres RLS" — but
that line is a slogan, not a design. This ADR is that design.

The decision is forced now (rather than later) by three things:

- **sauce-ey9d is queued** to add `Project` AR model, NOT-NULL `tenant_id`
  on `source_documents`, project-ownership validation, and acts_as_tenant
  scoping. It cannot proceed without the rules in this ADR.
- **`BIRD_OPEN_SIGNUP=1` is currently unsafe.** The flip is gated on this
  ADR.
- **The "single tenant from ENV" pattern is leaking.** Every controller,
  every job, every spec helper now references `FINCH_TENANT_SLUG`
  directly (15+ call sites under `ship/bird/spec/`). Each new feature
  that grows on top of it is one more rewrite when multi-tenancy lands.

## Decision Drivers

- **D1. Cross-tenant data leakage must be a structural impossibility, not
  a code-review responsibility.** The threat model is "an authenticated
  user from tenant A constructs a request that touches tenant B's data."
  Any design that relies on every controller author remembering to scope
  every query is rejected.
- **D2. The Account ↔ Tenant link must be migration-clean on a fresh
  database.** sauce-91b's bead explicitly says "fresh deployment — no
  backfill of demo accounts needed." That eliminates the painful
  backfill-existing-NULL-rows class of migration but does *not* eliminate
  the design question of "what is the rule when an Account has no
  Tenant?" (Answer: never).
- **D3. Phase 0 caller set is one (Bird → Brain), and the
  Bird→Brain trust boundary is the shared secret on
  `RequireSharedSecret`.** Brain is itself fully multi-tenant —
  `projects` carries `tenant_id UUID NOT NULL`
  (`ship/brain/migrations/00002_projects.sql`), every downstream
  table scopes through `projects.tenant_id` via JOIN, every store
  method in `ship/brain/internal/db/` takes `tenantID uuid.UUID` as
  an explicit parameter, and `RequireTenant`
  (`ship/brain/internal/api/tenant.go:45-60`) enforces the
  `X-Finch-Tenant` header on every authenticated request
  (`ship/brain/internal/db/edges_test.go:17` asserts the JOIN filter
  cannot be removed without leaking). What is *trusted* — not
  enforced — is the *value* of the tenant UUID Bird sends: any
  caller presenting the shared secret can claim any tenant UUID.
  The mitigation today is that Bird is the only holder of that
  secret. Hardening that binding (per-tenant secret / mTLS / signed
  JWT) before Phase 2+ is over-engineering for the current caller
  set.
- **D4. Scope 0 is "basic SaaS app" — not "multi-region, BAA, BYOK."**
  The right tier of complexity is "two paying customers can use Finch
  without seeing each other's data," not "ready for FedRAMP."
- **D5. Existing rodauth-rails / acts_as_tenant / action_policy stack
  must be used, not replaced.** Architecture doc §10 (line 671)
  rejects `apartment`. The Gemfile already has `acts_as_tenant`
  (line 30) and `action_policy` (line 27). Any decision that requires
  swapping these is out of scope.
- **D6. Demo posture must continue to work.** The seeded `finch`
  tenant (`ship/bird/db/seeds.rb:12`) and operator account
  (`ship/bird/db/seeds.rb:21`) need to keep booting under `make dev`
  and `make finch-up`. ENV-driven tenant resolution must die *as the
  default*, but seeding must still produce a working dev environment.

## Options Considered

The decision space splits into four orthogonal sub-decisions. Each
sub-section enumerates the options and resolves the chosen one. The
combined "Decision" section ties them together.

### Sub-decision 1: Tenant scoping mechanism

#### Option 1A: `acts_as_tenant` only (application-layer scoping)

Wire `acts_as_tenant :tenant` on every tenant-scoped model
(`Account`, `Project`, `SourceDocument`, `SourceExtraction`, future
`AuditLog`, etc.). Set `ActsAsTenant.current_tenant = current_tenant`
in an `ApplicationController` `around_action` so every AR query is
auto-filtered by `tenant_id`.

**Pros.**
- Simplest to ship: one `acts_as_tenant :tenant` line per model, one
  middleware-y `around_action`. No new DB infra.
- Same Postgres role for every connection; no GUC-management code.
- The gem is well-understood, in production use elsewhere, and the
  architecture doc already names it (line 233).
- Cleanly handles ActiveRecord-only access patterns (the dominant
  shape in Bird today — see all models under
  `ship/bird/app/models/`).

**Cons.**
- `acts_as_tenant` works by adding a `default_scope` and a
  `before_validation` hook. `default_scope` is bypassable: any
  `Model.unscoped.where(...)`, any raw `ActiveRecord::Base.connection.execute`,
  any cross-model JOIN that doesn't go through the scoped relation
  silently leaks across tenants. `paper_trail` versions, ActiveStorage
  blobs, and rodauth's Sequel queries (`ship/bird/app/misc/rodauth_browser.rb:17`
  uses Sequel against the same connection) all bypass it. This violates
  D1.
- `acts_as_tenant` ships a `require_tenant: true` mode that raises
  `ActsAsTenant::Errors::NoTenantSet` on any AR query when no tenant
  is set — eliminating the silent failure mode for ActiveRecord
  specifically. Even with this enabled, raw SQL,
  `paper_trail`, ActiveStorage, and Sequel-side rodauth queries all
  still bypass the gem's scoping. So `require_tenant: true` reduces
  but does not close the D1 gap.
- Background jobs (`ship/bird/app/jobs/source_document_extraction_job.rb`)
  must explicitly reset `ActsAsTenant.current_tenant` from a serialized
  job arg; forgetting it is silent.
- A bug in the per-request setup (e.g., an early-return path that
  forgets to set `current_tenant`) exposes data, not crashes a
  request. Failure is silent rather than loud.

#### Option 1B: Postgres RLS only

Drop `acts_as_tenant`. Use a non-superuser, non-`BYPASSRLS` Postgres
role for the Bird app connection. Per-request middleware does
`SET LOCAL app.tenant_id = '<uuid>'`. RLS policies on every
tenant-scoped table reference `current_setting('app.tenant_id')`.

**Pros.**
- Catches `unscoped`, raw SQL, `paper_trail`, ActiveStorage, and
  Sequel-side rodauth queries — all bypass `default_scope` but they
  cannot bypass an RLS policy enforced by Postgres (D1).
- Fail-loud: a missing `SET LOCAL` causes queries to return zero rows,
  which surfaces as a 404 / empty index — much more visible than a
  silent leak. With `FORCE ROW LEVEL SECURITY` even the table owner
  is constrained.
- Architecture-doc-aligned (`finch-architecture.md:249`).

**Cons.**
- RLS-only without an application-layer hint means *every* query goes
  through Postgres for the tenant filter. Lose the helpful surface of
  Rails associations (`current_tenant.projects`) unless you write the
  AR scoping by hand.
- Migrations and `db/structure.sql` get noisier. Rails' `schema.rb`
  format does not round-trip RLS policies — switching to
  `config.active_record.schema_format = :sql` is required, which is
  a substantive shift from the current setup
  (`ship/bird/db/schema.rb:1`, "auto-generated"). The flip is
  effectively one-way: there is no practical path back to
  `schema.rb` without losing the RLS definitions. `pg_dump` version
  on developer hosts must match the server major version or
  `structure.sql` diffs become noisy on every `db:migrate`.
  `db:schema:load` for tests becomes `psql -f db/structure.sql`,
  which must run as a privileged role (so it can declare RLS
  policies and set role attributes), then drop privileges to the
  app role before specs run. A `structure.sql` for a Rails 8 app
  with rodauth-oauth, ActiveStorage, and RLS policies typically
  runs 1500–3000 lines — PR diffs become hard to review without
  per-section tooling or a structured-diff viewer.
- `SET LOCAL` runs once per request; any code path that issues queries
  *outside* of a request (rake tasks, console, jobs that forget to
  set the GUC) sees zero rows. `bin/rails console` would need explicit
  GUC management or a `SUPERUSER` connection toggle.
- Dev/test ergonomics suffer: factories, fixtures, seeds, and operator
  scripts all must set the GUC or run as a privileged role.
- Does not solve D1 *for code that uses a privileged connection by
  necessity* (e.g., a maintenance task running as `postgres`).
  Still, those are auditable in a way that "every controller" is not.

#### Option 1C: Layered — `acts_as_tenant` *and* RLS

`acts_as_tenant` provides the ergonomic surface (`current_tenant.projects`,
auto-scoping on `Model.where(...)`, factory bot integration). RLS is
the structural enforcement that catches whatever falls through. The
Bird app role is non-`BYPASSRLS`. Per-request middleware sets *both*
`ActsAsTenant.current_tenant` *and* `SET LOCAL app.tenant_id`.

**Pros.**
- Wins the ergonomic argument (D5: existing patterns) *and* the
  defence-in-depth argument (D1).
- Each layer's failure mode is loud in the *other* layer's domain: a
  forgotten `acts_as_tenant` call returns "wrong" data via raw SQL,
  but RLS still filters it; a forgotten `SET LOCAL` makes
  `current_tenant.projects` return zero rows because the underlying
  query sees no tenant in `app.tenant_id`.
- Explicitly named by the architecture doc (line 249).

**Cons.**
- Two systems to maintain. Drift is possible: an `acts_as_tenant`
  declaration without a matching RLS policy (or vice versa) is an
  invisible gap until exploited. Mitigated by a model spec that
  enumerates `ActsAsTenant`-using models and asserts each has an
  RLS policy on the corresponding table.
- The RLS-only cons (sql schema format, console ergonomics, GUC
  plumbing, rake/job care) all still apply.
- Per-request `SET LOCAL` is one extra round-trip *unless* it's
  pipelined into the connection-checkout `before_action`. Cost is
  ~hundreds of microseconds; not load-bearing at Scope 0 traffic.

#### Option 1D: Status quo (ENV-resolved single tenant)

Ship sauce-ey9d's `Project` model and project-ownership check, but
don't move from ENV-driven tenant resolution. Acceptable until the
second customer.

**Pros.**
- Zero new code in this ADR's wake.

**Cons.**
- Violates D1 the moment a second account exists.
- Locks `BIRD_OPEN_SIGNUP=0` indefinitely (D5 / D6 conflict — open
  signup is a P1 follow-up).
- Forces every future feature to be re-plumbed when multi-tenancy
  *does* land. Compounding cost.

### Sub-decision 2: Onboarding flow

#### Option 2A: Open signup creates account + tenant atomically

`POST /create-account` is `BIRD_OPEN_SIGNUP=1`. The `after_create_account`
rodauth hook creates a `Tenant` record and stamps the new
`Account.tenant_id`. The first account in a tenant is automatically
the tenant admin.

**Pros.**
- Lowest friction: anyone can sign up and get a working tenant in one
  step. Standard B2B SaaS shape (Linear, Vercel, etc.).
- No invite-token plumbing needed in the first cut.

**Cons.**
- Account verification, abuse, and CAPTCHA become real concerns
  immediately. Currently
  `ship/bird/app/misc/rodauth_browser.rb:88-95` halts
  `/verify-account` because no SMTP is wired. Open signup without
  email verification means anyone with a typo'd email creates an
  orphan tenant.
- Tenant slug collision on `tenants.slug` (UNIQUE — see
  `ship/bird/db/migrate/20260426201554_create_tenants.rb:19`) needs
  resolution: derive slug from email? Generate UUID slug? Prompt user?
- Inviting a *second* user into an existing tenant requires a
  separate invite flow anyway. Open signup only solves the first
  user.
- Brute-force / signup-spam mitigations (sauce-4si8 — Rack::Attack
  on `/create-account`) become hard prerequisites, not deferred work.

#### Option 2B: Operator-provisioned tenants, invite-only accounts

Tenants are created by Collibra operators via a rake task or admin
console (out of scope for this ADR — call it "operator bootstrap").
A tenant admin invites additional accounts via a token-based invite.
`/create-account` is unconditionally disabled (`BIRD_OPEN_SIGNUP=0`
stays the *only* setting).

**Pros.**
- Aligns with the demo's reality: "Connor seeds a tenant, Connor
  seeds an operator account." sauce-5ba already lives here.
- Defers email-verification and brute-force-on-signup to whenever
  the product strategy actually wants public signup.
- Keeps `/create-account` route dead, eliminating an entire class
  of attack surface (sauce-4si8's #2 concern, and several
  rate-limiting / reCAPTCHA follow-ups).
- Matches a B2B contract sales motion. Today there is no Self Serve
  product motion; building open signup ahead of one is over-build.

**Cons.**
- "Add a paying customer" requires Collibra-side action. Acceptable
  at Scope 0 (handful of customers); becomes a bottleneck at Scope 2+.
- Invite tokens need their own model + email delivery (or a "show
  Connor the invite link" admin console UI as a Phase-0 affordance).
- Doesn't match the Linear/Vercel mental model some early users may
  carry.

#### Option 2C: Hybrid — invite-only by default, flag-gated open signup

`BIRD_OPEN_SIGNUP=0` is the production default and the required
setting until a documented "open signup readiness" checklist is
satisfied (SMTP wired, Rack::Attack live, account verification
mandatory, CAPTCHA in place). Until then, onboarding is exclusively
operator-provisioned tenant + admin-invited accounts.

**Pros.**
- Captures the "we'll allow open signup eventually" reality without
  shipping it before its prerequisites land.
- The flag stays — same code path as today, no rip-and-replace later.
- The ADR is the locking mechanism: a future ADR or a checklist-passed
  bead is required to flip it.

**Cons.**
- Same costs as Option 2B in the near term; the open-signup work has
  a known cost in the readiness checklist.

### Sub-decision 3: Routing strategy

#### Option 3A: Subdomain routing (`<tenant-slug>.finch.app`)

Tenant resolved at the request layer via `Apartment::Elevators::Subdomain`
or a small bespoke `before_action` that parses
`request.subdomain` into a `Tenant.find_by(slug: ...)`. Sessions are
subdomain-scoped (a `tenant-a.finch.app` cookie does not authenticate
on `tenant-b.finch.app`).

**Pros.**
- Tenant identity is in the URL, not the session. Switching tenants
  requires hitting a different subdomain — clear UX.
- Sessions are naturally cross-tenant-isolated by cookie scope. A
  cookie-stealer who steals tenant A's cookie cannot use it on tenant
  B's surface.
- Works well with Collibra's multi-customer DNS posture (each
  customer gets a vanity host).

**Cons.**
- TLS provisioning per-tenant — wildcard cert (`*.finch.app`) covers
  it, but wildcard certs have their own cost (DNS-01 ACME, secret
  rotation, etc.). Demo and dev environments need
  `tenant-a.finch.local` + `/etc/hosts` plumbing or a wildcard via
  `nip.io`. Real friction for local dev.
- rodauth's `RodauthBrowser` configuration assumes one cookie domain.
  Per-subdomain sessions need either subdomain-bound cookies (loses
  SSO between subdomains, which is fine because they're separate
  tenants) or a shared parent domain cookie (which then *does* allow
  cross-subdomain leakage — anti-goal).
- Tenant slug becomes externally visible and load-bearing. Renaming
  it is a URL break.
- Mid-session tenant resolution is impossible — the URL *is* the
  tenant. A user who is a member of two tenants must log in twice (or
  build a tenant-switcher that bounces them through `/login` on the
  other subdomain). Acceptable, but real.
- Phase 0 demo deployment shape is "single host" per
  `finch-architecture.md` (s6-overlay, single
  container). Adding subdomain DNS plumbing for that is friction
  Scope 0 doesn't need.

#### Option 3B: Path-based tenant-in-URL (`/t/:tenant_slug/projects`)

Same idea as 3A but the tenant is in the path, not the host.

**Pros.**
- No DNS/TLS per-tenant plumbing. Single cert, single host.
- Tenant identity still URL-bound — tenant switch is a navigation,
  not a dropdown.

**Cons.**
- Adds a `:tenant_slug` constraint to *every* route in
  `ship/bird/config/routes.rb`. The MCP proxy
  (`ship/bird/config/routes.rb:43-48`) and OAuth endpoints
  (`/oauth/token`) become messier — do those live under `/t/...` too?
- Path prefix becomes part of every link, every redirect, every
  email body. Refactor cost is non-trivial.
- Cookie scope is shared across all tenants on the same host. A
  stolen cookie *is* a cross-tenant attack vector.
- Less idiomatic for a multi-tenant Rails app circa 2026.

#### Option 3C: Single domain, session-bound tenant

Tenant resolved from `current_account.tenant_id`. URL contains no
tenant marker. Sessions are scoped to one tenant (the one the account
belongs to).

**Pros.**
- Cheapest by far. Zero changes to `routes.rb`. One-line resolver in
  `application_controller.rb` (replace the ENV lookup at line 73 with
  `current_account&.tenant`).
- TLS / DNS / dev-environment plumbing unchanged.
- Demo and `make finch-up` keep working without DNS surgery.

**Cons.**
- A user who needs access to two tenants needs two accounts (or a
  cross-tenant impersonation feature, which we're not building).
  Acceptable for Scope 0 — most B2B SaaS users belong to one tenant.
- Tenant identity is invisible in the URL. Users with multiple
  accounts (one per tenant) need a clear "logged in as X@TenantA"
  affordance in the chrome (already partly present —
  `ship/bird/app/views/layouts/application.html.erb:31` renders
  `HeaderComponent.new(account: current_account)`).
- A future "I'm a member of two tenants" feature requires an explicit
  tenant-switch UI and session re-binding, but that's a clean
  forward path — sessions just become `{account_id, tenant_id}`
  pairs.

### Sub-decision 4: Brain-side tenant trust

#### Option 4A: Status quo — Brain trusts `X-Finch-Tenant` unconditionally

Brain's `RequireTenant`
(`ship/brain/internal/api/tenant.go:45-60`) parses the header and
trusts whatever Bird sends. No tenant-existence check.

**Pros.**
- Zero new code. Matches the architecture-doc decision
  (`finch-architecture.md:655-660`).
- Brain already enforces tenant isolation in SQL on every query —
  every store method in `ship/brain/internal/db/` takes
  `tenantID uuid.UUID` as a required parameter and joins through
  `projects.tenant_id`. A wrong tenant UUID returns empty results
  or errors, never another tenant's data. The "trust" is therefore
  scoped to *which* UUID Bird is allowed to claim, not whether
  Brain enforces isolation given that UUID.
- The actual trust boundary is the shared secret on
  `RequireSharedSecret` (`ship/brain/internal/api/router.go:52-54`):
  any caller presenting the secret can claim any tenant UUID, but
  the only holder of that secret is Bird, deployed inside the same
  appliance.
- Credential-binding (Option 4C) is deferred because the
  architecture-doc trigger condition (caller set expanding beyond
  Bird, *or* shared secret compromise) has not occurred — not
  because Brain lacks tenant scoping. The trust contract and its
  hardening trigger are documented in
  `ship/brain/internal/api/tenant.go:30-44` and
  `finch-architecture.md:655-660`.

**Cons.**
- An attacker who compromises the shared secret can claim any
  tenant. The architecture doc acknowledges this. Mitigation today
  is "Bird is the only caller and the secret stays inside the
  deployment."

#### Option 4B: Brain validates tenant existence against a Brain-side mirror

Brain holds a `tenants(id, created_at)` table populated by Bird via
a "tenant created" webhook (or eager polling). `RequireTenant`
adds `EXISTS (SELECT 1 FROM tenants WHERE id = $1)` to its check.

**Pros.**
- Catches "Bird sent garbage UUID" and "Bird sent UUID for a
  deleted tenant" cases. Fail-fast against typos.

**Cons.**
- Re-introduces the cross-DB ownership leak that ADR-003 was
  expressly written to avoid. The whole point of "Brain has no
  tenants table; tenant_id is opaque" is that Bird is the only
  source of truth.
- Adds a webhook surface (or a polling loop) that didn't exist.
- Doesn't actually solve D1 — an attacker with the shared secret
  who picks a *valid* tenant UUID still bypasses authorization.
  Trust still bottoms out in the secret.
- Doesn't address the actual trust gap (which UUID a caller is
  *allowed* to claim). Brain already enforces tenant isolation in
  SQL given a UUID; mirroring the tenant set adds bookkeeping, not
  authorization. Closing the real gap is Option 4C's job.

#### Option 4C: Tenant-credential binding (per-tenant secret / mTLS / signed JWT)

Bird mints per-request short-lived JWTs that encode the tenant; Brain
validates the JWT signature and uses the tenant claim. Or per-tenant
shared secrets, one per customer.

**Pros.**
- Cryptographically binds tenant identity to the credential. Defeats
  the architecture-doc's named threat ("any caller can claim any
  tenant").
- Required for the Phase 2+ browser-direct-to-Brain path
  (`finch-architecture.md:660`, option (c)).

**Cons.**
- Substantial work — JWT signing infra on Bird, JWKS or shared key
  distribution, Brain-side validation. Two weeks minimum.
- Premature for Phase 0 / Scope 0. The architecture doc's named
  trigger is "caller set expands beyond Bird OR shared secret
  compromise." Neither is true today.
- Locks us into a JWT shape before we know whether the Phase 2+
  browser-direct path will actually be JWT-based or, e.g., DPoP-bound.

### Sub-decision 5: Authorization (roles within a tenant)

#### Option 5A: All accounts in a tenant have equal rights

No role column. Any `current_account` whose tenant matches can do
anything. action_policy still gates "is the resource in my tenant",
just not "what can I do with it."

**Pros.**
- Simplest. Matches the demo posture.
- No role-management UI needed.

**Cons.**
- Tenant admin operations (invite member, deactivate member, change
  member role, transfer tenant ownership) leak to all members.
  Unacceptable for any tenant with more than one user.

#### Option 5B: Two-role enum on Account: `admin` | `member`

`accounts.role` integer enum. action_policy rules reference both
`record.tenant_id == user.tenant_id` *and* `user.admin?` for
admin-only actions.

**Pros.**
- Covers 95% of Scope 0 needs. Enough granularity to gate the
  genuine admin-only actions: invite member, deactivate member,
  change member role, transfer tenant ownership.
- Trivial migration.
- Forward-compatible with role expansion (add enum values).

**Cons.**
- Two-role-only. A future "billing manager who can't read documents"
  needs richer authorization (membership table, scoped roles). That's
  a separate ADR (the architecture doc names "ReBAC / SpiceDB" as a
  Phase 1+ deferred decision, line 677).

#### Option 5C: Membership table (`tenant_memberships`) with role per row

`Account` has many `TenantMembership`, each with a role. Users can
belong to multiple tenants.

**Pros.**
- The "I belong to two tenants" feature drops out for free.
- Cleaner data model long-term.

**Cons.**
- Routing decision (sub-decision 3) becomes harder: the "tenant in
  URL" options need re-thought. The "session-bound tenant" option
  needs the session to carry the *active membership*, not just the
  account.
- Three+ tables (`tenants`, `accounts`, `tenant_memberships`) and
  joins on every authorization check. Premature for Scope 0
  ("basic SaaS app").
- Same out-of-scope outcome — to constrain a "billing manager" role,
  you still need the per-resource scoping that ReBAC eventually
  provides; the membership table alone doesn't get you there.

## Decision

**Option 1C (layered acts_as_tenant + RLS) + Option 2C (invite-only by
default, flag-gated open signup) + Option 3C (single domain, session-bound
tenant) + Option 4A (Brain trusts header, status quo) + Option 5B
(admin/member role enum on Account).**

**Account ↔ Tenant association.** `Account belongs_to :tenant`,
`Tenant has_many :accounts`. `accounts.tenant_id` ends up
`NOT NULL`, but the migration is **two-step** because every
developer's local DB and every CI run already has the seeded
operator account at `ship/bird/db/seeds.rb:20` — adding
`tenant_id NOT NULL` in one shot fails with a null constraint
violation on every existing dev machine even though there is "no
production data" to backfill (sauce-91b's stated assumption is
about *production*, not about dev/CI rows that already exist).

1. **Migration A** — add `tenant_id uuid` (nullable). Update the
   demo seed (`ship/bird/db/seeds.rb:20`) so it looks up the
   `finch` tenant first and stamps the operator account's
   `tenant_id` on creation. Run a one-time data step inside
   Migration A that backfills `accounts.tenant_id` for any rows
   that exist in the current environment, using the seeded
   `finch` tenant UUID.
2. **Migration B** — apply `NOT NULL` and a foreign-key constraint
   to `tenants(id)`.
3. Existing tests and factories that build `Account` without a
   tenant break loudly between Migration A and Migration B; they
   are updated to use the `FinchTenantSetup` helper or an explicit
   `tenant: t`. (Factories without a tenant were already a latent
   bug — they minted accounts for "the ENV tenant," whoever that
   was at spec runtime.)

**Email uniqueness stays global.** `accounts.email` remains
globally unique (the existing index on the email column stays
as-is). A human who needs access to two tenants must hold two
accounts with distinct email addresses. This is the consequence of
Option 3C (see Routing below): rodauth has no tenant context at
login time and cannot safely disambiguate by `(tenant_id, email)` —
the login form takes email + password only, and rodauth's session
resume runs *before* `current_tenant` is resolvable. Per-tenant
email uniqueness becomes an option only after the membership-table
ADR (Follow-up #10) lands and the session learns to carry an
active tenant separately from the account; until then, email is
the only safe lookup key.

**Tenant scoping (D1).** Every tenant-scoped model gets
`acts_as_tenant :tenant`. Per-request middleware (a `before_action`
in `ApplicationController`) sets both:

- `ActsAsTenant.current_tenant = current_account.tenant`
- `ActiveRecord::Base.connection.execute("SET LOCAL app.tenant_id = '#{tenant_id}'")`

Tenant-scoped tables get an `ENABLE ROW LEVEL SECURITY` migration
plus a policy `USING (tenant_id = current_setting('app.tenant_id')::uuid)`.
The Bird app role is non-`BYPASSRLS`, non-superuser. Migration runs use
a privileged role (or `SET LOCAL row_security = off`) — documented in
the migration template.

**`accounts` is intentionally excluded from RLS.** `accounts` is the
tenant *bridge*, not a tenant-scoped resource. `current_tenant` is
derived from `current_account.tenant` *after* rodauth resolves the
session, but rodauth's session-resume Sequel query
(`ship/bird/app/misc/rodauth_browser.rb:17` —
`Sequel.postgres(extensions: :activerecord_connection)`) looks up
`accounts` by email *before* `current_tenant` is known. Gating
`accounts` on a GUC that does not exist until *after* the account
lookup completes returns zero rows and breaks login for every user.
Email uniqueness (see "Account ↔ Tenant association" below) is what
keeps `accounts` lookups safe in the absence of RLS.

**`tenants` is also excluded from RLS** — it is the root anchor;
any connection that can query `tenants` at all is legitimate (the
shared-secret + non-`BYPASSRLS` role is the trust boundary, not a
self-referential tenant filter on the tenants table itself).

**Tables under RLS (first cut):**

| Table | Tenant column | Status |
|---|---|---|
| `projects` | `tenant_id` direct | first RLS bead (sauce-ey9d) |
| `source_documents` | `tenant_id` direct (NULLable today; promoted by sauce-ey9d) | first RLS bead (sauce-ey9d) |
| `source_extractions` | via `projects` FK | first RLS bead (sauce-ey9d) |
| future audit / event tables | `tenant_id` direct | added with the table |

**Explicitly excluded from RLS (with reasons):**

- `accounts` — tenant bridge, queried by rodauth before `current_tenant` exists (see above).
- `tenants` — root anchor (see above).
- `solid_queue_*`, `solid_cache_*`, `solid_cable_*` — infra control-plane, cross-tenant by design.
- `active_storage_blobs`, `active_storage_attachments`, `active_storage_variant_records`
  (`ship/bird/db/schema.rb:38-69`) — no `tenant_id` column today; correct policy
  shape is non-trivial (must traverse `attachments → record_type/record_id` to
  reach the owning model's tenant) and is deferred to its own bead (Follow-up).
- `oauth_applications`, `oauth_grants`, `oauth_*` (rodauth-oauth) — scope
  shape (per-tenant vs cross-tenant Collibra-issued client) is itself a
  product decision; deferred to its own bead (Follow-up).
- `versions` (`paper_trail`) — gem is in `Gemfile:42` but the `versions`
  table does not exist in `schema.rb` yet. RLS gets added at the same
  time the table is created.

A model spec (`spec/models/tenant_isolation_spec.rb`) enumerates every
model that calls `acts_as_tenant` and asserts the corresponding table
has an RLS policy referencing `app.tenant_id`. Drift fails CI. The
spec also asserts the *exclusion* list above is intentional (a model
that newly calls `acts_as_tenant` without an RLS policy fails CI; a
model that needs to be on the exclusion list must edit the spec
explicitly).

**Account creation outside a session context.** `current_tenant`
derives from `current_account.tenant` (see Routing below), so any
code path that creates an `Account` *before* a session exists must
set `ActsAsTenant.current_tenant` explicitly. Specifically:

- **Seeds** (`ship/bird/db/seeds.rb`) wrap account creation in
  `ActsAsTenant.with_tenant(Tenant.find_by!(slug: ...)) { Account.create!(...) }`.
- **Operator-bootstrap rake task** (Follow-up #5) wraps the admin
  account creation the same way.
- **Invite-acceptance flow** (Follow-up #6) calls
  `ActsAsTenant.with_tenant(invite.tenant) { Account.create!(...) }`
  inside the controller action that processes the accepted token.

Naïve `current_tenant.accounts.create!` in any of these contexts
raises `ActsAsTenant::Errors::NoTenantSet` (or, worse, creates an
account with the wrong `tenant_id` if a stale `current_tenant`
leaks from a prior request). The `with_tenant` block is the
documented escape hatch.

**Background jobs and the GUC.** `ApplicationJob` gains an
`around_perform` that:

1. Deserializes `tenant_id` from a standard job argument (every
   tenant-scoped job MUST take `tenant_id` as its first arg);
2. Resolves `Tenant.find(tenant_id)` and sets
   `ActsAsTenant.current_tenant = tenant`;
3. Executes `SET LOCAL app.tenant_id = '<uuid>'` on
   `ActiveRecord::Base.connection` inside an explicit transaction
   wrapper before yielding to `perform`.

Background jobs run in a separate process with a fresh connection;
the request-cycle `SET LOCAL` does not carry over. `solid_queue_*`
control-plane tables (`solid_queue_jobs`, `solid_queue_processes`,
`solid_queue_ready_executions`, etc.) are cross-tenant by design and
are on the RLS exclusion list above.

`db/schema.rb` is replaced with `db/structure.sql`
(`config.active_record.schema_format = :sql` in
`ship/bird/config/application.rb`). This is a one-way conversion
(RLS policies do not survive `schema.rb` round-trips, so there is no
practical path back). Cost detail covered in the Consequences table.

**Onboarding (Option 2C).** `BIRD_OPEN_SIGNUP=0` remains the production
default, enforced by
`ship/bird/app/misc/rodauth_browser.rb:81-83`. A new bead delivers
operator-provisioned tenants (rake task or minimal admin console — out
of scope here) and an invite-token flow for admins to add members. The
`BIRD_OPEN_SIGNUP=1` flip is gated behind a documented readiness
checklist tracked as a follow-up bead (SMTP wired,
`verify_account_grace_period` route un-halted, Rack::Attack live per
sauce-4si8, signup creates a tenant atomically in
`after_create_account`).

**Routing (Option 3C).** Single domain. `current_tenant` derives from
`current_account.tenant`, replacing
`ship/bird/app/controllers/application_controller.rb:72-79`'s ENV lookup.
The header bar
(`ship/bird/app/views/layouts/application.html.erb:31`) is updated to
show `current_account.email + " · " + current_tenant.name` so the
active tenant is visible. `FINCH_TENANT_SLUG` continues to work *only*
in the seeds path and `FinchTenantSetup` test helper, which both target
a deterministic dev tenant by slug — production never reads it.

A future "user with two tenants" capability is deferred to a
membership-table ADR (see sub-decision 5C in Rejected Alternatives).
For now, one Account belongs to exactly one Tenant.

**Brain trust (Option 4A).** No change. Brain continues to trust
`X-Finch-Tenant` from Bird. The existing trust contract
(`ship/brain/internal/api/tenant.go:30-44`) and architecture-doc §9
(`finch-architecture.md:655-660`) remain authoritative.
This ADR explicitly rejects 4B (cross-DB tenant mirror) and defers 4C
(per-tenant credential binding) to its named architecture-doc trigger.

**Authorization (Option 5B).** `Account` gains a `role` integer enum
(`{ admin: 0, member: 1 }`). `action_policy` rules reference
`current_account.tenant == record.tenant` for membership checks and
`current_account.admin?` for tenant-admin actions: invite member,
deactivate member, change member role, transfer tenant ownership.
action_policy is already in the Gemfile (`ship/bird/Gemfile:27`);
the `app/policies/` directory is created by this work.

### Why these weights

- **D1 (no leakage by structure)** is the single largest force. It
  rules out 1A and 1D. 1B alone trades silent leaks for silent empty
  result sets — a different bug class, but still surprising. 1C is
  the only option where a single-layer mistake fails loudly in the
  *other* layer.
- **D3 + D4 (Phase 0 simplicity)** rule out 4B and 4C; they're
  solving Phase 2+ problems with Phase 0 budget.
- **D5 (existing stack)** plus the architecture doc's published
  intent (line 233) make 1C the path of least resistance among
  options that satisfy D1.
- **D6 (demo posture)** is what kills 3A and 3B for now; the
  appliance-shape `make finch-up` flow has no good answer for
  per-tenant DNS in dev. 3C costs nothing today and the migration
  to a richer model is a clean forward step (session learns to carry
  `tenant_id`, then `membership_id`).
- **The chosen onboarding (2C)** trades "first user signup in 30
  seconds" for "no orphan tenants, no email-spam attack surface
  until the prerequisites land." Connor's role is a B2B contract
  motion, not a self-serve PLG motion (D6); this is the right
  trade for the next 2 quarters.

### What we're explicitly sacrificing

- **Multi-tenant membership.** A Collibra user who needs visibility
  into two customer tenants today has to log in twice. We chose
  this because the alternative (5C / membership table) blows up
  the routing and session-binding decisions and is over-build
  for Scope 0.
- **Public signup velocity.** Anyone who wants to try Finch needs
  Connor to provision a tenant. We chose this because the
  prerequisites for safe open signup (SMTP, CAPTCHA, rate-limiting,
  account verification flow) are themselves multi-bead efforts
  (sauce-4si8 is one of them).
- **Operational ergonomics in console / rake / jobs.** RLS makes
  `bin/rails console` empty by default unless you `SET LOCAL` or
  use a privileged connection. We chose this because D1 dominates
  ergonomics; the mitigations (a `Tenant.with_tenant(t) { ... }`
  helper, a documented console snippet) are well-understood.
- **`db/schema.rb` simplicity.** Switching to `structure.sql` adds
  Postgres-specific noise to the dump and breaks `schema.rb` users
  who were diff-reading it. The architecture is already
  Postgres-only (`finch-architecture.md` §6.1), so
  the portability cost is theoretical.

## Consequences

| Dimension | Easier | Harder |
|---|---|---|
| **Development** | `current_tenant` resolves from session; one place to read it. New models add `acts_as_tenant :tenant` + a one-line RLS policy migration. action_policy rules write naturally. | Every new tenant-scoped table needs a coordinated AR + RLS migration; CI spec enforces both halves. Console and seed/rake tasks need explicit `Tenant.with_tenant` blocks or a privileged-connection toggle. |
| **Operations** | Tenant onboarding is operator-driven and auditable (rake task + invite token). No DNS / TLS plumbing per tenant. Demo posture (`make dev`, `make finch-up`) keeps working. | `BIRD_OPEN_SIGNUP=1` requires a checklist before flipping. RLS policies must be in `structure.sql`; reviews of DB diffs need to read raw SQL. |
| **Security** | Cross-tenant leak via raw SQL, `unscoped`, `paper_trail`, ActiveStorage, Sequel-side rodauth queries — all blocked structurally by RLS. Failure mode of either layer is surfaced by the other. Account ↔ Tenant FK + NOT NULL closes the orphan-account class. | Brain still trusts a header (Option 4A); shared-secret compromise still means "any caller can claim any tenant." Documented and **bounded**: trust scope is explicitly limited to processes able to read `$BIRD_BRAIN_SHARED_SECRET` in the deployment. Any expansion of co-resident processes inside the appliance container, or a confirmed secret compromise, triggers the §9 hardening path (Follow-up #9). |
| **Testing** | A model spec enumerates `acts_as_tenant`-using models and asserts each has an RLS policy. Drift caught at CI. `Tenant.with_tenant(t) { ... }` blocks already supported by `acts_as_tenant`. | All existing factories that build `Account` need a `tenant`. Existing specs that use `FINCH_TENANT_SLUG` env-flipping (15+ call sites) must migrate to `FinchTenantSetup` helper or explicit `with_tenant` blocks. |
| **Performance** | None claimed. | One extra `SET LOCAL` per request — sub-millisecond on local Postgres; negligible at Scope 0 traffic. Revisit if/when the request budget tightens. |
| **Connection pooling** | Phase 0 ships direct-to-Postgres (single appliance container, see `finch-architecture.md` §6.1) — `SET LOCAL app.tenant_id` survives for the duration of the per-request transaction with no pooling intermediary. | Introducing PgBouncer in **transaction-pool mode** later silently breaks correctness: the connection can be returned to the pool between AR queries within a single Rails action, clearing the GUC for subsequent queries and producing empty result sets on RLS-protected tables. Migrations to PgBouncer transaction-pool require switching from `SET LOCAL` to `SET app.tenant_id` inside an explicit per-request `BEGIN/COMMIT` wrapper (or running PgBouncer in session-pool mode, with the corresponding connection-count cost). Documented as a trigger condition for a future ADR. |
| **Migration cost** | Fresh production deployment — no production backfill. Two-step migration handles existing dev/CI rows cleanly (Migration A nullable + data step, Migration B `NOT NULL` + FK). | One-way `structure.sql` conversion (no practical path back without losing RLS). `pg_dump` version on dev hosts must match server major version. `db:schema:load` for tests must run as a privileged role then drop. `structure.sql` PR diffs run 1500–3000 lines and need explicit reviewer tooling. RLS policy migrations across all tenant-scoped tables (`projects`, `source_documents`, `source_extractions`, future audit tables); `accounts`, `tenants`, infra control-plane, ActiveStorage and OAuth tables are explicitly *not* under RLS in the first cut. |

## Rejected Alternatives

- **1A (`acts_as_tenant` only).** Silently leaks across `unscoped`,
  raw SQL, JOINs, ActiveStorage, `paper_trail`, and the Sequel-side
  rodauth queries. Violates D1.
- **1B (RLS only).** Loses the ergonomic Rails surface (`current_tenant.projects`)
  that the rest of the codebase already depends on; violates D5.
- **1D (status quo).** Locks signup off forever and compounds rewrite
  cost on every new feature.
- **2A (open signup atomic with tenant create).** Pulls forward the
  whole "open signup readiness" cost (SMTP, CAPTCHA, signup
  rate-limiting, slug collision UX) before this ADR can land.
- **2B (operator-provisioned, no flag).** Strictly worse than 2C —
  same posture today, but harder to evolve (the flag is the
  evolution path).
- **3A (subdomain).** DNS / TLS / dev-environment plumbing too
  expensive for Scope 0 demo posture; rodauth cookie scoping needs
  rework.
- **3B (path-prefix).** Refactor cost across `routes.rb`, MCP
  proxy, OAuth endpoints; cookie still shared across tenants
  on one host.
- **4B (Brain validates tenant against mirror).** Re-introduces the
  cross-DB ownership coupling ADR-003 expressly avoided; doesn't
  defeat the actual threat (compromised secret + valid UUID).
- **4C (per-tenant credential binding).** Over-build for Phase 0;
  premature commitment to a specific binding (JWT vs DPoP vs mTLS).
  Defer to its named architecture-doc trigger.
- **5A (no roles).** Tenant admin operations leak to all members.
- **5C (membership table).** Right model long-term; wrong cost-fit
  for Scope 0. Will revisit when the "user in two tenants" use
  case appears.

## Follow-ups

This ADR closes the planning bead **sauce-91b**. Specific implementation
beads — to be filed when this ADR is accepted:

1. **`Account belongs_to :tenant` + role enum** — adds `tenant_id NOT
   NULL` and `role` integer to `accounts`, updates seeds + factories
   + `FinchTenantSetup`, and replaces the `current_tenant` ENV lookup
   in `ApplicationController#current_tenant`. *(Net new bead; precondition
   for sauce-ey9d.)*
2. **`structure.sql` conversion + first RLS policy** — flip
   `config.active_record.schema_format = :sql`, add the per-request
   `SET LOCAL app.tenant_id` middleware, add the first RLS policies
   on `projects` and `source_documents`. *(Net new bead.)*
   **Ordering constraint:** the per-request `SET LOCAL app.tenant_id`
   middleware (wired in `ApplicationController` and the
   `ApplicationJob` `around_perform`) MUST be deployed and verified
   *before* any policy is enabled via
   `ALTER TABLE ... ENABLE ROW LEVEL SECURITY`. Enabling RLS on a
   table without the GUC live causes every query against that table
   to return zero rows, which surfaces as a 404 / empty index. The
   middleware change and the first `ENABLE ROW LEVEL SECURITY` ship
   atomically in the same PR; CI must include a smoke test that
   asserts the middleware runs (e.g., a request spec that reads
   `current_setting('app.tenant_id', true)` and expects the
   request's tenant UUID).
   **Reviewer-tooling note:** PR template gains a callout that
   `structure.sql` diffs are large and need explicit review; CI
   pins `pg_dump` major version to match the Postgres server major
   version so diffs stay stable across developer hosts.
3. **sauce-ey9d execution** — proceed with `Project` AR model,
   `acts_as_tenant` on `SourceDocument` + `Project`, RLS policies
   on `projects` and `source_documents`. *(Already filed; this ADR
   is its planning blocker.)*
4. **`action_policy` baseline** — `app/policies/application_policy.rb`,
   `account_policy.rb` with admin-only `invite?` and `remove_member?`
   actions, integration into all controllers. *(Net new bead.)*
5. **Operator-provisioned tenant flow** — rake task `tenants:create`
   + minimal admin console UI for Connor to provision a tenant +
   first admin account. *(Net new bead; precondition for any second
   customer.)*
6. **Invite-token flow** — `Invite` model, mailer (depends on SMTP),
   `/invites/:token` accept flow. *(Net new bead.)*
7. **`BIRD_OPEN_SIGNUP=1` readiness checklist** — bead documents the
   gate: SMTP wired, `verify_account_grace_period` route un-halted,
   sauce-4si8 (Rack::Attack on `/create-account`) merged, signup
   handler creates a tenant atomically in `after_create_account`.
   *(Net new bead.)*
8. **sauce-4si8** — already filed; on the critical path for #7.
9. **Tenant-credential-binding ADR (deferred).** When the trigger in
   `finch-architecture.md:655-660` fires, a follow-up
   ADR replaces `X-Finch-Tenant` header trust with one of the named
   options (per-tenant secret / mTLS-SAN / signed JWT). Not a Scope 0
   concern.
10. **Membership-table ADR (deferred).** When a real user needs
    access to multiple tenants in one session, an ADR replaces
    `Account belongs_to :tenant` with `Account has_many
    :tenant_memberships`. Out of scope here.
11. **Scope `active_storage_*` tables.** `active_storage_blobs`,
    `active_storage_attachments`, `active_storage_variant_records`
    (`ship/bird/db/schema.rb:38-69`) have no `tenant_id` column.
    Bead designs the policy shape — most likely a join through
    `active_storage_attachments.record_type/record_id` to the
    owning model's `tenant_id` — and ships the migration. Until
    this lands, application-layer code is the only thing keeping
    blob lookups tenant-scoped.
12. **Scope `oauth_*` tables (rodauth-oauth).** `oauth_applications`,
    `oauth_grants`, and friends need a product decision on
    per-tenant vs. cross-tenant Collibra-issued client posture
    before RLS shape can be designed. Bead opens that decision
    and lands the policy.
13. **`paper_trail` `versions` table.** When the table is created,
    the same migration enables RLS with a tenant-aware policy
    (likely via `item_type/item_id` join through to the audited
    model's tenant). Until then there is nothing to protect.

## References

- `ship/bird/app/controllers/application_controller.rb:72-79` —
  current ENV-driven `current_tenant`; replaced by session-bound resolution.
- `ship/bird/app/models/tenant.rb` — current `Tenant` model (no
  associations).
- `ship/bird/app/models/account.rb` — current `Account` model (no
  `belongs_to :tenant`).
- `ship/bird/app/models/source_document.rb:54` — current
  `belongs_to :tenant, optional: true` to be tightened by sauce-ey9d
  after this ADR.
- `ship/bird/db/migrate/20260425041100_create_rodauth_base.rb:5` —
  accounts table without `tenant_id`.
- `ship/bird/db/migrate/20260426201554_create_tenants.rb` — tenants
  table; baseline this ADR builds on.
- `ship/bird/db/migrate/20260428032358_add_tenant_id_to_source_documents.rb`
  — sauce-uhvo's denormalized `tenant_id`; the precedent and the
  pattern this ADR generalizes.
- `ship/bird/db/seeds.rb:12` — single-tenant demo seed.
- `ship/bird/Gemfile:27,30` — `action_policy` (line 27) and
  `acts_as_tenant` (line 30) already present; not added by this ADR.
- `ship/bird/app/misc/rodauth_browser.rb:81-83` — `BIRD_OPEN_SIGNUP=0`
  enforcement point.
- `ship/bird/app/services/brain_client.rb:374-378` — Bird → Brain
  `X-Finch-Tenant` header injection.
- `ship/brain/internal/api/tenant.go:30-44` — Brain's documented
  trust contract; this ADR explicitly preserves it (Option 4A).
- `ship/brain/internal/api/router.go:52-54` — `RequireSharedSecret`
  + `RequireTenant` middleware chain.
- `ship/brain/migrations/00002_projects.sql` — Brain `projects`
  table with `tenant_id UUID NOT NULL`. Brain holds no `tenants`
  table to FK against (preserving ADR-003's cross-DB-impossibility),
  but every store method enforces tenant scoping in SQL.
- `ship/brain/internal/db/edges_test.go:17` — asserts the tenant
  JOIN filter on edges queries cannot be removed without leaking
  cross-tenant data; documents Brain's structural tenant isolation.
- `finch-architecture.md:233,249,655-660` —
  architecture-doc anchors this ADR is filling in
  (`acts_as_tenant` + RLS strategic intent at 233/249, Bird→Brain
  trust contract at 655-660).
- `finch-architecture.md:247-251` — §5.2
  "Multi-tenancy (Bird and Brain)"; corrected to record that Brain
  is also multi-tenant and enforces tenant scoping at the SQL
  layer on every store method.
- `003-bird-brain-databases.md` — preserves the
  no-cross-DB-FK invariant this ADR honors.
- **sauce-91b** — closed by this ADR.
- **sauce-ey9d** — unblocks downstream of this ADR.
- **sauce-5ba** — filed `BIRD_OPEN_SIGNUP=0` posture this ADR formalizes.
- **sauce-4si8** — Rack::Attack on `/create-account` etc.; on the
  critical path for the open-signup readiness checklist (follow-up #7).
- **sauce-e5k** — auth & security hardening epic; tenant-credential-binding
  ADR (follow-up #9) belongs in this epic.

## Amendment — 2026-05-17 — Signup-link operator-bootstrap mechanism (sauce-nj1r)

Option 2C (Onboarding) requires a concrete shape for "operator provisions a
new tenant." The amendment below instantiates that mechanism without
re-opening the policy: `BIRD_OPEN_SIGNUP=0` remains the production default,
tenants remain operator-provisioned, and accounts remain invite-bound.

**Issuance.** Operators issue signup links via
`bundle exec rails 'tenants:create_signup_link[name,slug,admin_email]'`
(`ship/bird/lib/tasks/tenants.rake:37-56`). The rake creates the `Tenant`
row and a pending seed-admin `Invite` atomically via
`Tenants::CreateEmpty` (`ship/bird/app/services/tenants/create_empty.rb`),
then prints an absolute redemption URL to stdout, bracketed by
`===== SIGNUP LINK =====` / `===== END =====` banner lines and a
"this URL will only be shown once — copy it now" warning
(`tenants.rake:50-53`).

**Redemption.** Recipients redeem at `GET/POST /signup/:tenant_slug/:token`
(`ship/bird/app/controllers/signups_controller.rb`, a near-clone of
`InviteAcceptancesController`, mounted at
`ship/bird/config/routes.rb:5-6` as `signups#show` / `signups#create`).
The recipient chooses their own password. The email is pre-filled
(operator-typed at issuance) and displayed as static text, not editable
input (eng-review m1: avoid suggesting the field is mutable).

**Token storage.** Signup-link tokens reuse the existing `Invite` model
with a new `seed_admin` boolean column added by migration
`ship/bird/db/migrate/20260517000001_add_seed_admin_flag_to_invites.rb`.
No separate `TenantSignupToken` model. A partial unique index
(`index_invites_one_pending_seed_admin_per_tenant`, predicate
`seed_admin = true AND accepted_at IS NULL`) enforces "at most one
pending seed-admin invite per tenant" — the slot is freed once the
invite is accepted or expires.

**Service split.** `Tenants::Provision`
(`ship/bird/app/services/tenants/provision.rb`) remains the legacy
bootstrap primitive: it is still used only by the original
`tenants:create` rake (`tenants.rake:5-32`) for the appliance's first
tenant (`finch`), which provisions both tenant and admin account in one
operator-known-password step. The signup-link path uses
`Tenants::CreateEmpty` (issuance — mints Tenant + seed-admin Invite, no
Account) and `InviteAcceptanceService.accept` (redemption — same code
path as the existing invite-acceptance flow, with a one-line ternary
tweak at `ship/bird/app/services/invite_acceptance_service.rb:52`:
`role: invite.seed_admin? ? :admin : invite.role`).

**Zero-account invariant.** A `Tenant` row may exist with zero `Account`
rows during the signup-link redemption window. This is now an explicit
documented invariant in the `Tenant` model header
(`ship/bird/app/models/tenant.rb:3`). The Account ↔ Tenant association
(NOT NULL + FK from the main Decision section) still holds — the
asymmetry is that `Tenant has_many :accounts` may legitimately be empty
during the window between `Tenants::CreateEmpty#call` and a successful
redemption.

**Orphan recovery.** Manual `tenants:delete_orphan[slug]` rake at Scope 0
(`tenants.rake:61-75`). The rake transactionally asserts
`tenant.accounts.exists?` is false before issuing `tenant.destroy!`; the
DB-level FK on `accounts.tenant_id` (`NO ACTION` / RESTRICT) is the
ultimate guard against destroying a tenant whose redeemer just minted
an Account in a racing transaction — the worst-case race ends in an FK
violation on the operator's side, never destruction of a just-minted
Account. Promote to a `Tenants::ExpireOrphans` background job once
Bird's job runner is wired (deferred, non-blocking).

**Rate limit.** Rack::Attack throttle `signup_redeem/ip` at 20 req / 60s
per IP on `POST /signup/:tenant_slug/:token` only
(`ship/bird/config/initializers/rack_attack.rb:333-336`). GET is not
throttled (link-preview / share-card unfurls). The
`tenants:create_signup_link` rake itself is not Rack::Attack-gated;
shell access to the appliance is the gate.

**Mechanism, not policy.** This is a mechanism instantiation of the
already-accepted Option 2C policy. The canonical "create a tenant"
surface for new customers is now the `tenants:create_signup_link` rake;
the signup link is the admin-binding mechanism against an
already-created tenant. The appliance's first tenant (`finch`) still
boots via the legacy `tenants:create` rake to preserve the demo
posture (D6).

### Non-goals (explicit)

- **Parallel-rake safety is not engineered.** Operators do not pipeline
  `create_signup_link` or `delete_orphan` in parallel. Concurrent
  invocations rely on `tenants.slug UNIQUE`
  (`ship/bird/db/migrate/20260426201554_create_tenants.rb:19`) and the
  per-row FK semantics as the only consistency contract.
- **Concurrent operator-vs-redeemer races** are required only to "no
  silent data loss." The worst-case race (operator runs `delete_orphan`
  while a redemption commits) ends in a DB-level FK violation on the
  operator's side; the just-minted Account survives.

### Scope-0 operator toolkit

The Scope-0 operator toolkit is exactly two rake tasks:

- `tenants:create_signup_link[name,slug,admin_email]` — issue.
- `tenants:delete_orphan[slug]` — destroy a Tenant that has zero
  Accounts.

Reissue and revoke semantics are achieved by delete-and-recreate
(`tenants:delete_orphan` followed by `tenants:create_signup_link`).
Dedicated `reissue_signup_link` / `revoke_signup_link` rakes are
**not** shipped at Scope 0; they will be added only if operators
report friction with the destroy-and-recreate pattern.

### References (amendment)

- `docs/signup-link-onboarding.md` — full design rationale,
  alternatives considered, and §11 RLS implications under eager-create.
- `docs/signup-link-onboarding-review.md` — engineering review (the
  m1/m3/m4 notes referenced above land here).
- `ship/bird/lib/tasks/tenants.rake:37-75` — `tenants:create_signup_link`
  and `tenants:delete_orphan`.
- `ship/bird/app/services/tenants/create_empty.rb` — issuance service.
- `ship/bird/app/services/invite_acceptance_service.rb:52` — seed-admin
  role ternary.
- `ship/bird/app/controllers/signups_controller.rb` — redemption
  controller.
- `ship/bird/config/routes.rb:5-6` — `/signup/:tenant_slug/:token`
  routes.
- `ship/bird/db/migrate/20260517000001_add_seed_admin_flag_to_invites.rb`
  — `seed_admin` column + partial unique index.
- `ship/bird/config/initializers/rack_attack.rb:333-336` —
  `signup_redeem/ip` throttle.
- `ship/bird/app/models/tenant.rb:3` — zero-account invariant comment.
- **sauce-nj1r** — closed by this amendment.
