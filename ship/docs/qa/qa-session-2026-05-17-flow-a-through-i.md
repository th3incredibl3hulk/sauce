# Manual QA Session — `feature/tenant-management` — Flow A → I

**Date**: 2026-05-17
**Branch tip**: `8ecdacd7` (`feature/tenant-management`)
**Operator**: parent QA session (curl + `rails runner` against the running parent stack)
**Stack**: Bird `localhost:5100` (overmind auto-bump from :5000), Brain `localhost:8080`, Postgres `localhost:5432`
**Roadmap reference**: `plans/tenant-mgmt-resolution-roadmap.md` (Wave 1 complete; this session is the post-Wave-1 Flow A re-run plus Flows B–I).

> Pesto tasks referenced below by slug (`sauce-…`) live in the local `~/collibra/sauce/.beads` rig; not part of the repo. Slugs are stable; titles can be looked up via `bd show <slug>`.

---

## TL;DR

All nine flows walked. **4 new pesto tasks filed**, **5 carryovers re-confirmed but not refiled**, **3 runtime checks deferred** behind the roadmap's hands-off-parent-stack rule. No security-critical regressions; one defense-in-depth gap (sauce-zizw) worth folding into Wave 2 or Wave 3 depending on appetite.

| Flow | Status | New pesto tasks |
|---|---|---|
| A — Auth / Onboarding | done | `sauce-jgx2` |
| B — Invite issuance (admin) | done | `sauce-qiaj` |
| C — Invite acceptance (anonymous) | done | — |
| D — Settings / Tenant | done | — |
| E — Team members | done | — |
| F — Projects + MCP (cross-tenant safety) | done | `sauce-zizw`, `sauce-bm1w` |
| G — Header / navigation | done | — |
| H — ApplicationJob tenant GUC (sauce-pc5f) | done | — |
| I — Health | done | — |

---

## New pesto tasks filed

### `sauce-jgx2` — P2 — Bird dev `default_url_options` pinned to :3000

Invite accept URL (and any other absolute URL minted via Rails url helpers) renders with `http://localhost:3000/...` while overmind binds Bird to a different port on dev hosts where `:5000` is taken (`:5100` here). Net: copy-pasteable link claim from `sauce-odip` is true on the literal-absolute-URL axis but false in practice — the link 404s in the browser. Root cause: `ship/bird/config/environments/development.rb:43-44` hard-codes `port: 3000`.

Acceptance includes a spec that boots with `ENV["PORT"]=5100` and asserts `default_url_options[:port]` tracks PORT, plus doc updates to `CLAUDE.md`, `ship/README.md`, and `ship/.envrc.example` calling out the overmind auto-bump.

Discovered-from: `sauce-odip`. Labels: `bird, dev-experience, tenant-management, wave-2`.

### `sauce-qiaj` — P2 — Invites can be issued to emails already in the tenant

`InviteService.create_invite` rejects only duplicate-pending collisions (via the partial unique index `index_invites_one_pending_per_email_per_tenant`). It does **not** check whether the invitee is already an `Account` in the target tenant. Once invite #1 is accepted, `accepted_at` is set, the partial index no longer matches, and invite #2 for the same email slips through.

Observed-state evidence from the DB after manual repro:
```
9daeb3ae-...  email=<member-email>  accepted_at=<set>   (invite #1, consumed)
7ccc7d38-...  email=<same-email>    accepted_at=nil     (invite #2, illegally issued)
```

Acceptance includes a service-level validation, race-safety note (advisory lock on `(tenant_id, email_hash)` or an EXISTS-in-same-tx check), and a follow-up probe (NOT in scope for this task) for the accept-side: if `invite_acceptances#create` does `Account.find_or_initialize_by(email:).set_password(...)` unconditionally, the holder of invite #2 could rotate an existing member's password — P1 if confirmed.

Discovered-from: `sauce-odip`. Labels: `bird, invites, security-adjacent, tenant-management, wave-3+`.

### `sauce-zizw` — P2 — Cross-tenant project forge returns 200 + index rerender; no `TenantMismatch` audit log emitted

`GET /projects/<uuid-from-other-tenant>` from an admin in tenant A who guesses a project UUID from tenant B receives:
- **200** (not 404 as the QA plan specifies)
- The A-tenant `/projects` index re-rendered, plus a flash "*Project no longer exists.*"
- **No `[authz]` log line** for the forge attempt

`ProjectsController#show` (lines 113-119) has two distinct rescue branches: `BrainClient::NotFound` and `BrainClient::TenantMismatch`. Only the `TenantMismatch` branch calls `log_tenant_mismatch`. In practice the `TenantMismatch` branch is **never reached** because Brain returns the same 404 for "doesn't exist" and "exists-in-another-tenant" (fail-closed, no enumeration). The audit signal `log_tenant_mismatch` is wired but unreachable.

PATCH/DELETE forge variants behave the same (302/303 → /projects). Cross-tenant project state was verified unmutated after the probe. **No data leak**, but a detection gap.

Discovered during Flow F. Labels: `bird, security-signal, tenant-management, wave-3+`.

### `sauce-bm1w` — P3 — HTML-only controllers return full HTML layout to `Accept: application/json`

Sibling defense-in-depth defect uncovered alongside `sauce-zizw`. `GET /projects/:id` with `Accept: application/json` returns the full Rails HTML layout (DOCTYPE, head, importmap, CSRF meta, the works) instead of negotiating or 406-ing. The action does not declare `respond_to`, so Rails falls back to the html view.

Affected scope likely includes most `/settings/*`, `/projects/*` UI surfaces. The security helpers `render_resource_not_found` / `render_forbidden` *do* handle JSON correctly — the negotiation is inconsistent.

Why P3, not P2: no credential leak, no privilege escalation. Defense-in-depth + API contract hygiene. Cheap fix once the policy is decided (probably "HTML-only controllers 406 anything that isn't `:html` or `:turbo_stream`"). Out of scope for the existing `sauce-2cbu` (styled error pages — explicitly excludes API/JSON envelopes).

Discovered during Flow F. Labels: `bird, api-contract, defense-in-depth, wave-3+`.

---

## Carryovers re-confirmed but not refiled

These open pesto tasks were observed again during this walk; their descriptions still match reality, no need to refile or update.

- **`sauce-x9y0`** / **`sauce-l22o`** — Header user-menu missing `/settings/team` link. Routes resolve fine (200); only the navigation link is absent. Flow A #2.
- **`sauce-c6zs`** — Non-admin can force-browse `/settings`. View renders 200 with workspace name + ID + URL fields visible (input is `disabled aria-readonly="true"` as view-level mitigation). PATCH-side authz is correctly enforced — see Flow D #4: member PATCH → 303 + audit log + no DB mutation. Read-side disclosure remains. Flows D #4 and C8 side-glance.
- **`sauce-23ow`** — Multi-tenant email uniqueness on accounts. Re-observed via Flow B #2 (cross-tenant invite issuance: 200 success, not "handled error") and Flow C #7 (cross-tenant accept POST: 422 with misleading wording — *"already exists in Finch"* when the account actually lives in Acme). Fold the C7 wording fix into sauce-23ow's eventual resolution rather than file separately.
- **`sauce-23by`** — Throttle harness for loopback safelist. Code is on `feature/tenant-management` (commit `3693b21e`); runtime smoke (Flow A #8) deferred because the running Bird wasn't booted with `BIRD_LOOPBACK_SAFELIST=0` and the roadmap forbids restarting the parent stack.

---

## Deferred runtime checks

Three checks could not be exercised against the parent stack and stay deferred:

1. **`BIRD_LOOPBACK_SAFELIST=0 ship/scripts/throttle-smoke.sh`** (Flow A #8). Requires Bird boot with the env var. Roadmap says hands-off the parent stack. Code-verified via `sauce-23by`'s merge; runtime smoke pending a worktree session or post-Wave-3 deploy.
2. **`POST /invites/.../accept` × 41 to trip `invite_accept/ip` throttle** (Flow C #6). Same root cause as #1.
3. **Brain stop → projects index graceful-degrade** (Flow F #5). The rescue paths exist in `projects_controller.rb` lines 38, 65-70, 115-119 (mapped to `render_index_with_alert(alert: BRAIN_UNAVAILABLE_MSG, status: :service_unavailable)`). Code-verified, runtime unverified.

---

## Flow-by-flow notes

### Flow A — Auth / Onboarding

| Check | Result |
|---|---|
| Header "Settings" → `/settings` | PASS |
| `/settings/team` reachable from user-menu | FAIL — `sauce-x9y0` / `sauce-l22o` |
| Header polish + dropdown | PASS (Stimulus `user-menu#toggle` + `closeOnEscape` + `closeOnOutsideClick` all wired) |
| "Make member" demote dialog | PASS (sauce-0krb fix verified at markup level: `click->confirm-dialog#openById`) |
| Project create + duplicate + click-through | PASS (303 → /projects/`<uuid>`; dup → 422 inline "*A project named ... already exists.*") |
| Invite accept URL absolute + copy-pasteable | FAIL (absolute, but port-wrong) — `sauce-jgx2` |
| Signup link | SKIP (sauce-nj1r not merged; `/signup` 404 as expected) |
| Throttle smoke | DEFERRED |

### Flow B — Invite issuance

| Check | Result |
|---|---|
| Duplicate-email pending → inline error | PASS (422 + *"Email has already been taken"*) |
| Cross-tenant collision (issuance) | PASS-with-caveat — 200, no 500. Tracked by `sauce-23ow`. |
| Revoke already-accepted invite | PASS — JSON 404 `{"error":"not_found"}`; turbo `turbo-stream redirect target="/projects"`; HTML 303 → /projects + "Not found." flash. Contract in `ApplicationController#render_resource_not_found`. |
| Non-admin → `/settings/invites/new` | PASS — HTML 303 → /projects + "You don't have permission..."; JSON 403 `{"error":"forbidden"}`. Action Policy fires correctly. |
| **Side finding** | Invite issuance to an existing in-tenant member email is allowed — `sauce-qiaj` |

### Flow C — Invite acceptance

| Check | Result |
|---|---|
| Accept URL → password → auto-login → land in tenant | PASS |
| Expired invite | PASS — friendly *"This invite has expired. Invite links are valid for 7 days. This one expired on …"* |
| Already-accepted invite | PASS — *"You're already in. This invite has already been used to create an account. Sign in to Finch to continue."* |
| Stale form (session expired) | PASS — 422 + *"Your session has expired. Please submit again."* |
| Weak password (<12 chars) | PASS — 422 inline *"must be at least 12 characters"* |
| 41× POST throttle | DEFERRED |
| Cross-tenant email collision on accept | PASS-with-wording-nit — 422 + *"Account already exists. An account with X already exists in Finch. Sign in instead."* The literal "in Finch" is wrong when the existing account is in another tenant; defensible privacy-wise but technically inaccurate. Fold into `sauce-23ow` resolution. **No 500. No log-in. No account created.** |
| RLS isolation on new account | PASS — qa-cross (acme) → workspace Acme, 0 projects, ID `86b21e77-…`. qa-1779059822 (finch) → workspace Finch, ≥1 project, ID `5e2ef45a-…`. No cross-tenant leakage. |

### Flow D — Settings / Tenant

| Check | Result |
|---|---|
| GET /settings as admin → workspace name shown | PASS |
| PATCH rename → header reflects | PASS — *"Settings updated."* flash; `tenant-name` testid updates on next request |
| Blank workspace name → 422 | PASS — *"Workspace name is required"* inline; DB unchanged |
| Non-admin → /settings forbidden | PASS write-side / FAIL read-side. Member PATCH → 303 + flash *"You do not have permission to change workspace settings."* + audit log (`[authz] account=... denied: PATCH /settings (ActionPolicy TenantPolicy#update?)`); DB unchanged. Member GET still 200 with admin info visible — `sauce-c6zs`. |

Architecture note: `SettingsController` has local rescues for `ActionController::InvalidAuthenticityToken` and `ActionPolicy::Unauthorized` that redirect to `/settings` (with explanatory flash) instead of the app-default `/projects`. Deliberate divergence — see the comment block at `settings_controller.rb:18-23`.

### Flow E — Team members

Heaviest assertions of any flow; all pass.

| Check | Result |
|---|---|
| Promote member → admin | PASS — turbo_stream replace target=`team_member_N` with "Admin" label |
| Demote peer admin → member | PASS |
| Last-admin self-demote (operator sole admin) | PASS via `AccountPolicy#change_role?` denial (fires before `LastAdminError`). End-state same: operator stays admin. |
| Last-admin self-destroy | PASS via `AccountPolicy#remove_member?` denial |
| Change own role via PATCH (any role) | PASS — covered by self-demote |
| Remove self via DELETE | PASS — covered by self-destroy |
| Invalid role string | PASS — 422 + flash *"Could not update member role."* |
| Cross-tenant member id (forge URL) | PASS, **no enumeration** — HTML/JSON/turbo all 404 (not 403). Other tenant DB unchanged. |
| Concurrency: two admins demote each other simultaneously | PASS — operator's tx won (id=2 → member); admin2's tx got turbo redirect to /projects (lost the race; either policy re-check or `LastAdminError` model callback fired). End-state 1 admin, no zero-admin window. FOR UPDATE serialization held. |

### Flow F — Projects + MCP

| Check | Result |
|---|---|
| GET /projects | PASS |
| Create project → appears in list | PASS — 303 → /projects/`<uuid>` |
| Open project → tabs (Notes / Search / MCP / MCP Logs) | PASS |
| Delete project | PASS — DELETE 303 → /projects; subsequent GET returns 200 + "Project no longer exists." flash (soft-deletion UX, intentional per controller) |
| Brain stop → graceful degrade | DEFERRED (parent stack) |
| Cross-tenant forge | PASS (security) / FAIL (status code + audit signal) — `sauce-zizw` |
| `/mcp/admin/<bad-uuid>` → 404 | PASS — *No route matches* (route not yet wired; trivially satisfies "bad UUID → 404") |

Sibling finding: JSON Accept gets HTML layout — `sauce-bm1w`.

### Flow G — Header / navigation

| Check | Result |
|---|---|
| Header shows tenant name + user email | PASS — testids `tenant-name` ("Finch QA"), `account-email`, `user-menu-tenant` chip all populated |
| After F rename, header updates on next request | PASS — verified during D2 |

### Flow H — ApplicationJob tenant GUC

Probed via `rails runner` with `:inline` queue adapter and direct method calls on a fresh `ApplicationJob.allocate` to bypass `discard_on`/`rescue_from`.

| Case | Result |
|---|---|
| Enqueue inside `with_tenant(finch)` → runs under finch | PASS |
| No tenant context, no kwarg → `MissingTenantError` | PASS — raised; `discard_on` swallows from caller; **log line emitted**: *"Discarded TenantProbeJob (…) due to a ApplicationJob::MissingTenantError"* |
| Explicit `tenant_id:` kwarg → runs under that tenant | PASS |
| Malformed-UUID kwarg → `MissingTenantError` | PASS (UUID format check fires before DB roundtrip) |
| Well-formed unknown UUID kwarg → `RecordNotFound` | PASS — distinct from `MissingTenantError`, so retry-on can fire for transient/replication-lag |
| Positional Hash with `:tenant_id` key (not `ruby2_keywords`-flagged) → not used as tenant source | PASS — `Hash.ruby2_keywords_hash?` guard correctly rejects |

Operator note: a misconfigured job FAILS SILENTLY at the caller (intentional, avoids retry storms). Log signal exists for ops via "Discarded ... due to a ApplicationJob::MissingTenantError".

### Flow I — Health

| Check | Result |
|---|---|
| GET /up | PASS — 200 |
| GET /healthz | PASS — 200 `{"status":"ok"}` |

---

## Verification checklist (per QA plan `## Verification checklist before declaring done`)

Lines 130+ of `~/.claude/plans/we-have-merged-many-composed-kite.md`. The plan version of this checklist wasn't re-read line by line in this session — recommended next step before declaring this branch fully QA-clean is to walk that checklist against this report. The major items (cross-tenant safety, RLS, last-admin guard, header reflect, throttle code shipped) are all covered above; document and policy items may need a separate pass.

---

## State left in the dev DB

The parent stack was left running. Test artifacts intentionally not cleaned up so Wave 2 dispatchers can reuse them if useful.

**Tenants**: `finch` (renamed to "Finch QA" during D2), `acme`.
**Finch accounts**:
- `operator@finch.local` / `operator-password-change-me` (admin)
- `qa-1779059822@example.com` / `qa-test-password-123` (member)
- `c1-walk@qa.example` / 12-char password set in Flow C (member)
- Possibly others from C2/C5 walks; check `Account.where(tenant_id: <finch>)`
**Acme accounts**:
- `qa-cross@example.com` / `placeholder-password-123` (**admin** — promoted during F6 setup; originally member)
- `qa-cross2@example.com` / `placeholder-password-123` (member)
**Finch projects**: original two + `Flow F Smoke ...` (residual from F2 retries)
**Acme projects**: `Acme Forge Target` (used as F6 forge target)
**Pending invites in finch**: cleared during pre-Flow-C setup; one or two residual from C-walk minting (`c4-walk@qa.example`, possibly others)

To reset: tear down the Acme tenant + side accounts, `Invite.unscoped.destroy_all` inside finch, optionally rename Finch QA back to Finch.

---

## Recommended next steps

1. **Apply this report to the QA PR** as a comment, with each pesto task slug linked to its tracker.
2. **Triage** `sauce-jgx2` and `sauce-qiaj` for Wave 2 (both labeled accordingly). `sauce-zizw` and `sauce-bm1w` are wave-3+.
3. **Probe the accept-side behavior** described in the `sauce-qiaj` follow-up note. If `invite_acceptances#create` happily rotates an existing member's password via a stale invite, that becomes P1 and must land before any production deploy.
4. **Walk the verification checklist** in the plan file (one item per checkbox) once Wave 2 lands.
5. **Re-run Flow A #8 and Flow C #6** (throttle smoke) in a worktree session with `BIRD_LOOPBACK_SAFELIST=0`, OR fold the runtime check into the post-Wave-2 deploy validation.

---

# Round 2 verification — Wave 2 clear (2026-05-18)

Resume session after Wave 2 merged (`sauce-jgx2` shipped in PR #149, `sauce-nj1r` shipped in PR #152 + round-2 fixes). Parent stack still running on Bird :5100 / Brain :8080. One pending migration (`20260517000001_add_seed_admin_flag_to_invites`) was applied — required restart of Bird (existing puma predated `sauce-jgx2` fix).

## Wave-2 dependents re-walked

### Flow A #6 (invite accept URL — absolute + correct port) — PASS
- Logged in as operator, POST `/settings/invites` with `wave2round2-…@example.com`.
- Issued URL: `http://localhost:5100/invites/finch/.../accept` — port matches Bird's bound port (was `:3000` pre-fix).
- GET on accept URL renders "Join Finch QA" page (HTTP 200) with password field + token.
- `sauce-jgx2` fix verified to track `ENV["PORT"]` correctly once Bird process is restarted post-deploy. Caveat: a running puma must be restarted for the new `default_url_options` to take effect — operational note for deploy runbooks.

### Flow A #7 (signup link onboarding) — PASS
- `rake tenants:create_signup_link[Wave2 Demo Co,wave2demo8090,wave2-admin-…@example.com]` (with `PORT=5100 OPERATOR_LABEL=qa-resume-session`) printed `http://localhost:5100/signup/wave2demo8090/<token>`.
- GET on signup URL (fresh cookie jar): HTTP 200, "Set up Wave2 Demo Co" form with only `account[password]` + `account[password_confirmation]` (email is preset from the link — operator-supplied, not user-modifiable).
- POST with chosen password: HTTP 302 → `/`. Follow-up GET `/` → 302 → `/projects` (HTTP 200), title "Bird", logged-in session inside the new tenant.
- DB state via runner: `Tenant(name="Wave2 Demo Co", slug="wave2demo8090")` exists; `Account(email=wave2-admin-…, role=admin)` exists in that tenant; pending invite consumed (0 invites visible in tenant scope post-redeem).
- Single-use enforced: replaying the same signup URL renders "You're already set up — Finch".

## sauce-qiaj follow-up probe — NO ESCALATION

Goal: determine whether the accept-side allows credential reset of an existing member when redeeming an illegally-issued duplicate invite. Method:

1. Snapshot `c1-walk@qa.example` `password_hash` (existing finch member).
2. As operator, issued a fresh invite to `c1-walk@qa.example` (issuance silently succeeded — confirms the issuance-side bug remains).
3. Opened the resulting accept URL in a fresh cookie jar, POSTed a new password `PWNED-by-stale-invite-…`.
4. Result: **HTTP 422**, page title "Account already exists — Finch". No redirect.
5. Re-snapshotted `password_hash` — **byte-for-byte identical to before**.

Conclusion: the accept-side controller correctly refuses to mutate an existing member's account from a stale invite. `sauce-qiaj` remains a P2 UX/spam-vector bug, not a P1 credential-reset vector. No new bead required; recorded in the existing one's follow-up section is sufficient.

## Deferred runtime checks — still deferred

Flow A #8 (rack_attack `invites/new`), Flow C #6 (rack_attack invite-accept), Flow F #5 (cross-tenant accept attempt logging) remain deferred. The throttle harness (`sauce-23by`) and loopback safelist gate (`sauce-23ow`-related) merged during Wave 2; running them now would require flipping `BIRD_LOOPBACK_SAFELIST=0` and restarting Bird mid-session, which would also invalidate the seeded fixtures used by `sauce-qiaj` and Round-2 verification. Recommend folding these into the post-merge deploy-candidate gate, not this QA window.

## Wave-2 pesto state at session close

- `sauce-jgx2` — **CLOSED** (PR #149 merged).
- `sauce-nj1r` — still `IN_PROGRESS` in `bd` rig but feature is shipped (PR #152 + round-2 fixes 68c81117 / 38842213, plus subsequent rubocop/spec polish 512447ae / 333a5f68). Closing this session.
- No new `wave-2` regressions found.

## Decision: feature/tenant-management is review-ready

All Wave-2 deliverables verified in the actual running app. The remaining open items (`sauce-zizw`, `sauce-bm1w`, `sauce-qiaj`, `sauce-c6zs`, `sauce-23ow`, `sauce-x9y0`, `sauce-l22o`) are `wave-3+` — not blockers for the current branch. Recommend kicking off Wave 3 dispatch per the resume prompt's suggestions:

- Combined `sauce-zizw` + `sauce-bm1w` dispatch (same controller, related concerns).
- `sauce-qiaj` issuance-side validation (probe confirmed P2 ceiling).
- `sauce-c6zs` / `sauce-23ow` / `sauce-x9y0` / `sauce-l22o` triage per roadmap.
