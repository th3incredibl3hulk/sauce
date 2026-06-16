# Engineering Review: Signup-link onboarding (sauce-nj1r) — v2 design

**Reviewer:** Eng Reviewer
**Plan under review:** `docs/signup-link-onboarding.md` (v2, eager-create framing)
**Scope decision incorporated:** Only `tenants:create_signup_link` and `tenants:delete_orphan` rakes ship in this PR. `reissue_signup_link` / `revoke_signup_link` are DROPPED.

---

## TL;DR Verdict

**REVISE.** The architecture is sound and the framing change (lazy → eager) is a clear improvement on RLS surface and code reuse. But the design carries **two CRITICAL gaps**, **four MAJOR issues**, and several MINOR cleanups that need to be addressed before the TDD chain dispatches. The most serious is a **lurking double-submit / re-issue concurrency hole** in `Tenants::CreateEmpty` (issue C2) and an **incorrect claim that the partial unique index suffices for `delete_orphan` → `create_signup_link` reissue** (issue C1, which is now load-bearing because dedicated reissue/revoke rakes were dropped).

The dropping of `reissue_signup_link` and `revoke_signup_link` is **defensible but increases the importance of `delete_orphan` correctness** — see issue M1.

---

## Architecture: SOUND

The eager-create framing is the right call. Confirmed:

- The redemption request handler reduces to "use existing invite-acceptance plumbing," which is already proven correct (`ship/bird/app/services/invite_acceptance_service.rb:16-86`, `ship/bird/app/controllers/invite_acceptances_controller.rb:1-227`).
- `Tenant.create!` moves out of the public unauthenticated path into a rake — same RLS posture as the working `Tenants::Provision` (`ship/bird/app/services/tenants/provision.rb:14-62`).
- Component boundaries are clear: rake → `Tenants::CreateEmpty` (issuance), controller → `InviteAcceptanceService.accept` (redemption). No new model, no new controller hierarchy.
- Existing patterns honored: URL-helper-before-INSERT orphan guard (sauce-odip, `ship/bird/app/services/invite_service.rb:26-31`), `skip_before_action :require_browser_account/set_current_tenant/skip_verify_authorized` (`invite_acceptances_controller.rb:20-22`), `ensure_connection_leased` (`invite_acceptances_controller.rb:199-201`).

---

## Data Flow: GAPS

Tracing issuance → redemption end-to-end:

1. **Issuance (rake → `Tenants::CreateEmpty`):** Cross-tenant email check → `Tenant.create!` → URL emission → `Invite.create!` under `with_tenant`. All inside one `ActiveRecord::Base.transaction`. **Gap:** see C2 below — the cross-tenant email check is outside the transaction's serializability fence.

2. **URL hand-off:** stdout only. **Gap:** if the operator's terminal scrollback truncates or the URL gets mis-pasted (a 7-character `Digest::SHA256` prefix is logged but not the full token), there is no recovery without `delete_orphan + create_signup_link`. The design accepts this; verify the rake prints the URL with clear delimiters and warns "this URL will not be shown again."

3. **Redemption (GET `/signup/:tenant_slug/:token`):** `resolve_tenant` (global table, no RLS) → `resolve_invite` (under `with_tenant`, RLS-engaged SELECT). Identical to invite-acceptance. Sound.

4. **Redemption (POST):** `InviteAcceptanceService.accept` with one-line role tweak. The service `FOR UPDATE`-locks the invite row, validates state, creates `Account`, marks `invite.accepted_at`. Sound except for the leak audit in M2 below.

5. **State during the window:** Tenant exists, zero Accounts. Invariant audit (§3) is **mostly** correct — see M3 for one surface that was missed.

---

## Edge Cases: PARTIALLY COVERED

See findings below. Re-issue concurrency (C2), `delete_orphan` racing redemption (C1, M1), and double-submit semantics (verified — see M4) need explicit treatment.

---

## Test Strategy: MISSING

The design doesn't enumerate specs at all. See "Spec Coverage Plan" below (review angle 9). This is the biggest gap relative to handing the plan to a TDD chain.

---

## Deployment Risk: LOW–MEDIUM

- Migration is additive (`add_column :invites, :is_seed_admin, :boolean, null: false, default: false` + partial index). Safe under `strong_migrations` because the default is non-volatile and the table is small at Scope 0.
- Rollback: drop column + index. No data loss for existing invites (the column would be `false` for all).
- No data backfill required.
- Feature-flag: not strictly required since the public surface is gated by the absence of a route until the controller lands. Optional `BIRD_SIGNUP_LINKS_ENABLED` if we want operator-side kill switch — design doesn't call for one. Acceptable.
- Monitoring: design names two log events. Add an alert on `[signup_link] redeemed` so the demo team sees admin-binding events. Out of scope for Scope 0 but flag for follow-up.

---

## Dependencies: STABLE

- PR #145 (`BIRD_PUBLIC_URL` + per-env `default_url_options`) is merged — verified at `ship/bird/config/environments/production.rb:64-82`. URL emission is safe.
- `BirdActsAsTenantGucSync` / `BirdRlsConnectionReset` already proven by the invite flow.
- No new external dependencies.

---

## Findings (severity-ordered)

### CRITICAL

#### C1 — `delete_orphan` + `create_signup_link` race against in-flight redemption

The user has decided that "reissue/revoke" collapse to `delete_orphan` + `create_signup_link`. This assumes `delete_orphan` is safe under all concurrent states. It is **not** safe under one concrete race:

**Scenario.** Operator wants to revoke a still-valid URL because they think it leaked. Recipient is mid-redemption.

- T0: Recipient POSTs `/signup/acme/abc...`. Controller enters `InviteAcceptanceService.accept`. Service opens a transaction and acquires `FOR UPDATE` row lock on the `Invite` row (`invite_acceptance_service.rb:22-23`).
- T1: Operator runs `tenants:delete_orphan[acme]`. This calls `tenant.destroy!`, which:
  - Loads `accounts` to evaluate `dependent: :restrict_with_error` (`tenant.rb:7`) — at this instant `accounts.count == 0` because the Account.save! hasn't committed yet (it's inside the FOR UPDATE'd transaction).
  - `destroy!` proceeds. The `invites` FK is `ON DELETE CASCADE` (`db/migrate/20260513000001_create_invites.rb:8`), so PG will queue a cascade on the `Invite` row — which is **row-locked by the redemption transaction**. The operator's rake will BLOCK on the lock until T2.
- T2: Redemption commits. `Account` exists. `accepted_at` is set.
- T3: Operator's lock-wait unblocks. The PG `restrict_with_error` check has **already passed** (it ran at T1 before the wait). The cascade deletes the `Invite`. The cascade also tries to delete the `Tenant`. But now the `Tenant` has an `Account` (committed at T2). **What happens?**

`dependent: :restrict_with_error` is enforced **in Ruby** during `destroy`, not by a PG FK. The check already happened. There is no SQL-level guard against deleting a tenant with accounts. The cascade on `invites` is the only PG-level cascade; `accounts.tenant_id` FK behavior needs to be checked.

**Action item before TDD:** Read the migration that creates `accounts.tenant_id` and confirm its `on_delete` posture. If it is `CASCADE` or `NULLIFY` (and not `RESTRICT`), then the race above silently **destroys the admin Account that was just minted**. If it is `RESTRICT` at the DB level, the operator's `tenant.destroy!` will fail at T3 with a FK violation and the orphan stays — recoverable, but the operator will be confused.

`delete_orphan` MUST either:
1. Take an advisory lock on `tenant_id` before checking `accounts.count`, OR
2. Use `SELECT … FOR UPDATE` on a pending seed-admin invite row and re-check `accounts.count == 0` inside the same transaction, OR
3. Be documented as "do not run during business hours when an operator might be expecting a redemption."

Option (2) is cheapest. The design must spell this out.

**Cite:** `ship/bird/app/models/tenant.rb:7-8`, `ship/bird/db/migrate/20260513000001_create_invites.rb:8`, `ship/bird/app/services/invite_acceptance_service.rb:20-67`.

#### C2 — `Tenants::CreateEmpty` cross-tenant email check is not serializable

In §5, the design has:

```ruby
if ActsAsTenant.without_tenant { Account.unscoped.where(email: @admin_email).exists? }
  raise ActiveRecord::RecordInvalid.new(...)
end
# ... later, inside transaction:
ActiveRecord::Base.transaction do
  tenant = Tenant.create!(...)
  # ...
end
```

The email check is **outside** the transaction. Two operators (or one operator running the rake twice in parallel for two different tenants with the same admin email) can both pass the check, both create tenants, both create Invites. Then at redemption time, one of them will fail the `Account.email_unique_globally` validator (`account.rb:85-101`) — but **the orphan Tenant for the loser remains** with no way to redeem.

This is arguably acceptable at Scope 0 (operators won't pipeline rakes), but it's a latent footgun. The fix is trivial: move the check **inside** the transaction (before `Tenant.create!`), and rely on `accounts(email)` partial unique index as the final consistency boundary. `Tenants::Provision:22-31` has the same structural flaw — at least make `CreateEmpty` no worse.

Stronger fix: add a `SELECT … FROM accounts WHERE email = ? FOR UPDATE` (no-op lock on the absent row is implicit via the unique index check) so two parallel rakes serialize at the index level. Sonnet-tier executor will not figure this out; spell it out for the TDD chain.

**Cite:** Design `docs/signup-link-onboarding.md:193-203`; `ship/bird/app/services/tenants/provision.rb:22-31`; `ship/bird/app/models/account.rb:85-101`.

### MAJOR

#### M1 — Reissue-by-delete is sufficient ONLY for unredeemed invites (validate scope)

User's reasoning: "by definition the tenant has zero accounts in those scenarios." That holds for **URL lost** (recipient never redeemed) and **URL compromised before redemption**. It does NOT hold for:

- **URL compromised after redemption.** Recipient created an admin Account. URL is now invalid (consumed). Whoever compromised the URL is too late to use it; but if they also got the credentials post-redemption, that's an account-takeover problem, not a signup-link problem. **Out of scope — correctly.**
- **Operator typo'd the admin email** and recipient hasn't redeemed yet. `delete_orphan + create_signup_link` works (Tenant has zero accounts). Sound.
- **Operator typo'd the slug.** Same — `delete_orphan[wrong-slug]` then re-issue with the right slug. Sound.

The scoping holds. Document the boundary explicitly in the design: "If the seed-admin Account has been created, neither `delete_orphan` nor any signup-link rake can reach it. Use standard Account lifecycle tools." Add a note to the `delete_orphan` rake's `desc` line.

**However:** the design's §9 still says "operator should revoke the still-valid token before re-issuing" via `revoke_signup_link`. That rake is now dropped. The substitute flow is `delete_orphan + create_signup_link`, which DESTROYS the tenant row. If the slug must stay the same (operator already told recipient "join /acme/..."), the new tenant will get a different UUID — that's fine, but operators need to know that "revoke" now means "destroy and re-mint." Update §9 narrative to reflect the dropped rakes.

**Cite:** Design `docs/signup-link-onboarding.md:305-321`.

#### M2 — `invite.role` semantics drift if `is_seed_admin = true` and `invite.role != :admin`

The design proposes:
```ruby
role: invite.is_seed_admin? ? :admin : invite.role
```

But `Tenants::CreateEmpty` sets `role: :admin` on the seed-admin invite anyway ("informational"). So the ternary is defensive. Fine. But there are surfaces that read `invite.role` without going through the service:

- `ship/bird/app/controllers/settings/members_controller.rb` and `app/policies/invite_policy.rb` — list / index views that may render a role column. If a seed-admin invite is shown in a tenant's invites list (under the admin's eventual view), it will read `:admin`. Consistent with v2's choice.
- `ship/bird/app/services/invite_service.rb:36` creates invites with explicit `role:` from caller. No drift.
- **Action item:** confirm no code path uses `is_seed_admin?` as a tenant-scoping signal (it should only ever affect Account creation). Grep for `is_seed_admin` after implementation; should appear only in: migration, model accessor, `InviteAcceptanceService` ternary, log line.

The one-line tweak in `InviteAcceptanceService` is surgical. Risk is low.

**Counter-argument check (boolean vs. role-enum):** Confirmed — `admin?` predicate is called in **10+ policy callsites** (`app/policies/account_policy.rb:6,10,14,18,22`, `app/policies/invite_policy.rb:5,9,13,17`, `app/policies/tenant_policy.rb:9`, `app/models/account.rb:119`, `app/controllers/settings/members_controller.rb:61,122`). Adding `seed_admin` to the role enum would force every `admin?` check to also evaluate `seed_admin?`, and would force the partial unique indexes / `not_demoting_last_admin` / `prevent_destroying_last_admin` checks to include both roles. Boolean is correct. **Architect's reasoning holds.**

**Counter to my counter:** could we put the discriminator on `Invite.role` (e.g., add a new role enum value just on invites)? No — the `Invite.role` enum is defined as `enum :role, Account.roles` (`invite.rb:17`). Diverging the enums adds more drift than the boolean. Boolean wins.

**Cite:** `ship/bird/app/models/invite.rb:17`; multiple policy files above.

#### M3 — Invariant audit (§3) missed one surface: `tenants:delete_orphan` itself

The audit verifies "no current code breaks on a zero-account tenant." Correct for everything that exists today. But the **new** code being added in this PR — `delete_orphan` — is the one code path that **does** depend on `accounts.count == 0` as a precondition. It must:

1. Be guarded by `has_many :accounts, dependent: :restrict_with_error` (Ruby-level).
2. Also re-check `Tenant.accounts.exists?` under `with_tenant` after acquiring an advisory or row lock (see C1).
3. Cascade-delete pending invites for the tenant (the FK cascades, but the rake should log how many were destroyed).

The design's §6 lists `delete_orphan` but does not specify the locking strategy or the post-condition log. Spell it out.

**Cite:** Design `docs/signup-link-onboarding.md:259-263`; `ship/bird/app/models/tenant.rb:7`.

#### M4 — Partial unique index conflict with existing pending-per-email index

Reviewed both indexes:
- Existing: `index_invites_one_pending_per_email_per_tenant` ON (`tenant_id`, `email`) WHERE `accepted_at IS NULL` (`db/migrate/20260513000001_create_invites.rb:24`).
- New: `index_invites_one_pending_seed_admin_per_tenant` ON (`tenant_id`, `is_seed_admin`) WHERE `is_seed_admin = true AND accepted_at IS NULL`.

These do NOT conflict — they enforce different things. But consider the case: operator runs `create_signup_link[acme, admin@acme.test]`, then (without `delete_orphan`) immediately runs `create_signup_link[acme, admin2@acme.test]`. The `Tenant.create!` will fail on slug uniqueness, so the second rake aborts. Sound.

After `delete_orphan + create_signup_link` (the now-canonical reissue): the prior tenant row and its CASCADE'd Invite are gone. New tenant gets a new UUID, new Invite, new partial-unique index slot. No conflict. Sound.

**However:** the design implies the partial unique index "enforces revocation before re-issue" (§2, "re-issuance against the same tenant must revoke (set `accepted_at` or hard-delete) the prior pending row first"). With dedicated reissue/revoke rakes DROPPED, the **only** way to re-issue within the same Tenant row is `delete_orphan` (destroys Tenant, partial index becomes irrelevant). So the partial unique index has no Scope-0 enforcement role — it's defensive for the future when reissue rake comes back. **Keep it** (cheap defense in depth) but update §2 to note its current role is forward-looking, not load-bearing for Scope 0.

**Cite:** Design `docs/signup-link-onboarding.md:99-111`.

### MINOR

#### m1 — Double-submit safety: verified, but document it

Reviewed `InviteAcceptanceService.accept` (`invite_acceptance_service.rb:16-67`):
- `FOR UPDATE` row lock on `Invite` (line 23) serializes concurrent acceptances.
- `accepted_at` check at line 44 inside the transaction makes the second submit see `:already_accepted`.
- `RecordNotUnique` rescue (line 80) handles `accounts(email)` partial unique race.

**Double-submit is correctly handled.** Add an explicit spec for it (see Spec Coverage below). The design §11 hand-waves "use the existing invite-acceptance plumbing"; cite the lock line.

#### m2 — `tenants:create_signup_link` rake doesn't lock the slug between rakes

Two operators running `create_signup_link[acme, ...]` in parallel: one wins the `tenants.slug UNIQUE` constraint, the other gets `RecordNotUnique` and aborts. Sound. But the loser may have already passed the cross-tenant email check (C2). Combined fix: do email check inside transaction, after `Tenant.create!` is attempted. Cheap.

#### m3 — Rake task `puts` is the user-visible URL contract

The URL is emitted to stdout. If the rake is run under `tee` or via SSH with line buffering, the URL may interleave with other log output. Recommend:
- Print a clear delimiter line: `===== SIGNUP LINK (copy this URL) =====`
- Print the URL on its own line.
- Print `===== END =====`.
- The `[signup_link] issued` log line goes to `Rails.logger`, which by default in Rails 8 production goes to stdout too — interleaving risk. Either log to `Rails.logger.info` and rely on `--quiet` discipline, or write the URL to `$stdout.puts` and the audit line to `Rails.logger.info` and call it done.

#### m4 — `Tenants::CreateEmpty` Result return is inside the transaction block

Sketched code:
```ruby
ActiveRecord::Base.transaction do
  # ...
  Result.new(...)
end
```

`ActiveRecord::Base.transaction` returns the block's value. This works. But if any callsite does early-return inside the block (e.g., a future refactor adds a guard), the transaction commits silently — bare `return` from `ActiveRecord::Base.transaction` does NOT roll back. The `InviteAcceptanceService` (line 26, 38, 42, 46) uses `raise ActiveRecord::Rollback` explicitly with this hazard called out at line 32-35. Mirror that pattern's comment in `CreateEmpty` to prevent future drift.

#### m5 — Logger digest prefix length inconsistency

`InviteService` logs `digest_prefix=#{digest[0, 8]}` (`invite_service.rb:57`). `Tenants::CreateEmpty` design uses the same `[0, 8]`. Consistent — good.

#### m6 — `is_seed_admin` column has no model-level helper

Add `Invite#seed_admin?` (or just rely on the auto-generated boolean predicate `is_seed_admin?` — Rails 8 generates this for boolean columns named `is_*`?). Actually, Rails generates `is_seed_admin?` only because of the `?` suffix being added; the canonical Rails idiom is `seed_admin?` without the `is_` prefix. **Decision:** drop the `is_` prefix on the column name → `seed_admin` (boolean). Rails will auto-generate `seed_admin?`. This is cosmetic but the design's `invite.is_seed_admin?` reads awkwardly. Architect's call.

---

## Spec Coverage Plan (Phase 2 TDD chain must produce)

The design has zero test enumeration — fill the gap:

### Migration spec
- `spec/migrations/add_seed_admin_flag_to_invites_spec.rb` — boolean default false on existing rows; partial unique index rejects two pending seed-admin invites for same tenant.

### Service: `Tenants::CreateEmpty`
- Happy path: creates Tenant + Invite, returns URL, fires log line.
- Cross-tenant email collision: raises `RecordInvalid`, no Tenant row left behind. **Lock down the C2 fix.**
- Slug collision (Tenant already exists): raises `RecordNotUnique`, no Invite row left behind.
- URL helper failure mode (mock `accept_signup_url` to raise): no orphan rows.
- Transaction rollback on `Invite.create!` failure: no orphan Tenant.

### Service: `InviteAcceptanceService` (extend existing specs)
- Seed-admin invite mints Account with `role: :admin` regardless of `invite.role` field.
- Seed-admin invite double-submit: second submit returns `Failure(:already_accepted)`. Cite the `FOR UPDATE` lock behavior.

### Rake: `tenants:create_signup_link`
- Happy path: prints URL with delimiters, exits 0.
- Missing args: aborts with clear error per-arg.
- Slug collision: aborts; no orphan rows.
- Cross-tenant email collision: aborts; no orphan rows.
- Logs `[signup_link] issued` line with expected fields.

### Rake: `tenants:delete_orphan`
- Happy path (tenant has zero accounts): destroys tenant + cascades invites; prints count.
- Tenant has accounts: aborts with `restrict_with_error` message; tenant and accounts preserved.
- Tenant does not exist: aborts cleanly.
- **Race spec (C1):** in-flight redemption holds row lock; `delete_orphan` blocks then either aborts with FK violation or completes safely depending on chosen lock strategy. This is the highest-value spec in the suite.

### Request specs: `SignupController` (or whatever the controller is named)
- GET happy path → renders form with pre-filled read-only email.
- GET with invalid token → renders `:invalid` error view.
- GET with expired token → renders `:expired`.
- GET with already-accepted token → renders `:already_accepted`.
- POST happy path → creates Account, logs in via rodauth, redirects to `root_path`.
- POST with mismatched password confirmation → renders form with error.
- POST with weak password → renders form with `PASSWORD_MIN_LENGTH` error.
- POST with expired/already-accepted token → renders error view (NOT a form; mirrors `invite_acceptances_controller.rb:86-98` leak guard).
- CSRF stale: re-render form with session-stale notice (mirror `invite_acceptances_controller.rb:31-52`).
- Rate-limit: 21st POST in 60s returns 429.
- Double-submit POST: second submit gets `:already_accepted`.

### System spec (Cuprite)
- End-to-end: rake → copy URL → visit URL → submit form → redirected to root, signed in as admin.

---

## ADR amendment vs. new ADR

**Architect's call (amendment) is defensible — barely.** The policy posture is unchanged (operator-provisioned, invite-only). What's new:
- A new public unauthenticated route (`GET/POST /signup/:tenant_slug/:token`).
- A new data invariant (`Tenant` row may exist with zero `Account` rows).
- A new property on `Invite` (`is_seed_admin`).

These are **mechanism** decisions, not policy. ADR-005 already commits to "operator chooses; invite is the binding mechanism." The eager-create vs. lazy-create choice IS new and IS architecturally significant — but it's downstream of §2C, not in conflict with it.

**Verdict: amendment is sufficient.** But the amendment text in §10 should explicitly call out:
1. The new zero-account invariant.
2. The new public route surface.
3. The `Tenants::CreateEmpty` vs. `Tenants::Provision` decomposition rationale.

The current draft amendment covers (1) and (2) and (3). Tighten the language to make clear ADR-005 §2C remains authoritative on policy; this amendment is mechanism-only.

---

## Action Items (in order)

1. **C1**: Specify the lock strategy for `tenants:delete_orphan` to prevent the in-flight-redemption race. Confirm `accounts.tenant_id` FK on-delete posture in the migration. Add the race spec to Phase 2.
2. **C2**: Move the cross-tenant email check inside the `ActiveRecord::Base.transaction` in `Tenants::CreateEmpty`. Add the serializability rationale to the design.
3. **M1**: Update §9 narrative to reflect that `revoke_signup_link` / `reissue_signup_link` are dropped, and document the boundary ("post-redemption ⇒ no signup-link tool helps").
4. **M3**: Spell out `tenants:delete_orphan` semantics: lock strategy, post-condition logging, cascade behavior.
5. **M4**: Note in §2 that the partial unique index is forward-looking under Scope 0 (no reissue rake to enforce against same Tenant row).
6. **m4**: Mirror the `InviteAcceptanceService` rollback-vs-return comment in `Tenants::CreateEmpty`.
7. **m6**: Decide on column name (`seed_admin` vs. `is_seed_admin`); recommend `seed_admin`.
8. **Spec plan**: Adopt the enumerated spec coverage above into the design as §13.
9. **ADR amendment**: Tighten language to make policy-vs-mechanism distinction explicit.

---

## Recommended Next Step

**REVISE.** Return to architect/planner to incorporate C1, C2, M1, M3 into the design before the TDD chain dispatches. Once C1 and C2 are resolved, the rest are accept-with-comments-grade and the TDD chain can pick them up as spec requirements.

After revision, this plan should be implementation-ready.
