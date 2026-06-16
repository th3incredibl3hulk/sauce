# Header Redesign — User Menu Dropdown

Addresses **sauce-e181** (collapse Settings + Logout under a user-menu dropdown on identity)
and **sauce-a65a** (Settings link points to `/settings/invites` instead of `/settings`).

Scope: `ship/bird/app/views/header_component.rb`, new
`ship/bird/app/javascript/controllers/user_menu_controller.js`, one new system
spec, plus the test-infrastructure migration in §10 and the view-spec rewrite
plan in §11.

**Label decision:** the menu uses **"Sign out"** (not "Logout") throughout —
trigger affordance, button text, view-spec assertions, helper label, system
spec. Rationale: "Sign out" pairs naturally with the anonymous-state "Sign in"
affordance (§1c). Cost: one batched rename across helper + specs (enumerated
in §11). Applied consistently in §1b, §3, §5, §8, §10, §11.

---

## 1. Annotated wireframe

### 1a. Closed header state — admin, logged in

```
+--------------------------------------------------------------------------------------------+
| /Finch                                  acme-workspace |  operator@example.com   v          |
| ^^^^^^                                  ^^^^^^^^^^^^^^ ^  ^^^^^^^^^^^^^^^^^^^^^^^ ^          |
|   |                                          |        |             |             |          |
|   BRAND_MARK + BRAND_NAME (left)             |        |             |             caret/chevron
|   href="/projects"                           |        |             |             text-foreground/40
|                                              |        |             |             rotates 180deg when open
|                                              |        |             |
|                                              |        |             TRIGGER button (whole identity cluster)
|                                              |        |             - text: account email, truncated max-w-[14rem]
|                                              |        |             - data-testid="user-menu-trigger"
|                                              |        |             - aria-haspopup="menu"
|                                              |        |             - aria-expanded="false"
|                                              |        |             - title={full email}
|                                              |        |
|                                              |        |             (the trigger + panel are wrapped in a
|                                              |        |              <div data-controller="user-menu"
|                                              |        |                   data-testid="user-menu"> — this
|                                              |        |              testid is the stable hook for the
|                                              |        |              `invite_acceptances_spec.rb:92`
|                                              |        |              OR-selector. See §5, §11.)
|                                              |        |
|                                              |        SEP "|" (decorative, aria-hidden)
|                                              |
|                                              TENANT NAME (read-only chip, not the trigger)
|                                              - text-foreground/40, truncate max-w-[12rem]
|                                              - title={tenant.name}
|                                              - data-testid="tenant-name"
+--------------------------------------------------------------------------------------------+
```

Closed-state right-cluster, left → right:
`[tenant-name]  |  [identity-trigger (email + caret)]`.

Logout button and Settings link are **removed from the bar**; they live inside
the menu only.

### 1b. Open menu state

```
+--------------------------------------------------------------------------------------------+
| /Finch                                  acme-workspace |  operator@example.com   ^          |
+--------------------------------------------------------------------------------------------+
                                                         +-----------------------------+
                                                         | operator@example.com        |   <- header row (non-interactive)
                                                         | acme-workspace              |      muted, full untruncated email + tenant
                                                         +-----------------------------+
                                                         | Settings                    |   <- a[href="/settings"]
                                                         +-----------------------------+
                                                         | Sign out                    |   <- form POST /logout (button)
                                                         +-----------------------------+
                                                         (placeholder slots, not rendered yet:
                                                          Profile, Theme, API tokens — see §3)
```

- Panel is absolutely positioned, right-aligned to the trigger.
- Panel width: `min-w-[16rem]` so it can hold the un-truncated email.
- The trigger remains visible and unchanged behind the panel — **no layout shift**
  because the panel is `absolute` and the trigger doesn't change size.
- Caret rotates 180deg (CSS only, via `aria-expanded="true"` selector — see §5).

### 1c. Anonymous state (logged out)

```
+--------------------------------------------------------------------------------------------+
| /Finch                                                                          Sign in    |
+--------------------------------------------------------------------------------------------+
```

Unchanged from today — no menu, single `Sign in` link at `/login`.

---

## 2. Interaction spec

| Event                            | Behavior                                                                                                  |
|----------------------------------|-----------------------------------------------------------------------------------------------------------|
| Click on trigger                 | `toggle` → if closed, open; if open, close. `event.preventDefault()`+`stopPropagation()`.                 |
| Click outside panel + trigger    | Close. (Listener on `document`, gated by `!this.element.contains(target)`.)                               |
| `Esc` keydown (anywhere)         | Close, **return focus to trigger**.                                                                       |
| Tab from trigger when open       | Native tab order moves into first menu item (Settings).                                                   |
| Shift+Tab from first menu item   | Returns to trigger.                                                                                       |
| Tab past last menu item          | Native behavior: leaves the menu (no focus trap). Next outside-click handler will then close on next click. We do **not** trap focus. |
| Trigger keyboard activation      | `Enter` / `Space` on the `<button>` natively fires click → toggle.                                        |
| Arrow keys                       | **Not implemented in v1.** See §8 honesty note.                                                            |
| Sign-out form submit             | Native form POST to `/logout`. Button disabled on submit via `data-turbo="false"` + `disabled` attribute set in `submit` JS event handler in the controller (single line). |
| Page nav (Turbo or full)         | Controller `disconnect()` removes listeners; menu state is per-page-load only.                            |

**Focus on open**: do **not** auto-focus the first item. Click-to-open keeps focus
on the trigger (matches how `dropdown_controller.js` behaves today); the user can
press Tab to enter the menu. This is the deliberate v1 trade-off — see §8.

**Focus return on close (Esc only)**: when Esc closes the menu, the controller
explicitly calls `this.triggerTarget.focus()` so the user isn't dumped on
`<body>`.

**Focus return on outside-click**: none. The click already moved focus.

---

## 3. Menu items

In display order, top → bottom:

| Slot                | Destination               | Markup                                                                                  | testid                  | Notes |
|---------------------|---------------------------|-----------------------------------------------------------------------------------------|-------------------------|-------|
| Header row          | none                      | `<div role="presentation">` — full email + tenant name (no truncation inside panel)     | `user-menu-header`      | Non-interactive, gives context now that the trigger is truncated. |
| (separator)         | —                         | `<div class="border-t border-foreground/10" role="separator">`                          | —                       | |
| **Settings**        | `settings_path` (`/settings`) | `<a href="…" role="menuitem" data-testid="settings-link">`                          | `settings-link`         | **Fixes sauce-a65a.** Visible to all logged-in users (admin + member) — non-admins need a self-service path to change their password. Admin-only sections inside `/settings` are gated server-side (sauce-c6zs). |
| **Sign out**        | `POST /logout`            | `<form action="/logout" method="post" data-turbo="false">` → `<button role="menuitem">` | `logout-button` (new)   | Keeps `authenticity_token` hidden input. |

### Placeholder slots (not rendered now, but reserve the position)

In future PRs, insert between the header row and Settings:

```
[header row]
─────────────
Profile          → /profile        (above Settings)
Theme            → toggle, no nav  (below Profile)
API tokens       → /settings/tokens (above Settings, or grouped under Settings)
─────────────
Settings
Sign out
```

Convention: nav items first, toggles second, admin/destructive last. Sign out
always last and visually separated by a top border.

---

## 4. Layout rationale

Right cluster (left → right):

1. **Tenant name** — read-only context chip. Stays leftmost so the eye reads
   "workspace I'm in → who I am → what I can do". Tenant is *where*, identity
   is *who*, menu is *what*.
2. **Separator `|`** — kept (matches current visual rhythm).
3. **Identity trigger** (email + caret) — the affordance. Putting it rightmost
   places it at the natural target for a right-anchored dropdown panel and
   matches the convention every web app the user has ever used.

Why not lead with tenant-as-trigger? Tenant switching is not a flow we have
(single-tenant today). Making it interactive implies an action that doesn't
exist.

Why no avatar/initials circle? The aesthetic is mono-typographic and
"terminal"-like (`font-mono`, `tracking-[0.14em]`, uppercase). Circular avatar
chips would be the only round shape in the entire chrome and would clash.
Caret-after-text matches the rest of the bar.

---

## 5. Tailwind class plan

Existing tokens preserved; new constants added to `HeaderComponent`.

The trigger and panel live inside a single wrapper:

```
<div data-controller="user-menu"
     data-action="keydown@window->user-menu#closeOnEscape click@window->user-menu#closeOnOutsideClick"
     data-testid="user-menu"
     class="relative">
  <button data-testid="user-menu-trigger" …>…</button>
  <div data-testid="user-menu-panel" role="menu" …>…</div>
</div>
```

The `data-testid="user-menu"` on the wrapper exists specifically so
`invite_acceptances_spec.rb:92`'s OR-selector resolves to a real element
(see §11 must-do). It also gives the shared `sign_out` helper (§10) a stable
"is the menu component on this page" probe.

```ruby
# Trigger
TRIGGER       = "group inline-flex items-center gap-2 min-w-0 focus:outline-none " \
                "focus-visible:ring-1 focus-visible:ring-accent/40 rounded-sm px-1 py-0.5 " \
                "hover:bg-foreground/5 transition-colors"
TRIGGER_EMAIL = "font-mono text-xs tracking-[0.14em] text-muted truncate max-w-[14rem] " \
                "group-hover:text-foreground transition-colors"
CARET         = "font-mono text-[0.65rem] text-foreground/40 transition-transform " \
                "group-aria-expanded:rotate-180"  # requires aria-expanded variant

# Panel
PANEL         = "absolute right-0 top-full mt-2 min-w-[16rem] " \
                "bg-background border border-foreground/15 shadow-lg " \
                "py-1 z-30 hidden"
# Note: we keep `hidden` as the toggle class to stay consistent with dropdown_controller.js,
# even though user_menu_controller.js is a separate controller.

# Menu rows
MENU_HEADER   = "px-3 py-2 font-mono text-[0.7rem] tracking-[0.12em] text-muted/80 select-none"
MENU_HEADER_2 = "font-mono text-[0.65rem] tracking-[0.18em] text-foreground/40 uppercase"
MENU_SEP      = "border-t border-foreground/10 my-1"
MENU_ITEM     = "block w-full text-left px-3 py-2 " \
                "font-mono text-xs tracking-[0.14em] uppercase text-muted " \
                "hover:bg-foreground/5 hover:text-foreground " \
                "focus:outline-none focus:bg-foreground/5 focus:text-foreground " \
                "transition-colors"
MENU_ITEM_DESTRUCTIVE = MENU_ITEM  # no special color — terminal aesthetic doesn't do red
```

**Variant note (resolved):** Bird is on Tailwind v3 via `tailwindcss-rails`,
which lacks the `aria-expanded` variant. **Decision: JS class toggle.** The
controller does `this.caretTarget.classList.toggle("rotate-180")` on
open/close. The `CARET` constant therefore drops the
`group-aria-expanded:rotate-180` and reads `font-mono text-[0.65rem]
text-foreground/40 transition-transform`. See §12 Decisions.

Tokens reused as-is: `text-foreground`, `text-muted`, `text-accent`,
`bg-background`, `border-foreground/10`, `border-foreground/15`.

---

## 6. Truncation rules

| Element            | Class                              | Title attr               | Rationale |
|--------------------|------------------------------------|--------------------------|-----------|
| Trigger email      | `truncate max-w-[14rem]`           | `title={@account.email}` | Long emails (e.g. SSO) overflow the bar otherwise. Existing `EMAIL` constant uses the same width. |
| Tenant name (bar)  | `truncate max-w-[12rem]`           | `title={@tenant.name}`   | Already in place today. |
| Panel header email | none (full width, wraps allowed via `break-all`) | none           | Panel is the escape hatch for the truncated trigger; show it in full. |
| Panel header tenant| none                               | none                     | Same. |

Truncation kicks in via `truncate` (CSS `text-overflow: ellipsis`). Always
paired with `title` so the full string is reachable by hover/screen reader.

---

## 7. Empty / loading / disabled states

| State                    | Behavior |
|--------------------------|----------|
| Logged out (`@account` nil) | Render `Sign in` link only. **No menu, no trigger, no caret.** Matches today. |
| Logged in, non-admin     | Trigger renders. Panel includes header row + Settings + Sign out. Non-admins land on a `/settings` view that shows password-change only; admin-only sections are gated server-side (sauce-c6zs). |
| Logged in, admin         | Trigger renders. Panel includes header row + Settings + Sign out (Settings page shows admin-only sections). |
| Sign-out submission       | Form's submit button gets `disabled` attribute set on `submit` event (one-line `submit` action in `user_menu_controller.js`). Prevents double-POST. No spinner — POST is sub-100ms locally and we redirect immediately. |
| Brain/Bird boot, account loading | Header is server-rendered; there is no "loading" intermediate. Anonymous fallback covers it. |
| Tenant nil but account present (shouldn't happen post-tenant-management, but defensive) | Trigger renders without the tenant chip; menu header row omits tenant line. Matches today's `if @tenant` guard. |

---

## 8. Accessibility commitments

What we **will** ship in v1:

- Trigger is a real `<button type="button">` with:
  - `aria-haspopup="menu"`
  - `aria-expanded="false"` (toggled to `"true"` by controller)
  - `aria-controls="user-menu-panel"`
  - `id="user-menu-trigger"`
- Panel is `<div role="menu" aria-labelledby="user-menu-trigger" id="user-menu-panel">`.
- Each interactive row carries `role="menuitem"`. The header row is
  `role="presentation"` (decorative).
- The separator is `role="separator"`.
- Caret is `aria-hidden="true"`.
- Esc closes and returns focus to the trigger.
- Focus ring on the trigger uses `focus-visible:ring-accent/40` (visible to
  keyboard users, hidden on mouse click).
- `title` attrs back every truncated string (already covered in §6).

What we **will not** ship in v1 (deliberately scoped out — be honest with
reviewers):

- **No arrow-key navigation between menu items.** Users tab through them with
  native Tab order. The WAI-ARIA `menu` pattern technically expects arrow keys;
  we accept the partial-conformance trade-off because (a) the menu has 2 items
  today, (b) Tab order is intuitive, (c) adding roving tabindex + arrow
  handling triples the controller's surface area. Documented as a known gap.
- **No focus trap.** Tabbing past the last item leaves the menu; this is fine
  because the next outside-click closes it.
- **No `aria-activedescendant`.** Standard focus moves between buttons; screen
  readers announce each menu item on focus.

If a future a11y review demands full menubar pattern, the upgrade path is:
add a `keydown` handler in `user_menu_controller.js` that handles
ArrowDown/ArrowUp/Home/End with a tabindex roving model. The markup as
specified does not need to change.

---

## 9. Out of scope

Considered and explicitly rejected for this PR — do not ask:

- **Avatar generation / initials chip.** Clashes with mono/terminal aesthetic
  (§4). Revisit only if/when we add a multi-tenant switcher that needs visual
  differentiation between workspaces.
- **Theme toggle wiring.** Listed as a placeholder slot (§3) but not wired —
  no theme system exists yet in Bird.
- **Profile page.** Placeholder slot only; no route, no controller.
- **API tokens UI.** Placeholder slot only.
- **Tenant switcher.** Single-tenant today; not a menu item.
- **Replacing `dropdown_controller.js` with a shared base controller.** The
  existing dropdown is used by other surfaces; we add a *new* sibling
  `user_menu_controller.js` with Esc + focus-return so we don't risk
  regressing those surfaces. Consolidation is a separate refactor.
- **Animating the panel.** No fade/slide — instant `hidden` toggle. Matches
  the rest of the chrome (terminal aesthetic = no decorative motion).
- **Moving the Phlex view to ERB.** Stays in `header_component.rb`.

---

## Implementation notes for the executor (non-binding)

These are *suggestions for the implementing agent*, not part of the design
contract:

- Controller path: `ship/bird/app/javascript/controllers/user_menu_controller.js`.
  Register via the conventional `controllers/index.js` autoloader (check how
  `dropdown_controller.js` is wired — same path).
- Controller surface: targets `["trigger", "menu"]`; actions `toggle`,
  `close`, `closeOnEscape` (window keydown filter for `key === "Escape"`),
  `disableOnSubmit` (sets `event.target.querySelector('button[type=submit]').disabled = true`).
- Phlex side: wrap the right cluster's identity+panel in
  `div(data: { controller: "user-menu", action: "keydown@window->user-menu#closeOnEscape" })`.
- Preserve `data-testid="account-email"`, `data-testid="tenant-name"`,
  `data-testid="settings-link"` exactly so existing specs in
  `authentication_flow_spec.rb`, `invite_acceptances_spec.rb`,
  `signup_flow_spec.rb` still match. The `account-email` testid stays on the
  trigger's email span. The `tenant-name` testid stays on the bar chip
  (not the menu duplicate).
- **Spec deltas required** (call out in PR body) — full enumeration in §11.
  The four href-change sites and the rename-from-"Logout" sites are listed
  there; do not miss any.
- New system spec location: `ship/bird/spec/system/header_user_menu_spec.rb`.
  Two examples: (1) admin opens menu → clicks Settings → lands on `/settings`;
  (2) any logged-in user opens menu → clicks Sign out → lands on `/login`.

  **Cuprite race-protection (mandatory pattern):** assert the panel is open
  via `aria-expanded="true"` (or panel-visible) *before* interacting with menu
  items. The Stimulus `hidden`-class toggle is not synchronous with the click
  in CI; without the wait, `within('[data-testid="user-menu-panel"]') { … }`
  intermittently raises `Capybara::ElementNotFound`. This mirrors the
  `feedback_bird_webmock_after_debounced_js` pattern.

  ```ruby
  # Example 2 — sign out flow
  sign_in_as
  visit "/projects"
  trigger = find('[data-testid="user-menu-trigger"]')
  trigger.click
  # WAIT FIRST — do not race the Stimulus toggle.
  expect(page).to have_css(
    '[data-testid="user-menu-trigger"][aria-expanded="true"]', wait: 5
  )
  expect(page).to have_css('[data-testid="user-menu-panel"]:not(.hidden)')
  within('[data-testid="user-menu-panel"]') { click_on "Sign out" }
  expect(page).to have_current_path(%r{\A/login(\z|\?|/)}, wait: 5)
  ```

---

## 10. Test infrastructure migration — `sign_out` helper

`ship/bird/spec/support/auth_helpers.rb:77-84` defines a single `sign_out`
helper that today calls `click_button("Logout")` directly against the
bar-mounted form. **Every `type: :system` spec that calls `sign_out` —
auth, invite acceptance, signup, and any future suite — depends on this
helper.** Updating the helper in one place (rather than each call site)
keeps the migration to a single diff and prevents N callers from drifting.

### Required rewrite (design contract, not implementation code)

The helper must:

1. **Open the menu** by clicking `[data-testid="user-menu-trigger"]`
   (the new trigger element). Do not click the wrapper `[data-testid="user-menu"]`
   — the wrapper is presentational; the button is the affordance.
2. **Wait** for `[data-testid="user-menu-trigger"][aria-expanded="true"]`
   (Capybara `have_css` with `wait: 5`). This is the Cuprite-race guard
   from §implementation-notes; it is **not optional** — without it the
   subsequent click races the Stimulus toggle.
3. **Click "Sign out"** scoped to `[data-testid="user-menu-panel"]` via
   `within(...) { click_button("Sign out") }`. The button label is the
   literal string "Sign out" (see §label-decision in scope preamble).
4. **Assert redirect** to `/login` as today (`have_current_path(%r{\A/login...})`).

### Exact selectors the helper targets

| Step | Selector | Action |
|---|---|---|
| Open | `[data-testid="user-menu-trigger"]` | `click` |
| Wait | `[data-testid="user-menu-trigger"][aria-expanded="true"]` | `have_css(..., wait: 5)` |
| Scope | `[data-testid="user-menu-panel"]` | `within { ... }` |
| Sign out | label `"Sign out"` | `click_button("Sign out")` |

### Implementer hint (non-binding)

The header-comment block at lines 73-80 of `auth_helpers.rb` must be
updated alongside the body — the current comment claims "HeaderComponent
renders a real `<form action="/logout"...>` with a Logout submit
button. Click rather than POST directly..." Both the affordance shape
("Logout button") and the label ("Logout") are wrong after this PR.

### Call-site impact (informational — no per-spec changes needed)

Because the helper is the single seam, the following callers inherit the
new behavior with zero per-file edits:

- All system specs in `ship/bird/spec/system/` that include `sign_out` —
  including invite-acceptance flows where the helper is invoked between
  identity changes.

The only specs that need direct edits are the ones with **inline** logout
clicks (i.e. they call `click_button("Logout")` or
`within('header form[action="/logout"]')` directly, bypassing the helper).
Those are enumerated in §11.

---

## 11. Phlex view spec coverage — `header_component_spec.rb`

`ship/bird/spec/views/header_component_spec.rb` is the unit-level guard
for the Phlex markup. The redesign changes (a) the panel containment of
Settings + Sign out, (b) the Settings href, (c) the Sign out button
label, and (d) introduces new ARIA. The view-spec must reflect all four.

### Assertions that stay (unchanged)

| Line(s) | Assertion | Reason it survives |
|---|---|---|
| 33-34 | `account-email` testid present with email text | Trigger still renders the email; testid preserved per §implementation-notes. |
| 37-38 | `tenant-name` testid with tenant name text | Tenant chip stays in the bar. |
| 41-42 | `tenant-name` `title` attr equals tenant name | Truncation rule unchanged (§6). |
| 45-46 | `tenant-name` `aria-label` "Active workspace: ..." | Tenant chip a11y unchanged. |
| 49-50 | `form[action="/logout"][method="post"]` exists | Form still exists, now inside the panel. |
| 53-55 | CSRF `authenticity_token` hidden input | Form contents preserved verbatim per §should-fix-3. |
| 68-71 | `data-turbo="false"` on the logout form | Same — verbatim move. |
| 73-74 | Authenticated state does NOT render `a[href="/login"]` | Still true. |
| 89-90 (tenant nil) | renders account email | Trigger still renders when tenant is nil (§7 row 6). |
| 93-94 (tenant nil) | does NOT render `tenant-name` node | Conditional unchanged. |
| 125-126 (member) | renders `settings-link` (Settings is visible to all logged-in users) | §7 row 2 (revised post-QA): non-admins also see Settings so they can self-serve password change; admin-only sections inside `/settings` are gated server-side per sauce-c6zs. |
| 150-167 (anonymous) | All four anonymous-state assertions | §1c unchanged. |

### Assertions that get **rewritten**

| Line(s) | Old | New |
|---|---|---|
| 58-60 | `form[action="/logout"] button[type="submit"]` text `/logout/i` | Same selector, text `/sign out/i` (label change — §label-decision). |
| 113-114 (admin) | `a[data-testid="settings-link"][href="/settings/invites"]` | Same selector, `href="/settings"` (sauce-a65a). |
| 144 (combined) | Same as 113-114 | Same fix. |
| 49-50 + 53-55 + 68-71 | Implicit "form lives in the bar" — assertion semantics fine, but the surrounding context comments may reference bar-level placement | Update comments only; assertions still match because they don't constrain ancestor. |

### Assertions that get **added** (new coverage)

The Phlex view-spec is the right place to lock down initial markup state.
JS-driven state changes (open/close, `aria-expanded="true"`) belong in
the system spec — the view-spec only sees the server-rendered initial
HTML.

1. **Trigger element**
   - `[data-testid="user-menu-trigger"]` exists as a `<button type="button">`.
   - `aria-haspopup="menu"`.
   - `aria-expanded="false"` (initial state — toggling is JS, out of scope for this spec).
   - `aria-controls="user-menu-panel"` (id matches the panel below).
   - `id="user-menu-trigger"`.
2. **Wrapper element**
   - `[data-testid="user-menu"]` exists and carries `data-controller="user-menu"`
     (asserts the Stimulus binding is wired — catches regressions where the
     attr is dropped during refactors).
3. **Panel element**
   - `[data-testid="user-menu-panel"]` exists with `role="menu"`.
   - Carries the `hidden` class on initial render (closed-by-default —
     this is the JS toggle target).
   - `aria-labelledby="user-menu-trigger"` and `id="user-menu-panel"`.
4. **Menu items**
   - `settings-link` carries `role="menuitem"` (admin context).
   - Sign-out `<button>` inside the form carries `role="menuitem"`.
   - The header row inside the panel uses `role="presentation"` and contains
     the full (un-truncated) email + tenant name.
5. **Separator**
   - `role="separator"` element exists between the header row and the
     first menuitem for **all logged-in users** — Settings is always
     rendered (admin + member), so the separator is always present in
     the authenticated header. (Earlier draft scoped this to admins; the
     scope expanded during manual QA when non-admins were given UI
     access to Settings for self-serve password change. See §7 row 2
     and sauce-c6zs for the server-side page authz.)
6. **Caret**
   - `aria-hidden="true"` on the caret element.

### Spec file deltas summary (must-update list)

| File | Line(s) | Change |
|---|---|---|
| `ship/bird/spec/support/auth_helpers.rb` | 73-84 | Rewrite per §10 — open menu, wait on `aria-expanded`, click "Sign out". |
| `ship/bird/spec/views/header_component_spec.rb` | 58-60 | Label `/logout/i` → `/sign out/i`. |
| `ship/bird/spec/views/header_component_spec.rb` | 113-114 | Settings href `/settings/invites` → `/settings`. |
| `ship/bird/spec/views/header_component_spec.rb` | 144 | Same. |
| `ship/bird/spec/views/header_component_spec.rb` | NEW examples | Add all assertions in "Assertions that get added" above. |
| `ship/bird/spec/system/invite_flow_spec.rb` | 64 | href `/settings/invites` → `/settings`. |
| `ship/bird/spec/system/authentication_flow_spec.rb` | 68 | Inline `click_on "Logout"` → menu-traversal with `aria-expanded` wait + `click_on "Sign out"`. (Per §12 Decisions.) |
| `ship/bird/spec/system/invite_acceptances_spec.rb` | 92 | No code change — the `[data-testid="user-menu"]` OR-selector becomes live once the wrapper testid lands. (Per §12 Decisions option-a.) |
| `ship/bird/spec/system/header_user_menu_spec.rb` | NEW | Two examples per §implementation-notes, with mandatory Cuprite race-protection wait. |

---

## 12. Decisions (formerly Open Questions — now resolved)

| # | Question | Decision | Rationale |
|---|---|---|---|
| 1 | Caret rotate: CSS `group-aria-expanded:rotate-180` variant, or JS class toggle? | **JS class toggle.** Controller does `this.caretTarget.classList.toggle("rotate-180")`. | Bird is on Tailwind v3 via `tailwindcss-rails`, which lacks the `aria-expanded` variant. Adding plugin surface for a single 180deg rotate is not worth it. One line in the controller. |
| 2 | `authentication_flow_spec.rb:68` — update inline, or rely on new `header_user_menu_spec.rb`? | **Update inline.** | The auth smoke is the only end-to-end assertion that the logout form is wired up from a real session. Punting to the new menu spec leaves the auth flow asserting nothing past login. Two-step it with the Cuprite wait (§11 row 7). |
| 3 | `invite_flow_spec.rb:64` — change the href, or change the route? | **Change the href to `/settings`.** | The `/settings` route exists (`config/routes.rb:28`); this is sauce-a65a's whole point. Production code in `header_component.rb:48` changes from `invites_path` to `settings_path` and the spec follows. |
| 4 | `invite_acceptances_spec.rb:92` stray `[data-testid="user-menu"]` selector — add the testid to the new wrapper, or remove the alternate selector? | **Add the testid to the wrapper.** | The wrapper is a single attribute; the testid gives the shared `sign_out` helper and future specs a stable "menu component is present" probe. Removing it from the spec instead just throws away an assertion the prior author wanted. See §5 markup + §1a wireframe. |
