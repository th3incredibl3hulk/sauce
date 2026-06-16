# frozen_string_literal: true

require "rails_helper"

# Settings::TeamInvitesController — invite create/destroy from the team page.
#
# Routes (config/routes.rb):
#   scope "/settings" do
#     resources :team_invites, only: [:create, :destroy], controller: "settings/team_invites"
#   end
#
# Contract (sauce-f8xj plan §"Turbo Stream pattern"):
#   - create success → turbo_stream APPEND on #team_invites_list with the new
#     invite row (containing the accept URL block inline).
#   - create 422 (duplicate / invalid) → turbo_stream REPLACE on #team-invite-form.
#   - destroy success → turbo_stream REMOVE #team_invite_<id>.
#   - destroy on already-deleted id (404) → idempotent turbo_stream REMOVE head :ok.
#   - All actions admin-only (InvitePolicy#create? + new InvitePolicy#destroy?).
RSpec.describe "Settings::TeamInvites requests", type: :request do
  include FinchTenantSetup

  let(:finch_tenant) { Tenant.find_by!(slug: Tenant::FINCH_SLUG) }
  let(:admin_password)  { "admin-pw-#{SecureRandom.hex(4)}" }
  let(:member_password) { "member-pw-#{SecureRandom.hex(4)}" }
  let(:admin_email)     { "admin-#{SecureRandom.hex(4)}@finch.local" }
  let(:member_email)    { "member-#{SecureRandom.hex(4)}@finch.local" }

  let(:admin_account)  { create_admin(email: admin_email, password: admin_password) }
  let(:member_account) { create_member(email: member_email, password: member_password) }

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

  # -----------------------------------------------------------------------
  # Finding #45: CSRF rescue. Settings::TeamInvitesController#rescue_from
  # ActionController::InvalidAuthenticityToken redirects to /settings/team
  # with flash[:alert] = SESSION_EXPIRED_MSG. With allow_forgery_protection
  # enabled and no token, the protect_from_forgery middleware raises and
  # the rescue handler converts it into a friendly redirect.
  # -----------------------------------------------------------------------
  describe "CSRF rescue (POST without a valid token)" do
    before do
      admin_account
      login_as(email: admin_email, password: admin_password)
    end

    around do |example|
      saved = ActionController::Base.allow_forgery_protection
      ActionController::Base.allow_forgery_protection = true
      example.run
    ensure
      ActionController::Base.allow_forgery_protection = saved
    end

    it "redirects to /settings/team with a flash[:alert]" do
      post "/settings/team_invites",
           params: { invite: { email: "csrf-#{SecureRandom.hex(4)}@finch.local", role: "member" } }
      expect(response).to have_http_status(:found)
      expect(response.location.to_s).to include("/settings/team")
      expect(flash[:alert]).to be_present
    end

    it "does NOT persist an invite when the CSRF token is missing" do
      expect {
        post "/settings/team_invites",
             params: { invite: { email: "csrf2-#{SecureRandom.hex(4)}@finch.local", role: "member" } }
      }.not_to change(Invite, :count)
    end
  end

  # -----------------------------------------------------------------------
  # POST /settings/team_invites
  # -----------------------------------------------------------------------
  describe "POST /settings/team_invites" do
    context "when admin with a new email" do
      before do
        admin_account
        login_as(email: admin_email, password: admin_password)
      end

      it "responds 200 (turbo_stream append)" do
        post "/settings/team_invites",
             params: { invite: { email: "new-hire-#{SecureRandom.hex(4)}@finch.local", role: "member" } },
             headers: { "Accept" => "text/vnd.turbo-stream.html" }
        expect(response).to have_http_status(:ok)
      end

      it "persists the invite" do
        expect {
          post "/settings/team_invites",
               params: { invite: { email: "new-hire-#{SecureRandom.hex(4)}@finch.local", role: "member" } },
               headers: { "Accept" => "text/vnd.turbo-stream.html" }
        }.to change(Invite, :count).by(1)
      end

      it "renders a turbo-stream append action targeting #team_invites_list" do
        post "/settings/team_invites",
             params: { invite: { email: "new-hire-#{SecureRandom.hex(4)}@finch.local", role: "member" } },
             headers: { "Accept" => "text/vnd.turbo-stream.html" }
        expect(response.body).to include("turbo-stream")
        expect(response.body).to include(%(action="append"))
        expect(response.body).to include("team_invites_list")
      end

      it "embeds the accept URL inline on the new row" do
        post "/settings/team_invites",
             params: { invite: { email: "new-hire-#{SecureRandom.hex(4)}@finch.local", role: "member" } },
             headers: { "Accept" => "text/vnd.turbo-stream.html" }
        expect(response.body).to match(%r{/invites/[A-Za-z0-9_-]+/[A-Za-z0-9_-]{43}/accept})
      end
    end

    # ---------------------------------------------------------------------
    # Finding #48: create success must surface a user-visible flash notice
    # ("Invite sent" or equivalent) in the response. The TeamView accepts
    # `flash_notice:` but the controller never sets flash[:notice] AND the
    # view never renders the notice slot. Drive via response body so either
    # an inline turbo_stream notice or a redirect-with-flash GET satisfies.
    # ---------------------------------------------------------------------
    context "when admin successfully creates an invite (flash notice contract)" do
      before do
        admin_account
        login_as(email: admin_email, password: admin_password)
      end

      it "renders a user-visible 'Invite sent' notice in the response body" do
        post "/settings/team_invites",
             params: { invite: { email: "new-hire-#{SecureRandom.hex(4)}@finch.local", role: "member" } },
             headers: { "Accept" => "text/vnd.turbo-stream.html" }
        expect(response.body).to match(/invite sent/i)
      end
    end

    # ---------------------------------------------------------------------
    # Finding #38 (lower priority): create must NOT include a
    # `turbo_stream.remove("team_invites_empty")` action when the empty
    # state was already removed by a prior create. We capture the broader
    # invariant: when there are ALREADY pending invites at request time,
    # the response should not bother re-removing the empty-state frame.
    # ---------------------------------------------------------------------
    context "when admin creates an invite while other invites are already pending" do
      before do
        admin_account
        ActsAsTenant.with_tenant(finch_tenant) do
          create(:invite, tenant: finch_tenant, invited_by: admin_account)
        end
        login_as(email: admin_email, password: admin_password)
      end

      it "does NOT emit a turbo-stream remove targeting #team_invites_empty" do
        post "/settings/team_invites",
             params: { invite: { email: "second-#{SecureRandom.hex(4)}@finch.local", role: "member" } },
             headers: { "Accept" => "text/vnd.turbo-stream.html" }
        # If a remove action is present, it must NOT target team_invites_empty.
        # We assert the joint condition: no remove+empty pairing in the body.
        expect(response.body).not_to match(/action="remove"[^>]*team_invites_empty|team_invites_empty[^>]*action="remove"/)
        # And the simpler invariant: the literal id should not appear under a
        # remove action — encoded as a target attribute on a turbo-stream tag.
        expect(response.body).not_to include(%(target="team_invites_empty"))
      end
    end

    # ---------------------------------------------------------------------
    # Mutation-by-imagination (M10): creating the FIRST pending invite while
    # an ACCEPTED invite already exists must still emit the empty-state
    # remove. The snapshot must scope by `.pending` (not `.count` over all
    # invite states), or the accepted invite would suppress the remove and
    # the user would see the new pending row appear *underneath* the stale
    # "No pending invites." copy.
    # ---------------------------------------------------------------------
    context "when admin creates the first pending invite while an accepted invite exists" do
      before do
        admin_account
        ActsAsTenant.with_tenant(finch_tenant) do
          create(:invite, :accepted, tenant: finch_tenant, invited_by: admin_account)
        end
        login_as(email: admin_email, password: admin_password)
      end

      it "emits a turbo-stream remove targeting #team_invites_empty" do
        post "/settings/team_invites",
             params: { invite: { email: "first-pending-#{SecureRandom.hex(4)}@finch.local", role: "member" } },
             headers: { "Accept" => "text/vnd.turbo-stream.html" }
        expect(response.body).to include(%(target="team_invites_empty"))
        expect(response.body).to match(/<turbo-stream\s+action="remove"[^>]*target="team_invites_empty"/)
      end
    end

    context "when admin submits a duplicate pending email" do
      before do
        admin_account
        login_as(email: admin_email, password: admin_password)
        ActsAsTenant.with_tenant(finch_tenant) do
          create(:invite, tenant: finch_tenant, invited_by: admin_account, email: "dup-team@finch.local")
        end
      end

      it "responds 422 (turbo_stream replace on the form)" do
        post "/settings/team_invites",
             params: { invite: { email: "dup-team@finch.local", role: "member" } },
             headers: { "Accept" => "text/vnd.turbo-stream.html" }
        expect(response).to have_http_status(:unprocessable_content)
      end

      it "does NOT persist a second invite" do
        expect {
          post "/settings/team_invites",
               params: { invite: { email: "dup-team@finch.local", role: "member" } },
               headers: { "Accept" => "text/vnd.turbo-stream.html" }
        }.not_to change(Invite, :count)
      end

      it "renders a turbo-stream replace action targeting #team-invite-form" do
        post "/settings/team_invites",
             params: { invite: { email: "dup-team@finch.local", role: "member" } },
             headers: { "Accept" => "text/vnd.turbo-stream.html" }
        expect(response.body).to include("turbo-stream")
        expect(response.body).to include(%(action="replace"))
        expect(response.body).to include("team-invite-form")
      end
    end

    context "when admin submits an invalid email format" do
      before do
        admin_account
        login_as(email: admin_email, password: admin_password)
      end

      it "responds 422 and does not persist" do
        expect {
          post "/settings/team_invites",
               params: { invite: { email: "not-an-email", role: "member" } },
               headers: { "Accept" => "text/vnd.turbo-stream.html" }
        }.not_to change(Invite, :count)
        expect(response).to have_http_status(:unprocessable_content)
      end
    end

    # ---------------------------------------------------------------------
    # Finding #44: InviteForm has `validates :role, inclusion: { in: Account.roles.keys }`.
    # An unknown role like "godking" must fail validation and re-render the
    # form (422) — not crash or silently default to "member".
    # ---------------------------------------------------------------------
    context "when admin submits an invalid role value" do
      before do
        admin_account
        login_as(email: admin_email, password: admin_password)
      end

      it "responds 422 and does not persist" do
        expect {
          post "/settings/team_invites",
               params: { invite: { email: "valid-#{SecureRandom.hex(4)}@finch.local", role: "godking" } },
               headers: { "Accept" => "text/vnd.turbo-stream.html" }
        }.not_to change(Invite, :count)
        expect(response).to have_http_status(:unprocessable_content)
      end

      it "re-renders the invite form via turbo-stream replace on #team-invite-form" do
        post "/settings/team_invites",
             params: { invite: { email: "valid-#{SecureRandom.hex(4)}@finch.local", role: "godking" } },
             headers: { "Accept" => "text/vnd.turbo-stream.html" }
        expect(response.body).to include("turbo-stream")
        expect(response.body).to include(%(action="replace"))
        expect(response.body).to include("team-invite-form")
      end
    end

    context "when actor is member" do
      before do
        admin_account # need at least one admin for tenant to be valid baseline
        member_account
        login_as(email: member_email, password: member_password)
      end

      it "responds 403 on JSON" do
        post "/settings/team_invites",
             params: { invite: { email: "new@finch.local", role: "member" } },
             headers: { "Accept" => "application/json" }
        expect(response).to have_http_status(:forbidden)
      end

      it "does NOT persist an invite" do
        expect {
          post "/settings/team_invites",
               params: { invite: { email: "new@finch.local", role: "member" } }
        }.not_to change(Invite, :count)
      end
    end
  end

  # -----------------------------------------------------------------------
  # DELETE /settings/team_invites/:id
  # -----------------------------------------------------------------------
  describe "DELETE /settings/team_invites/:id" do
    let(:pending_invite) do
      ActsAsTenant.with_tenant(finch_tenant) do
        create(:invite, tenant: finch_tenant, invited_by: admin_account)
      end
    end

    context "when admin revokes a pending invite" do
      before do
        admin_account
        pending_invite
        login_as(email: admin_email, password: admin_password)
      end

      it "responds 200 (turbo_stream)" do
        delete "/settings/team_invites/#{pending_invite.id}",
               headers: { "Accept" => "text/vnd.turbo-stream.html" }
        expect(response).to have_http_status(:ok)
      end

      it "destroys the invite" do
        id = pending_invite.id
        delete "/settings/team_invites/#{id}",
               headers: { "Accept" => "text/vnd.turbo-stream.html" }
        expect(Invite.where(id: id)).to be_empty
      end

      it "renders a turbo-stream remove targeting #team_invite_<id>" do
        id = pending_invite.id
        delete "/settings/team_invites/#{id}",
               headers: { "Accept" => "text/vnd.turbo-stream.html" }
        expect(response.body).to include("turbo-stream")
        expect(response.body).to include(%(action="remove"))
        expect(response.body).to include("team_invite_#{id}")
      end
    end

    context "when the invite id is already gone (idempotent stale-revoke)" do
      before do
        admin_account
        login_as(email: admin_email, password: admin_password)
      end

      it "responds 200 (idempotent — designer §10)" do
        delete "/settings/team_invites/00000000-0000-0000-0000-000000000000",
               headers: { "Accept" => "text/vnd.turbo-stream.html" }
        expect(response).to have_http_status(:ok)
      end

      it "still renders a turbo-stream remove targeting the requested id" do
        delete "/settings/team_invites/00000000-0000-0000-0000-000000000000",
               headers: { "Accept" => "text/vnd.turbo-stream.html" }
        expect(response.body).to include("turbo-stream")
        expect(response.body).to include(%(action="remove"))
        expect(response.body).to include("team_invite_00000000-0000-0000-0000-000000000000")
      end
    end

    context "when actor is member" do
      before do
        admin_account
        pending_invite
        member_account
        login_as(email: member_email, password: member_password)
      end

      it "responds 403 on JSON" do
        delete "/settings/team_invites/#{pending_invite.id}",
               headers: { "Accept" => "application/json" }
        expect(response).to have_http_status(:forbidden)
      end

      it "does NOT destroy the invite" do
        id = pending_invite.id
        delete "/settings/team_invites/#{id}"
        expect(Invite.where(id: id)).to exist
      end
    end

    # ---------------------------------------------------------------------
    # Finding #5 (RevokeGuard): destroy on an ACCEPTED invite must be a no-op
    # at the row level. The accepted invite represents a completed acceptance
    # — revoking it would corrupt audit history. Align with members#destroy
    # 404-class response on JSON.
    # ---------------------------------------------------------------------
    context "when admin tries to revoke an ALREADY-ACCEPTED invite" do
      let(:accepted_invite) do
        ActsAsTenant.with_tenant(finch_tenant) do
          create(:invite, :accepted, tenant: finch_tenant, invited_by: admin_account)
        end
      end

      before do
        admin_account
        accepted_invite
        login_as(email: admin_email, password: admin_password)
      end

      it "responds with 404-class status (consistent with members#destroy)" do
        delete "/settings/team_invites/#{accepted_invite.id}",
               headers: { "Accept" => "application/json" }
        expect(response).to have_http_status(:not_found)
      end

      it "does NOT destroy the accepted invite" do
        id = accepted_invite.id
        delete "/settings/team_invites/#{id}",
               headers: { "Accept" => "text/vnd.turbo-stream.html" }
        ActsAsTenant.with_tenant(finch_tenant) do
          expect(Invite.where(id: id)).to exist
        end
      end
    end

    # ---------------------------------------------------------------------
    # Finding #6: destroy on a non-existent id should be 404 (matches
    # members#destroy), NOT 200 with a stale turbo-stream remove. The
    # existing "idempotent stale-revoke" context above is wrong on the new
    # contract — but that context is left in place so the conflict is
    # explicit; it is expected to be revised by the GREEN phase to align.
    # ---------------------------------------------------------------------
    context "when the invite id does not exist (alignment with members#destroy)" do
      before do
        admin_account
        login_as(email: admin_email, password: admin_password)
      end

      it "responds 404 on JSON" do
        delete "/settings/team_invites/00000000-0000-0000-0000-000000000000",
               headers: { "Accept" => "application/json" }
        expect(response).to have_http_status(:not_found)
      end
    end

    # ---------------------------------------------------------------------
    # Finding #36: revoking the LAST pending invite must re-render the
    # `#team_invites_empty` empty-state element via turbo_stream so the
    # "No pending invites" copy reappears without a reload. The current
    # controller only emits a `remove` action; the empty-state stays hidden.
    # ---------------------------------------------------------------------
    context "when admin revokes the last pending invite" do
      let(:sole_pending_invite) do
        ActsAsTenant.with_tenant(finch_tenant) do
          create(:invite, tenant: finch_tenant, invited_by: admin_account)
        end
      end

      before do
        admin_account
        sole_pending_invite
        login_as(email: admin_email, password: admin_password)
      end

      it "renders a turbo-stream action that re-shows #team_invites_empty" do
        # Sanity: there is exactly one pending invite before the revoke.
        ActsAsTenant.with_tenant(finch_tenant) do
          expect(Invite.pending.count).to eq(1)
        end

        delete "/settings/team_invites/#{sole_pending_invite.id}",
               headers: { "Accept" => "text/vnd.turbo-stream.html" }

        expect(response).to have_http_status(:ok)
        expect(response.body).to include("turbo-stream")
        # The element id of the empty-state frame defined in TeamView.
        expect(response.body).to include("team_invites_empty")
        # The actual user-visible empty-state copy must be present so the
        # user sees "No pending invites." without a full reload. This is
        # the load-bearing assertion: replace/update with the rendered
        # empty-state content (not just a `remove` of the row).
        expect(response.body).to include("No pending invites")
        # Verify the turbo-stream action is "replace" (not "remove" or
        # "update") so the empty-state placeholder is actually rendered.
        doc = Capybara::Node::Simple.new(response.body)
        ts = doc.find("turbo-stream[target='team_invites_empty']", visible: false)
        expect(ts["action"]).to eq("replace")
      end

      # Mutation-by-imagination guard: if the controller emits the empty-state
      # component with `hidden: true`, the copy is in the markup but invisible
      # to the user. The empty-state must be rendered *visible* on the
      # last-pending revoke path, so the rendered div for #team_invites_empty
      # must NOT carry the `hidden` Tailwind utility class.
      it "renders the empty-state element without the `hidden` class" do
        delete "/settings/team_invites/#{sole_pending_invite.id}",
               headers: { "Accept" => "text/vnd.turbo-stream.html" }

        # Locate the rendered empty-state div fragment and ensure no
        # class="hidden" annotation on it. The component renders
        # <div id="team_invites_empty" ...> ... </div>.
        expect(response.body).to match(/<div\s+id="team_invites_empty"(?![^>]*class="[^"]*\bhidden\b)/)
      end
    end

    # ---------------------------------------------------------------------
    # L1: destroy! — callback aborts must surface rather than be silently
    # swallowed. When a before_destroy callback throws :abort the controller
    # must not return 200 as if the destroy succeeded.
    # ---------------------------------------------------------------------
    context "when a before_destroy callback aborts the destroy" do
      let(:aborting_invite) do
        ActsAsTenant.with_tenant(finch_tenant) do
          create(:invite, tenant: finch_tenant, invited_by: admin_account)
        end
      end

      before do
        admin_account
        aborting_invite
        login_as(email: admin_email, password: admin_password)
        # Stub destroy! on the specific record instance to raise
        # RecordNotDestroyed — the error Rails raises when a before_destroy
        # callback throws :abort. We intercept the scope lookup so we can
        # attach the stub before the controller calls destroy!.
        record = aborting_invite
        allow(record).to receive(:destroy!).and_raise(
          ActiveRecord::RecordNotDestroyed.new("aborted by callback", record)
        )
        relation = Invite.where(tenant_id: finch_tenant.id)
        allow(Invite).to receive(:where).with(tenant_id: finch_tenant.id).and_return(relation)
        allow(relation).to receive(:find_by).with(id: aborting_invite.id.to_s).and_return(record)
      end

      it "raises an error (destroy! surfaces callback abort rather than silently succeeding)" do
        expect {
          delete "/settings/team_invites/#{aborting_invite.id}",
                 headers: { "Accept" => "text/vnd.turbo-stream.html" }
        }.to raise_error(ActiveRecord::RecordNotDestroyed)
      end
    end

    # ---------------------------------------------------------------------
    # Mutation-by-imagination (M5): revoking the LAST PENDING invite while
    # an ACCEPTED invite exists must still re-render the empty-state. The
    # scoping must be `.pending.none?`, not `.none?` (which would treat the
    # accepted invite as "not empty" and skip emitting the empty-state).
    # ---------------------------------------------------------------------
    context "when admin revokes the last pending invite while an accepted invite exists" do
      let(:sole_pending_invite) do
        ActsAsTenant.with_tenant(finch_tenant) do
          create(:invite, tenant: finch_tenant, invited_by: admin_account)
        end
      end
      let(:accepted_invite) do
        ActsAsTenant.with_tenant(finch_tenant) do
          create(:invite, :accepted, tenant: finch_tenant, invited_by: admin_account)
        end
      end

      before do
        admin_account
        sole_pending_invite
        accepted_invite
        login_as(email: admin_email, password: admin_password)
      end

      it "re-renders the empty-state copy (pending-scoped, not all-invites)" do
        delete "/settings/team_invites/#{sole_pending_invite.id}",
               headers: { "Accept" => "text/vnd.turbo-stream.html" }
        expect(response).to have_http_status(:ok)
        expect(response.body).to include("team_invites_empty")
        expect(response.body).to include("No pending invites")
      end
    end

    # ---------------------------------------------------------------------
    # Finding #36 (counter-case): revoking a NON-last pending invite must
    # NOT re-render the empty-state (other invites still exist).
    # ---------------------------------------------------------------------
    context "when admin revokes one of several pending invites" do
      let(:first_invite) do
        ActsAsTenant.with_tenant(finch_tenant) do
          create(:invite, tenant: finch_tenant, invited_by: admin_account)
        end
      end
      let(:second_invite) do
        ActsAsTenant.with_tenant(finch_tenant) do
          create(:invite, tenant: finch_tenant, invited_by: admin_account)
        end
      end

      before do
        admin_account
        first_invite
        second_invite
        login_as(email: admin_email, password: admin_password)
      end

      it "does NOT include the empty-state copy in the turbo-stream response" do
        delete "/settings/team_invites/#{first_invite.id}",
               headers: { "Accept" => "text/vnd.turbo-stream.html" }
        expect(response).to have_http_status(:ok)
        expect(response.body).not_to include("No pending invites")
      end
    end

    context "when target invite is in a different tenant" do
      let(:foreign_invite) do
        foreign_tenant = ActsAsTenant.without_tenant { create(:tenant) }
        foreign_admin  = ActsAsTenant.without_tenant { create(:account, tenant: foreign_tenant, role: :admin) }
        ActsAsTenant.with_tenant(foreign_tenant) do
          create(:invite, tenant: foreign_tenant, invited_by: foreign_admin)
        end
      end

      before do
        admin_account
        foreign_invite
        login_as(email: admin_email, password: admin_password)
      end

      it "does NOT destroy the foreign invite" do
        foreign = foreign_invite
        id = foreign.id
        delete "/settings/team_invites/#{id}",
               headers: { "Accept" => "text/vnd.turbo-stream.html" }
        # Invites are RLS-protected: querying with app.tenant_id = finch hides
        # rows in any other tenant entirely. ActsAsTenant.without_tenant clears
        # the GUC to '' which the policy treats as NULL (no rows visible), so
        # we cannot use it to probe across tenants. Instead, point the GUC at
        # the foreign tenant directly and wrap in `with_tenant(foreign)` so the
        # in-process acts_as_tenant scope agrees. The crucial invariant: the
        # foreign invite still exists.
        # Invites are RLS-protected; to probe the foreign-tenant row we must
        # switch the in-process scope (which sets `app.tenant_id` via
        # TenantGucSync) to the foreign tenant. Force-clear the per-connection
        # GUC cache first so sync_tenant_guc actually issues set_config (the
        # cache short-circuits when it believes the GUC is already correct,
        # which can drift from reality across rack-test requests).
        ActiveRecord::Base.connection.instance_variable_set(:@bird_guc_last_tenant_id, nil)
        ActsAsTenant.with_tenant(foreign.tenant) do
          expect(Invite.where(id: id)).to exist
        end
      end
    end
  end
end
