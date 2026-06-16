# frozen_string_literal: true

require "rails_helper"

# Invites request spec.
#
# Routes (config/routes.rb):
#   scope "/settings" do
#     resources :invites, only: [:new, :create, :index]
#   end
#
# Authorization:
#   - InvitePolicy is ROLE_GATED — member denial → 403, not 404.
#   - Unauthenticated → rodauth bounce to /login (302).
RSpec.describe "Invites requests", type: :request do
  include FinchTenantSetup

  let(:finch_tenant) { Tenant.find_by!(slug: Tenant::FINCH_SLUG) }
  let(:admin_password) { "admin-pw-#{SecureRandom.hex(4)}" }
  let(:member_password) { "member-pw-#{SecureRandom.hex(4)}" }
  let(:admin_email)  { "admin-#{SecureRandom.hex(4)}@finch.local" }
  let(:member_email) { "member-#{SecureRandom.hex(4)}@finch.local" }

  let(:admin_account) do
    ActsAsTenant.without_tenant do
      Account.create!(
        email: admin_email,
        tenant: finch_tenant,
        status: :verified,
        role: :admin
      ).tap { |a| a.set_password(admin_password) }.tap(&:save!)
    end
  end

  let(:member_account) do
    ActsAsTenant.without_tenant do
      Account.create!(
        email: member_email,
        tenant: finch_tenant,
        status: :verified,
        role: :member
      ).tap { |a| a.set_password(member_password) }.tap(&:save!)
    end
  end

  # rodauth login helper that doesn't depend on the seeded operator account.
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

  describe "GET /settings/invites/new" do
    context "when admin" do
      before do
        admin_account
        login_as(email: admin_email, password: admin_password)
      end

      it "responds 200" do
        get "/settings/invites/new"
        expect(response).to have_http_status(:ok)
      end

      it "renders an email input (name='invite[email]')" do
        get "/settings/invites/new"
        expect(response.body).to include('name="invite[email]"')
      end
    end

    context "when member" do
      before do
        member_account
        login_as(email: member_email, password: member_password)
      end

      it "responds 403 (role-gated denial, not cross-tenant)" do
        get "/settings/invites/new"
        # ROLE_GATED_POLICIES → 403 forbidden render path. The HTML branch
        # in render_forbidden redirects to /projects with :see_other; JSON
        # branch returns 403. We assert via the JSON Accept header to pin
        # the canonical 403 status.
        get "/settings/invites/new", headers: { "Accept" => "application/json" }
        expect(response).to have_http_status(:forbidden)
      end
    end

    context "when unauthenticated" do
      it "redirects to /login" do
        get "/settings/invites/new"
        expect(response).to have_http_status(:found)
        expect(response.location.to_s).to include("/login")
      end
    end
  end

  describe "POST /settings/invites" do
    context "when admin with valid params" do
      before do
        admin_account
        login_as(email: admin_email, password: admin_password)
      end

      it "responds 200 and exposes an accept URL the admin can copy" do
        expect {
          post "/settings/invites", params: { invite: { email: "new-hire@finch.local", role: "member" } }
        }.to change(Invite, :count).by(1)
        expect(response).to have_http_status(:ok)
        expect(response.body).to match(%r{/invites/[A-Za-z0-9_-]+/[A-Za-z0-9_-]{43}/accept})
      end

      it "persists token_digest equal to SHA256 of the token surfaced in the response" do
        post "/settings/invites", params: { invite: { email: "new-hire@finch.local", role: "member" } }
        token = response.body[%r{/invites/[A-Za-z0-9_-]+/([A-Za-z0-9_-]{43})/accept}, 1]
        expect(token).not_to be_nil, "expected an accept URL with a token in the response body"
        invite = Invite.order(:created_at).last
        expect(invite.token_digest).to eq(Digest::SHA256.hexdigest(token))
      end

      # C19-IssuedNoStore: the issued response embeds the one-time invite token
      # in the rendered HTML (accept URL). Without explicit caching/referrer
      # controls, the credential can leak via HTTP intermediaries, browser
      # bfcache, "Save As...", or Referer headers on outbound link clicks.
      it "sets Cache-Control: no-store on the issued response" do
        post "/settings/invites", params: { invite: { email: "new-hire@finch.local", role: "member" } }
        expect(response).to have_http_status(:ok)
        expect(response.headers["Cache-Control"].to_s).to include("no-store")
      end

      it "sets Pragma: no-cache on the issued response" do
        post "/settings/invites", params: { invite: { email: "new-hire@finch.local", role: "member" } }
        expect(response).to have_http_status(:ok)
        expect(response.headers["Pragma"]).to eq("no-cache")
      end

      it "sets Referrer-Policy: no-referrer on the issued response" do
        post "/settings/invites", params: { invite: { email: "new-hire@finch.local", role: "member" } }
        expect(response).to have_http_status(:ok)
        expect(response.headers["Referrer-Policy"]).to eq("no-referrer")
      end
    end

    context "when admin with an invalid email" do
      before do
        admin_account
        login_as(email: admin_email, password: admin_password)
      end

      it "responds 422 and does not persist an invite" do
        expect {
          post "/settings/invites", params: { invite: { email: "not-an-email", role: "member" } }
        }.not_to change(Invite, :count)
        expect(response).to have_http_status(:unprocessable_content)
      end
    end

    context "when admin with a blank role" do
      before do
        admin_account
        login_as(email: admin_email, password: admin_password)
      end

      it "responds 422 and does not persist an invite" do
        expect {
          post "/settings/invites", params: { invite: { email: "valid@x.com", role: "" } }
        }.not_to change(Invite, :count)
        expect(response).to have_http_status(:unprocessable_content)
      end
    end

    context "when admin with an invalid role value" do
      before do
        admin_account
        login_as(email: admin_email, password: admin_password)
      end

      it "responds 422 and does not persist an invite" do
        expect {
          post "/settings/invites", params: { invite: { email: "valid@x.com", role: "godking" } }
        }.not_to change(Invite, :count)
        expect(response).to have_http_status(:unprocessable_content)
      end
    end

    context "when admin submits own email (case variant)" do
      before do
        admin_account
        login_as(email: admin_email, password: admin_password)
      end

      it "responds 422 and does not persist an invite" do
        expect {
          post "/settings/invites", params: { invite: { email: admin_email.upcase, role: "member" } }
        }.not_to change(Invite, :count)
        expect(response).to have_http_status(:unprocessable_content)
      end

      # R2C1 #1: pin the body-level message on self-invite. Round-1's status-only
      # assertion passed against Rails' default 422 error page (which happens
      # to embed the exception message as substring) — that's not a contract we
      # want. The controller must rescue ActiveRecord::RecordInvalid and
      # re-render the form so the validator's own message reaches the user.
      #
      # The dev-mode diagnostic page also contains "cannot be your own address"
      # in its embedded exception script tag, so the body-substring check alone
      # is insufficient. We additionally assert the response is NOT the Rails
      # ExceptionWrapper diagnostic page (which is what currently renders).
      it "renders the validator's 'cannot be your own address' message in the form re-render" do
        post "/settings/invites", params: { invite: { email: admin_email.upcase, role: "member" } }
        expect(response).to have_http_status(:unprocessable_content)
        expect(response.body).to include("cannot be your own address")
        expect(response.body).not_to include("Action Controller: Exception caught")
      end

      # R2C1 #2: confirm we re-render the InviteForm (not the Rails error page)
      # by checking the form's email input element with its expected name attr
      # AND the user's submitted value preserved for round-trip.
      it "re-renders the InviteForm with the submitted email value round-tripped" do
        post "/settings/invites", params: { invite: { email: admin_email.upcase, role: "member" } }
        expect(response).to have_http_status(:unprocessable_content)
        expect(response.body).to include('name="invite[email]"')
        expect(response.body).to include(%(value="#{admin_email.upcase}"))
      end
    end

    # R2C1 #3: pending-uniqueness path (C12 validator). Issue one invite, then
    # POST a duplicate — controller must rescue RecordInvalid from the model
    # validator and re-render the form with the validator's :taken message.
    context "when admin submits a duplicate pending email" do
      before do
        admin_account
        login_as(email: admin_email, password: admin_password)
        ActsAsTenant.with_tenant(finch_tenant) do
          create(:invite, tenant: finch_tenant, invited_by: admin_account, email: "dup@finch.local")
        end
      end

      it "responds 422 and does not persist a second invite" do
        expect {
          post "/settings/invites", params: { invite: { email: "dup@finch.local", role: "member" } }
        }.not_to change(Invite, :count)
        expect(response).to have_http_status(:unprocessable_content)
      end

      it "renders the uniqueness validator's :taken message in the form re-render" do
        post "/settings/invites", params: { invite: { email: "dup@finch.local", role: "member" } }
        expect(response).to have_http_status(:unprocessable_content)
        # Rails' default :taken translation is "has already been taken".
        expect(response.body).to include("has already been taken")
        # And it must be a form re-render, not the Rails ExceptionWrapper page.
        expect(response.body).not_to include("Action Controller: Exception caught")
      end

      it "re-renders the InviteForm with the submitted email value round-tripped" do
        post "/settings/invites", params: { invite: { email: "dup@finch.local", role: "member" } }
        expect(response.body).to include('name="invite[email]"')
        expect(response.body).to include(%(value="dup@finch.local"))
      end

      # R2C1 #6 (guard, expected PASS): case-insensitive uniqueness must keep
      # working when the implementation drops `case_sensitive: false` from the
      # validator (citext does the work). Submit a case-variant of an existing
      # pending email and assert the validator still rejects.
      it "rejects a case-variant of an existing pending email (citext guard)" do
        expect {
          post "/settings/invites", params: { invite: { email: "DUP@finch.local", role: "member" } }
        }.not_to change(Invite, :count)
        expect(response).to have_http_status(:unprocessable_content)
      end
    end

    context "when member" do
      before do
        member_account
        login_as(email: member_email, password: member_password)
      end

      it "responds 403 and does not persist an invite" do
        expect {
          post "/settings/invites",
               params: { invite: { email: "new-hire@finch.local", role: "member" } },
               headers: { "Accept" => "application/json" }
        }.not_to change(Invite, :count)
        expect(response).to have_http_status(:forbidden)
      end
    end

    # C22 #47: unauthenticated must bounce to /login and not create an invite.
    context "when unauthenticated" do
      it "redirects to /login and does not create an invite" do
        expect {
          post "/settings/invites", params: { invite: { email: "new-hire@finch.local", role: "member" } }
        }.not_to change(Invite, :count)
        expect(response).to have_http_status(:found)
        expect(response.location.to_s).to include("/login")
      end
    end
  end

  describe "GET /settings/invites" do
    # C22 #48: unauthenticated index must bounce to /login.
    context "when unauthenticated" do
      it "redirects to /login" do
        get "/settings/invites"
        expect(response).to have_http_status(:found)
        expect(response.location.to_s).to include("/login")
      end
    end

    context "when admin" do
      before do
        admin_account
        login_as(email: admin_email, password: admin_password)
      end

      let!(:pending_invite) do
        ActsAsTenant.with_tenant(finch_tenant) do
          create(:invite, tenant: finch_tenant, invited_by: admin_account, email: "pending-#{SecureRandom.hex(4)}@finch.local")
        end
      end

      it "responds 200" do
        get "/settings/invites"
        expect(response).to have_http_status(:ok)
      end

      it "lists the pending invite by email" do
        get "/settings/invites"
        expect(response.body).to include(pending_invite.email)
      end

      it "does NOT include any raw token in the response body" do
        # The index view should display digests/metadata only; raw tokens
        # exist only in the issued response right after POST. Assert the
        # digest itself doesn't leak either — that would let a reader
        # invert it via collision-checking known tokens.
        get "/settings/invites"
        expect(response.body).not_to include(pending_invite.token_digest)
      end
    end

    context "when member" do
      before do
        member_account
        login_as(email: member_email, password: member_password)
      end

      it "responds 403" do
        get "/settings/invites", headers: { "Accept" => "application/json" }
        expect(response).to have_http_status(:forbidden)
      end
    end

    # C22 #55: when an invite's inviter has been deleted (FK nullified per
    # on_delete: :nullify), the index view falls back to a literal "deleted"
    # string in the Issued-by column rather than raising NoMethodError.
    context "when an invite has invited_by_id: nil (inviter deleted)" do
      before do
        admin_account
        login_as(email: admin_email, password: admin_password)
      end

      it "renders 'deleted' in the issued-by column and does not raise" do
        invite = ActsAsTenant.with_tenant(finch_tenant) do
          create(:invite, tenant: finch_tenant, invited_by: admin_account, email: "orphan-#{SecureRandom.hex(4)}@finch.local")
        end
        # Bypass model validation (C18 inviter_tenant_match runs on validate; we
        # need a persisted row with a literally-NULL invited_by_id). update_columns
        # writes directly via UPDATE bypassing callbacks/validations.
        invite.update_columns(invited_by_id: nil)

        get "/settings/invites"
        expect(response).to have_http_status(:ok)
        expect(response.body).to include("deleted")
      end
    end
  end
end
