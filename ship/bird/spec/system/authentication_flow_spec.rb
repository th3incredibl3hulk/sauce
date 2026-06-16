# frozen_string_literal: true

require "rails_helper"

capybara_available = begin
  require "capybara"
  true
rescue Gem::LoadError, LoadError
  false
end

unless capybara_available
  RSpec.describe "Authentication flow (SKIPPED: capybara not bundled)", type: :unit do
    it "is skipped because capybara is not in the Gemfile" do
      skip "capybara is not in the Gemfile"
    end
  end
else
  # End-to-end: anon /projects → /login → fill creds → /projects → logout → /login.
  # Wait on a UI side-effect (have_css) before asserting WebMock have_requested
  # — bare have_requested races the debounce in CI.
  RSpec.describe "Authentication flow", type: :system do
    include BrainStub
    include FinchTenantSetup

    let(:operator_email)    { "operator@finch.local" }
    let(:operator_password) { "operator-password-change-me" }

    it "anon /projects → /login → log in → /projects → logout → /login" do
      # Use find_or_create_by! so the spec is safe when db:prepare has already
      # seeded the operator account (e.g. CI). Matches the AuthHelpers pattern.
      tenant = Tenant.find_by!(slug: "finch")
      ActsAsTenant.without_tenant do
        Account.find_or_create_by!(email: operator_email) do |a|
          a.status = :verified
          a.tenant = tenant
          a.set_password(operator_password)
        end
      end
      stub_brain_list_projects(returning: [])

      # Anon access bounces to /login
      visit "/projects"
      expect(page).to have_current_path("/login", ignore_query: true)

      # Login form
      fill_in "login", with: operator_email
      fill_in "password", with: operator_password
      click_on "Sign in"

      # Lands on /projects
      expect(page).to have_current_path("/projects", ignore_query: true)

      # Header shows the logged-in email (data-testid hook for the spec wait).
      expect(page).to have_css('header [data-testid="account-email"]',
                               text: operator_email)
      # And the active tenant name alongside it (sauce-x1zt).
      expect(page).to have_css('header [data-testid="tenant-name"]',
                               text: tenant.name)
      # The logout form lives inside the user-menu panel (display:none when
      # closed); use visible: :all so Capybara finds it regardless of panel state.
      expect(page).to have_css('header form[action="/logout"]', visible: :all)

      # And Brain was hit (after the UI side-effect to avoid CI races).
      expect(WebMock).to have_requested(:get, %r{/v1/projects}).at_least_once

      # Open the user-menu dropdown and click "Sign out" → bounce to /login.
      # Wait for aria-expanded="true" before interacting with the panel —
      # mandatory Cuprite race guard (Stimulus toggle is async in CI).
      find('[data-testid="user-menu-trigger"]').click
      expect(page).to have_css('[data-testid="user-menu-trigger"][aria-expanded="true"]', wait: 5)
      within('[data-testid="user-menu-panel"]') { click_on "Sign out" }
      expect(page).to have_current_path("/login", ignore_query: true)
    end
  end
end
