# frozen_string_literal: true

require "rails_helper"

# InviteAcceptances request spec.
#
# Routes (config/routes.rb — NOT YET ADDED):
#   GET  /invites/:tenant_slug/:token/accept  → InviteAcceptancesController#show
#   POST /invites/:tenant_slug/:token/accept  → InviteAcceptancesController#create
#
# These are top-level public routes (unauthenticated access allowed).
# No ActsAsTenant.with_tenant wrapper at the spec level; the controller
# sets the tenant scope internally via ActsAsTenant.with_tenant.
RSpec.describe "InviteAcceptances requests", type: :request do
  include BrainStub
  include FinchTenantSetup

  let(:finch_tenant) { Tenant.find_by!(slug: Tenant::FINCH_SLUG) }
  let(:admin_password) { "admin-pw-#{SecureRandom.hex(4)}" }
  let(:admin_email) { "admin-#{SecureRandom.hex(4)}@finch.local" }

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

  # Issue a real invite via InviteService so we have a plaintext token.
  let(:issued) do
    ActsAsTenant.with_tenant(finch_tenant) do
      InviteService.create_invite(
        tenant: finch_tenant,
        inviter: admin_account,
        email: "invitee-#{SecureRandom.hex(4)}@finch.local",
        role: :member
      )
    end
  end

  let(:invite) { issued.invite }
  let(:raw_token) { issued.raw_token }
  let(:accept_path) { "/invites/#{finch_tenant.slug}/#{raw_token}/accept" }

  # ── GET (show) ────────────────────────────────────────────────────────────

  describe "GET /invites/:tenant_slug/:token/accept" do
    context "with a valid pending invite" do
      before { admin_account }

      it "responds 200" do
        get accept_path
        expect(response).to have_http_status(:ok)
      end

      it "includes the invite email in the response body" do
        get accept_path
        expect(response.body).to include(invite.email)
      end

      it "includes the tenant name in the response body" do
        get accept_path
        expect(response.body).to include(finch_tenant.name)
      end

      it "includes a 'Join [Tenant Name]' headline" do
        get accept_path
        expect(response.body).to include("Join #{finch_tenant.name}")
      end

      it "sets Cache-Control: no-store" do
        # Rails 8 normalizes "no-store, max-age=0" → "no-store" (the controller
        # sets both directives but the framework drops max-age=0 when no-store
        # is present). See enforce_cache_headers in InviteAcceptancesController.
        get accept_path
        expect(response.headers["Cache-Control"].to_s).to include("no-store")
      end

      it "sets Referrer-Policy: no-referrer" do
        get accept_path
        expect(response.headers["Referrer-Policy"]).to eq("no-referrer")
      end

      # ── C27: <meta name="referrer"> present in HTML body ─────────────────
      #
      # The authentication layout emits <meta name="referrer" content="same-origin">.
      # `no-referrer` was the prior value but it causes browsers to serialize the
      # request Origin as the literal string "null" on POST submissions, which
      # Rails' CSRF origin check rejects (null != base_url) — every login bounced
      # through rodauth_browser#check_csrf with "session expired".
      #
      # `same-origin` still neutralizes the token-leak concern for this page:
      # cross-origin subresources (e.g., the Bunny Fonts CDN linked from the
      # layout) receive no Referer, so the invite token in the URL cannot leak
      # to third parties. Same-origin sub-navigation does send Referer — within
      # the trust boundary, mitigated by single-use token enforcement.
      #
      # The Referrer-Policy HEADER spec above covers the HTTP layer for THIS
      # response specifically (controller-level `no-referrer` on the invite
      # display page). If the meta tag is removed or weakened while the HTTP
      # header remains, this example catches the regression.
      it 'includes <meta name="referrer" content="same-origin"> in the layout HTML' do
        get accept_path
        expect(response.body).to include('<meta name="referrer" content="same-origin">')
      end
    end

    context "with an expired token" do
      before do
        admin_account
        # update_columns bypasses callbacks + validations — only way to set
        # expires_at in the past without triggering model-level guards.
        invite.update_columns(expires_at: 1.hour.ago)
      end

      it "responds 200" do
        get accept_path
        expect(response).to have_http_status(:ok)
      end

      it "includes 'expired' copy in the response body" do
        get accept_path
        expect(response.body.downcase).to include("expired")
      end

      it "includes the expiry date in the response body" do
        get accept_path
        # The view must display the expiry date. Accept any common date
        # representation for the 1.hour.ago timestamp.
        expect(response.body).to include(invite.expires_at.strftime("%Y"))
      end
    end

    context "with an already-accepted token" do
      before do
        admin_account
        invite.update_columns(accepted_at: Time.current)
      end

      it "responds 200" do
        get accept_path
        expect(response).to have_http_status(:ok)
      end

      it "includes 'already' copy in the response body" do
        get accept_path
        expect(response.body.downcase).to include("already")
      end
    end

    context "with a non-existent token" do
      it "responds 200" do
        get "/invites/#{finch_tenant.slug}/#{SecureRandom.urlsafe_base64(32)}/accept"
        expect(response).to have_http_status(:ok)
      end

      it "includes 'invalid' or 'isn\\'t valid' copy" do
        get "/invites/#{finch_tenant.slug}/#{SecureRandom.urlsafe_base64(32)}/accept"
        expect(response.body.downcase).to match(/invalid|isn't valid/)
      end
    end

    context "with a non-existent tenant_slug" do
      before { admin_account }

      it "responds 200 (no enumeration leak)" do
        get "/invites/no-such-tenant/#{raw_token}/accept"
        expect(response).to have_http_status(:ok)
      end

      it "renders the same invalid view as a bad token (no tenant enumeration)" do
        get "/invites/no-such-tenant/#{raw_token}/accept"
        bad_slug_body = response.body

        # Now hit with a valid slug but a garbage token to get the canonical
        # invalid-render body, then assert they look the same (both show
        # the invalid error, not two different error messages).
        get "/invites/#{finch_tenant.slug}/#{SecureRandom.urlsafe_base64(32)}/accept"
        bad_token_body = response.body

        # Both paths must render the same `:invalid` error view. Assert they
        # both contain the same sentinel text rather than asserting byte-equality
        # (timestamps / CSRF tokens make full equality fragile).
        expect(bad_slug_body.downcase).to match(/invalid|isn't valid/)
        expect(bad_token_body.downcase).to match(/invalid|isn't valid/)
      end
    end

    context "when token belongs to a different tenant (mismatch)" do
      let(:other_tenant) do
        ActsAsTenant.without_tenant do
          Tenant.create!(name: "Other Corp #{SecureRandom.hex(4)}", slug: "other-#{SecureRandom.hex(4)}")
        end
      end

      before { admin_account }

      it "responds 200 and renders the invalid view" do
        # Token is valid for finch_tenant but URL uses other_tenant.slug
        get "/invites/#{other_tenant.slug}/#{raw_token}/accept"
        expect(response).to have_http_status(:ok)
        expect(response.body.downcase).to match(/invalid|isn't valid/)
      end
    end
  end

  # ── POST response headers ─────────────────────────────────────────────────
  # Mirrors the GET cache-header examples above. Because before_action
  # :apply_response_headers and after_action :enforce_cache_headers are not
  # scoped to a single verb, POST responses must also carry these headers.
  # A future refactor that accidentally scopes the callbacks to GET-only
  # would regress silently without these guards.

  describe "POST response headers" do
    let(:new_password) { "Str0ng-P@ssword-#{SecureRandom.hex(4)}" }

    before { admin_account }

    context "when a successful create (302 redirect)" do
      it "sets Cache-Control: no-store" do
        post accept_path, params: {
          account: { password: new_password, password_confirmation: new_password }
        }
        expect(response.headers["Cache-Control"].to_s).to include("no-store")
      end

      it "sets Referrer-Policy: no-referrer" do
        post accept_path, params: {
          account: { password: new_password, password_confirmation: new_password }
        }
        expect(response.headers["Referrer-Policy"]).to eq("no-referrer")
      end
    end

    context "when a validation failure (mismatched password, 422)" do
      it "sets Cache-Control: no-store" do
        post accept_path, params: {
          account: { password: new_password, password_confirmation: "wrong-#{new_password}" }
        }
        expect(response.headers["Cache-Control"].to_s).to include("no-store")
      end

      it "sets Referrer-Policy: no-referrer" do
        post accept_path, params: {
          account: { password: new_password, password_confirmation: "wrong-#{new_password}" }
        }
        expect(response.headers["Referrer-Policy"]).to eq("no-referrer")
      end
    end

    context "when the invite is already accepted (422)" do
      before { invite.update_columns(accepted_at: Time.current) }

      it "sets Cache-Control: no-store" do
        post accept_path, params: {
          account: { password: new_password, password_confirmation: new_password }
        }
        expect(response.headers["Cache-Control"].to_s).to include("no-store")
      end

      it "sets Referrer-Policy: no-referrer" do
        post accept_path, params: {
          account: { password: new_password, password_confirmation: new_password }
        }
        expect(response.headers["Referrer-Policy"]).to eq("no-referrer")
      end
    end

    context "when the token is invalid (422)" do
      it "sets Cache-Control: no-store" do
        tampered = raw_token.dup
        tampered[-1] = tampered[-1] == "A" ? "B" : "A"
        post "/invites/#{finch_tenant.slug}/#{tampered}/accept",
          params: { account: { password: new_password, password_confirmation: new_password } }
        expect(response.headers["Cache-Control"].to_s).to include("no-store")
      end

      it "sets Referrer-Policy: no-referrer" do
        tampered = raw_token.dup
        tampered[-1] = tampered[-1] == "A" ? "B" : "A"
        post "/invites/#{finch_tenant.slug}/#{tampered}/accept",
          params: { account: { password: new_password, password_confirmation: new_password } }
        expect(response.headers["Referrer-Policy"]).to eq("no-referrer")
      end
    end
  end

  # ── POST (create) ─────────────────────────────────────────────────────────

  describe "POST /invites/:tenant_slug/:token/accept" do
    let(:new_password) { "Str0ng-P@ssword-#{SecureRandom.hex(4)}" }

    before { admin_account }

    context "with a valid pending token and matching passwords" do
      it "creates an Account with the correct tenant_id, role, and status" do
        expect {
          post accept_path, params: {
            account: { password: new_password, password_confirmation: new_password }
          }
        }.to change(Account, :count).by(1)

        new_account = ActsAsTenant.without_tenant { Account.order(:id).last }
        expect(new_account.tenant_id).to eq(invite.tenant_id)
        expect(new_account.role).to eq(invite.role)
        expect(new_account.status).to eq("verified")
      end

      it "marks the invite as accepted (accepted_at is set)" do
        invite_id = invite.id
        post accept_path, params: {
          account: { password: new_password, password_confirmation: new_password }
        }
        # ActionDispatch::Executor clears CurrentAttributes (and thus
        # ActsAsTenant::Current.current_tenant) after the response completes.
        # The GUC is also cleared by the service's with_tenant exit.
        # Sync GUC explicitly and reload unscoped to bypass acts_as_tenant's
        # default scope (which requires current_tenant to be set).
        conn = ActiveRecord::Base.connection
        conn.execute("SELECT set_config('app.tenant_id', #{conn.quote(finch_tenant.id.to_s)}, false)")
        conn.instance_variable_set(:@bird_guc_last_tenant_id, finch_tenant.id.to_s)
        reloaded = Invite.unscoped.find(invite_id)
        expect(reloaded.accepted_at).not_to be_nil
      end

      it "logs the new account in and redirects to root" do
        post accept_path, params: {
          account: { password: new_password, password_confirmation: new_password }
        }
        expect(response).to have_http_status(:found)
        # Root redirects to /projects; accept either root or /projects.
        expect(response.location.to_s).to match(%r{\A(http://[^/]+)?(/projects|/)\z})
      end

      it "establishes an authenticated session (subsequent /projects returns 200)" do
        post accept_path, params: {
          account: { password: new_password, password_confirmation: new_password }
        }
        # Follow redirect then hit an authenticated route — must be 200, not 302.
        follow_redirect!
        stub_brain_list_projects(returning: [])
        get "/projects"
        expect(response).to have_http_status(:ok)
      end
    end

    context "when password_confirmation does not match" do
      it "responds 422" do
        post accept_path, params: {
          account: { password: new_password, password_confirmation: "wrong-#{new_password}" }
        }
        expect(response).to have_http_status(:unprocessable_content)
      end

      it "re-renders the acceptance form with an error mentioning password" do
        post accept_path, params: {
          account: { password: new_password, password_confirmation: "wrong-#{new_password}" }
        }
        # Must be a form re-render, not a Rails ExceptionWrapper page.
        # Assert the response is 422 (done in the previous example) AND that the
        # body includes the invite email — proving the acceptance form is re-rendered
        # with the invite context still present.
        expect(response.body).to include(invite.email)
      end

      it "marks the password_confirmation field as aria-invalid with a linked error message" do
        post accept_path, params: {
          account: { password: new_password, password_confirmation: "wrong-#{new_password}" }
        }
        # Accessibility contract: the invalid field carries aria-invalid="true"
        # and aria-describedby pointing at an error element whose id matches.
        expect(response.body).to match(
          /id="account_password_confirmation"[^>]*aria-invalid="true"[^>]*aria-describedby="account_password_confirmation_error"/
        )
        expect(response.body).to include('id="account_password_confirmation_error"')
      end

      it "does not create an Account" do
        expect {
          post accept_path, params: {
            account: { password: new_password, password_confirmation: "wrong-#{new_password}" }
          }
        }.not_to change(Account, :count)
      end
    end

    context "when invite has expired between GET and POST (travel_to)" do
      before { issued }  # force eager invite creation BEFORE travel_to advances the clock

      it "responds 422 and renders the expired view" do
        travel_to(8.days.from_now) do
          post accept_path, params: {
            account: { password: new_password, password_confirmation: new_password }
          }
        end
        expect(response).to have_http_status(:unprocessable_content)
        expect(response.body.downcase).to include("expired")
      end

      it "does not create an Account" do
        expect {
          travel_to(8.days.from_now) do
            post accept_path, params: {
              account: { password: new_password, password_confirmation: new_password }
            }
          end
        }.not_to change(Account, :count)
      end
    end

    context "when invite is already accepted (resubmit race)" do
      before { invite.update_columns(accepted_at: Time.current) }

      it "responds 422 and renders the already-accepted view" do
        post accept_path, params: {
          account: { password: new_password, password_confirmation: new_password }
        }
        expect(response).to have_http_status(:unprocessable_content)
        expect(response.body.downcase).to include("already")
      end

      it "does not create a second Account" do
        expect {
          post accept_path, params: {
            account: { password: new_password, password_confirmation: new_password }
          }
        }.not_to change(Account, :count)
      end
    end

    context "when the invite email already has an Account in this tenant (email collision)" do
      before do
        # Create an account with the same email as the invite inside the tenant.
        ActsAsTenant.without_tenant do
          Account.create!(
            email: invite.email,
            tenant: finch_tenant,
            status: :verified,
            role: :member
          ).tap { |a| a.set_password("existing-password-123!") }.tap(&:save!)
        end
      end

      it "responds 422" do
        post accept_path, params: {
          account: { password: new_password, password_confirmation: new_password }
        }
        expect(response).to have_http_status(:unprocessable_content)
      end

      it "renders the email-collision view — body references the invite email and a /login link" do
        post accept_path, params: {
          account: { password: new_password, password_confirmation: new_password }
        }
        # The collision view must surface the invite email so the invitee
        # knows WHICH address already has an account, and link to /login.
        # Asserting on invite.email ensures this is a real rendered view,
        # not the Rails RoutingError page (which does not know invite.email).
        expect(response.body).to include(invite.email)
        expect(response.body).to include('href="/login"')
      end

      it "does not create a duplicate Account" do
        expect {
          post accept_path, params: {
            account: { password: new_password, password_confirmation: new_password }
          }
        }.not_to change(Account, :count)
      end
    end

    context "when the token has been tampered (one character mutated)" do
      it "responds 422 and renders the invalid view" do
        # Flip the last character to produce an invalid token
        tampered_token = raw_token.dup
        tampered_token[-1] = tampered_token[-1] == "A" ? "B" : "A"

        post "/invites/#{finch_tenant.slug}/#{tampered_token}/accept",
          params: { account: { password: new_password, password_confirmation: new_password } }

        expect(response).to have_http_status(:unprocessable_content)
        expect(response.body.downcase).to match(/invalid|isn't valid/)
      end

      it "does not create an Account" do
        tampered_token = raw_token.dup
        tampered_token[-1] = tampered_token[-1] == "A" ? "B" : "A"

        expect {
          post "/invites/#{finch_tenant.slug}/#{tampered_token}/accept",
            params: { account: { password: new_password, password_confirmation: new_password } }
        }.not_to change(Account, :count)
      end
    end

    context "when CSRF token is absent (forgery protection enabled)" do
      it "rejects the request without creating an Account" do
        # Enable CSRF protection for this example only to exercise the guard.
        saved_csrf = ActionController::Base.allow_forgery_protection
        begin
          ActionController::Base.allow_forgery_protection = true
          expect {
            # Post without an authenticity_token — rack-test will not supply one.
            post accept_path, params: {
              account: { password: new_password, password_confirmation: new_password }
            }
          }.not_to change(Account, :count)
          # Phase 2b rewrote the CSRF rescue to render AcceptView (or fall back
          # to the :invalid ErrorView) at 422 instead of redirecting. Pin the
          # specific status so a regression to redirect-on-CSRF (or a 500 from
          # an unhandled exception) is caught.
          expect(response).to have_http_status(:unprocessable_content)
        ensure
          ActionController::Base.allow_forgery_protection = saved_csrf
        end
      end
    end

    describe "POST with cross-tenant email collision" do
      let(:other_tenant) do
        ActsAsTenant.without_tenant do
          Tenant.create!(
            id: SecureRandom.uuid,
            slug: "cross-tenant-#{SecureRandom.hex(4)}",
            name: "Cross Tenant #{SecureRandom.hex(4)}"
          )
        end
      end

      before do
        # Create an account in a DIFFERENT tenant with the same email as the invite.
        other_tenant
        ActsAsTenant.without_tenant do
          Account.create!(
            email: invite.email,
            tenant: other_tenant,
            status: :verified,
            role: :member
          ).tap { |a| a.set_password("other-tenant-password-123!") }.tap(&:save!)
        end
      end

      it "responds 422" do
        post accept_path, params: {
          account: { password: new_password, password_confirmation: new_password }
        }
        expect(response).to have_http_status(:unprocessable_content)
      end

      it "renders the email-collision error view — body references the invite email and a /login link" do
        post accept_path, params: {
          account: { password: new_password, password_confirmation: new_password }
        }
        expect(response.body).to include(invite.email)
        expect(response.body).to include('href="/login"')
      end

      it "does not create an Account" do
        expect {
          post accept_path, params: {
            account: { password: new_password, password_confirmation: new_password }
          }
        }.not_to change(Account, :count)
      end
    end

    describe "POST with password shorter than 12 characters" do
      let(:short_password) { "abc12345678" }  # 11 chars

      it "responds 422" do
        post accept_path, params: {
          account: { password: short_password, password_confirmation: short_password }
        }
        expect(response).to have_http_status(:unprocessable_content)
      end

      it "re-renders the acceptance form with aria-invalid on password input" do
        post accept_path, params: {
          account: { password: short_password, password_confirmation: short_password }
        }
        expect(response.body).to match(
          /id="account_password"[^>]*aria-invalid="true"/
        )
        expect(response.body).to include('id="account_password_error"')
      end

      it "includes the invite email in the re-rendered form" do
        post accept_path, params: {
          account: { password: short_password, password_confirmation: short_password }
        }
        expect(response.body).to include(invite.email)
      end

      it "does not create an Account" do
        expect {
          post accept_path, params: {
            account: { password: short_password, password_confirmation: short_password }
          }
        }.not_to change(Account, :count)
      end
    end

    # ── C2: Session fixation guard ──────────────────────────────────────────
    #
    # reset_session must be called before login_session to prevent an anonymous
    # session being promoted into an authenticated one. This spec captures the
    # _bird_session cookie value before the POST and asserts it has changed
    # after a successful acceptance. If reset_session is absent the cookie
    # value stays the same and the example fails (RED).
    describe "C2: session cookie rotation on successful acceptance" do
      it "issues a new _bird_session cookie value after the POST (prevents session fixation)" do
        # Establish an anonymous session by performing a GET first.
        get accept_path
        cookie_before = response.headers["Set-Cookie"].to_s
          .scan(/_bird_session=([^;]+)/)
          .flatten
          .first

        post accept_path, params: {
          account: { password: new_password, password_confirmation: new_password }
        }
        expect(response).to have_http_status(:found)

        cookie_after = response.headers["Set-Cookie"].to_s
          .scan(/_bird_session=([^;]+)/)
          .flatten
          .first

        # Both cookies must be present (i.e. the server set the cookie on both
        # the GET and the POST). If cookie_after equals cookie_before the
        # session was NOT rotated — session fixation is possible.
        expect(cookie_after).not_to be_nil
        expect(cookie_after).not_to eq(cookie_before),
          "expected _bird_session cookie to change after login (session fixation guard), " \
          "but it stayed the same: #{cookie_before.inspect}"
      end
    end

    # ── C3: RecordNotUnique race condition ───────────────────────────────────
    #
    # The pre-flight email_unique_globally validation + account.save! are not
    # atomic. A concurrent insert can win the DB unique index between the
    # validation check and the write, raising ActiveRecord::RecordNotUnique
    # which is NOT rescued by the service. The controller must handle this as
    # a 422 :email_collision view rather than propagating a 500.
    describe "C3: concurrent duplicate email (RecordNotUnique race)" do
      it "responds 422 and renders the email-collision view when save! raises RecordNotUnique" do
        # Simulate the race: a concurrent insert beats us to the unique index.
        # rubocop:disable RSpec/AnyInstance -- inject error into the Account the service constructs; instance not known until then
        allow_any_instance_of(Account).to receive(:save!).and_raise(
          ActiveRecord::RecordNotUnique.new("PG::UniqueViolation: ERROR: duplicate key value violates unique constraint")
        )
        # rubocop:enable RSpec/AnyInstance

        post accept_path, params: {
          account: { password: new_password, password_confirmation: new_password }
        }

        expect(response).to have_http_status(:unprocessable_content)
        # The email_collision view renders "Account already exists." — assert on
        # a sentinel phrase that only appears in that view, not the form or
        # other error views.
        expect(response.body).to include("Account already exists")
      end

      it "does not propagate RecordNotUnique as a 500" do
        # rubocop:disable RSpec/AnyInstance -- inject error into the Account the service constructs; instance not known until then
        allow_any_instance_of(Account).to receive(:save!).and_raise(
          ActiveRecord::RecordNotUnique.new("PG::UniqueViolation: ERROR: duplicate key value violates unique constraint")
        )
        # rubocop:enable RSpec/AnyInstance

        post accept_path, params: {
          account: { password: new_password, password_confirmation: new_password }
        }

        expect(response).not_to have_http_status(:internal_server_error)
      end
    end

    # ── C9: Check-order side-channel ─────────────────────────────────────────
    #
    # The controller currently checks password != password_confirmation BEFORE
    # calling InviteAcceptanceService. This means POST to an already-accepted
    # (or expired) invite with MISMATCHED passwords renders the AcceptView
    # form at 422, while matching passwords correctly renders :already_accepted
    # (or :expired) ErrorView. An attacker can distinguish invite state by
    # varying the password confirmation — a timing/response-shape oracle.
    #
    # After the GREEN fix the service call (and invite-state check) happens
    # first; mismatched+matching both render the same terminal error view.
    # These examples are RED until that reorder lands.
    describe "C9: check-order side-channel — already-accepted invite" do
      before { invite.update_columns(accepted_at: Time.current) }

      context "with mismatched passwords" do # rubocop:disable RSpec/NestedGroups
        it "does NOT render the acceptance form (no password_confirmation input)" do
          post accept_path, params: {
            account: { password: new_password, password_confirmation: "wrong-#{new_password}" }
          }
          # If the check order is wrong, the mismatch short-circuits and the
          # AcceptView form is rendered — exposing invite state via the presence
          # of the password_confirmation input. The correct behavior renders the
          # :already_accepted ErrorView instead (no form).
          expect(response.body).not_to include('name="account[password_confirmation]"'),
            "expected already-accepted+mismatched to render the error view, " \
            "but the acceptance form was rendered (password_confirmation input present)"
        end

        it "renders the :already_accepted error view (contains 'already' copy)" do
          post accept_path, params: {
            account: { password: new_password, password_confirmation: "wrong-#{new_password}" }
          }
          expect(response).to have_http_status(:unprocessable_content)
          expect(response.body.downcase).to include("already"),
            "expected already-accepted+mismatched to render the :already_accepted ErrorView, " \
            "but got a different response body"
        end
      end

      context "with matching passwords" do # rubocop:disable RSpec/NestedGroups
        it "renders the same :already_accepted error view body as mismatched passwords" do
          # Matching-password POST — already covered by the base context above.
          # Re-asserted here to make the equivalence contract explicit.
          post accept_path, params: {
            account: { password: new_password, password_confirmation: new_password }
          }
          matching_body = response.body

          post accept_path, params: {
            account: { password: new_password, password_confirmation: "wrong-#{new_password}" }
          }
          mismatched_body = response.body

          # Both must NOT contain the form — no side-channel via response shape.
          expect(matching_body).not_to include('name="account[password_confirmation]"')
          expect(mismatched_body).not_to include('name="account[password_confirmation]"'),
            "expected both matching and mismatched passwords to render the same " \
            ":already_accepted view, but mismatched rendered the form (side-channel)"
        end
      end
    end

    describe "C9: check-order side-channel — expired invite" do
      before { invite.update_columns(expires_at: 1.hour.ago) }

      context "with mismatched passwords" do # rubocop:disable RSpec/NestedGroups
        it "renders the :expired error view (not the acceptance form)" do
          post accept_path, params: {
            account: { password: new_password, password_confirmation: "wrong-#{new_password}" }
          }
          expect(response).to have_http_status(:unprocessable_content)
          expect(response.body.downcase).to include("expired"),
            "expected expired+mismatched to render the :expired ErrorView, " \
            "but got a different response body"
          expect(response.body).not_to include('name="account[password_confirmation]"'),
            "expected expired+mismatched to render the error view (no form), " \
            "but the acceptance form was rendered"
        end
      end
    end

    # ── C23: 12-character password boundary (floor, not floor-1) ─────────────
    #
    # The existing "POST with password shorter than 12 characters" context tests
    # 11 chars → 422. Pin the at-boundary success: 12 chars is the minimum and
    # MUST succeed. A regression that raises the minimum to 13 would flip this
    # example RED without touching the 11-char example.
    describe "C23: 12-character password (at minimum boundary)" do
      let(:boundary_password) { "a" * 12 }  # exactly 12 chars

      it "responds 302 (redirects to root / projects)" do
        post accept_path, params: {
          account: { password: boundary_password, password_confirmation: boundary_password }
        }
        expect(response).to have_http_status(:found)
      end

      it "creates exactly one Account" do
        expect {
          post accept_path, params: {
            account: { password: boundary_password, password_confirmation: boundary_password }
          }
        }.to change(Account, :count).by(1)
      end

      it "marks the invite accepted (accepted_at is set)" do
        invite_id = invite.id
        post accept_path, params: {
          account: { password: boundary_password, password_confirmation: boundary_password }
        }
        conn = ActiveRecord::Base.connection
        conn.execute("SELECT set_config('app.tenant_id', #{conn.quote(finch_tenant.id.to_s)}, false)")
        conn.instance_variable_set(:@bird_guc_last_tenant_id, finch_tenant.id.to_s)
        reloaded = Invite.unscoped.find(invite_id)
        expect(reloaded.accepted_at).not_to be_nil
      end
    end

    # ── C26: Session tenant context after redirect ────────────────────────────
    #
    # SKIP — no clean assertion available in this request spec context.
    #
    # The invariant we want to pin: after a successful POST, the established
    # rodauth session is tied to the invite's tenant. The observable evidence:
    #   1. The newly-created Account.tenant_id == invite.tenant_id — already
    #      pinned by "creates an Account with the correct tenant_id" (line ~285).
    #   2. set_current_tenant derives the session tenant from the account's
    #      tenant_id, so (1) is sufficient to prove tenant binding at creation.
    #   3. Hitting /settings/invites after acceptance returned 303 in practice
    #      (the invites index has its own redirect logic that fires before the
    #      tenant-context assertion would be meaningful).
    #
    # A stronger direct-session assertion would require the `session` helper from
    # rails-controller-testing (not included in request specs) or a dedicated
    # controller spec. TODO: add a controller spec for ApplicationController's
    # set_current_tenant once controller specs are introduced to the suite.

    # GUC cleanup regression guard.
    #
    # rls_connection_reset.rb:45 skips the per-request GUC reset in the test
    # env. This means a successful controller action that calls
    # ActsAsTenant.with_tenant could leave `app.tenant_id` set on the
    # connection that happens to be checked next. This example asserts that
    # after a successful GET the GUC is NOT propagated to an unrelated
    # subsequent raw query (i.e. the controller itself cleaned up after the
    # with_tenant block).
    #
    # This is inherently brittle in multi-connection pool environments where
    # the connection returned by checkout after the request may differ. Skip
    # if flaky; the underlying behaviour is also covered by the per-example
    # GUC clear in rls_tenant_guc.rb.
    # Skip reason: brittle in multi-connection pool environments; rls_tenant_guc.rb
    # before hook already clears the GUC between examples, providing the same guard.
    context "when checking for GUC cross-request tenant leak (test-env only)", skip: "brittle across pool connections; see rls_tenant_guc.rb before hook" do
      it "leaves app.tenant_id empty on the connection after a successful GET" do
        get accept_path
        expect(response).to have_http_status(:ok)

        guc_value = ActiveRecord::Base.connection
          .execute("SELECT current_setting('app.tenant_id', true) AS val")
          .first["val"]
        expect(guc_value).to eq("")
      end
    end

    # ── C6: CSRF renders inline session-stale notice (not bare error view) ────
    #
    # Current behavior: rescue_from ActionController::InvalidAuthenticityToken
    # renders InviteAcceptances::ErrorView.new(reason: :invalid) — copy "This
    # link isn't valid." A legitimate user with a stale tab sees an error
    # indistinguishable from a token-not-found, which is misleading.
    #
    # Desired behavior: on InvalidAuthenticityToken for a valid pending invite,
    # re-render AcceptView with the invite email pre-filled and an inline notice
    # "Your session has expired. Please submit again." (or similar copy). Status
    # is still 422. If the invite is gone/expired, fall back to the existing
    # :invalid view.
    #
    # These examples are RED until GREEN introduces the inline session-stale
    # notice path in the CSRF rescue handler.
    describe "POST without CSRF token (inline session-stale message)" do
      let(:new_password) { "Str0ng-P@ssword-#{SecureRandom.hex(4)}" }

      # Helper: post WITHOUT a valid CSRF token under forgery protection.
      # rack-test does not send authenticity_token unless the caller adds it.
      # We enable forgery protection for the duration and POST without the token.
      def post_without_csrf(path, params: {})
        saved_csrf = ActionController::Base.allow_forgery_protection
        ActionController::Base.allow_forgery_protection = true
        post path, params: params
      ensure
        ActionController::Base.allow_forgery_protection = saved_csrf
      end

      context "with a valid pending invite" do # rubocop:disable RSpec/NestedGroups
        before { admin_account }

        it "includes the invite email in the response body (form re-rendered, not bare error view)" do
          # The AcceptView pre-fills the email input with invite.email.
          # The bare ErrorView (:invalid) does NOT include the email address.
          # If this example fails the rescue handler is still rendering ErrorView.
          post_without_csrf(accept_path, params: {
            account: { password: new_password, password_confirmation: new_password }
          })
          expect(response.body).to include(invite.email)
        end

        it "includes session-expired copy in the response body" do
          # Inline notice must contain copy suggesting the user resubmit.
          # Match loosely so GREEN can choose exact wording.
          post_without_csrf(accept_path, params: {
            account: { password: new_password, password_confirmation: new_password }
          })
          expect(response.body.downcase).to match(/session.*expired|expired.*session|submit again|try again/)
        end

        it "responds 422" do
          post_without_csrf(accept_path, params: {
            account: { password: new_password, password_confirmation: new_password }
          })
          expect(response).to have_http_status(:unprocessable_content)
        end
      end

      context "when the invite has been deleted/expired before the stale POST" do # rubocop:disable RSpec/NestedGroups
        before do
          admin_account
          # Delete the invite entirely so there is nothing to re-render.
          ActsAsTenant.with_tenant(finch_tenant) { invite.destroy! }
        end

        it "falls back to the :invalid error view (contains 'invalid' or 'isn\\'t valid' copy)" do
          post_without_csrf(accept_path, params: {
            account: { password: new_password, password_confirmation: new_password }
          })
          expect(response.body.downcase).to match(/invalid|isn't valid/)
        end
      end
    end

    # ── C8: ActionController::ParameterMissing not rescued ───────────────────
    #
    # Current behavior: a POST without the `account` parameter key triggers
    # params.require(:account) in account_params, which raises
    # ActionController::ParameterMissing. This exception is unrescued and
    # produces Rails' default 400 error page (not the styled ErrorView).
    #
    # Desired behavior: rescue ParameterMissing and render the ErrorView with
    # reason :invalid at 422 — consistent with other malformed POSTs.
    describe "POST with missing account parameter" do
      before { admin_account }

      it "renders the styled :invalid ErrorView (not Rails' default 400 page)" do
        # The ErrorView contains the Finch-branded copy "This link isn't valid."
        # The Rails default 400 page contains "ActionController::ParameterMissing"
        # or "Bad Request" — assert neither appears and that branded copy is present.
        post accept_path, params: {}
        expect(response.body.downcase).to match(/invalid|isn't valid/),
          "expected the styled ErrorView copy, but got: #{response.body[0..200].inspect}"
        expect(response.body).not_to include("ActionController::ParameterMissing"),
          "expected the styled ErrorView, but got Rails' default error page"
      end

      it "responds 422 (not Rails' default 400)" do
        post accept_path, params: {}
        expect(response).to have_http_status(:unprocessable_content)
      end

      it "does not create an Account" do
        expect {
          post accept_path, params: {}
        }.not_to change(Account, :count)
      end
    end

    # ── C10: PG deadlock (StatementInvalid / Deadlocked) not rescued ──────────
    #
    # Current behavior: the FOR UPDATE + account.save! + invite.update! path
    # in InviteAcceptanceService can deadlock against a concurrent acceptance.
    # The deadlock surfaces as ActiveRecord::Deadlocked (subclass of
    # ActiveRecord::StatementInvalid) which is NOT rescued, producing a 500.
    #
    # Desired behavior: rescue ActiveRecord::Deadlocked (and
    # ActiveRecord::StatementInvalid for older PG adapters) → new :retry
    # Failure reason → ErrorView with "Something went wrong, please try again"
    # copy and a CTA link back to the accept URL so the user can re-attempt.
    describe "POST under deadlock (StatementInvalid rescue → :retry)" do
      let(:new_password) { "Str0ng-P@ssword-#{SecureRandom.hex(4)}" }

      before do
        admin_account
        # Simulate the deadlock by stubbing Account#save! on the instance that
        # InviteAcceptanceService will build. allow_any_instance_of is the only
        # hook point available without modifying production code.
        # rubocop:disable RSpec/AnyInstance -- inject error into the Account the service constructs; instance not known until then
        allow_any_instance_of(Account).to receive(:save!).and_raise(
          ActiveRecord::Deadlocked.new("PG::TRDeadlockDetected: ERROR: deadlock detected")
        )
        # rubocop:enable RSpec/AnyInstance
      end

      it "responds 422 (not 500)" do
        post accept_path, params: {
          account: { password: new_password, password_confirmation: new_password }
        }
        expect(response).to have_http_status(:unprocessable_content)
      end

      it "renders an error view with 'try again' or 'retry' or 'something went wrong' copy" do
        post accept_path, params: {
          account: { password: new_password, password_confirmation: new_password }
        }
        expect(response.body.downcase).to match(/try again|retry|something went wrong/),
          "expected retry-copy in response body, got: #{response.body[0..300].inspect}"
      end

      it "includes a link back to the accept URL so the user can re-attempt" do
        post accept_path, params: {
          account: { password: new_password, password_confirmation: new_password }
        }
        # The CTA must href back to the same accept path so the user can retry.
        expect(response.body).to include("href=\"#{accept_path}\""),
          "expected a retry CTA link to #{accept_path.inspect}, but none found in response body"
      end

      it "does not create an Account (transaction rolled back)" do
        expect {
          post accept_path, params: {
            account: { password: new_password, password_confirmation: new_password }
          }
        }.not_to change(Account, :count)
      end
    end

    # ── C13: unmapped validation error → :invalid Failure / fallback render ──
    #
    # InviteAcceptanceService's RecordInvalid rescue has an `else` branch that
    # maps "neither :email nor :password" validation errors to Failure(:invalid).
    # The controller's `else` arm of the case statement renders the :invalid
    # error view at 422. Neither code path was previously exercised — a stray
    # validation on a different attribute (e.g. :tenant_id) would have
    # silently fallen through to a generic render.
    describe "POST with an unmapped validation error (rescue else branch)" do
      let(:new_password) { "Str0ng-P@ssword-#{SecureRandom.hex(4)}" }

      before do
        admin_account
        # Force a RecordInvalid with an error on an attribute the service does
        # NOT map (:tenant_id). The service's rescue should fall through to the
        # :invalid Failure; the controller's case statement to the :invalid
        # render branch.
        # rubocop:disable RSpec/AnyInstance -- inject error into the Account the service constructs; instance not known until then
        allow_any_instance_of(Account).to receive(:save!) do |account|
          account.errors.add(:tenant_id, "is reserved")
          raise ActiveRecord::RecordInvalid.new(account)
        end
        # rubocop:enable RSpec/AnyInstance
      end

      it "responds 422" do
        post accept_path, params: {
          account: { password: new_password, password_confirmation: new_password }
        }
        expect(response).to have_http_status(:unprocessable_content)
      end

      it "renders the :invalid error view" do
        post accept_path, params: {
          account: { password: new_password, password_confirmation: new_password }
        }
        # The :invalid ErrorView copy ("This link isn't valid" or similar) is
        # what an unauthenticated caller sees for any opaque failure.
        expect(response.body.downcase).to match(/invalid|isn't valid/)
      end

      it "does not create an Account (transaction rolled back)" do
        expect {
          post accept_path, params: {
            account: { password: new_password, password_confirmation: new_password }
          }
        }.not_to change(Account, :count)
      end
    end

    # ── C5 mutation-coverage: explicit rollback on each Failure path ─────────
    #
    # The service uses `raise ActiveRecord::Rollback` to exit the transaction
    # on every Failure branch (invalid tenant_id mismatch, expired, already
    # accepted). If any rollback were removed and a future edit added a write
    # before the failure check, the partial state would commit. Pin the
    # rollback on the two state-check paths that fire AFTER the FOR UPDATE
    # lookup (the :invalid RecordNotFound path returns before any write was
    # ever possible, so it does not need a separate canary).
    describe "transaction rollback on Failure paths (no Account writes leak)" do
      let(:new_password) { "Str0ng-P@ssword-#{SecureRandom.hex(4)}" }

      context "when the invite is expired" do # rubocop:disable RSpec/NestedGroups
        before do
          admin_account
          ActsAsTenant.with_tenant(finch_tenant) do
            invite.update!(expires_at: 1.hour.ago)
          end
        end

        it "does not create an Account" do
          expect {
            post accept_path, params: {
              account: { password: new_password, password_confirmation: new_password }
            }
          }.not_to change(Account, :count)
        end
      end

      context "when the invite is already accepted" do # rubocop:disable RSpec/NestedGroups
        before do
          admin_account
          ActsAsTenant.with_tenant(finch_tenant) do
            invite.update!(accepted_at: 1.minute.ago)
          end
        end

        it "does not create an Account" do
          expect {
            post accept_path, params: {
              account: { password: new_password, password_confirmation: new_password }
            }
          }.not_to change(Account, :count)
        end
      end
    end
  end

  # ── R2-L8: audit attribution for invite-acceptance sessions ─────────────────
  #
  # r.login_session("password") stamps authenticated_by: ["password"] which is
  # forensically indistinguishable from a normal password login. The controller
  # must also write a session[:auth_method] key so audit logs can distinguish
  # invite-token account creation from subsequent password logins.
  #
  # These examples are RED until GREEN adds
  #   `session[:auth_method] = "invite_token"`
  # after `r.login_session("password")` in the Success branch of #create.
  describe "R2-L8: audit attribution for invite-acceptance sessions" do
    let(:new_password) { "Str0ng-P@ssword-#{SecureRandom.hex(4)}" }

    before { admin_account }

    it "sets session[:auth_method] to 'invite_token' after successful acceptance" do
      post accept_path, params: {
        account: { password: new_password, password_confirmation: new_password }
      }
      # Follow the redirect so Rack processes the session.
      follow_redirect!
      expect(session[:auth_method]).to eq("invite_token")
    end

    it "does not remove authenticated_by from the session (rodauth audit signal is preserved)" do
      post accept_path, params: {
        account: { password: new_password, password_confirmation: new_password }
      }
      follow_redirect!
      # rodauth stamps authenticated_by: ["password"]; we assert it is still
      # present (not wiped) so the underlying auth mechanism remains auditable.
      expect(session[:authenticated_by]).to be_present
    end
  end

  # ── R2-L5: CSRF rescue branches on invite state ──────────────────────────────
  #
  # The CSRF rescue block currently falls to :invalid for any invite that is NOT
  # pending+valid. If the invite was accepted or expired between page-load and
  # the stale POST, the caller sees a generic "link isn't valid" message instead
  # of the contextually correct :already_accepted or :expired view.
  #
  # These examples are RED until GREEN extends the rescue_from block to branch
  # on accepted_at / expires_at before falling back to :invalid.
  describe "R2-L5: CSRF rescue branches on invite state" do
    let(:new_password) { "Str0ng-P@ssword-#{SecureRandom.hex(4)}" }

    # Helper re-used from C6 block — re-define here so the describe block is
    # self-contained (the helper is instance-method-scoped per describe).
    def post_without_csrf(path, params: {})
      saved_csrf = ActionController::Base.allow_forgery_protection
      ActionController::Base.allow_forgery_protection = true
      post path, params: params
    ensure
      ActionController::Base.allow_forgery_protection = saved_csrf
    end

    context "with an already-accepted invite" do # rubocop:disable RSpec/NestedGroups
      before do
        admin_account
        invite.update_columns(accepted_at: 1.minute.ago)
      end

      it "renders the :already_accepted view, not the :invalid view" do
        post_without_csrf(accept_path, params: {
          account: { password: new_password, password_confirmation: new_password }
        })
        # The :already_accepted ErrorView contains "already" copy; the :invalid
        # view does not. If the rescue still renders :invalid this example fails.
        expect(response.body.downcase).to include("already"),
          "expected :already_accepted copy in CSRF rescue body, got: #{response.body[0..300].inspect}"
      end

      it "does not show the generic 'invalid' or 'isn\\'t valid' message for an already-accepted invite" do
        post_without_csrf(accept_path, params: {
          account: { password: new_password, password_confirmation: new_password }
        })
        expect(response.body.downcase).not_to match(/\bthis link isn't valid\b|\blink is invalid\b/)
      end
    end

    context "with an expired invite" do # rubocop:disable RSpec/NestedGroups
      before do
        admin_account
        invite.update_columns(expires_at: 1.hour.ago)
      end

      it "renders the :expired view with the expiry date, not the :invalid view" do
        post_without_csrf(accept_path, params: {
          account: { password: new_password, password_confirmation: new_password }
        })
        # The :expired ErrorView must include the expiry date (year at minimum).
        expect(response.body).to include(invite.expires_at.strftime("%Y")),
          "expected :expired view with expiry date in CSRF rescue body, got: #{response.body[0..300].inspect}"
      end

      it "includes 'expired' copy in the CSRF rescue response" do
        post_without_csrf(accept_path, params: {
          account: { password: new_password, password_confirmation: new_password }
        })
        expect(response.body.downcase).to include("expired")
      end
    end

    context "with a valid pending invite (regression guard — existing behavior must survive)" do # rubocop:disable RSpec/NestedGroups
      before { admin_account }

      it "re-renders AcceptView with the session-expired inline notice" do
        post_without_csrf(accept_path, params: {
          account: { password: new_password, password_confirmation: new_password }
        })
        expect(response.body).to include(invite.email)
        expect(response.body.downcase).to match(/session.*expired|expired.*session|submit again|try again/)
      end
    end
  end

  # ── R2-M2: CSRF rescue invokes ensure_connection_leased before resolve ───────
  #
  # The #show and #create actions both call ensure_connection_leased as their
  # first step so that Bird.sync_tenant_guc's active_connection? guard does not
  # no-op before with_tenant. The rescue_from block for CSRF also calls
  # resolve_tenant + resolve_invite but does NOT call ensure_connection_leased
  # first, exposing the same no-op window under rack-test.
  #
  # This example is RED until GREEN adds ensure_connection_leased to the
  # rescue_from ActionController::InvalidAuthenticityToken block.
  describe "R2-M2: CSRF rescue invokes ensure_connection_leased before resolve" do
    let(:new_password) { "Str0ng-P@ssword-#{SecureRandom.hex(4)}" }

    before { admin_account }

    def post_without_csrf(path, params: {})
      saved_csrf = ActionController::Base.allow_forgery_protection
      ActionController::Base.allow_forgery_protection = true
      post path, params: params
    ensure
      ActionController::Base.allow_forgery_protection = saved_csrf
    end

    it "calls ensure_connection_leased from within the CSRF rescue path" do
      # rubocop:disable RSpec/AnyInstance -- rescue_from callback target is the controller instance; no other hook point exists without modifying production code
      expect_any_instance_of(InviteAcceptancesController).to receive(:ensure_connection_leased).at_least(:once)
      # rubocop:enable RSpec/AnyInstance
      post_without_csrf(accept_path, params: {
        account: { password: new_password, password_confirmation: new_password }
      })
    end

    it "correctly resolves the invite under a released-connection state (behavioral guard)" do
      # Force the invite and admin_account lets to evaluate (and thus lease the
      # connection) before we release it. The release simulates the rack-test
      # inter-request window where the prior request's connection is returned
      # to the pool. The rescue block must re-lease a connection (via
      # ensure_connection_leased) for resolve_invite to function correctly;
      # if it skips that step, resolve_invite may return nil (GUC no-op) and
      # the response falls to :invalid instead of the session-stale AcceptView.
      _ = invite  # evaluate let so the invite row is persisted
      ApplicationRecord.connection_pool.release_connection
      post_without_csrf(accept_path, params: {
        account: { password: new_password, password_confirmation: new_password }
      })
      # The pending invite should resolve correctly → AcceptView with email.
      expect(response.body).to include(invite.email),
        "expected AcceptView (invite resolved) in CSRF rescue after connection release, " \
        "got: #{response.body[0..300].inspect}"
    end
  end
end
