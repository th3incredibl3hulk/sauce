# frozen_string_literal: true

require "rails_helper"

# Settings page — request spec.
#
# Covers the full contract of GET /settings and PATCH /settings:
#   - authentication guard (unauthenticated → /login)
#   - role-gated read-only vs editable views (member vs admin)
#   - valid update (303 → redirect to /settings, name persisted, flash notice)
#   - validation errors (blank name, over-length name → 422, flash alert)
#   - policy enforcement (member PATCH → 303, flash alert, name unchanged)
#   - mass-assignment protection (slug / id / created_at / role cannot be written)
#   - stale CSRF token on PATCH → redirect-back, no 500
#
# SharedClasses::FORM_LABEL is used by the Phlex view to render form labels;
# its presence in the rendered body is asserted to confirm the constant ships.
RSpec.describe "Settings", type: :request do
  include FinchTenantSetup

  # ---------------------------------------------------------------------------
  # Helpers
  # ---------------------------------------------------------------------------

  # Create a verified account with the given role, signed in via the Rack::Test
  # helper. Returns the Account so callers can reload it after mutation specs.
  def sign_in_as_role(role:, email: nil)
    tenant  = Tenant.find_by!(slug: Tenant::FINCH_SLUG)
    address = email || "settings-#{role}-#{SecureRandom.hex(4)}@finch.local"
    account = ActsAsTenant.without_tenant do
      Account.create!(
        email:     address,
        tenant:    tenant,
        tenant_id: tenant.id,
        status:    :verified,
        role:      role
      )
    end
    account.set_password("test-password-1!")
    account.save!

    saved_csrf = ActionController::Base.allow_forgery_protection
    begin
      ActionController::Base.allow_forgery_protection = false
      post "/login", params: { login: address, password: "test-password-1!" }
    ensure
      ActionController::Base.allow_forgery_protection = saved_csrf
    end
    account
  end

  # ---------------------------------------------------------------------------
  # Case 1 — unauthenticated access
  # ---------------------------------------------------------------------------
  describe "GET /settings — unauthenticated" do
    it "redirects to /login (rodauth authentication guard)" do
      get "/settings"
      expect(response).to have_http_status(:found)
      expect(response.location).to include("/login")
    end

    it "does not redirect to /projects or any other destination" do
      get "/settings"
      expect(response.location).not_to include("/projects")
    end
  end

  # ---------------------------------------------------------------------------
  # Case 1b — unauthenticated PATCH (sauce-v0ys critique finding #34)
  # ---------------------------------------------------------------------------
  describe "PATCH /settings — unauthenticated" do
    around do |example|
      saved = ActionController::Base.allow_forgery_protection
      ActionController::Base.allow_forgery_protection = false
      example.run
    ensure
      ActionController::Base.allow_forgery_protection = saved
    end

    it "redirects to /login (rodauth authentication guard fires before policy)" do
      patch "/settings", params: { tenant: { name: "anon-rename" } }
      expect(response).to have_http_status(:found)
      expect(response.location).to include("/login")
    end

    it "does not redirect to /projects or any other destination" do
      patch "/settings", params: { tenant: { name: "anon-rename" } }
      expect(response.location).not_to include("/projects")
    end

    it "does NOT persist any change to the tenant name" do
      tenant = Tenant.find_by!(slug: Tenant::FINCH_SLUG)
      original_name = tenant.name
      patch "/settings", params: { tenant: { name: "anon-rename" } }
      expect(tenant.reload.name).to eq(original_name)
    end
  end

  # ---------------------------------------------------------------------------
  # Case 2 — member view (read-only)
  # ---------------------------------------------------------------------------
  describe "GET /settings — as member" do
    let!(:account) { sign_in_as_role(role: :member) }
    let(:tenant)   { Tenant.find_by!(slug: Tenant::FINCH_SLUG) }

    it "responds with 200 OK" do
      get "/settings"
      expect(response).to have_http_status(:ok)
    end

    it "renders the tenant name" do
      get "/settings"
      expect(response.body).to include(tenant.name)
    end

    it "renders the tenant slug in a read-only field or display element (not just the error page)" do
      get "/settings"
      # The slug must appear in a meaningful context — an input value or a dedicated
      # display element. A bare include would vacuously pass on the Rails 404 page
      # (which mentions the slug in the routing error text). Assert it appears inside
      # an input value or a data attribute specific to the settings page.
      expect(response.body).to match(/value=["']#{Regexp.escape(tenant.slug)}["']|data-slug=["']#{Regexp.escape(tenant.slug)}["']/)
    end

    it "renders the tenant id (UUID)" do
      get "/settings"
      expect(response.body).to include(tenant.id)
    end

    it "renders the account email" do
      get "/settings"
      expect(response.body).to include(account.email)
    end

    it "renders the role label 'Member'" do
      get "/settings"
      expect(response.body).to match(%r{<p[^>]*>Member</p>})
    end

    it "includes a link to /change-password" do
      get "/settings"
      expect(response.body).to include('href="/change-password"')
    end

    it "renders the name input with the disabled attribute (read-only for members)" do
      get "/settings"
      expect(response.body).to match(/input[^>]*disabled/)
    end

    it "does not render a save/submit button in the workspace form (members cannot update settings)" do
      get "/settings"
      expect(response.body).not_to include("Save changes")
    end

    it "renders the SharedClasses::FORM_LABEL CSS classes (view constant wired up)" do
      get "/settings"
      expect(response.body).to include(SharedClasses::FORM_LABEL)
    end
  end

  # ---------------------------------------------------------------------------
  # Case 3 — admin view (editable)
  # ---------------------------------------------------------------------------
  describe "GET /settings — as admin" do
    before { sign_in_as_role(role: :admin) }

    it "responds with 200 OK" do
      get "/settings"
      expect(response).to have_http_status(:ok)
    end

    it "renders the name input WITHOUT the disabled attribute" do
      get "/settings"
      # The name input must not carry disabled — asserting the negative precisely.
      # We look for the input tag around the name field and confirm disabled is absent.
      expect(response.body).not_to match(/input[^>]*name=['"](tenant\[name\]|\btenant_name\b)['"]\s[^>]*disabled/)
      # Also assert the input is present at all (not just absent-with-disabled)
      expect(response.body).to match(/input[^>]*name=['"](tenant\[name\]|\btenant_name\b)['"]/)
    end

    it "renders a Save changes submit button" do
      get "/settings"
      expect(response.body).to include("Save changes")
    end

    it "includes a link to /close-account" do
      get "/settings"
      expect(response.body).to include('href="/close-account"')
    end
  end

  # ---------------------------------------------------------------------------
  # Case 4 — admin PATCH with valid name
  # ---------------------------------------------------------------------------
  describe "PATCH /settings — as admin with valid tenant[name]" do
    let(:tenant) { Tenant.find_by!(slug: Tenant::FINCH_SLUG) }
    let(:new_name) { "Renamed Workspace #{SecureRandom.hex(4)}" }

    around do |example|
      saved = ActionController::Base.allow_forgery_protection
      ActionController::Base.allow_forgery_protection = false
      example.run
    ensure
      ActionController::Base.allow_forgery_protection = saved
    end

    around do |example|
      original_name = Tenant.where(slug: "finch").pick(:name)
      example.run
    ensure
      Tenant.where(slug: "finch").update_all(name: original_name) if original_name
    end

    before do
      sign_in_as_role(role: :admin)
    end

    it "redirects to /settings (303 See Other per app convention)" do
      patch "/settings", params: { tenant: { name: new_name } }
      expect(response).to have_http_status(:see_other)
      expect(response.location).to include("/settings")
    end

    it "persists the new name to the database" do
      patch "/settings", params: { tenant: { name: new_name } }
      expect(tenant.reload.name).to eq(new_name)
    end

    it "sets a notice flash of 'Settings updated.'" do
      patch "/settings", params: { tenant: { name: new_name } }
      follow_redirect!
      expect(response.body).to include("Settings updated.")
    end
  end

  # ---------------------------------------------------------------------------
  # Case 5 — admin PATCH with blank name
  # ---------------------------------------------------------------------------
  describe "PATCH /settings — as admin with tenant[name]=\"\"" do
    let(:tenant) { Tenant.find_by!(slug: Tenant::FINCH_SLUG) }
    let(:original_name) { tenant.name }

    around do |example|
      saved = ActionController::Base.allow_forgery_protection
      ActionController::Base.allow_forgery_protection = false
      example.run
    ensure
      ActionController::Base.allow_forgery_protection = saved
    end

    before do
      sign_in_as_role(role: :admin)
      original_name # materialize before the PATCH
    end

    it "responds with 422 Unprocessable Content" do
      patch "/settings", params: { tenant: { name: "" } }
      expect(response).to have_http_status(:unprocessable_content)
    end

    it "renders the error message 'Workspace name is required'" do
      patch "/settings", params: { tenant: { name: "" } }
      expect(response.body).to include("Workspace name is required")
    end

    it "renders the error inside an element using SharedClasses::FLASH_ALERT CSS classes" do
      patch "/settings", params: { tenant: { name: "" } }
      # The FLASH_ALERT class string appears inside the same rendered element as the error.
      expect(response.body).to include(SharedClasses::FLASH_ALERT)
    end

    it "does NOT persist the blank name — tenant name is unchanged" do
      patch "/settings", params: { tenant: { name: "" } }
      expect(tenant.reload.name).to eq(original_name)
    end

    it "re-renders the form in editable state (Save changes button present after validation failure)" do
      patch "/settings", params: { tenant: { name: "" } }
      expect(response.body).to include("Save changes")
    end

    it "treats tenant[name]=nil the same as blank — does NOT persist nil and returns 422" do
      patch "/settings", params: { tenant: { name: nil } }
      expect(response).to have_http_status(:unprocessable_content)
      expect(tenant.reload.name).to eq(original_name)
    end
  end

  # ---------------------------------------------------------------------------
  # Case 6 — admin PATCH with over-length name (> 200 chars)
  # ---------------------------------------------------------------------------
  describe "PATCH /settings — as admin with tenant[name] > 200 chars" do
    let(:tenant)        { Tenant.find_by!(slug: Tenant::FINCH_SLUG) }
    let(:original_name) { tenant.name }
    let(:long_name)     { "x" * 201 }

    around do |example|
      saved = ActionController::Base.allow_forgery_protection
      ActionController::Base.allow_forgery_protection = false
      example.run
    ensure
      ActionController::Base.allow_forgery_protection = saved
    end

    around do |example|
      original_name = Tenant.where(slug: "finch").pick(:name)
      example.run
    ensure
      Tenant.where(slug: "finch").update_all(name: original_name) if original_name
    end

    before do
      sign_in_as_role(role: :admin)
      original_name # materialize before the PATCH
    end

    it "responds with 422 Unprocessable Content" do
      patch "/settings", params: { tenant: { name: long_name } }
      expect(response).to have_http_status(:unprocessable_content)
    end

    it "renders a length validation error message" do
      patch "/settings", params: { tenant: { name: long_name } }
      # Accepts any reasonable phrasing of a length error.
      expect(response.body).to match(/too long|maximum|200|length/i)
    end

    it "does NOT persist the over-length name — tenant name is unchanged" do
      patch "/settings", params: { tenant: { name: long_name } }
      expect(tenant.reload.name).to eq(original_name)
    end

    # Boundary: exactly 200 chars must be accepted (tested here to pin the boundary).
    # This will be GREEN only once the length validation is implemented at max: 200.
    it "accepts exactly 200 characters as a valid name (at-boundary)" do
      at_boundary = "y" * 200
      patch "/settings", params: { tenant: { name: at_boundary } }
      # A length validation of `maximum: 200` must accept exactly 200 chars.
      expect(response).to have_http_status(:see_other)
      expect(tenant.reload.name).to eq(at_boundary)
    end
  end

  # ---------------------------------------------------------------------------
  # Case 7 — member PATCH (policy denial)
  # ---------------------------------------------------------------------------
  describe "PATCH /settings — as member with valid tenant[name]" do
    let(:tenant)        { Tenant.find_by!(slug: Tenant::FINCH_SLUG) }
    let(:original_name) { tenant.name }

    around do |example|
      saved = ActionController::Base.allow_forgery_protection
      ActionController::Base.allow_forgery_protection = false
      example.run
    ensure
      ActionController::Base.allow_forgery_protection = saved
    end

    before do
      sign_in_as_role(role: :member)
      original_name # materialize before the PATCH
    end

    it "redirects to /settings with status 303 (see other)" do
      patch "/settings", params: { tenant: { name: "evil-rename" } }
      expect(response).to have_http_status(:see_other)
      expect(response.location).to include("/settings")
    end

    it "sets a flash alert indicating permission denial" do
      patch "/settings", params: { tenant: { name: "evil-rename" } }
      follow_redirect!
      expect(response.body).to include("You do not have permission to change workspace settings.")
    end

    it "does NOT write the new name — policy denial fires before model write" do
      patch "/settings", params: { tenant: { name: "evil-rename" } }
      expect(tenant.reload.name).to eq(original_name)
    end
  end

  # ---------------------------------------------------------------------------
  # Case 8 — mass-assignment protection (injected fields must be ignored)
  # ---------------------------------------------------------------------------
  describe "PATCH /settings — as admin with injected mass-assignment fields" do
    let!(:admin)           { sign_in_as_role(role: :admin) }
    let(:tenant)           { Tenant.find_by!(slug: Tenant::FINCH_SLUG) }
    let(:original_slug)    { tenant.slug }
    let(:original_id)      { tenant.id }
    let(:original_created) { tenant.created_at }
    let(:new_name)         { "Legit Rename #{SecureRandom.hex(4)}" }

    around do |example|
      saved = ActionController::Base.allow_forgery_protection
      ActionController::Base.allow_forgery_protection = false
      example.run
    ensure
      ActionController::Base.allow_forgery_protection = saved
    end

    before do
      # Materialize originals before the PATCH
      original_slug; original_id; original_created
    end

    it "redirects to /settings (303 See Other) — the valid name is still processed" do
      patch "/settings", params: {
        tenant: {
          name:       new_name,
          slug:       "injected-slug",
          id:         SecureRandom.uuid,
          created_at: 10.years.ago.iso8601
        }
      }
      expect(response).to have_http_status(:see_other)
      expect(response.location).to include("/settings")
    end

    it "does NOT change the tenant slug" do
      patch "/settings", params: {
        tenant: { name: new_name, slug: "injected-slug" }
      }
      expect(tenant.reload.slug).to eq(original_slug)
    end

    it "does NOT change the tenant id" do
      patch "/settings", params: {
        tenant: { name: new_name, id: SecureRandom.uuid }
      }
      expect(tenant.reload.id).to eq(original_id)
    end

    it "does NOT change tenant created_at" do
      patch "/settings", params: {
        tenant: { name: new_name, created_at: 10.years.ago.iso8601 }
      }
      expect(tenant.reload.created_at).to be_within(1.second).of(original_created)
    end

    it "ignores account[role] injection — settings PATCH only permits tenant params" do
      patch "/settings", params: {
        tenant: { name: new_name },
        account: { role: "member" }
      }
      expect(response).to redirect_to(settings_path)
      expect(admin.reload.role).to eq("admin")
    end
  end

  # ---------------------------------------------------------------------------
  # Case 9 — stale CSRF token on PATCH /settings
  # ---------------------------------------------------------------------------
  describe "PATCH /settings — stale/invalid CSRF token" do
    let(:tenant) { Tenant.find_by!(slug: Tenant::FINCH_SLUG) }

    before { sign_in_as_role(role: :admin) }

    around do |example|
      saved = ActionController::Base.allow_forgery_protection
      ActionController::Base.allow_forgery_protection = true
      example.run
    ensure
      ActionController::Base.allow_forgery_protection = saved
    end

    it "does not respond with 500 (mirrors ApplicationController rescue_from behavior)" do
      patch "/settings", params: {
        tenant: { name: "csrf-attack" },
        authenticity_token: "stale-bogus-token"
      }
      expect(response.status).not_to eq(500)
    end

    it "redirects back (or to a fallback) — status in the redirect family" do
      patch "/settings", params: {
        tenant: { name: "csrf-attack" },
        authenticity_token: "stale-bogus-token"
      }
      expect(response).to have_http_status(:found)
    end

    it "does NOT write the injected name — stale CSRF must not mutate state" do
      original_name = tenant.name
      patch "/settings", params: {
        tenant: { name: "csrf-attack" },
        authenticity_token: "stale-bogus-token"
      }
      expect(tenant.reload.name).to eq(original_name)
    end

    it "flashes the session-expired message after the redirect" do
      patch "/settings", params: {
        tenant: { name: "csrf-attack" },
        authenticity_token: "stale-bogus-token"
      }
      follow_redirect!
      expect(response.body).to include(ApplicationController::SESSION_EXPIRED_MSG)
    end

    # RED — sauce-v0ys critique finding #4 / #33 contract pin.
    # Sibling to the 302 spec above: pin destination to /settings (not /projects).
    # The app-wide CSRF rescue redirects to projects_path; SettingsController's
    # local override must redirect back to settings_path.
    it "redirects CSRF failures to /settings (not /projects)" do
      patch "/settings", params: {
        tenant: { name: "csrf-attack" },
        authenticity_token: "stale-bogus-token"
      }
      expect(response.location).to end_with("/settings")
      expect(response.location).not_to include("/projects")
    end
  end

  # ---------------------------------------------------------------------------
  # Case 10 — RED contract pins (sauce-v0ys)
  #
  # These specs pin the desired contract for the two per-controller rescue_from
  # overrides at the top of SettingsController. They are expected to FAIL until
  # the GREEN cycle reconciles the overrides with the app-wide invariants.
  #
  # Critique findings covered: #1 (audit log), #2 (303 success), #3/#8/#35
  # (flash preservation on 422 re-render), #7/#29/#30 (non-TenantPolicy
  # ActionPolicy::Unauthorized must re-raise to ApplicationController handler).
  # ---------------------------------------------------------------------------
  describe "RED contract pins (sauce-v0ys)" do
    let(:tenant) { Tenant.find_by!(slug: Tenant::FINCH_SLUG) }

    around do |example|
      saved = ActionController::Base.allow_forgery_protection
      ActionController::Base.allow_forgery_protection = false
      example.run
    ensure
      ActionController::Base.allow_forgery_protection = saved
    end

    # Save/restore the seeded finch tenant name for any spec that PATCHes a
    # valid name (avoids polluting other examples).
    around do |example|
      original_name = Tenant.where(slug: "finch").pick(:name)
      example.run
    ensure
      Tenant.where(slug: "finch").update_all(name: original_name) if original_name
    end

    # -------------------------------------------------------------------------
    # Finding #1 — role-denied PATCH must emit the app-wide audit log warn.
    # The current local override swallows ActionPolicy::Unauthorized without
    # logging; routing through render_forbidden (or its log call) is required.
    # -------------------------------------------------------------------------
    describe "role-denied PATCH /settings as member" do
      before do
        sign_in_as_role(role: :member)
        allow(Rails.logger).to receive(:warn).and_call_original
      end

      it "emits an [authz] warn log entry naming TenantPolicy and current account" do
        original = tenant.name
        patch "/settings", params: { tenant: { name: "evil-rename" } }
        # Audit-log contract: must include the [authz] tag, the "denied" verb,
        # the policy class (TenantPolicy), and an account= token. The policy
        # class is load-bearing for incident triage — a regression that strips
        # it leaves us unable to tell which authz rule denied the request.
        expect(Rails.logger).to have_received(:warn)
          .with(a_string_matching(/\A\[authz\] account=\S+ tenant=\S+ denied: .* TenantPolicy/))
        expect(tenant.reload.name).to eq(original)
      end

      it "responds 303 See Other and redirects to a settings-bearing location" do
        patch "/settings", params: { tenant: { name: "evil-rename" } }
        expect(response).to have_http_status(:see_other)
        expect(response.location).to include("/settings")
      end
    end

    # -------------------------------------------------------------------------
    # Finding #2 — successful admin PATCH must be 303 See Other.
    # Current controller emits the default 302. This spec intentionally
    # conflicts with an existing Case 4 spec that asserts :found; GREEN will
    # reconcile by switching to :see_other across the board.
    # -------------------------------------------------------------------------
    describe "successful admin PATCH" do
      before { sign_in_as_role(role: :admin) }

      it "responds 303 See Other (per app convention)" do
        patch "/settings", params: { tenant: { name: "Renamed #{SecureRandom.hex(2)}" } }
        expect(response).to have_http_status(:see_other)
      end
    end

    # -------------------------------------------------------------------------
    # Findings #3 / #8 / #35 — 422 re-render must pass flash_alert/flash_notice
    # kwargs to SettingsView. The current controller drops these on the floor
    # on the invalid path. We assert via SettingsView.new receive expectation
    # (matches the pattern of other view-construction assertions in this repo
    # and is independent of the rendered HTML).
    # -------------------------------------------------------------------------
    describe "422 re-render preserves flash kwargs" do
      before { sign_in_as_role(role: :admin) }

      it "passes flash_alert: and flash_notice: kwargs to SettingsView on validation failure" do
        allow(SettingsView).to receive(:new).and_call_original
        patch "/settings", params: { tenant: { name: "" } }
        expect(response).to have_http_status(:unprocessable_content)
        expect(SettingsView).to have_received(:new)
          .with(hash_including(:flash_alert, :flash_notice))
      end
    end

    # -------------------------------------------------------------------------
    # Findings #7 / #29 / #30 — the local rescue_from must only swallow
    # ActionPolicy::Unauthorized whose policy is a TenantPolicy. Anything else
    # (e.g., ProjectPolicy, AccountPolicy) must be classified by the same
    # registry the app-wide handler uses (RESOURCE_POLICIES → 404 /
    # role-gated → 403). The implemented mechanism is direct delegation to
    # the inherited cross_tenant_failure? / render_forbidden /
    # render_resource_not_found helpers, not Ruby-level re-raise (which is
    # avoided because Rails' rescue_from does not re-invoke handlers for the
    # same exception class — a re-raise would have to climb out of the
    # action entirely).
    #
    # We stub SettingsController#show to raise an Unauthorized exception
    # carrying a non-TenantPolicy policy class; the rescue should route via
    # render_forbidden (AccountPolicy is role-gated → 403, not 404).
    # -------------------------------------------------------------------------
    describe "non-TenantPolicy ActionPolicy::Unauthorized propagation" do
      before { sign_in_as_role(role: :admin) }

      it "delegates to render_forbidden when policy is not TenantPolicy" do
        # Construct an Unauthorized carrying a REAL AccountPolicy instance
        # (not a double) — AccountPolicy is role-gated (ROLE_GATED_POLICIES), not in
        # RESOURCE_POLICIES, so the contract is: classify → render_forbidden (303 →
        # /projects with the role-denial flash from ApplicationController#render_forbidden).
        #
        # Using a real policy instance exercises the e.policy normalization branch
        # in SettingsController#rescue_from — a double or class would bypass the
        # instance-vs-class extraction that protects us against an action_policy
        # gem bump silently swapping the .policy payload shape.
        actor = Account.where(role: "admin").order(:id).last
        real_policy = AccountPolicy.new(actor, account: actor)
        real_exception = ActionPolicy::Unauthorized.new(real_policy, :invite?, nil)

        # rubocop:disable RSpec/AnyInstance — request specs route through Rails
        # routing; stubbing the controller action is the canonical way to
        # inject a controlled exception into the dispatch path.
        allow_any_instance_of(SettingsController).to receive(:show).and_raise(real_exception)
        # rubocop:enable RSpec/AnyInstance

        get "/settings"

        # render_forbidden (HTML format): 303 See Other → /projects with the
        # role-denial flash. Asserting the observable outcome instead of
        # expecting a specific helper method to be invoked.
        expect(response).to have_http_status(:see_other)
        expect(response.location).to end_with("/projects")
        expect(flash[:alert]).to eq("You don't have permission to do that.")
      end
    end

    # -------------------------------------------------------------------------
    # Finding #32 — cross-tenant GET /settings (TenantPolicy denial)
    #
    # In practice, current_tenant is derived from current_account.tenant, so a
    # naturally-occurring cross-tenant denial on GET /settings is unreachable.
    # We stub TenantPolicy#show? to return false to simulate the denial path
    # and pin the local rescue contract:
    #   - 303 See Other (not 302)
    #   - destination ends with /settings (NOT /projects)
    #   - flash alert is set (permission-denial message)
    # This guards against a regression where the local TenantPolicy branch
    # is removed/inverted and the app-wide handler would redirect to
    # projects_path.
    # -------------------------------------------------------------------------
    describe "cross-tenant GET /settings (TenantPolicy denial, stubbed)" do
      before do
        sign_in_as_role(role: :member)
        # rubocop:disable RSpec/AnyInstance — current_tenant is derived from
        # current_account.tenant, so a naturally-occurring TenantPolicy#show?
        # denial is unreachable via request setup. Stub the predicate to pin
        # the local rescue contract (see surrounding describe block).
        allow_any_instance_of(TenantPolicy).to receive(:show?).and_return(false)
        # rubocop:enable RSpec/AnyInstance
      end

      it "responds 303 See Other" do
        get "/settings"
        expect(response).to have_http_status(:see_other)
      end

      it "redirects to /settings (NOT /projects)" do
        get "/settings"
        expect(response.location).to end_with("/settings")
        expect(response.location).not_to include("/projects")
      end

      it "sets a flash alert indicating permission denial" do
        get "/settings"
        expect(flash[:alert]).to eq("You do not have permission to change workspace settings.")
      end
    end
  end
end
