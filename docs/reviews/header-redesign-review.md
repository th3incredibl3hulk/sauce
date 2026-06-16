# Eng Review — Header Redesign (sauce-e181 + sauce-a65a)

**Verdict:** APPROVE_WITH_CHANGES

The design is feasible on existing Phlex + Stimulus + Tailwind with zero new deps. The interaction spec is concrete enough to implement. There are three categories of must-fix before code lands: (1) spec call-sites the design under-counted, (2) a stale `sign_out` helper that will break every system spec that logs out, (3) a couple of a11y/markup specifics that should be nailed down now rather than left to the executor's interpretation.

---

## Designer's open questions — answers

1. **Caret rotate — JS toggle vs `group-aria-expanded:rotate-180`.** Use the JS toggle. Tailwind v3 (which Bird is on; tailwindcss-rails ships v3) does not include the `aria-expanded` variant by default and requires either a `tailwind.config.js` extension or v4. Adding plugin surface for a 180deg rotate is not worth it. One line in the controller (`this.caretTarget.classList.toggle("rotate-180")`) is the right call. **Confirms designer's recommendation.**

2. **`spec/system/authentication_flow_spec.rb:68` (`click_on "Logout"`).** Update it. The auth smoke is the only end-to-end assertion that the logout form is actually wired up from a real session; punting it to the new header-menu spec leaves the auth flow asserting nothing past login. Two-step it: open the menu via `find('[data-testid="user-menu-trigger"]').click`, wait on `have_css('[data-testid="user-menu-panel"][aria-expanded]'...)` or visible panel, then `within('[data-testid="user-menu-panel"]') { click_on "Sign out" }`. **Confirms designer's recommendation, with the explicit wait — see Must-fix 4.**

3. **`spec/system/invite_flow_spec.rb:64` href change.** Yes, must change to `/settings`. The route `/settings` exists (`ship/bird/config/routes.rb:28` — `settings, only: %i[show update], controller: :settings`), so this is a safe redirect target. **Confirms.** But the design under-counted the blast radius — see Spec files section, there are 4 distinct assertion sites for the old href, not 1.

---

## Must-fix before implementation

1. **`sign_out` helper at `ship/bird/spec/support/auth_helpers.rb:81` calls `click_button("Logout")` with no menu traversal.** This helper is used by `type: :system` specs across the suite (auth, invite acceptance, signup flows). The redesign hides the Logout button behind the dropdown, so every spec that calls `sign_out` will break with `Capybara::ElementNotFound`. Update the helper to: open the trigger, wait for the panel, click "Sign out". Also rename the button label assertion — the design changes the label from "Logout" to "Sign out". Either rename it back in the design or update the helper's label.

2. **Label inconsistency: "Logout" vs "Sign out".** Header bar today renders the button as "Logout" (`header_component.rb:61`). The design's menu uses "Sign out" (§3, §1b). Pick one and apply everywhere. `auth_helpers.rb#sign_out` and the new system spec both depend on this label. Recommend "Sign out" (matches "Sign in" parity in anonymous state) — but then `click_button("Logout")` everywhere becomes `click_button("Sign out")`.

3. **View spec coverage of the redesign is missing from the plan.** `ship/bird/spec/views/header_component_spec.rb` has at least 8 assertions tied to the current markup (lines 33, 38, 42, 46, 58, 90, 94, 113-114, 125-126, 144-147, 161-166). The design only mentions one new *system* spec. The view spec needs significant rewriting — both for the new panel markup and the `settings-link` href change. The executor needs an explicit list, or it will guess.

4. **System-spec Cuprite race protection is under-specified.** The design's "find trigger → click → click Sign out" pattern races the JS `hidden` toggle in CI. Per project's `feedback_bird_webmock_after_debounced_js` pattern, assert on the UI side-effect first: `expect(page).to have_css('[data-testid="user-menu-trigger"][aria-expanded="true"]')` (or `panel:not(.hidden)`) *before* `within(panel) { click_on "Sign out" }`. Bake this into the design's spec snippet so executor doesn't drop it.

5. **`invite_acceptances_spec.rb:92` already references `[data-testid="user-menu"]` as an alternate selector.** This is dead code today (no such testid renders) but suggests a prior naming convention. The design uses `user-menu-trigger` / `user-menu-panel`. Either add `data-testid="user-menu"` to the wrapper div (cheap, single attr) so this assertion becomes meaningful, or update the spec to drop the alternate. Don't leave an OR-selector pointing at a non-existent element.

6. **Non-admin authenticated state markup.** The design (§7) says non-admins get a trigger + panel with header row + Sign out only (no Settings row). That's correct, but verify the panel still renders `role="menu"` and the Settings row's absence doesn't leave a stray separator. A 2-row menu (header + Sign out) with the separator collapsing is fine; just be explicit in the Phlex view that the separator before Settings is conditional on `@account.admin?`.

---

## Should-fix / follow-up

1. **`aria-controls` and `id` uniqueness.** Design specifies `id="user-menu-panel"` and `id="user-menu-trigger"`. If `HeaderComponent` ever renders twice on a page (e.g., a layout bug or component test) these IDs collide. Low risk but cheap to namespace with the account id or a `SecureRandom.hex(4)`.

2. **Focus return on outside-click.** Design says "none — the click already moved focus." Fine for mouse, but if outside-click is triggered by a keyboard-driven action (rare, but `Enter` on a same-document link with the menu open closes the menu), focus will be on the new link, not lost. Acceptable trade-off; document it inline in the controller.

3. **The CSRF token + `data-turbo="false"` survives.** Confirmed by design §3 ("Keeps `authenticity_token` hidden input"). Make sure the executor reads `header_component.rb:59-62` and *literally moves* those lines, not rewrites the form.

4. **Tenant chip is now read-only outside the menu but visually identical to the trigger's email.** §4 calls this out, but consider giving the tenant chip a slightly different treatment (e.g., no hover) so users don't try to click it. Minor.

5. **Arrow-key gap is acceptable for 2 items.** Agree with §8's honesty note. When the placeholder slots (Profile, Theme, API tokens) land, revisit roving tabindex — but that's a future PR's problem.

---

## Spec files that will need updates

| File | Line(s) | Change |
|---|---|---|
| `ship/bird/spec/system/invite_flow_spec.rb` | 64 | `href="/settings/invites"` → `href="/settings"` |
| `ship/bird/spec/system/authentication_flow_spec.rb` | 68 | `within('header form[action="/logout"]') { click_on "Logout" }` → open menu, wait on `aria-expanded="true"`, then `within('[data-testid="user-menu-panel"]') { click_on "Sign out" }` |
| `ship/bird/spec/system/invite_acceptances_spec.rb` | 92 | Drop the `[data-testid="user-menu"]` alternate, OR add that testid to the new wrapper div |
| `ship/bird/spec/support/auth_helpers.rb` | 73-84 | Rewrite `sign_out` to traverse the menu; update label if "Logout" → "Sign out" |
| `ship/bird/spec/views/header_component_spec.rb` | 58 | "logout form has a submit button labeled Logout" — update label if renamed |
| `ship/bird/spec/views/header_component_spec.rb` | 113-114 | `href="/settings/invites"` → `href="/settings"` |
| `ship/bird/spec/views/header_component_spec.rb` | 144 | `href="/settings/invites"` → `href="/settings"` |
| `ship/bird/spec/views/header_component_spec.rb` | (whole file) | Add coverage for new trigger/panel markup (`aria-haspopup`, `aria-expanded` default, `role="menu"`, `role="menuitem"` rows, panel `hidden` class) |
| `ship/bird/spec/system/header_user_menu_spec.rb` | NEW | Two examples per design §implementation notes |

Designer's enumeration mentioned 2 sites for the href change; the actual count is **4** (`invite_flow_spec.rb:64`, `header_component_spec.rb:113-114`, `header_component_spec.rb:144`, plus the production code in `header_component.rb:48`). Don't miss any.

---

## Notes

- **Route fix surface area is clean.** `invites_path` only appears in `header_component.rb:48`. Other surfaces use literal `/settings/invites`, `/settings/invites/new`, `/settings/team_invites` — those are still valid routes per `routes.rb:75-79` and unrelated to the bug. Just the header link is wrong.
- **CSRF + Turbo: confirmed preserved** per design §3 and §implementation notes (move the existing form lines verbatim).
- **Anonymous state: confirmed preserved** per design §1c (single `Sign in` link to `/login`, unchanged).
- **Tenant-nil with account-present case handled** per design §7 row 6 — matches today's `if @tenant` guard.
- **No new dependencies.** Pattern mirrors existing `dropdown_controller.js` (verified at `ship/bird/app/javascript/controllers/dropdown_controller.js`), which already handles `aria-expanded` toggling, outside-click, and `hidden` class — the new `user_menu_controller.js` is a sibling with added Esc handling and focus return. Justified split (don't risk regressing existing dropdown consumers).
- **Tailwind v3 caveat:** confirms the JS-toggle decision for the caret. No plugin work needed.

---

**Next action:** Update the design doc (or the implementation prompt) with the must-fix items above — especially the `auth_helpers.rb#sign_out` rewrite, the label decision, the full view-spec change list, and the explicit Cuprite `aria-expanded` wait — then hand off to executor.
