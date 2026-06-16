# frozen_string_literal: true

require "rails_helper"

# Settings::MembersController — admin actions on accounts in the same tenant.
#
# Routes (config/routes.rb):
#   scope "/settings" do
#     resources :members, only: [:update, :destroy], controller: "settings/members"
#   end
#
# Contract (from sauce-f8xj plan):
#   - authorize! per-record (AccountPolicy#change_role? / #remove_member?)
#     fires BEFORE role param validation — pin order so an unauthorized member
#     posting garbage role still gets 403, not 422.
#   - role param must be in %w[admin member] — anything else → 422 (NOT a 500
#     from the enum ArgumentError).
#   - Last-admin invariant: cannot demote or destroy the row that would leave
#     the tenant with zero admins; enforced by `Account.where(role: :admin).lock("FOR UPDATE")`.
#   - Self-target denied at policy layer (AccountPolicy#change_role? /
#     #remove_member? include record.id != account.id).
#   - Cross-tenant target denied by ApplicationPolicy#ensure_tenant_match pre_check
#     → cross_tenant_failure? routes to 404 (not 403) per ApplicationController.
RSpec.describe "Settings::Members requests", type: :request do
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
  # PATCH /settings/members/:id  (role change)
  # -----------------------------------------------------------------------
  describe "PATCH /settings/members/:id" do
    context "when admin promotes a member to admin" do
      before do
        admin_account
        member_account
        login_as(email: admin_email, password: admin_password)
      end

      it "responds 200 (turbo_stream)" do
        patch "/settings/members/#{member_account.id}",
              params: { role: "admin" },
              headers: { "Accept" => "text/vnd.turbo-stream.html" }
        expect(response).to have_http_status(:ok)
      end

      it "renders a turbo_stream that replaces the member row" do
        patch "/settings/members/#{member_account.id}",
              params: { role: "admin" },
              headers: { "Accept" => "text/vnd.turbo-stream.html" }
        expect(response.body).to include("turbo-stream")
        expect(response.body).to include(%(action="replace"))
      end

      it "persists the new role on the target account" do
        patch "/settings/members/#{member_account.id}",
              params: { role: "admin" },
              headers: { "Accept" => "text/vnd.turbo-stream.html" }
        expect(member_account.reload.role).to eq("admin")
      end

      # A1 regression: the turbo_stream replace must pass viewer_is_admin: true
      # so the re-rendered row still exposes the ⋯ dropdown for the admin viewer.
      # Currently fails because the controller omits the kwarg → component defaults
      # viewer_is_admin: to false → trigger disappears after the role change.
      it "the re-rendered turbo_stream row includes the member-actions-trigger (A1 — admin viewer)" do
        patch "/settings/members/#{member_account.id}",
              params: { role: "admin" },
              headers: { "Accept" => "text/vnd.turbo-stream.html" }
        expect(response).to have_http_status(:ok)
        expect(response.media_type).to eq(Mime[:turbo_stream].to_s)
        expect(response.body).to include("member-actions-trigger")
      end
    end

    context "when admin demotes another admin (>=2 admins remain after)" do
      let(:other_admin_email) { "other-admin-#{SecureRandom.hex(4)}@finch.local" }
      let!(:other_admin) { create_admin(email: other_admin_email) }

      before do
        admin_account
        login_as(email: admin_email, password: admin_password)
      end

      it "responds 200 and demotes the target to member" do
        patch "/settings/members/#{other_admin.id}",
              params: { role: "member" },
              headers: { "Accept" => "text/vnd.turbo-stream.html" }
        expect(response).to have_http_status(:ok)
        expect(other_admin.reload.role).to eq("member")
      end
    end

    context "when admin tries to demote themselves (policy self-guard)" do
      before do
        admin_account
        login_as(email: admin_email, password: admin_password)
      end

      it "denies with 303 redirect to /projects (role-gated forbidden)" do
        patch "/settings/members/#{admin_account.id}",
              params: { role: "member" }
        expect(response).to have_http_status(:see_other)
        expect(response.location.to_s).to include("/projects")
      end

      it "does NOT change the admin's role" do
        expect {
          patch "/settings/members/#{admin_account.id}", params: { role: "member" }
        }.not_to(change { admin_account.reload.role })
      end
    end

    context "when demotion would drop the tenant below one admin (last-admin guard)" do
      let(:other_admin_email) { "other-admin-#{SecureRandom.hex(4)}@finch.local" }
      let!(:other_admin) { create_admin(email: other_admin_email) }

      before do
        admin_account
        login_as(email: admin_email, password: admin_password)
        # Why the stub IS the correct coverage here:
        # The controller's FOR UPDATE guard fires when `admin_ids == [target.id]`,
        # i.e. the target is the SOLE remaining admin after re-read under lock.
        # That state only arises in a real race: a concurrent transaction already
        # committed the demotion of the OTHER admin between policy-check and
        # lock-acquisition. A sequential test cannot produce that state via
        # policy-allowed paths (actor is admin → policy passes; actor demotes
        # other admin → both are in admin_ids → guard never trips). The stub
        # injects the post-race DB state (only the target's id in admin_ids) so
        # the controller branch is exercised without artificial concurrency.
        # The actual FOR UPDATE lock serialization is covered in
        # spec/models/account_concurrent_role_spec.rb.
        allow(Account).to receive(:where).and_call_original
        admins_relation = instance_double(ActiveRecord::Relation)
        allow(admins_relation).to receive(:lock).with("FOR UPDATE").and_return(admins_relation)
        allow(admins_relation).to receive(:pluck).with(:id).and_return([ other_admin.id ])
        allow(Account).to receive(:where)
          .with(tenant_id: finch_tenant.id, role: :admin)
          .and_return(admins_relation)
      end

      it "responds 422" do
        patch "/settings/members/#{other_admin.id}",
              params: { role: "member" },
              headers: { "Accept" => "text/vnd.turbo-stream.html" }
        expect(response).to have_http_status(:unprocessable_content)
      end

      it "does NOT change the target's role" do
        expect {
          patch "/settings/members/#{other_admin.id}",
                params: { role: "member" },
                headers: { "Accept" => "text/vnd.turbo-stream.html" }
        }.not_to(change { other_admin.reload.role })
      end
    end

    # Mutation defense (no stubs): the controller's last-admin guard must fire
    # when admin_ids actually equals [target.id]. Without this real-row case,
    # mutating `admin_ids == [target.id]` to `admin_ids.include?(target.id)`
    # would slip past the stubbed last-admin context above.
    context "when the demoter IS the only admin (real DB state)" do
      let(:co_admin_email) { "co-admin-#{SecureRandom.hex(4)}@finch.local" }

      before do
        admin_account
        # Seed a non-admin so the tenant has a realistic member roster, not
        # just two admins, when evaluating the last-admin guard.
        create_member(email: "real-member-#{SecureRandom.hex(4)}@finch.local")
        login_as(email: admin_email, password: admin_password)
      end

      it "with TWO real admins, demoting one succeeds (200 + role change)" do
        co_admin = create_admin(email: co_admin_email)
        patch "/settings/members/#{co_admin.id}",
              params: { role: "member" },
              headers: { "Accept" => "text/vnd.turbo-stream.html" }
        expect(response).to have_http_status(:ok)
        expect(co_admin.reload.role).to eq("member")
      end

      it "with ONE real admin and the request targeting a member, no guard fires" do
        # Sanity: the guard branch is `target.role == 'admin' && new_role == 'member'`
        # — promoting a member to admin must not be blocked even when there is
        # exactly one admin in the tenant.
        member = create_member(email: "promotee-#{SecureRandom.hex(4)}@finch.local")
        patch "/settings/members/#{member.id}",
              params: { role: "admin" },
              headers: { "Accept" => "text/vnd.turbo-stream.html" }
        expect(response).to have_http_status(:ok)
        expect(member.reload.role).to eq("admin")
      end
    end

    # -----------------------------------------------------------------------
    # C2-MembersUpdate-ErrorMap — error MESSAGE distinction (critique #1, #12).
    #
    # Two distinct failure paths must surface two distinct user-visible
    # messages. Today both routes funnel through `render_role_invalid`
    # because the model's `not_demoting_last_admin` validator adds the
    # error on `:role`, and the controller `rescue ActiveRecord::RecordInvalid`
    # cannot tell "bad role param" apart from "last-admin invariant".
    #
    #   Path A: last-admin demotion that escapes the controller's FOR UPDATE
    #           pre-check (e.g. a concurrent peer demotion landed AFTER the
    #           lock pluck but BEFORE the model validator ran, or the actor
    #           is the sole admin and the controller's `==` check is mutated
    #           to `include?` and slips past). The user MUST see the
    #           last-admin sentence, not the generic role-invalid sentence.
    #   Path B: any other RecordInvalid surfacing on the role attribute
    #           (today: none; tomorrow: e.g. a future role-format validator).
    #           The user sees the generic "Could not update member role."
    #
    # The controller distinguishes the two paths by inspecting
    # `record.errors.details` for the `:last_admin` symbol error code emitted
    # by Account#not_demoting_last_admin. Matching on a symbol rather than a
    # message substring keeps the routing robust to copy changes.
    # -----------------------------------------------------------------------
    context "when RecordInvalid escapes with the last-admin validator error" do
      let(:other_admin_email) { "other-admin-#{SecureRandom.hex(4)}@finch.local" }
      let!(:other_admin) { create_admin(email: other_admin_email) }

      before do
        admin_account
        login_as(email: admin_email, password: admin_password)
        # Force the controller's FOR UPDATE pre-check to see "plenty of
        # admins" so it does NOT raise LastAdminError. Then make
        # Account#update! raise the model's last-admin RecordInvalid as
        # if `not_demoting_last_admin` fired (post-race state where the
        # admin set drifted between lock-pluck and row-update).
        allow(Account).to receive(:where).and_call_original
        admins_relation = instance_double(ActiveRecord::Relation)
        allow(admins_relation).to receive(:lock).with("FOR UPDATE").and_return(admins_relation)
        # Three ids so admin_ids != [other_admin.id] — controller pre-check
        # is bypassed and RecordInvalid becomes the failure path under test.
        allow(admins_relation).to receive(:pluck).with(:id)
                              .and_return([ admin_account.id, other_admin.id, SecureRandom.uuid ])
        allow(Account).to receive(:where)
          .with(tenant_id: finch_tenant.id, role: :admin)
          .and_return(admins_relation)

        # Intercept #update! on the specific target instance the controller
        # loads. Match by id so we don't disturb any unrelated Account#update!
        # the request pipeline might invoke.
        target_id = other_admin.id
        original_update = Account.instance_method(:update!)
        # rubocop:disable RSpec/AnyInstance -- target instance is loaded inside the controller; we cannot stub it directly
        allow_any_instance_of(Account).to receive(:update!) do |account, *args|
          if account.id == target_id
            # Mirror the model: symbol error code + human-readable message.
            # The controller routes on the symbol (errors.details), so the
            # message text is purely for the rendered alert.
            account.errors.add(:role, :last_admin, message: "cannot demote the last admin in the tenant")
            raise ActiveRecord::RecordInvalid.new(account)
          else
            original_update.bind_call(account, *args)
          end
        end
        # rubocop:enable RSpec/AnyInstance
      end

      it "responds 422" do
        patch "/settings/members/#{other_admin.id}",
              params: { role: "member" },
              headers: { "Accept" => "text/vnd.turbo-stream.html" }
        expect(response).to have_http_status(:unprocessable_content)
      end

      it "renders the last-admin error message, NOT the generic role-invalid message" do
        patch "/settings/members/#{other_admin.id}",
              params: { role: "member" },
              headers: { "Accept" => "text/vnd.turbo-stream.html" }
        expect(response.body).to include("Cannot leave the tenant without an admin.")
        expect(response.body).not_to include("Could not update member role.")
      end
    end

    # NOTE: this context PASSES today (the controller already produces the
    # generic message for ALL RecordInvalid surfacings). It is kept here as
    # the *regression guard* half of the "two distinct paths, two distinct
    # messages" requirement — GREEN must still pass this once the
    # last-admin error class is split out, otherwise the fix would
    # over-correct by routing every RecordInvalid to the last-admin copy.
    context "when RecordInvalid surfaces WITHOUT the last-admin validator error" do
      before do
        admin_account
        member_account
        login_as(email: admin_email, password: admin_password)
        # Simulate a generic, non-last-admin RecordInvalid bubbling out of
        # target.update! — e.g. a future validator unrelated to the
        # last-admin sentinel.
        target_id = member_account.id
        original_update = Account.instance_method(:update!)
        # rubocop:disable RSpec/AnyInstance -- target instance is loaded inside the controller; we cannot stub it directly
        allow_any_instance_of(Account).to receive(:update!) do |account, *args|
          if account.id == target_id
            # Generic RecordInvalid — no `:last_admin` symbol code, just a
            # plain message. Controller must route this to the generic
            # role-invalid alert, NOT the last-admin alert.
            account.errors.add(:role, "is not a known value")
            raise ActiveRecord::RecordInvalid.new(account)
          else
            original_update.bind_call(account, *args)
          end
        end
        # rubocop:enable RSpec/AnyInstance
      end

      it "responds 422 with the generic role-invalid message" do
        patch "/settings/members/#{member_account.id}",
              params: { role: "member" },
              headers: { "Accept" => "text/vnd.turbo-stream.html" }
        expect(response).to have_http_status(:unprocessable_content)
        expect(response.body).to include("Could not update member role.")
        expect(response.body).not_to include("Cannot leave the tenant without an admin.")
      end
    end

    context "when role param is garbage" do
      before do
        admin_account
        member_account
        login_as(email: admin_email, password: admin_password)
      end

      it "responds 422 (NOT 500)" do
        patch "/settings/members/#{member_account.id}",
              params: { role: "godking" },
              headers: { "Accept" => "text/vnd.turbo-stream.html" }
        expect(response).to have_http_status(:unprocessable_content)
      end

      it "does NOT change the target's role" do
        expect {
          patch "/settings/members/#{member_account.id}", params: { role: "godking" }
        }.not_to(change { member_account.reload.role })
      end
    end

    context "when role param is missing" do
      before do
        admin_account
        member_account
        login_as(email: admin_email, password: admin_password)
      end

      it "responds 422" do
        patch "/settings/members/#{member_account.id}",
              params: {},
              headers: { "Accept" => "text/vnd.turbo-stream.html" }
        expect(response).to have_http_status(:unprocessable_content)
      end

      it "does NOT change the target's role" do
        expect {
          patch "/settings/members/#{member_account.id}", params: {}
        }.not_to(change { member_account.reload.role })
      end
    end

    context "when target id does not exist" do
      before do
        admin_account
        login_as(email: admin_email, password: admin_password)
      end

      it "responds 404 (via render_resource_not_found / RecordNotFound)" do
        get "/settings/team"  # warm the session
        patch "/settings/members/00000000-0000-0000-0000-000000000000",
              params: { role: "admin" },
              headers: { "Accept" => "application/json" }
        # Cross-tenant scope can't find it; canonical not-found path.
        expect(response.status).to(satisfy { |s| [ 404, 303 ].include?(s) })
      end

      # ---------------------------------------------------------------
      # C2-MembersUpdate-ErrorMap — 404 response-shape.
      #
      # As shipped: members#update returns `head :not_found` (404 + empty body)
      # on a missing id for all Accept types. team_invites#destroy intentionally
      # diverges — it returns a turbo-stream remove (200) on missing id because
      # DELETE is idempotent and the UI row is already gone. The two controllers
      # are NOT expected to agree on the missing-id shape.
      # ---------------------------------------------------------------
      it "responds 404 with an empty body for turbo-stream PATCH on missing id" do
        patch "/settings/members/00000000-0000-0000-0000-000000000000",
              params: { role: "admin" },
              headers: { "Accept" => "text/vnd.turbo-stream.html" }
        expect(response).to have_http_status(:not_found)
        expect(response.body).to be_empty
      end

      it "responds 404 for HTML PATCH on missing id (head :not_found, no body)" do
        patch "/settings/members/00000000-0000-0000-0000-000000000000",
              params: { role: "admin" },
              headers: { "Accept" => "text/html" }
        expect(response).to have_http_status(:not_found)
        expect(response.body).to be_empty
      end
    end

    context "when actor is member" do
      before do
        admin_account
        member_account
        login_as(email: member_email, password: member_password)
      end

      it "responds 403 (role-gated denial) on JSON" do
        patch "/settings/members/#{admin_account.id}",
              params: { role: "member" },
              headers: { "Accept" => "application/json" }
        expect(response).to have_http_status(:forbidden)
      end

      it "does NOT change the admin's role" do
        expect {
          patch "/settings/members/#{admin_account.id}", params: { role: "member" }
        }.not_to(change { admin_account.reload.role })
      end
    end

    context "when target is in a different tenant (cross-tenant pre_check)" do
      let(:foreign_tenant) { ActsAsTenant.without_tenant { create(:tenant) } }
      let(:foreign_account) do
        ActsAsTenant.without_tenant { create(:account, tenant: foreign_tenant, role: :member) }
      end

      before do
        admin_account
        foreign_account
        login_as(email: admin_email, password: admin_password)
      end

      it "does NOT change the foreign account's role" do
        patch "/settings/members/#{foreign_account.id}", params: { role: "admin" }
        expect(foreign_account.reload.role).to eq("member")
      end

      it "responds with 404-class not-found (RESOURCE_POLICIES route, OR pre_check via cross_tenant_failure?)" do
        patch "/settings/members/#{foreign_account.id}",
              params: { role: "admin" },
              headers: { "Accept" => "application/json" }
        # Cross-tenant denial routes through render_resource_not_found (404 JSON),
        # OR the row is invisible via acts_as_tenant scoping → RecordNotFound (also 404).
        expect(response).to have_http_status(:not_found)
      end
    end
  end

  # -----------------------------------------------------------------------
  # DELETE /settings/members/:id  (remove member)
  # -----------------------------------------------------------------------
  describe "DELETE /settings/members/:id" do
    context "when admin removes a member" do
      before do
        admin_account
        member_account
        login_as(email: admin_email, password: admin_password)
      end

      it "responds 200 (turbo_stream)" do
        delete "/settings/members/#{member_account.id}",
               headers: { "Accept" => "text/vnd.turbo-stream.html" }
        expect(response).to have_http_status(:ok)
      end

      it "destroys the account" do
        member_id = member_account.id
        delete "/settings/members/#{member_id}",
               headers: { "Accept" => "text/vnd.turbo-stream.html" }
        expect(Account.where(id: member_id)).to be_empty
      end

      it "renders a turbo_stream remove action targeting the row" do
        delete "/settings/members/#{member_account.id}",
               headers: { "Accept" => "text/vnd.turbo-stream.html" }
        expect(response.body).to include("turbo-stream")
        expect(response.body).to include(%(action="remove"))
      end
    end

    context "when admin tries to remove themselves" do
      before do
        admin_account
        login_as(email: admin_email, password: admin_password)
      end

      it "denies with 303 redirect (role-gated forbidden)" do
        delete "/settings/members/#{admin_account.id}"
        expect(response).to have_http_status(:see_other)
      end

      it "does NOT destroy the admin account" do
        admin_id = admin_account.id
        delete "/settings/members/#{admin_id}"
        expect(Account.where(id: admin_id)).to exist
      end
    end

    context "when destroying the target would leave the tenant with zero admins" do
      let(:other_admin) { create_admin(email: "other-#{SecureRandom.hex(4)}@finch.local") }

      before do
        admin_account
        login_as(email: admin_email, password: admin_password)
        # Why the stub IS the correct coverage here — see identical rationale in
        # the PATCH last-admin context above. The destroy path has the same
        # sequential-test limitation: the guard `admin_ids == [target.id]` only
        # fires when a concurrent txn already stripped the OTHER admin, which
        # cannot happen in a single-threaded test via policy-allowed requests.
        # Stub injects the post-race state. Lock serialization is in
        # spec/models/account_concurrent_role_spec.rb.
        admins_relation = instance_double(ActiveRecord::Relation)
        allow(admins_relation).to receive(:lock).with("FOR UPDATE").and_return(admins_relation)
        allow(admins_relation).to receive(:pluck).with(:id).and_return([ other_admin.id ])
        allow(Account).to receive(:where).and_call_original
        allow(Account).to receive(:where)
          .with(tenant_id: finch_tenant.id, role: :admin)
          .and_return(admins_relation)
      end

      it "responds 422" do
        delete "/settings/members/#{other_admin.id}",
               headers: { "Accept" => "text/vnd.turbo-stream.html" }
        expect(response).to have_http_status(:unprocessable_content)
      end

      it "does NOT destroy the target" do
        id = other_admin.id
        delete "/settings/members/#{id}",
               headers: { "Accept" => "text/vnd.turbo-stream.html" }
        expect(Account.where(id: id)).to exist
      end
    end

    # M5 backstop: model's prevent_destroying_last_admin callback fires
    # (throw :abort → RecordNotDestroyed) when the FOR UPDATE pre-check is
    # bypassed. Stub the pre-check to pass (admin_ids has >1 entry) so the
    # model callback becomes the last line of defense.
    context "when destroy! raises RecordNotDestroyed (model callback backstop)" do
      let!(:target_admin) { create_admin(email: "target-admin-#{SecureRandom.hex(4)}@finch.local") }

      before do
        admin_account
        login_as(email: admin_email, password: admin_password)
        # Make the FOR UPDATE pre-check see multiple admins so LastAdminError
        # is NOT raised by the controller. The model callback then fires
        # independently and throw :abort causes destroy! to raise RecordNotDestroyed.
        admins_relation = instance_double(ActiveRecord::Relation)
        allow(admins_relation).to receive(:lock).with("FOR UPDATE").and_return(admins_relation)
        allow(admins_relation).to receive(:pluck).with(:id)
                              .and_return([ admin_account.id, target_admin.id, SecureRandom.uuid ])
        allow(Account).to receive(:where).and_call_original
        allow(Account).to receive(:where)
          .with(tenant_id: finch_tenant.id, role: :admin)
          .and_return(admins_relation)
        # Stub destroy! directly to raise RecordNotDestroyed (model callback outcome).
        original_destroy = Account.instance_method(:destroy!)
        # rubocop:disable RSpec/AnyInstance
        allow_any_instance_of(Account).to receive(:destroy!) do |instance|
          if instance.id == target_admin.id
            # Mirror prevent_destroying_last_admin: add the error THEN raise, so
            # the controller's introspection guard correctly identifies this as a
            # last-admin abort rather than an unrelated RecordNotDestroyed.
            instance.errors.add(:base, Account::LAST_ADMIN_DESTROY_MESSAGE)
            raise ActiveRecord::RecordNotDestroyed.new("prevented by callback", instance)
          else
            original_destroy.bind_call(instance)
          end
        end
        # rubocop:enable RSpec/AnyInstance
      end

      it "responds 422 (last-admin violation path)" do
        delete "/settings/members/#{target_admin.id}",
               headers: { "Accept" => "text/vnd.turbo-stream.html" }
        expect(response).to have_http_status(:unprocessable_content)
      end

      it "renders the last-admin alert message" do
        delete "/settings/members/#{target_admin.id}",
               headers: { "Accept" => "text/vnd.turbo-stream.html" }
        expect(response.body).to include("Cannot leave the tenant without an admin.")
      end

      it "does NOT destroy the target" do
        id = target_admin.id
        delete "/settings/members/#{id}",
               headers: { "Accept" => "text/vnd.turbo-stream.html" }
        expect(Account.where(id: id)).to exist
      end
    end

    # Guard against unconditional RecordNotDestroyed rescue: if a destroy! raises
    # RecordNotDestroyed for a reason OTHER than the last-admin callback (e.g. a
    # future before_destroy that aborts for an unrelated reason), the controller
    # must re-raise so it surfaces as 500, not mislead the user with
    # "Cannot leave the tenant without an admin."
    context "when destroy! raises RecordNotDestroyed with a non-last-admin error" do
      let!(:target_member) { create_member(email: "target-member-#{SecureRandom.hex(4)}@finch.local") }

      before do
        admin_account
        login_as(email: admin_email, password: admin_password)
        target_id = target_member.id
        original_destroy = Account.instance_method(:destroy!)
        # rubocop:disable RSpec/AnyInstance
        allow_any_instance_of(Account).to receive(:destroy!) do |instance|
          if instance.id == target_id
            # Simulate an unrelated before_destroy abort — NO last-admin error on :base.
            instance.errors.add(:base, "some other reason")
            raise ActiveRecord::RecordNotDestroyed.new("some other reason", instance)
          else
            original_destroy.bind_call(instance)
          end
        end
        # rubocop:enable RSpec/AnyInstance
      end

      it "re-raises as 500 rather than rendering the last-admin alert" do
        expect {
          delete "/settings/members/#{target_member.id}",
                 headers: { "Accept" => "text/vnd.turbo-stream.html" }
        }.to raise_error(ActiveRecord::RecordNotDestroyed)
      end
    end

    context "when actor is member" do
      before do
        admin_account
        member_account
        login_as(email: member_email, password: member_password)
      end

      it "responds 403 on JSON" do
        delete "/settings/members/#{admin_account.id}",
               headers: { "Accept" => "application/json" }
        expect(response).to have_http_status(:forbidden)
      end

      it "does NOT destroy the admin" do
        admin_id = admin_account.id
        delete "/settings/members/#{admin_id}"
        expect(Account.where(id: admin_id)).to exist
      end
    end

    context "when target id does not exist" do
      before do
        admin_account
        login_as(email: admin_email, password: admin_password)
      end

      it "responds with 404-class status on JSON" do
        delete "/settings/members/00000000-0000-0000-0000-000000000000",
               headers: { "Accept" => "application/json" }
        expect(response).to have_http_status(:not_found)
      end
    end
  end
end
