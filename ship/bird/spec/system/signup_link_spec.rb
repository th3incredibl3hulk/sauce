# frozen_string_literal: true

require "rails_helper"

# Signup link system spec (Cuprite, end-to-end).
#
# Tests the full happy path for a seed-admin invite redemption:
#   1. Issue a signup link via direct DB insert (simulating the rake output).
#   2. Visit the accept URL.
#   3. Fill in password + confirmation → submit.
#   4. Land at /projects authenticated as admin.
#
# Route `accept_signup_url` / SignupController do NOT exist until Phase 2.D GREEN.
# This spec is RED until then.
#
# Design note — why finch_tenant instead of a random custom tenant:
#   stub_brain_list_projects uses DEFAULT_TENANT_ID (the seeded finch tenant's
#   UUID) as the X-Finch-Tenant header value. A custom random tenant produces
#   a different tenant_id, causing WebMock not to match the stub and raising
#   a "real HTTP connections are disabled" error after the POST redirects to
#   /projects. Using the finch tenant (id == DEFAULT_TENANT_ID) keeps the stub
#   in sync without modifying production helpers.

capybara_available = begin
  require "capybara"
  true
rescue Gem::LoadError, LoadError
  false
end

unless capybara_available
  RSpec.describe "Signup link redemption (SKIPPED: capybara not bundled)", type: :unit do
    it "is skipped because capybara is not in the Gemfile" do
      skip "capybara is not in the Gemfile"
    end
  end
else
  RSpec.describe "Signup link redemption", type: :system do
    include BrainStub
    include FinchTenantSetup

    let(:finch_tenant)   { Tenant.find_by!(slug: Tenant::FINCH_SLUG) }
    let(:admin_email)    { "admin-e2e-#{SecureRandom.hex(4)}@finch.local" }
    let(:admin_password) { "Str0ng-E2E-P@ssword!" }
    let(:raw_token)      { SecureRandom.urlsafe_base64(32) }
    let(:token_digest)   { Digest::SHA256.hexdigest(raw_token) }

    let(:invite) do
      t = finch_tenant
      ActsAsTenant.without_tenant do
        conn = ActiveRecord::Base.connection
        tid = t.id.to_s
        conn.execute("SELECT set_config('app.tenant_id', #{conn.quote(tid)}, false)")
        conn.instance_variable_set(:@bird_guc_last_tenant_id, tid)

        Invite.create!(
          tenant:       t,
          invited_by:   nil,
          email:        admin_email,
          role:         :admin,
          seed_admin:   true,
          token_digest: token_digest,
          expires_at:   7.days.from_now
        )
      end
    end

    # The URL that will be printed by the rake task and sent to the operator.
    # This is the shape Phase 2.D GREEN will register as `accept_signup_path`.
    let(:accept_url) { "/signup/#{finch_tenant.slug}/#{raw_token}" }

    describe "happy path — admin redeems a signup link" do
      it "admin can complete registration and land on the authenticated projects page" do
        stub_brain_list_projects(returning: [])

        # Ensure tenant + invite rows exist before visiting.
        invite

        visit accept_url

        # Form must show the tenant/workspace name.
        expect(page).to have_text(finch_tenant.name)

        # Admin email must be visible (read-only / static display).
        expect(page).to have_text(admin_email)

        # Password fields must be present.
        expect(page).to have_field("account_password")
        expect(page).to have_field("account_password_confirmation")

        # Fill in and submit.
        fill_in "account_password",              with: admin_password
        fill_in "account_password_confirmation", with: admin_password
        click_button "Create account"

        # After submission the admin should be redirected to /projects.
        expect(page).to have_current_path(%r{\A(/projects|/)\z}, wait: 5)

        # Authenticated UI signal.
        expect(page).to have_css(
          '[data-testid="account-email"], [data-testid="user-menu"], header [class*="account"]',
          wait: 5
        )

        # Database postconditions:
        # 1. Exactly one Account exists for this invite email with role: :admin.
        #    Use find_by on email — accounts.id is bigint (Rodauth convention,
        #    no created_at column), and there may be other accounts in the finch
        #    tenant from other specs; scoping by email is unambiguous.
        account = ActsAsTenant.without_tenant { Account.find_by(email: admin_email) }
        expect(account).not_to be_nil
        expect(account.role).to eq("admin")
        expect(account.status).to eq("verified")
        expect(account.email).to eq(admin_email)

        # 2. The invite is marked accepted.
        conn = ActiveRecord::Base.connection
        conn.execute(
          "SELECT set_config('app.tenant_id', #{conn.quote(finch_tenant.id.to_s)}, false)"
        )
        conn.instance_variable_set(:@bird_guc_last_tenant_id, finch_tenant.id.to_s)
        reloaded_invite = Invite.unscoped.find(invite.id)
        expect(reloaded_invite.accepted_at).not_to be_nil
      end
    end
  end
end
