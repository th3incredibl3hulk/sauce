# frozen_string_literal: true

# AuthHelpers — sign-in helpers for specs that exercise authenticated surfaces.
#
# Two helpers:
#   sign_in     — request-spec helper; POSTs /login via Rack::Test so the
#                 rodauth session cookie is set on subsequent requests.
#   sign_in_as  — system-spec helper; drives the real /login form.
#
# Both helpers default to the seeded operator credentials. They use
# find_or_create_by!(email:) so they no-op when the operator account is
# already present (e.g. via db/seeds.rb in CI). Calling them in the same
# example as `create(:account, email: "operator@finch.local", ...)` is
# safe — find_or_create_by! returns the existing row.
module AuthHelpers
  DEFAULT_EMAIL    = "operator@finch.local"
  DEFAULT_PASSWORD = "operator-password-change-me"

  # Request specs: POST to /login and pick up the session cookie via Rack::Test.
  # Returns the Account.
  #
  # Some specs flip `allow_forgery_protection = true` to test CSRF behavior
  # on real controllers. rodauth's /login endpoint also enforces CSRF in
  # that mode, so temporarily disable forgery protection just for the
  # sign-in POST and restore it before yielding back to the spec.
  def sign_in(email: DEFAULT_EMAIL, password: DEFAULT_PASSWORD)
    tenant = Tenant.find_by!(slug: Tenant::FINCH_SLUG)
    account = ActsAsTenant.without_tenant do
      Account.find_or_create_by!(email: email, tenant_id: tenant.id) do |a|
        a.status = :verified
        a.tenant = tenant
        a.set_password(password)
      end
    end
    account.update_columns(status: Account.statuses[:verified])
    saved_csrf = ActionController::Base.allow_forgery_protection
    begin
      ActionController::Base.allow_forgery_protection = false
      post "/login", params: { login: account.email, password: password }
    ensure
      ActionController::Base.allow_forgery_protection = saved_csrf
    end
    # Tighter than have_http_status(:redirect): assert the EXACT post-login
    # destination (RodauthBrowser configures login_redirect "/projects").
    # If a future change breaks login redirect targeting, every spec that
    # uses `sign_in` fails fast with a clear "expected /projects" diff
    # rather than degrading silently to "logged in but somewhere else".
    expect(response).to have_http_status(:found)
    expect(response.location.to_s).to include("/projects")
    account
  end

  # System specs: visit /login and submit the rendered form. Uses the same
  # input names the LoginView Phlex template emits (`login`, `password`).
  def sign_in_as(email: DEFAULT_EMAIL, password: DEFAULT_PASSWORD)
    tenant = Tenant.find_by!(slug: Tenant::FINCH_SLUG)
    ActsAsTenant.without_tenant do
      Account.find_or_create_by!(email: email, tenant_id: tenant.id) do |a|
        a.status = :verified
        a.tenant = tenant
        a.set_password(password)
      end
    end
    visit "/login"
    fill_in "login", with: email
    fill_in "password", with: password
    click_button("Sign in")
    # Allow query strings — some flows append flash params.
    expect(page).to have_current_path(%r{\A/projects(\z|\?|/)}, wait: 5)
    page
  end

  # System specs: open the user-menu dropdown and click "Sign out".
  # After logout, rodauth redirects to /login. Use this between identity
  # changes inside a single example (e.g., admin invites → sign out → accept
  # as new user → sign out → sign back in as admin).
  def sign_out
    # HeaderComponent renders a user-menu trigger button. Open the menu first,
    # wait for aria-expanded="true" (Cuprite race guard — Stimulus toggle is
    # async), then click "Sign out" scoped to the panel.
    find('[data-testid="user-menu-trigger"]').click
    expect(page).to have_css('[data-testid="user-menu-trigger"][aria-expanded="true"]', wait: 5)
    within('[data-testid="user-menu-panel"]') { click_button("Sign out") }
    expect(page).to have_current_path(%r{\A/login(\z|\?|/)}, wait: 5)
    page
  end
end

RSpec.configure do |config|
  config.include AuthHelpers, type: :request
  config.include AuthHelpers, type: :system
end
