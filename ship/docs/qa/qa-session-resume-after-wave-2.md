# Resume prompt — Manual QA after Wave 2 lands

**Use when**: Wave 2 dispatch has merged and you want to pick up the QA thread.
**Prerequisite session summary**: `ship/docs/qa/qa-session-2026-05-17-flow-a-through-i.md`
**Roadmap**: `plans/tenant-mgmt-resolution-roadmap.md`

---

## Quick orient

You are resuming the manual QA of `feature/tenant-management`. The previous session walked **Flows A → I** against Wave 1 + the in-flight Wave 2 changes that had landed at that point. The full report is at `ship/docs/qa/qa-session-2026-05-17-flow-a-through-i.md`. Read it before doing anything.

### What Wave 2 covers (verify by checking pesto task status)

```bash
export BEADS_DIR=~/collibra/sauce/.beads
bd list --label wave-2                       # show wave-2 tasks (open + in_progress + closed)
bd list --label wave-2 --status in_progress  # what's still being worked
bd show sauce-nj1r                            # signup-link onboarding
bd show sauce-jgx2                            # default_url_options port mismatch
```

At previous-session close:
- `sauce-jgx2` was filed and labeled `wave-2`. By the end of session it was `in_progress` (Wave 2 picked it up).
- `sauce-nj1r` (signup-link onboarding) was the original Wave-2 dispatch.
- Roadmap says `sauce-nj1r` soft-depends on `sauce-odip` (closed) and signs off with the throttle harness `sauce-23by` (merged).

### What this session has to do

1. **Verify Wave 2 is fully merged** into `feature/tenant-management`. Check `git log feature/tenant-management` for `sauce-nj1r` and `sauce-jgx2` commit slugs.
2. **Re-run the Flow A items that depended on Wave 2**:
   - Flow A #6 (invite accept URL absolute + copy-pasteable) — `sauce-jgx2` should make the link point at the actual running port. Re-test on `localhost:5100` (or whatever port overmind picks); the link host:port must match.
   - Flow A #7 (signup link via `tenants:create_signup_link`) — previously SKIPPED because `/signup` was 404. Now should produce a redeemable link. See `*signup-link*` for the design contract.
3. **Decide whether to unblock the deferred runtime checks** (Flow A #8, Flow C #6, Flow F #5) or keep them deferred. Roadmap rule "hands off parent stack" no longer applies once Wave 2 is in — but a worktree session is still cleaner than restarting the parent stack mid-QA.
4. **Triage the wave-3+ pesto tasks** for the next dispatch wave:

   ```bash
   bd list --label wave-3+
   ```

   At previous-session close, the wave-3+ queue was:
   - `sauce-zizw` — P2 — cross-tenant project forge returns 200 instead of 404; no `TenantMismatch` audit log
   - `sauce-qiaj` — P2 — invites can be issued to emails already in the tenant
   - `sauce-bm1w` — P3 — HTML-only controllers return HTML to `Accept: application/json`

   Plus carryovers `sauce-x9y0`, `sauce-l22o`, `sauce-c6zs`, `sauce-23ow` (cross-tenant email semantics — also absorbs Flow C7 wording fix).

5. **Run the `sauce-qiaj` follow-up probe** described in the bead body. Goal: determine whether `invite_acceptances#create` allows credential reset of an existing member when a stale invite for that member's email is accepted. If yes, escalate to P1 immediately.
6. **Walk the QA plan's `## Verification checklist before declaring done`** (line 130+ of `~/.claude/plans/we-have-merged-many-composed-kite.md`) item by item against the merged code.
7. If the checklist clears, declare `feature/tenant-management` ready for whatever the next gate is (review-ready, deploy-candidate, merge to main).

---

## Stack / dev environment

Parent QA stack (assume still running unless told otherwise):

| Service | Port | Health check |
|---|---|---|
| Bird (Rails, via overmind) | **5100** (auto-bump from 5000) | `curl http://localhost:5100/up` → 200 green pixel |
| Brain (Go) | 8080 | `curl http://localhost:8080/healthz` → 200 `{"status":"ok"}` |
| Postgres | 5432 | n/a |

**Important port note**: `make up` runs Bird via overmind, which auto-bumps PORT to the next free port if :5000 is in use. The previous session saw Bird on :5100. This is the symptom that drove `sauce-jgx2`. If `sauce-jgx2`'s fix is `option A` (read PORT at boot), the invite link host:port should now match wherever Bird is bound. Verify before running Flow A #6.

To find what port Bird is on right now:
```bash
ps aux | grep '[p]uma' | grep -oE 'tcp://[^)]+'
# or
overmind connect bird   # shows the bound port
```

---

## Credentials and seed state left over from last session

The parent DB was not reset between sessions. Use these to skip setup unless they no longer exist (check with `bd show sauce-23ow` for any seed-cleanup decisions).

**Tenants**:
- `finch` — was renamed to "Finch QA" during Flow D2; either still "Finch QA" or renamed back
- `acme` — created during cross-tenant tests

**Finch accounts**:
- `operator@finch.local` / `operator-password-change-me` — admin (seed default)
- `qa-1779059822@example.com` / `qa-test-password-123` — member (created in Flow C1)
- `c1-walk@qa.example` / 12-char password set at accept time — member (Flow C walk creation)
- Other ephemeral C-walk accounts may exist

**Acme accounts** (relevant for cross-tenant forge / collision tests):
- `qa-cross@example.com` / `placeholder-password-123` — promoted to **admin** during Flow F6 setup (was member; promote was via DB direct, not UI)
- `qa-cross2@example.com` / `placeholder-password-123` — member

**Projects left over**:
- finch: 2 originals + `Flow F Smoke …` test artifacts
- acme: `Acme Forge Target` (forge target for Flow F6)

**Pending invites in finch**: residual from C-walks; likely `c4-walk@qa.example` and others. Inspect via `/settings/team` or rails runner.

If you want a fresh slate, the cleanup pattern from previous session:
```ruby
# /tmp/scrub.rb — drop test artifacts
ActsAsTenant.without_tenant do
  finch = Tenant.find_by!(slug: "finch")
  acme  = Tenant.find_by(slug: "acme")
  ActsAsTenant.with_tenant(finch) do
    Invite.unscoped.where(accepted_at: nil).destroy_all
    Account.unscoped.where("email LIKE 'qa-%' OR email LIKE 'c1-walk%' OR email LIKE 'c2-walk%' OR email LIKE 'c4-walk%' OR email LIKE 'c5-walk%'").destroy_all
  end
  acme&.destroy   # drops the acme tenant + its accounts + projects (cascade)
  finch.update!(name: "Finch") if finch.name != "Finch"
end
```

Run via `cd ship/bird && mise exec ruby@3.3.10 -- bundle exec rails runner /tmp/scrub.rb`. **Do not run unless you're sure you don't need the seeded cross-tenant fixtures** — the qa-cross account is the cleanest existing-account-in-another-tenant fixture for testing `sauce-qiaj` and `sauce-23ow`.

---

## Login / curl workflow that worked last session

Direct HTTP via curl, no browser needed for the assertion-heavy items. Pattern:

```bash
# Login as operator
rm -f /tmp/qa.jar
/usr/bin/curl -s -c /tmp/qa.jar -b /tmp/qa.jar http://localhost:5100/login > /tmp/_l.html
TOK=$(python3 -c "import re; m=re.search(r'authenticity_token\" value=\"([^\"]+)\"', open('/tmp/_l.html').read()); print(m.group(1))")
/usr/bin/curl -s -b /tmp/qa.jar -c /tmp/qa.jar -o /dev/null --max-redirs 0 \
  -X POST http://localhost:5100/login \
  --data-urlencode "authenticity_token=$TOK" \
  --data-urlencode "login=operator@finch.local" \
  --data-urlencode "password=operator-password-change-me"
```

Use `/usr/bin/curl` (absolute path) inside for-loops to bypass the `rtk` shim — it fails on the bare command name in subshells.

For CSRF on subsequent POSTs: fetch the relevant form page and pull `authenticity_token` from the specific form (last form on the page is usually logout — don't take `[-1]`).

For `rails runner` use:
```bash
cd ship/bird && mise exec ruby@3.3.10 -- bundle exec rails runner /tmp/script.rb
```

`mise current ruby` reports 3.3.10 but `.ruby-version` says 4.0.3 — overrides correctly via mise exec. Otherwise bundler picks 4.0.3 and explodes.

For ActiveJob testing: set `ActiveJob::Base.queue_adapter = :inline` to get full serialize/deserialize through perform_later in a single process. `discard_on MissingTenantError` swallows the contract failure from callers — use `perform_now` (or `.allocate` + direct method call on the around_perform) when you need to OBSERVE the exception rather than just verify "perform never ran".

---

## Wave 2 verification — re-run script

```bash
# Re-run Flow A #6: invite accept URL host:port should match running Bird
/usr/bin/curl -s -b /tmp/qa.jar -c /tmp/qa.jar http://localhost:5100/settings/invites/new > /tmp/_new.html
TOK=$(python3 -c "import re; print(re.findall(r'authenticity_token\" value=\"([^\"]+)\"', open('/tmp/_new.html').read())[-1])")
/usr/bin/curl -s -b /tmp/qa.jar -c /tmp/qa.jar -o /tmp/_out.html \
  -X POST http://localhost:5100/settings/invites \
  --data-urlencode "authenticity_token=$TOK" \
  --data-urlencode "invite[email]=wave2-verify-$(date +%s)@example.com" \
  --data-urlencode "invite[role]=member"
python3 -c "import re; m=re.search(r'value=\"(http://localhost:[0-9]+/invites/[^\"]+)\"', open('/tmp/_out.html').read()); print('Accept URL:', m.group(1) if m else 'NOT FOUND')"
# PASS iff the port in the URL matches Bird's actual port (e.g. :5100, not :3000)
```

```bash
# Re-run Flow A #7: signup link
# Look up the new CLI task in the codebase (Wave 2 deliverable):
grep -rn "create_signup_link\|signup_link" ship/bird/lib/tasks/ ship/bird/app/ | head -10

# Run the task — exact invocation per Wave 2 ADR:
cd ship/bird && mise exec ruby@3.3.10 -- bundle exec rake tenants:create_signup_link[...]
# OR rails runner per the ADR — verify the actual contract
# Then redeem the link in a private window and confirm:
# - new tenant created
# - new admin account in that tenant
# - logged-in session lands in the new tenant
```

---

## Pesto-task dispatch suggestions for Wave 3

Open in `wave-3+`:

| Task | Pri | Why dispatch first |
|---|---|---|
| `sauce-qiaj` | P2 | Security-adjacent; follow-up probe could escalate to P1 — front-load |
| `sauce-zizw` | P2 | Detection gap (no audit log on cross-tenant forge); small fix |
| `sauce-bm1w` | P3 | Cheap once policy decided; can ride alongside `sauce-zizw` (same controller) |
| `sauce-c6zs` | P2 (open from earlier) | Member force-browse of /settings; aligns with E5/E6 hardening |
| `sauce-23ow` | P2 | Multi-tenant email uniqueness — absorbs Flow C7 wording fix |
| `sauce-x9y0` / `sauce-l22o` | P2 / P2 | UX gap; small UI change |

`sauce-zizw` + `sauce-bm1w` touch the same controller — consider one combined dispatch.

---

## Files this session left behind

- `ship/docs/qa/qa-session-2026-05-17-flow-a-through-i.md` — full session report (PR-comment ready)
- `ship/docs/qa/qa-session-resume-after-wave-2.md` — this file
- No code changes to `feature/tenant-management` from QA itself (all changes were via dispatches that closed independently)

---

## When you're done

If the post-Wave-2 walk and the Verification Checklist both clear:

1. Append a "Round 2 verification — Wave 2 clear" section to `ship/docs/qa/qa-session-2026-05-17-flow-a-through-i.md`, mirroring the format.
2. Comment on the QA PR linking both files.
3. Close the relevant `wave-2`-labeled pesto tasks if not already closed by the dispatch sessions.
4. Either start Wave 3 dispatch (per the suggestions above) or hand control back to the orchestrator.
