# frozen_string_literal: true

require "rails_helper"

capybara_available = begin
  require "capybara"
  true
rescue Gem::LoadError, LoadError
  false
end

unless capybara_available
  RSpec.describe "Header user menu (SKIPPED: capybara not bundled)", type: :unit do
    it "is skipped because capybara is not in the Gemfile" do
      skip "capybara is not in the Gemfile"
    end
  end
else
  RSpec.describe "Header user menu", type: :system do
    include BrainStub
    include FinchTenantSetup

    let(:finch_tenant) { Tenant.find_by!(slug: Tenant::FINCH_SLUG) }

    # ── helpers ──────────────────────────────────────────────────────────────

    def create_account(email:, password:, role: :member)
      ActsAsTenant.without_tenant do
        Account.find_or_create_by!(email: email, tenant_id: finch_tenant.id) do |a|
          a.status = :verified
          a.role   = role
          a.tenant = finch_tenant
          a.set_password(password)
        end.tap do |a|
          a.update_columns(
            status: Account.statuses[:verified],
            role:   Account.roles[role]
          )
        end
      end
    end

    def open_user_menu
      find('[data-testid="user-menu-trigger"]').click
      # Mandatory Cuprite race guard — Stimulus `hidden`-class toggle is not
      # synchronous with the click in CI. Do NOT remove or replace with sleep.
      expect(page).to have_css('[data-testid="user-menu-trigger"][aria-expanded="true"]', wait: 5)
    end

    # ── examples ─────────────────────────────────────────────────────────────

    describe "Settings navigation" do
      it "admin opens menu → clicks Settings → lands on /settings (not /settings/invites)" do
        create_account(email: "menu-admin@finch.local", password: "menu-admin-password-ok", role: :admin)
        stub_brain_list_projects(returning: [])
        sign_in_as(email: "menu-admin@finch.local", password: "menu-admin-password-ok")

        open_user_menu

        within('[data-testid="user-menu-panel"]') { click_on "Settings" }

        expect(page).to have_current_path("/settings", wait: 5)
      end
    end

    # sauce-x9y0 — Team link is universally visible in the user menu, between
    # the existing separator and the Settings link. Both admins and members
    # can click it and land on /settings/team (read-only for members; write
    # gating is enforced inside the page, not at the link).
    describe "Team navigation (sauce-x9y0)" do
      it "admin opens menu → clicks Team → lands on /settings/team" do
        create_account(email: "menu-admin-team@finch.local", password: "menu-admin-team-pw-ok", role: :admin)
        stub_brain_list_projects(returning: [])
        sign_in_as(email: "menu-admin-team@finch.local", password: "menu-admin-team-pw-ok")

        open_user_menu

        panel = find('[data-testid="user-menu-panel"]')
        expect(panel).to have_css('a[data-testid="team-link"][href="/settings/team"]')

        within('[data-testid="user-menu-panel"]') { find('[data-testid="team-link"]').click }
        expect(page).to have_current_path("/settings/team", wait: 5)
      end

      it "member opens menu → sees Team link → clicks → lands on /settings/team" do
        create_account(email: "menu-member-team@finch.local", password: "menu-member-team-pw-ok", role: :member)
        stub_brain_list_projects(returning: [])
        sign_in_as(email: "menu-member-team@finch.local", password: "menu-member-team-pw-ok")

        open_user_menu

        panel = find('[data-testid="user-menu-panel"]')
        expect(panel).to have_css('a[data-testid="team-link"][href="/settings/team"]')

        within('[data-testid="user-menu-panel"]') { find('[data-testid="team-link"]').click }
        expect(page).to have_current_path("/settings/team", wait: 5)
      end
    end

    describe "Sign out flow" do
      it "logged-in user opens menu → clicks Sign out → lands on /login" do
        create_account(email: "menu-member@finch.local", password: "menu-member-password-ok")
        stub_brain_list_projects(returning: [])
        sign_in_as(email: "menu-member@finch.local", password: "menu-member-password-ok")

        open_user_menu

        within('[data-testid="user-menu-panel"]') { click_on "Sign out" }

        expect(page).to have_current_path(%r{\A/login(\z|\?|/)}, wait: 5)
      end
    end

    describe "toggle-close (clicking trigger again closes menu)" do
      it "clicking the trigger a second time closes the menu (aria-expanded returns to false)" do
        create_account(email: "menu-toggle@finch.local", password: "menu-toggle-password-ok")
        stub_brain_list_projects(returning: [])
        sign_in_as(email: "menu-toggle@finch.local", password: "menu-toggle-password-ok")

        open_user_menu

        # Click trigger again to toggle closed.
        find('[data-testid="user-menu-trigger"]').click
        expect(page).to have_css('[data-testid="user-menu-trigger"][aria-expanded="false"]', wait: 5)
        # Panel must actually be hidden (display:none), not just aria-collapsed.
        expect(page).to have_css('[data-testid="user-menu-panel"].hidden', visible: :all)
      end
    end

    describe "outside-click dismissal" do
      it "clicking outside the menu closes it (aria-expanded returns to false)" do
        create_account(email: "menu-outside@finch.local", password: "menu-outside-password-ok")
        stub_brain_list_projects(returning: [])
        sign_in_as(email: "menu-outside@finch.local", password: "menu-outside-password-ok")

        open_user_menu

        # Click on the page body — a point outside the menu wrapper.
        find("body").click

        expect(page).to have_css(
          '[data-testid="user-menu-trigger"][aria-expanded="false"]',
          wait: 5
        )
        # Panel must actually be hidden (display:none), not just aria-collapsed.
        expect(page).to have_css('[data-testid="user-menu-panel"].hidden', visible: :all)
      end
    end

    describe "Escape key dismissal" do
      # NOTE: The "open via Enter" path is NOT covered here. Cuprite/Ferrum's send_keys(:return)
      # dispatches raw CDP key events which do not synthesize the browser-native button click that
      # a real Enter keypress produces, and toggle is wired to `click->user-menu#toggle` only
      # (no separate keydown handler). The Enter-to-open path is confirmed working in a real
      # browser but cannot be expressed as a stable Cuprite assertion without adding a
      # keydown@document->user-menu#openOnEnter Stimulus action — tracked as a follow-up bead.
      it "Esc closes the menu and returns focus to the trigger" do
        create_account(email: "menu-esc@finch.local", password: "menu-esc-password-ok")
        stub_brain_list_projects(returning: [])
        sign_in_as(email: "menu-esc@finch.local", password: "menu-esc-password-ok")

        open_user_menu

        # Send Escape from the trigger (which retains focus after click-open).
        # Sending from `body` via `find("body").send_keys` causes Cuprite/CDP
        # to re-focus body before dispatching, which races the programmatic
        # `triggerTarget.focus()` call. Sending from the trigger avoids that
        # CDP race while still exercising the `keydown@window` Stimulus action
        # (the event bubbles: trigger → body → html → document → window).
        find('[data-testid="user-menu-trigger"]').send_keys(:escape)

        expect(page).to have_css(
          '[data-testid="user-menu-trigger"][aria-expanded="false"]',
          wait: 5
        )

        # Focus must return to the trigger element after Esc (§8 commitment).
        focused_testid = page.evaluate_script("document.activeElement.dataset.testid")
        expect(focused_testid).to eq("user-menu-trigger")
      end
    end

    describe "non-admin (member) menu contents" do
      it "member opens menu → sees Settings → clicks → lands on /settings" do
        create_account(email: "menu-nonadmin@finch.local", password: "menu-nonadmin-password-ok", role: :member)
        stub_brain_list_projects(returning: [])
        sign_in_as(email: "menu-nonadmin@finch.local", password: "menu-nonadmin-password-ok")

        open_user_menu

        panel = find('[data-testid="user-menu-panel"]')

        # Settings is visible to non-admins so they can self-serve password change.
        # Page-level authorization (admin-only sections inside /settings) is sauce-c6zs.
        expect(panel).to have_css('a[data-testid="settings-link"][href="/settings"]')

        within('[data-testid="user-menu-panel"]') { click_on "Settings" }
        expect(page).to have_current_path("/settings", wait: 5)
      end

      it "member opens menu → Sign out works" do
        create_account(email: "menu-nonadmin2@finch.local", password: "menu-nonadmin2-password-ok", role: :member)
        stub_brain_list_projects(returning: [])
        sign_in_as(email: "menu-nonadmin2@finch.local", password: "menu-nonadmin2-password-ok")

        open_user_menu

        within('[data-testid="user-menu-panel"]') { click_on "Sign out" }
        expect(page).to have_current_path(%r{\A/login(\z|\?|/)}, wait: 5)
      end
    end
  end
end
