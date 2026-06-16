# frozen_string_literal: true

require "rails_helper"

capybara_available = begin
  require "capybara"
  true
rescue Gem::LoadError, LoadError
  false
end

unless capybara_available
  RSpec.describe "Invite acceptance flow (SKIPPED: capybara not bundled)", type: :unit do
    it "is skipped because capybara is not in the Gemfile" do
      skip "capybara is not in the Gemfile"
    end
  end
else
  RSpec.describe "Invite acceptance flow", type: :system do
    include BrainStub
    include FinchTenantSetup

    let(:finch_tenant) { Tenant.find_by!(slug: Tenant::FINCH_SLUG) }
    let(:admin_email) { "admin-acceptance-test-#{SecureRandom.hex(4)}@finch.local" }
    let(:admin_password) { "admin-acceptance-password" }
    let(:invitee_password) { "Str0ng-Invitee-P@ss!" }

    def create_admin
      ActsAsTenant.without_tenant do
        Account.find_or_create_by!(email: admin_email, tenant_id: finch_tenant.id) do |a|
          a.status = :verified
          a.role   = :admin
          a.tenant = finch_tenant
          a.set_password(admin_password)
        end.tap do |a|
          a.update_columns(
            status: Account.statuses[:verified],
            role: Account.roles[:admin]
          )
        end
      end
    end

    describe "happy path — invitee accepts an invite" do
      let(:admin) { create_admin }
      let(:invitee_email) { "invitee-system-#{SecureRandom.hex(4)}@finch.local" }

      let(:issued) do
        ActsAsTenant.with_tenant(finch_tenant) do
          InviteService.create_invite(
            tenant: finch_tenant,
            inviter: admin,
            email: invitee_email,
            role: :member
          )
        end
      end

      let(:raw_token) { issued.raw_token }
      let(:accept_url) { "/invites/#{finch_tenant.slug}/#{raw_token}/accept" }

      it "invitee can complete registration and land on the authenticated root" do
        stub_brain_list_projects(returning: [])

        # Ensure admin and invite exist before visiting the page.
        admin
        issued

        visit accept_url

        # Form must show the invitee's email in a readonly field.
        expect(page).to have_field("account_email", with: invitee_email, disabled: true)
          .or(have_css("input[readonly][value='#{invitee_email}']"))

        # Tenant name must be visible somewhere on the page.
        expect(page).to have_text(finch_tenant.name)

        # "Accept invitation" button must be present.
        expect(page).to have_button("Accept invitation")

        # Fill in password fields and submit.
        fill_in "account_password", with: invitee_password
        fill_in "account_password_confirmation", with: invitee_password
        click_button "Accept invitation"

        # After submission the invitee should be redirected and end up authenticated.
        # Root redirects to /projects; assert we land somewhere authenticated.
        expect(page).to have_current_path(%r{\A(/projects|/)\z}, wait: 5)

        # A user-menu element or account email in the header signals authenticated state.
        expect(page).to have_css(
          '[data-testid="account-email"], [data-testid="user-menu"], header [class*="account"]',
          wait: 5
        )
      end
    end
  end
end
