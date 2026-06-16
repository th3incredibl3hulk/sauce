# Signup-link onboarding (sauce-nj1r)

**Status:** Draft design v3 — implementation not started. Supersedes v2 (eng-review revisions inlined) and v1 (lazy-create framing).
**Author:** Architect (v1/v2), eng-review deltas inlined.
**Framing change:** v1 deferred `Tenant.create!` until redemption (lazy). v2 creates the `Tenant` row eagerly at link-issuance time and treats the signup link as an admin-binding mechanism against an already-existing tenant. v3 incorporates the eng-review findings under explicit non-goals (see "Non-goals" immediately below).

**Non-goals (explicit, user-confirmed):**
- **Parallel-rake safety is NOT a design goal.** Operators do not pipeline `tenants:create_signup_link` or `tenants:delete_orphan` in parallel. We do not engineer locks, advisory-locks, or serializable isolation against concurrent operator invocations. If two operators race, one wins on `tenants.slug UNIQUE`; the design accepts the resulting confusion. Eng-review C2 (cross-tenant email check serializability) is explicitly waived under this non-goal.
- **Concurrent-operator-vs-redeemer safety is required ONLY to the level of "no silent data loss."** It is NOT required to the level of "operator gets a friendly error." See §6 / C1 resolution below: under the worst-case race (operator runs `delete_orphan` while redeemer's transaction is committing), the DB-level FK constraint on `accounts.tenant_id` (which defaults to `NO ACTION` / `RESTRICT` per `db/migrate/20260507000002_add_tenant_constraint_to_accounts.rb:31-36`) raises a FK violation on the operator's side. The just-minted Account survives. Operator sees an error; that's acceptable.
**Parallels:** invite-acceptance flow (`ship/bird/app/controllers/invite_acceptances_controller.rb:1-227`, `ship/bird/app/services/invite_acceptance_service.rb:1-97`) — same JOIN-an-existing-tenant shape, with one twist: this Account is the **first** Account in its tenant, and at issuance time the tenant has zero accounts.
**Depends on:** PR #145 (sauce-odip) — `BIRD_PUBLIC_URL` + per-env `default_url_options` is landed (`ship/bird/config/environments/production.rb:64-82`, `development.rb:43-44`, `test.rb:43-44`), so absolute URL emission is safe.

---

## Summary

Recommend: (1) **rake task** `tenants:create_signup_link[name,slug,admin_email]` is the issuance surface for Scope 0 — it creates the `Tenant` row **and** the token row in one transaction, then prints the absolute redemption URL; (2) **reuse the existing `Invite` model** with a new `seed_admin` boolean column — the new framing collapses the v1 motivation for a separate `TenantSignupToken` table because the tenant already exists at issuance, so all four invariants that made `Invite` reuse hostile in v1 now hold trivially; (3) **redemption controller is a near-clone of `InviteAcceptancesController`** with the email field pre-filled and read-only (operator already chose it) — the route is `GET/POST /signup/:tenant_slug/:token` so it shares the resolve-tenant-from-URL shape and the existing route's middleware posture; (4) **orphan tenant handling: accept-and-sweep** — document the invariant "a `Tenant` row may exist with zero `Account` rows during the signup-link redemption window," and add a manual `tenants:delete_orphan[slug]` rake at Scope 0; promote to a background sweeper when Bird's job runner lands; (5) **`Tenants::Provision` is NOT decomposed** — it stays the atomic primitive for the legacy bootstrap rake; the eager-create path uses a new `Tenants::CreateEmpty` service (tenant row + seed-admin Invite, atomic); the redemption path is `InviteAcceptanceService.accept` with a one-line role tweak; (6) **rate limit at 20 req / 60s per IP** on `POST /signup/:tenant_slug/:token` — the endpoint mints a privileged admin account whose blast radius is the whole tenant; (7) **ADR-005 amendment, not new ADR** — the policy posture (operator-provisioned, invite-only) hasn't changed, only the mechanism.

Biggest cross-cutting risks under this framing:
- **Orphan tenants** are a real new data state. Nothing in the current code assumes "every Tenant has ≥1 Account" (audited below), so the invariant is paper-only — but a sweeper is still warranted to prevent unbounded growth of empty tenants from typo'd or abandoned operator invocations.
- **Slug squatting at issuance time** is now real: an operator who pre-creates `acme` blocks `acme` for everyone forever until the token expires AND the sweeper runs. Acceptable trade for the v1 redemption-time slug-race surface, but document it.
- **`Invite` model reuse hinges on one schema change.** A signup-link `Invite` has `invited_by_id IS NULL` (no operator Account exists yet to attribute it to). The current `belongs_to :invited_by, optional: true` (`invite.rb:15`) already permits this — the `invited_by_matches_tenant` validator (`invite.rb:50-55`) explicitly returns early when `invited_by` is nil — so no schema change is needed beyond the new `seed_admin` boolean. This is the load-bearing finding that flips the v1 verdict.

---

## 1. Operator issuance path

### Option (a) — Rake task `tenants:create_signup_link[name,slug,admin_email]` (recommended)

Operator runs:

```
bundle exec rails 'tenants:create_signup_link[Acme Inc,acme,admin@acme.test]'
```

Inside one DB transaction the task:

1. Creates the `Tenant` row (`name`, `slug` — both operator-typed).
2. Creates an `Invite` row scoped to that tenant, with `seed_admin: true`, `role: :admin` (informational), `email: admin@acme.test`, a fresh SHA-256-digested token, 7-day expiry, `invited_by_id: nil`.
3. Generates the absolute redemption URL via `accept_signup_url(tenant_slug:, token:)` (URL-helper call **before** the INSERT — orphan-row guard per `invite_service.rb:29` and sauce-odip).
4. Prints the URL to stdout.

If anything in 1–3 fails, the whole transaction rolls back — no orphan Tenant, no orphan Invite. If 4 raises (it shouldn't, URL helper is pure), we still committed, but the operator just lost the URL — they can re-issue another token bound to the (now-existing) tenant; see §9.

**Pros.**
- Mirrors today's `tenants:create` shape (`ship/bird/lib/tasks/tenants.rake:5-32`) — same operator muscle memory.
- Slug is locked at t=0 by `tenants.slug UNIQUE` (`db/migrate/20260426201554_create_tenants.rb:19`) and `Tenant.validates :slug, uniqueness: true` (`tenant.rb:9`). Eliminates the redemption-time slug-collision rescue branch v1 needed.
- No new model, no new migration except adding the `seed_admin` column.
- Operator label provenance can ride on `Rails.logger.info` at issuance time; skip the DB column for Scope 0.

**Cons.**
- Doesn't scale past Scope 0; every new tenant is an SSH+rake away.
- Operator can typo a slug. Recovery is `tenants:delete_orphan[acme]` (new task, only deletes tenants with zero accounts).
- Cross-tenant email collision is now caught at **issuance** time, not redemption — see `Tenants::Provision:22-31` for the pattern. If `admin@acme.test` already has a verified Account in some other tenant, the rake aborts and the tenant is not created. Better failure mode than v1 (which only caught it at redemption, after the user had already started the form).

### Option (b) — Superadmin role inside Bird (steelman, deferred)

A Bird user with cross-tenant `Operator` privileges issues links from a UI. Rejected for Scope 0: requires cross-tenant role concept that collides with `acts_as_tenant` + RLS; superadmin needs a home tenant; doesn't ship before demo. Tracked as a follow-up ADR.

### Option (c) — Out-of-band DB write (rejected)

No audit log, no validation, no URL emission. Not pursued.

### Why the lazy-create approach was rejected (v1 steelman, on the record)

v1 recommended deferring `Tenant.create!` until redemption: at issuance, write only a `TenantSignupToken` row carrying a `proposed_slug`; at redemption, the controller atomically mints both the tenant and the admin. The steelman:

1. **No orphan tenants ever exist.** Cleaner data model.
2. **Slug stays editable at redemption.** Useful when operator typos the slug.
3. **Single transaction.** Tenant only ever comes into being in one place.
4. **No data invariant change.** "A Tenant always has ≥1 Account" remains an implicit invariant.

**Why those don't win.**

- (1) Orphan tenants are cheap. The audit below (§3) shows zero code today assumes a tenant has ≥1 account. The invariant exists only in our heads. Trading a paper invariant for a real RLS hazard is bad arithmetic.
- (2) The user has explicitly dropped editable slug as scope creep (§4). With slug locked at issuance, (2) is no longer a benefit.
- (3) The "single transaction" story is the v1 architectural risk, not its strength: that transaction has to (i) `Tenant.create!` while RLS is disengaged, (ii) flip `app.tenant_id` via `with_tenant`, (iii) `Account.create!` against the freshly-stamped GUC, (iv) update the token row, **all in one request handler**. The `BirdActsAsTenantGucSync` + `BirdRlsConnectionReset` interaction is correct but load-bearing complexity inside a public unauthenticated endpoint. Eager-create moves the tenant insert to a rake task — a path that already correctly handles RLS via `Tenants::Provision` (`tenants/provision.rb:15-61`). The hardest part of the redemption controller becomes "the same shape as `InviteAcceptancesController` modulo the seed-admin role." Strictly smaller threat surface.
- (4) No code depends on the invariant. We're protecting a vibe.

**Verdict:** eager-create wins on smaller code change, smaller RLS surface in the request path, and free reuse of the existing `Invite` model. Lazy-create's only durable advantage was "no orphan tenants" — addressable with a sweeper at a fraction of the architectural cost.

---

## 2. Token storage — reuse `Invite` (recommended) vs. new `TenantSignupToken`

### v1's reasoning is now inverted

v1 §2 rejected `Invite` reuse on four grounds. Under eager-create, all four flip:

1. **`invites.tenant_id NOT NULL`** (`db/migrate/20260513000001_create_invites.rb:7-9`) — now compatible. The signup-link `Invite` is created bound to a real `Tenant` row in the rake transaction. No NULL anywhere.
2. **RLS policy `USING (tenant_id = NULLIF(current_setting('app.tenant_id', true), '')::uuid)`** (same migration, lines 30-32) — now satisfied. The rake task runs `ActsAsTenant.with_tenant(tenant) { Invite.create!(...) }` inside the rake context, so the GUC is set and the WITH CHECK passes.
3. **`acts_as_tenant :tenant` auto-stamp** (`invite.rb:14`) — now correct. The rake sets `with_tenant(tenant)`, the auto-stamp fires, `tenant_id` is the new tenant's id.
4. **`index_invites_one_pending_per_email_per_tenant`** (same migration, line 24) — now correct. Each tenant has at most one pending invite per email, which is exactly the semantics we want.

### The minimal schema change

**Add a boolean column `invites.seed_admin`.** Don't add a `seed_admin` value to `Account.roles` or `Invite.role`. Rationale: "seed admin" is a property of how the account was created, not of the account itself. A `seed_admin` role would force every `where(role: :admin)` query (e.g., `Account#not_demoting_last_admin` at `account.rb:103-111`) to grow `where(role: [:admin, :seed_admin])`.

The redemption flow translates `Invite.seed_admin?` into a created Account with `role: :admin`.

Migration sketch:

```ruby
class AddSeedAdminFlagToInvites < ActiveRecord::Migration[8.1]
  def change
    add_column :invites, :seed_admin, :boolean, null: false, default: false
    add_index  :invites, [:tenant_id, :seed_admin],
               unique: true,
               where:  "seed_admin = true AND accepted_at IS NULL",
               name:   "index_invites_one_pending_seed_admin_per_tenant"
  end
end
```

The partial unique enforces "at most one pending seed-admin invite per tenant." **Under Scope 0 with only `create_signup_link` + `delete_orphan` rakes, this index has no live enforcement role** — reissue happens by destroying the whole tenant, so the partial-unique slot is never contended on an existing Tenant row. Keep it as forward-looking defense-in-depth for the day a dedicated `reissue_signup_link` rake lands (eng-review M4).

### Verdict

**Reuse `Invite` with an `seed_admin` boolean.** One migration, enum untouched, one new partial index. No new model, no new controller class hierarchy. v1's `TenantSignupToken` table is rejected as duplicative.

---

## 3. Account / tenant invariants — does zero-account tenant break anything?

**Audited.** Searched `ship/bird/app/` and `ship/bird/lib/` for code that assumes a tenant has at least one account. Findings:

- `Tenant` model (`tenant.rb:1-12`): `has_many :accounts, dependent: :restrict_with_error`. This prevents deleting a tenant that **has** accounts; it does **not** require a tenant to have accounts. Zero-account tenants delete cleanly.
- `Tenant.find_by(slug: ...)` is the only "look up a tenant" surface in the codebase (`invite_acceptances_controller.rb:164`, `rodauth_browser.rb:213`, `demo/bootstrap.rb:149`, `tenants/provision.rb:18`, `demo.rake:29`). None enumerate or count accounts to validate the tenant.
- `Account.not_demoting_last_admin` (`account.rb:103-111`) and `Account.prevent_destroying_last_admin` (`account.rb:118-125`) operate per-Account on update/destroy. A zero-account tenant never triggers either.
- `Tenants::Provision` (`tenants/provision.rb:14-62`) is currently the only writer that creates a tenant + admin in one shot. After this design lands, it stays valid for the legacy rake path (§5).
- `ApplicationController#set_current_tenant` (`application_controller.rb:176-194`) reads `current_account&.tenant`. An empty tenant has no `current_account` to read it from, so this surface is irrelevant.
- `rodauth_browser.rb:213` falls back to `Tenant.find_by(slug: Tenant::FINCH_SLUG)` for the auth flow when no tenant is in scope. The seed `finch` tenant always has accounts; this surface is not exercised by an empty Acme tenant during the signup-link redemption window (the redemption controller skips `set_current_tenant` — see §11).

**Conclusion:** zero-account tenants are safe. No code change required to support the new data state. **Document the invariant flip** in the `Tenant` model header:

```ruby
# A Tenant row may exist with zero Account rows during the signup-link
# redemption window (between rake issuance and link redemption / expiry).
# See docs/signup-link-onboarding.md §3.
```

The `tenants:delete_orphan` rake (§6 below) provides manual recovery.

---

## 4. Slug behavior — locked at issuance

**User has dropped editable name/slug at redemption as scope creep.** Documented here as an explicit cut, not an oversight: the operator already typed both `name` and `slug` into the rake arguments. There is no UX value in re-prompting the recipient — they know which workspace they're joining (the operator told them out-of-band) and they did not pick the slug.

**Form shape.** Redemption form prompts for `password` and `password_confirmation` only. `email` is pre-filled and **read-only** (operator typed it; consistency with `Invite` flow's email handling at `invite_acceptance_service.rb:50-56`). Tenant name and slug are display-only ("You're joining **Acme Inc** (`/acme/...`).").

**Optional follow-up: allow email edit at redemption.** Out of scope. If the operator typos the email, recovery is operator revokes + re-issues (§9).

**Collision handling.** Trivial under eager-create: the only collision surface is `tenants:create_signup_link[acme,...]` when `acme` already exists. `Tenant.create!` raises `ActiveRecord::RecordNotUnique`; the rake task rescues and aborts with `"slug 'acme' already taken"`. v1's elaborate three-source-of-collision analysis collapses to one source — the rake transaction.

---

## 5. `Tenants::Provision` refactor under eager-create

### Current shape

`Tenants::Provision.new(name:, slug:, admin_email:, admin_password:).call` (`tenants/provision.rb:7-12`) atomically: creates-or-finds a Tenant, creates-or-finds a verified-admin Account inside it. Single caller today: `tenants:create` rake (`tenants.rake:12-17`).

### What changes

Three callers want different slices of "provision":

1. **Legacy `tenants:create` rake** — bootstrap path for the very first `finch` tenant. Operator knows the password. Wants both halves atomically. **Keep `Tenants::Provision` exactly as-is.**
2. **New `tenants:create_signup_link` rake** — creates Tenant + pending Invite, no Account. Uses `Tenants::CreateEmpty` (new).
3. **Redemption controller (new)** — Tenant already exists, Invite already exists, just needs to mint the Account. Uses `InviteAcceptanceService.accept` with one tweak: the existing service hard-codes `role: invite.role` (`invite_acceptance_service.rb:52`); under the boolean-flag approach, seed-admin invites use `role: :admin` directly. One line change:

   ```ruby
   # invite_acceptance_service.rb:49-54 — updated
   account = Account.new(
     email:     invite.email,
     status:    :verified,
     role:      invite.seed_admin? ? :admin : invite.role,
     tenant_id: tenant.id
   )
   ```

### New service: `Tenants::CreateEmpty`

```ruby
module Tenants
  class CreateEmpty
    Result = Data.define(:tenant, :invite, :raw_token, :accept_url)

    def initialize(name:, slug:, admin_email:, issued_by_label: nil)
      @name             = name
      @slug             = slug.to_s.strip.downcase
      @admin_email      = admin_email.to_s.strip.downcase
      @issued_by_label  = issued_by_label
    end

    def call
      # Cross-tenant email collision check BEFORE creating the tenant —
      # mirrors Tenants::Provision:22-31 but happens at issuance time so
      # we don't create an orphan tenant for an email that can never redeem.
      if ActsAsTenant.without_tenant { Account.unscoped.where(email: @admin_email).exists? }
        raise ActiveRecord::RecordInvalid.new(Tenant.new.tap { |t| t.errors.add(:base, "admin email already taken globally") })
      end

      raw_token = SecureRandom.urlsafe_base64(32)
      digest    = Digest::SHA256.hexdigest(raw_token)

      ActiveRecord::Base.transaction do
        tenant = Tenant.create!(name: @name, slug: @slug)

        # Generate URL BEFORE Invite insert — orphan-row guard pattern
        # established in invite_service.rb:29 (sauce-odip).
        accept_url = Rails.application.routes.url_helpers.accept_signup_url(
          tenant_slug: tenant.slug, token: raw_token
        )

        invite = ActsAsTenant.with_tenant(tenant) do
          Invite.create!(
            tenant:        tenant,
            invited_by:    nil,                # operator has no Account
            email:         @admin_email,
            role:          :admin,             # informational; redemption uses seed_admin
            seed_admin: true,
            token_digest:  digest,
            expires_at:    7.days.from_now
          )
        end

        Rails.logger.info(
          "[signup_link] issued tenant=#{tenant.id} slug=#{tenant.slug} " \
          "email=#{@admin_email} issued_by=#{@issued_by_label || 'unknown'} " \
          "invite=#{invite.id} digest_prefix=#{digest[0, 8]}"
        )

        Result.new(tenant: tenant, invite: invite, raw_token: raw_token, accept_url: accept_url)
      end
    end
  end
end
```

Three nice properties:
- URL generation **before** `Invite.create!` (sauce-odip orphan guard).
- Tenant-row creation happens **before** `with_tenant`. `Tenant` table has no RLS (`db/migrate/20260426201554_create_tenants.rb:1-22`), so this insert is unconstrained.
- `Invite.create!` runs inside `with_tenant(tenant)`, satisfying both `acts_as_tenant`'s auto-stamp and the RLS WITH CHECK on `invites`.

### Decomposition map

| Caller | Today | Under v2 |
|---|---|---|
| `tenants:create` rake | `Tenants::Provision` | unchanged |
| `tenants:create_signup_link` rake | (does not exist) | `Tenants::CreateEmpty` |
| Redemption controller | (does not exist) | `InviteAcceptanceService.accept` (1-line role tweak) |

`Tenants::Provision` is **not decomposed.** It remains the atomic "create tenant + admin" primitive for the legacy bootstrap path.

---

## 6. Orphan tenants — recommendation: **accept-and-sweep**

Three options weighed:

### (a) Accept it, document the invariant — **recommended baseline.**

- A `Tenant` row may exist with zero `Account` rows during the signup-link redemption window.
- Audit (§3) confirms no current code breaks. Documented in `tenant.rb` header.
- Recovery: operator runs `tenants:delete_orphan[acme]`. Implementation:
  ```ruby
  task :delete_orphan, [:slug] => :environment do |_, args|
    tenant = Tenant.find_by!(slug: args.fetch(:slug))
    ActiveRecord::Base.transaction do
      # Re-check inside transaction. Ruby-level restrict_with_error catches
      # the "already has accounts" case at .destroy!; DB-level FK on
      # accounts.tenant_id (NO ACTION / RESTRICT per migration 20260507000002)
      # is the ultimate guard if a redemption commits between this check and
      # destroy. No silent data loss possible.
      raise "tenant has accounts; not orphan" if tenant.accounts.exists?
      tenant.destroy! # cascades pending Invites via FK ON DELETE CASCADE
    end
    puts "deleted tenant #{tenant.slug} (#{tenant.id})"
  end
  ```
- **C1 race resolution (eng-review).** If an operator runs `delete_orphan` while a redeemer's `InviteAcceptanceService.accept` transaction is committing:
  - The redeemer's `FOR UPDATE` lock on the Invite row blocks the operator's cascade.
  - Once the redeemer commits, the operator's `tenant.destroy!` reaches the `accounts.tenant_id` FK check.
  - The FK has no `ON DELETE` clause → PG default `NO ACTION` = RESTRICT (verified: `db/migrate/20260507000002_add_tenant_constraint_to_accounts.rb:31-36`).
  - Operator's transaction aborts with `PG::ForeignKeyViolation`. The just-minted Account survives. Operator sees a stack trace.
  - **This is acceptable** — concurrent operator-vs-redeemer is not engineered as a friendly UX; it is engineered only to "no silent data loss." Confirmed.
- **Cost:** unbounded growth if operators abandon links. Bounded by operator pool × issuance frequency, which is tiny at Scope 0.

### (b) TTL sweeper job tied to token expiry — **recommended as a follow-up.**

- Background job: `Tenants::ExpireOrphans` runs daily. Finds Tenants with zero Accounts and all Invites expired or accepted. Hard-deletes.
- Why a follow-up not a Scope 0 requirement: Bird does not have a job runner wired in production yet. Building one for this design is over-build.

### (c) Hard-delete tenant on token expiry/revoke — **rejected.**

- Couples expiry detection to a synchronous code path. Also forecloses operator re-issue against the same slug (§9).

### Verdict

**Ship (a) now; build (b) when the job runner lands.** Document the invariant in `tenant.rb` and add `tenants:delete_orphan[slug]` as the manual recovery rake.

---

## 7. Rate limiting

**20 req / 60s per IP on `POST /signup/:tenant_slug/:token`.** Reasoning: each successful redemption mints a privileged admin in a tenant whose blast radius is full-tenant; 6x legitimate-retry headroom; matches "lower traffic, higher impact per request" framing. Implementation sketch mirrors `invite_accept/ip` at `ship/bird/config/initializers/rack_attack.rb:314-316`.

GET `/signup/:tenant_slug/:token` not rate-limited — same reasoning as `GET /invites/.../accept`.

The `tenants:create_signup_link` rake is not Rack::Attack-gated; shell access is the gate.

---

## 8. Audit / observability

Two events fire under eager-create:

- **`[signup_link] issued`** at `Tenants::CreateEmpty#call` end-of-transaction. Carries `tenant_id`, `slug`, `email`, `issued_by_label`, `invite_id`, `digest_prefix`. This is the **tenant-created** event for this flow.
- **`[signup_link] redeemed`** at `InviteAcceptanceService.accept` success branch, gated on `invite.seed_admin?`. Carries `tenant_id`, `invite_id`, `account_id`. This is the **admin-bound** event.

The tenant is created at issuance; firing a second "tenant created" event at redemption would double-count. Use `[signup_link] redeemed` for "tenant became active."

---

## 9. Failure / re-issue paths

**Scope-0 decision:** the operator toolkit is exactly two rake tasks — `tenants:create_signup_link` and `tenants:delete_orphan`. Dedicated `reissue` / `revoke` rakes are NOT shipped. Both reissue and revoke semantics are achieved by `delete_orphan + create_signup_link`. This works because seed-admin invites by definition exist only in zero-account tenants — pre-redemption — and `delete_orphan` is safe in that state.

### (a) Recipient never clicks; token expires.

- `Tenant` row remains with `accounts.count == 0`.
- Recovery: `tenants:delete_orphan[acme]` → `tenants:create_signup_link[Acme Inc,acme,admin@acme.test]`. Same slug works because the prior tenant row is gone.

### (b) Recipient loses the URL or operator suspects URL leakage; token still valid.

- Recovery: same as (a). `delete_orphan` destroys the tenant (cascades the Invite, invalidating the leaked URL); `create_signup_link` mints a fresh tenant + token.
- Cost: new Tenant UUID. If a downstream system has already pinned to the previous UUID, that pin breaks — but at Scope 0, no system holds a UUID before redemption.

### (c) Recipient clicks an expired or already-redeemed link.

- Same shape as `InviteAcceptancesController` today (`invite_acceptances_controller.rb:90-98`): render an error view with `:expired` or `:already_accepted`. Reuse the existing `InviteAcceptances::ErrorView` if copy generic enough; fork once otherwise.

### Scope boundary (eng-review M1)

Once redemption has succeeded, the Account exists. **No signup-link rake can reach it.** Recovery for a post-redemption admin-compromise is the standard Account lifecycle (password reset, account disable) — not signup-link tooling. Document this boundary in `tenants:delete_orphan`'s `desc` line: "deletes a Tenant only if it has zero Accounts."

**Recovery tooling is two small rake tasks**: `create_signup_link`, `delete_orphan`. All operate by tenant slug.

---

## 10. ADR

**Amendment to ADR-005, not a new ADR.** Suggested amendment text:

```markdown
## Amendment — 2026-05-17 — Signup-link operator-bootstrap mechanism (sauce-nj1r)

Option 2C requires a concrete shape for "operator provisions a new tenant."
The accepted shape:

- Operators issue signup links via
  `bundle exec rails tenants:create_signup_link[name,slug,admin_email]`.
  The rake creates the `Tenant` row and a pending seed-admin `Invite`
  atomically, then prints an absolute redemption URL.
- Recipients redeem at `GET/POST /signup/:tenant_slug/:token`, choosing
  their own password. Email is pre-filled (operator-typed) and read-only.
- Signup-link tokens reuse the existing `Invite` model with a new
  `seed_admin` boolean column. No separate `TenantSignupToken` model.
- `Tenants::Provision` remains the legacy bootstrap primitive (used only
  by the original `tenants:create` rake for the appliance's first tenant).
  The signup-link path uses `Tenants::CreateEmpty` (issuance) and
  `InviteAcceptanceService.accept` (redemption, with a one-line tweak
  for seed-admin role).
- A `Tenant` row may exist with zero `Account` rows during the signup-link
  redemption window. Documented as an explicit invariant in `tenant.rb`.
  Orphan recovery: manual `tenants:delete_orphan[slug]` rake at Scope 0;
  promote to a `Tenants::ExpireOrphans` background job when Bird's job
  runner is wired.

This is a mechanism instantiation of the already-accepted Option 2C
policy. The canonical "create a tenant" surface is now the rake; the
signup link is the admin-binding mechanism against an already-created
tenant. See docs/signup-link-onboarding.md for the full design.
```

**Why not a new ADR.** The policy posture (operator-provisioned, invite-only, `BIRD_OPEN_SIGNUP=0`) hasn't changed — ADR-005 §2C is still the governing decision. Only the mechanism is new.

---

## 11. RLS implications — much smaller than v1

The redemption request flow under eager-create:

1. Controller resolves `tenant = Tenant.find_by(slug: params[:tenant_slug])` — global table, no RLS, safe (mirrors `invite_acceptances_controller.rb:164`).
2. Controller looks up the `Invite` via `ActsAsTenant.with_tenant(tenant) { Invite.find_by(token_digest: ...) }` — RLS engages via `Bird.sync_tenant_guc`, GUC is set, SELECT succeeds.
3. Service calls `InviteAcceptanceService.accept(tenant:, token_digest:, password:)` — exact same code path the invite-acceptance flow uses today, which is already proven correct (`invite_acceptance_service.rb:16-86`).

**There is no in-request `Tenant.create!`** under eager-create. The v1 RLS surgery collapses to "use the existing invite-acceptance plumbing."

**Required posture** for the new controller, mirroring `invite_acceptances_controller.rb:20-22`:

```ruby
skip_before_action :require_browser_account
skip_before_action :set_current_tenant
skip_verify_authorized
```

**`ensure_connection_leased`** (`invite_acceptances_controller.rb:199-201`) is still required — under Cuprite/rack-test the connection lease can be released between requests, and `Bird.sync_tenant_guc` silently no-ops without a leased connection (`rls_connection_reset.rb:105`). Copy the helper verbatim.

This is the single largest reason the user picked this framing: the redemption controller no longer races a tenant insert against the GUC machinery in a public unauthenticated request handler.

---

## 12. Open issues / follow-ups (non-blocking)

- **Email delivery.** Out of scope — the rake prints the URL to stdout. Print with clear delimiters (eng-review m3): banner line, URL on its own line, end-banner.
- **Operator label provenance.** `ENV["OPERATOR_LABEL"]` → logger only at Scope 0.
- **`Tenants::ExpireOrphans` background job.** Defer until Bird wires a job runner.
- **Form UX for the read-only email field.** Display as static text rather than `<input readonly>` to avoid suggesting it's editable.
- **Invite revocation semantics.** Currently revoking means setting `accepted_at = Time.current`. Adding a `revoked_at` column would be cleaner but is out of scope.
- **Session reset on redemption.** Inherited from `invite_acceptances_controller.rb:121-128`: rodauth-rails performs the session rotation internally.
- **Dedicated `reissue_signup_link` / `revoke_signup_link` rakes.** Dropped from Scope 0 (delete-and-recreate covers it). Re-introduce if operators report friction with the destroy-and-recreate pattern.
- **`Tenants::CreateEmpty` early-return hazard (eng-review m4).** `ActiveRecord::Base.transaction` does not roll back on bare `return` — only on raised exceptions. Add a comment in the service mirroring `invite_acceptance_service.rb:32-35` to prevent future refactors from introducing silent commits.

---

## 13. Spec coverage plan (Phase 2 TDD chain input)

Adopted from eng-review. Specs the TDD chain must produce:

### Migration spec
- `spec/migrations/add_seed_admin_flag_to_invites_spec.rb` — boolean default `false` on existing rows; partial unique index rejects two pending seed-admin invites for same tenant.

### Service: `Tenants::CreateEmpty`
- Happy path: creates Tenant + Invite, returns URL, fires `[signup_link] issued` log line.
- Slug collision (Tenant already exists): raises `RecordNotUnique`, no Invite row left behind (transaction rolls back the Tenant insert too).
- URL helper failure (mock `accept_signup_url` to raise): no orphan rows.
- Transaction rollback on `Invite.create!` failure: no orphan Tenant.
- (Cross-tenant-email parallel-rake race spec is NOT required per design non-goals.)

### Service: `InviteAcceptanceService` (extend existing specs)
- Seed-admin invite mints Account with `role: :admin` (the one-line ternary tweak).
- Seed-admin invite double-submit: second submit returns `Failure(:already_accepted)`.

### Rake: `tenants:create_signup_link`
- Happy path: prints URL with banner delimiters, exits 0, logs `[signup_link] issued`.
- Missing args: aborts with clear error per-arg.
- Slug collision: aborts; no orphan rows.

### Rake: `tenants:delete_orphan`
- Happy path (zero accounts): destroys tenant + cascades invites; prints count.
- Tenant has accounts: aborts with `restrict_with_error`; tenant and accounts preserved.
- Tenant does not exist: aborts cleanly with `ActiveRecord::RecordNotFound`.
- (Parallel-rake-race spec is NOT required. C1 race is FK-protected at the DB; that's the contract.)

### Request specs: `SignupController`
- GET happy path → renders form with pre-filled, static-display email.
- GET with invalid token → renders `:invalid` error view.
- GET with expired token → renders `:expired`.
- GET with already-accepted token → renders `:already_accepted`.
- POST happy path → creates Account, signs in via rodauth, redirects to `root_path`.
- POST with mismatched password confirmation → renders form with error.
- POST with weak password → renders form with `PASSWORD_MIN_LENGTH` error.
- POST with expired/already-accepted token → renders error view (not form; mirror `invite_acceptances_controller.rb:86-98` leak guard).
- CSRF stale: re-render form with session-stale notice (mirror `invite_acceptances_controller.rb:31-52`).
- Rate-limit: 21st POST in 60s returns 429.
- Double-submit POST: second submit gets `:already_accepted`.

### System spec (Cuprite)
- End-to-end: rake → copy URL from stdout → visit URL → submit form → redirected to root, signed in as admin.

---

## References (files read in this worktree)

- `ship/bird/lib/tasks/tenants.rake:1-33`
- `ship/bird/app/services/tenants/provision.rb:1-64`
- `ship/bird/app/services/invite_service.rb:1-63`
- `ship/bird/app/services/invite_acceptance_service.rb:1-97`
- `ship/bird/app/controllers/invite_acceptances_controller.rb:1-227`
- `ship/bird/app/models/invite.rb:1-56`
- `ship/bird/app/models/account.rb:1-126`
- `ship/bird/app/models/tenant.rb:1-12`
- `ship/bird/app/misc/rodauth_browser.rb:88-117, 213`
- `ship/bird/db/migrate/20260426201554_create_tenants.rb:1-22`
- `ship/bird/db/migrate/20260513000001_create_invites.rb:1-48`
- `ship/bird/config/initializers/rls_connection_reset.rb:1-172`
- `ship/bird/config/initializers/rack_attack.rb:78-316`
- `ship/bird/config/environments/production.rb:64-82`
- `ship/bird/config/routes.rb:1-86`
- `005-tenant-management.md:261-340, 721-729`
