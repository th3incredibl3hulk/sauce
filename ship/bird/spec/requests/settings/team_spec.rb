# frozen_string_literal: true

require "rails_helper"

# Settings::TeamController#show — admin-only team-management page.
#
# Routes (config/routes.rb):
#   scope "/settings" do
#     resource :team, only: [:show], controller: "settings/team"
#   end
#
# Authorization: AccountPolicy#index? (admin true, member false). Member denial
# routes through ApplicationController#render_forbidden (HTML → /projects 303 +
# flash alert). Unauthenticated → rodauth bounces to /login (302).
RSpec.describe "Settings::Team requests", type: :request do
  include FinchTenantSetup

  let(:finch_tenant) { Tenant.find_by!(slug: Tenant::FINCH_SLUG) }
  let(:admin_password)  { "admin-pw-#{SecureRandom.hex(4)}" }
  let(:member_password) { "member-pw-#{SecureRandom.hex(4)}" }
  let(:admin_email)     { "admin-#{SecureRandom.hex(4)}@finch.local" }
  let(:member_email)    { "member-#{SecureRandom.hex(4)}@finch.local" }

  let(:admin_account) do
    create_admin(email: admin_email, password: admin_password)
  end

  let(:member_account) do
    create_member(email: member_email, password: member_password)
  end

  def login_as(email:, password:)
    saved_csrf = ActionController::Base.allow_forgery_protection
    begin
      ActionController::Base.allow_forgery_protection = false
      post "/login", params: { login: email, password: password }
    ensure
      ActionController::Base.allow_forgery_protection = saved_csrf
    end
    expect(response).to have_http_status(:found)
  end

  describe "GET /settings/team" do
    context "when admin" do
      before do
        admin_account
        login_as(email: admin_email, password: admin_password)
      end

      it "responds 200" do
        get "/settings/team"
        expect(response).to have_http_status(:ok)
      end

      it "renders the team page heading" do
        get "/settings/team"
        # Pentagram editorial: eyebrow "Workspace" + h1 "Team".
        expect(response.body).to include("Team")
      end

      it "lists the current admin in the member list" do
        get "/settings/team"
        # The admin's own email must appear somewhere in the rendered body.
        expect(response.body).to include(admin_email)
      end

      it "lists pending invites for the tenant" do
        pending_email = "pending-#{SecureRandom.hex(4)}@finch.local"
        ActsAsTenant.with_tenant(finch_tenant) do
          create(:invite, tenant: finch_tenant, invited_by: admin_account, email: pending_email)
        end
        get "/settings/team"
        expect(response.body).to include(pending_email)
      end

      it "does NOT list invites that have already been accepted" do
        accepted_email = "accepted-#{SecureRandom.hex(4)}@finch.local"
        ActsAsTenant.with_tenant(finch_tenant) do
          create(:invite, :accepted, tenant: finch_tenant, invited_by: admin_account, email: accepted_email)
        end
        get "/settings/team"
        expect(response.body).not_to include(accepted_email)
      end

      it "does NOT show pending invites from a different tenant" do
        foreign_tenant = ActsAsTenant.without_tenant { create(:tenant) }
        foreign_actor  = ActsAsTenant.without_tenant { create(:account, tenant: foreign_tenant, role: :admin) }
        foreign_email  = "foreign-invite-#{SecureRandom.hex(4)}@other.local"
        ActsAsTenant.without_tenant do
          create(:invite, tenant: foreign_tenant, invited_by: foreign_actor, email: foreign_email)
        end
        get "/settings/team"
        expect(response.body).not_to include(foreign_email)
      end
    end

    context "when member (sauce-x9y0 — read-only roster access)" do
      before do
        member_account
        login_as(email: member_email, password: member_password)
      end

      it "responds 200 (members can view the roster)" do
        get "/settings/team"
        expect(response).to have_http_status(:ok)
      end

      it "lists the current member in the roster" do
        get "/settings/team"
        expect(response.body).to include(member_email)
      end

      it "does NOT render the invite form heading" do
        get "/settings/team"
        expect(response.body).not_to include("Invite a teammate")
      end

      it "does NOT render the Pending invites section heading" do
        get "/settings/team"
        expect(response.body).not_to include("Pending invites")
      end

      # Mutation guard: the controller must short-circuit the pending_invites
      # query for non-admins — never touch Tenant#invites. This pins the
      # controller-level guard independently of the view-level `if @admin`
      # gate (defense in depth: either gate alone would mask a regression in
      # the other). Counts Invite-table queries rather than stubbing.
      it "does NOT query the invites table at all for non-admins" do
        get "/settings/team"
        invite_queries = 0
        callback = ->(_n, _s, _f, _id, payload) {
          invite_queries += 1 if payload[:sql].to_s.match?(/\bFROM\s+"invites"/i)
        }
        ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
          get "/settings/team"
        end
        expect(response).to have_http_status(:ok)
        expect(invite_queries).to eq(0)
      end

      it "does NOT include cross-tenant members in the body" do
        foreign_tenant = ActsAsTenant.without_tenant { create(:tenant) }
        foreign_email  = "foreign-member-#{SecureRandom.hex(4)}@other.local"
        ActsAsTenant.without_tenant do
          create(:account, tenant: foreign_tenant, email: foreign_email, role: :member)
        end
        get "/settings/team"
        expect(response.body).not_to include(foreign_email)
      end
    end

    context "when unauthenticated" do
      it "redirects to /login (rodauth bounce)" do
        get "/settings/team"
        expect(response).to have_http_status(:found)
        expect(response.location.to_s).to include("/login")
      end
    end
  end
end
