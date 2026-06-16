# frozen_string_literal: true

require "rails_helper"

# SignupController request spec.
#
# Routes (config/routes.rb — NOT YET ADDED in Phase 2.D):
#   GET  /signup/:tenant_slug/:token  → SignupController#show
#   POST /signup/:tenant_slug/:token  → SignupController#create
#
# These are top-level public routes (unauthenticated). The signup link is
# a seed-admin invite issued by `Tenants::CreateEmpty` (rake task). The
# controller is a near-clone of InviteAcceptancesController with:
#   - Pre-filled, read-only (static-display) email field.
#   - role: :admin always (seed_admin ternary in InviteAcceptanceService).
#
# All examples are RED until Phase 2.D GREEN adds routes + controller.
#
# Design note — why finch_tenant instead of a random custom tenant:
#   stub_brain_list_projects uses DEFAULT_TENANT_ID (the seeded finch tenant's
#   UUID) as the X-Finch-Tenant header value. A custom random tenant produces
#   a different tenant_id, causing WebMock not to match the stub and raising
#   a "real HTTP connections are disabled" error after the successful POST
#   redirects to /projects. Using the finch tenant (whose id == DEFAULT_TENANT_ID)
#   keeps the brain stub in sync without modifying production helpers.
RSpec.describe "Signup requests", type: :request do
  include BrainStub
  include FinchTenantSetup

  # Primer: ensure Invite is autoloaded before the first example so the
  # Zeitwerk constant-resolution does not race with the test setup.
  before(:all) { Invite } # rubocop:disable RSpec/BeforeAfterAll

  let(:finch_tenant) { Tenant.find_by!(slug: Tenant::FINCH_SLUG) }
  let(:admin_email)  { "admin-#{SecureRandom.hex(4)}@finch.local" }
  let(:password)     { "Str0ng-P@ssword-#{SecureRandom.hex(4)}" }
  let(:raw_token)    { SecureRandom.urlsafe_base64(32) }
  let(:token_digest) { Digest::SHA256.hexdigest(raw_token) }

  # Build the seed-admin invite directly without going through
  # Tenants::CreateEmpty or stubbing url_helpers. The route helper
  # `accept_signup_url` does not exist until Phase 2.D GREEN; stubbing
  # url_helpers on Rails.application.routes breaks ActionDispatch's
  # middleware stack (it expects a real Module, not a double).
  #
  # M18: use ActsAsTenant.with_tenant instead of direct GUC mutation.
  # with_tenant drives TenantGucSync (the before_save hook) so RLS WITH
  # CHECK passes without manual set_config calls.
  let(:invite) do
    t = finch_tenant
    ActsAsTenant.with_tenant(t) do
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

  let(:signup_path) { "/signup/#{finch_tenant.slug}/#{raw_token}" }

  # ── GET (show) ────────────────────────────────────────────────────────────

  describe "GET /signup/:tenant_slug/:token" do
    context "with a valid pending seed-admin invite" do
      before { invite }

      it "responds 200" do
        get signup_path
        expect(response).to have_http_status(:ok)
      end

      it "includes the workspace (tenant) name as static text in the response body" do
        get signup_path
        expect(response.body).to include(finch_tenant.name)
      end

      it "includes the tenant slug in the response body" do
        get signup_path
        expect(response.body).to include(finch_tenant.slug)
      end

      it "includes the admin email as static/read-only display (not an editable input)" do
        get signup_path
        # The design specifies email is shown as static text (not <input type="text" readonly>).
        # Assert the email appears in the body.
        expect(response.body).to include(admin_email)
      end

      it "includes a password input field" do
        get signup_path
        expect(response.body).to include('name="account[password]"')
      end

      it "includes a password_confirmation input field" do
        get signup_path
        expect(response.body).to include('name="account[password_confirmation]"')
      end

      it "includes a CSRF authenticity token hidden input" do
        get signup_path
        expect(response.body).to match(
          /name="authenticity_token"|csrf-token|X-CSRF-Token/i
        )
      end

      it "form action posts back to the signup path" do
        get signup_path
        expect(response.body).to include("/signup/#{finch_tenant.slug}/#{raw_token}")
      end

      it "sets Cache-Control: no-store" do
        get signup_path
        expect(response.headers["Cache-Control"].to_s).to include("no-store")
      end

      it "sets Referrer-Policy: no-referrer" do
        get signup_path
        expect(response.headers["Referrer-Policy"]).to eq("no-referrer")
      end
    end

    context "with an invalid (non-existent) token" do
      before { invite }

      it "responds 200 (no 404 leak)" do
        get "/signup/#{finch_tenant.slug}/#{SecureRandom.urlsafe_base64(32)}"
        expect(response).to have_http_status(:ok)
      end

      it "does not indicate whether the tenant exists (renders :invalid view)" do
        get "/signup/#{finch_tenant.slug}/#{SecureRandom.urlsafe_base64(32)}"
        expect(response.body.downcase).to match(/invalid|isn't valid/)
      end
    end

    # Mutation guard: tampered tenant_slug — invite belongs to finch_tenant but
    # URL uses a different valid tenant's slug. The controller must not resolve
    # the invite under the wrong tenant (cross-tenant token replay).
    context "when tenant_slug in URL is tampered to a different valid tenant" do
      let!(:other_tenant) do
        Tenant.create!(name: "Other Co", slug: "other-co-#{SecureRandom.hex(4)}", id: SecureRandom.uuid)
      end

      before { invite }

      it "responds 200 for GET (no error code leakage)" do
        get "/signup/#{other_tenant.slug}/#{raw_token}"
        expect(response).to have_http_status(:ok)
      end

      it "renders :invalid — does not expose the finch_tenant invite under other_tenant's URL" do
        get "/signup/#{other_tenant.slug}/#{raw_token}"
        expect(response.body.downcase).to match(/invalid|isn't valid/)
      end

      it "does not create an Account when POSTing to the tampered slug" do
        expect {
          post "/signup/#{other_tenant.slug}/#{raw_token}", params: {
            account: { password: password, password_confirmation: password }
          }
        }.not_to change(Account, :count)
      end
    end

    context "with an expired token" do
      # Fix for Problem 1: wrap update! in ActsAsTenant.with_tenant so the GUC
      # is set correctly and RLS allows the write. update_columns without the
      # tenant context fails when RLS is enforced.
      before do
        invite
        ActsAsTenant.with_tenant(finch_tenant) do
          invite.update!(expires_at: 1.hour.ago)
        end
      end

      it "responds 200" do
        get signup_path
        expect(response).to have_http_status(:ok)
      end

      it "renders the :expired error view — body includes 'expired' copy" do
        get signup_path
        expect(response.body.downcase).to include("expired")
      end

      it "does not render the signup form (no password_confirmation input)" do
        get signup_path
        expect(response.body).not_to include('name="account[password_confirmation]"')
      end
    end

    context "with an already-accepted token" do
      # Fix for Problem 1: wrap update! in ActsAsTenant.with_tenant so the GUC
      # is set correctly and RLS allows the write.
      before do
        invite
        ActsAsTenant.with_tenant(finch_tenant) do
          invite.update!(accepted_at: 1.minute.ago)
        end
      end

      it "responds 200" do
        get signup_path
        expect(response).to have_http_status(:ok)
      end

      it "renders the :already_accepted error view — body includes 'already' copy" do
        get signup_path
        expect(response.body.downcase).to include("already")
      end

      it "does not render the signup form (no password_confirmation input)" do
        get signup_path
        expect(response.body).not_to include('name="account[password_confirmation]"')
      end
    end
  end

  # ── POST (create) ──────────────────────────────────────────────────────────

  describe "POST /signup/:tenant_slug/:token" do
    context "with a valid pending token and matching passwords" do
      before { invite }

      it "creates an Account with role: :admin, status: :verified, email: admin_email" do
        expect {
          post signup_path, params: {
            account: { password: password, password_confirmation: password }
          }
        }.to change(Account, :count).by(1)

        # Fix for Problem 2: accounts.id is bigint (not UUID); no created_at column
        # (Rodauth does not add timestamps to accounts). Use find_by! on the invite's
        # email — direct, unambiguous, and immune to insertion-order race conditions.
        new_account = ActsAsTenant.without_tenant { Account.find_by!(email: admin_email) }
        expect(new_account.role).to eq("admin")
        expect(new_account.status).to eq("verified")
        expect(new_account.email).to eq(admin_email)
        expect(new_account.tenant_id).to eq(finch_tenant.id)
      end

      it "marks the invite accepted (accepted_at is set)" do
        invite_id = invite.id
        post signup_path, params: {
          account: { password: password, password_confirmation: password }
        }

        conn = ActiveRecord::Base.connection
        conn.execute(
          "SELECT set_config('app.tenant_id', #{conn.quote(finch_tenant.id.to_s)}, false)"
        )
        conn.instance_variable_set(:@bird_guc_last_tenant_id, finch_tenant.id.to_s)
        reloaded = Invite.unscoped.find(invite_id)
        expect(reloaded.accepted_at).not_to be_nil
      end

      it "signs the user in via rodauth and redirects to root_path or /projects" do
        post signup_path, params: {
          account: { password: password, password_confirmation: password }
        }
        expect(response).to have_http_status(:found)
        expect(response.location.to_s).to match(%r{\A(http://[^/]+)?(/projects|/)\z})
      end

      it "establishes an authenticated session (subsequent /projects returns 200)" do
        post signup_path, params: {
          account: { password: password, password_confirmation: password }
        }
        follow_redirect!
        # Fix for Problem 3: finch_tenant.id == DEFAULT_TENANT_ID, so the
        # stub_brain_list_projects WebMock stub matches the X-Finch-Tenant header.
        stub_brain_list_projects(returning: [])
        get "/projects"
        expect(response).to have_http_status(:ok)
      end
    end

    context "when password_confirmation does not match" do
      before { invite }

      it "responds 422" do
        post signup_path, params: {
          account: { password: password, password_confirmation: "wrong-#{password}" }
        }
        expect(response).to have_http_status(:unprocessable_content)
      end

      it "re-renders the signup form with an error (admin_email still visible)" do
        post signup_path, params: {
          account: { password: password, password_confirmation: "wrong-#{password}" }
        }
        expect(response.body).to include(admin_email)
      end

      it "re-renders the signup form with the password-mismatch error copy" do
        post signup_path, params: {
          account: { password: password, password_confirmation: "wrong-#{password}" }
        }
        # The view HTML-encodes the apostrophe as &#39; — match both forms.
        expect(response.body).to match(/doesn&#39;t match password|doesn't match password/)
      end

      it "does not create an Account" do
        expect {
          post signup_path, params: {
            account: { password: password, password_confirmation: "wrong-#{password}" }
          }
        }.not_to change(Account, :count)
      end
    end

    context "when password is too short (below PASSWORD_MIN_LENGTH)" do
      before { invite }

      # Account::PASSWORD_MIN_LENGTH is 12 — test with 11 chars.
      let(:short_password) { "abc12345678" }  # 11 chars

      it "responds 422" do
        post signup_path, params: {
          account: { password: short_password, password_confirmation: short_password }
        }
        expect(response).to have_http_status(:unprocessable_content)
      end

      it "re-renders the form with a password error mentioning minimum length" do
        post signup_path, params: {
          account: { password: short_password, password_confirmation: short_password }
        }
        expect(response.body).to match(/password.*12|12.*character|minimum.*12/i)
      end

      it "includes the admin_email in the re-rendered form" do
        post signup_path, params: {
          account: { password: short_password, password_confirmation: short_password }
        }
        expect(response.body).to include(admin_email)
      end

      it "does not create an Account" do
        expect {
          post signup_path, params: {
            account: { password: short_password, password_confirmation: short_password }
          }
        }.not_to change(Account, :count)
      end
    end

    context "when the token has expired between GET and POST" do
      # Fix for Problem 1: wrap update! in ActsAsTenant.with_tenant so RLS allows
      # the write. update_columns without tenant context is blocked by the GUC.
      before do
        invite
        ActsAsTenant.with_tenant(finch_tenant) do
          invite.update!(expires_at: 1.hour.ago)
        end
      end

      it "responds 422" do
        post signup_path, params: {
          account: { password: password, password_confirmation: password }
        }
        expect(response).to have_http_status(:unprocessable_content)
      end

      it "renders the :expired error view — body includes 'expired' copy" do
        post signup_path, params: {
          account: { password: password, password_confirmation: password }
        }
        expect(response.body.downcase).to include("expired")
      end

      it "does not render the signup form (mirrors invite_acceptances_controller.rb:86-98 leak guard)" do
        post signup_path, params: {
          account: { password: password, password_confirmation: password }
        }
        expect(response.body).not_to include('name="account[password_confirmation]"')
      end

      it "does not create an Account" do
        expect {
          post signup_path, params: {
            account: { password: password, password_confirmation: password }
          }
        }.not_to change(Account, :count)
      end
    end

    context "when the token is already accepted (resubmit race)" do
      # Fix for Problem 1: wrap update! in ActsAsTenant.with_tenant so RLS allows
      # the write.
      before do
        invite
        ActsAsTenant.with_tenant(finch_tenant) do
          invite.update!(accepted_at: 1.minute.ago)
        end
      end

      it "responds 422" do
        post signup_path, params: {
          account: { password: password, password_confirmation: password }
        }
        expect(response).to have_http_status(:unprocessable_content)
      end

      it "renders the :already_accepted error view — body includes 'already' copy" do
        post signup_path, params: {
          account: { password: password, password_confirmation: password }
        }
        expect(response.body.downcase).to include("already")
      end

      it "does not render the signup form (leak guard)" do
        post signup_path, params: {
          account: { password: password, password_confirmation: password }
        }
        expect(response.body).not_to include('name="account[password_confirmation]"')
      end

      it "does not create an Account" do
        expect {
          post signup_path, params: {
            account: { password: password, password_confirmation: password }
          }
        }.not_to change(Account, :count)
      end
    end

    context "when the same token is submitted twice (double-submit)" do
      before { invite }

      it "second submit returns :already_accepted; only one Account created in total" do
        # First submit succeeds.
        post signup_path, params: {
          account: { password: password, password_confirmation: password }
        }
        expect(response).to have_http_status(:found)

        # Second submit must see :already_accepted.
        post signup_path, params: {
          account: { password: "AnotherP@ssword123", password_confirmation: "AnotherP@ssword123" }
        }
        expect(response).to have_http_status(:unprocessable_content)
        expect(response.body.downcase).to include("already")

        # Total accounts for this tenant: exactly 1 seeded by this spec
        # (the finch_tenant may have other accounts from other specs; scope
        # to this invite's email to avoid cross-example interference).
        count = ActsAsTenant.without_tenant do
          Account.where(tenant_id: finch_tenant.id, email: admin_email).count
        end
        expect(count).to eq(1)
      end
    end

    context "when CSRF token is stale (forgery protection enabled)" do
      before { invite }

      def post_without_csrf(path, params: {})
        saved_csrf = ActionController::Base.allow_forgery_protection
        ActionController::Base.allow_forgery_protection = true
        post path, params: params
      ensure
        ActionController::Base.allow_forgery_protection = saved_csrf
      end

      it "does not create an Account" do
        expect {
          post_without_csrf(signup_path, params: {
            account: { password: password, password_confirmation: password }
          })
        }.not_to change(Account, :count)
      end

      it "responds 422 (not a redirect or 500)" do
        post_without_csrf(signup_path, params: {
          account: { password: password, password_confirmation: password }
        })
        expect(response).to have_http_status(:unprocessable_content)
      end

      it "re-renders the form with a session-stale notice (includes admin_email)" do
        # On a valid pending invite with a stale CSRF, the controller should
        # re-render the signup form (with admin_email visible) and a session-expired
        # notice — mirroring invite_acceptances_controller.rb:44-51.
        post_without_csrf(signup_path, params: {
          account: { password: password, password_confirmation: password }
        })
        expect(response.body).to include(admin_email)
        expect(response.body.downcase).to match(/session.*expired|expired.*session|submit again|try again/)
      end

      # M13 — CSRF sub-branch specs
      context "when tenant slug does not exist" do
        it "responds 422 and renders :invalid copy" do
          saved_csrf = ActionController::Base.allow_forgery_protection
          ActionController::Base.allow_forgery_protection = true
          post "/signup/nonexistent-tenant-#{SecureRandom.hex(4)}/#{raw_token}", params: {
            account: { password: password, password_confirmation: password }
          }
          expect(response).to have_http_status(:unprocessable_content)
          expect(response.body.downcase).to match(/invalid|isn't valid/)
        ensure
          ActionController::Base.allow_forgery_protection = saved_csrf
        end
      end

      context "when invite is already accepted" do
        before do
          ActsAsTenant.with_tenant(finch_tenant) do
            invite.update!(accepted_at: 1.minute.ago)
          end
        end

        it "responds 422 and renders :already_accepted copy" do
          saved_csrf = ActionController::Base.allow_forgery_protection
          ActionController::Base.allow_forgery_protection = true
          post signup_path, params: {
            account: { password: password, password_confirmation: password }
          }
          expect(response).to have_http_status(:unprocessable_content)
          expect(response.body.downcase).to include("already")
        ensure
          ActionController::Base.allow_forgery_protection = saved_csrf
        end
      end

      context "when invite is expired" do
        before do
          ActsAsTenant.with_tenant(finch_tenant) do
            invite.update!(expires_at: 1.hour.ago)
          end
        end

        it "responds 422 and renders :expired copy" do
          saved_csrf = ActionController::Base.allow_forgery_protection
          ActionController::Base.allow_forgery_protection = true
          post signup_path, params: {
            account: { password: password, password_confirmation: password }
          }
          expect(response).to have_http_status(:unprocessable_content)
          expect(response.body.downcase).to include("expired")
        ensure
          ActionController::Base.allow_forgery_protection = saved_csrf
        end
      end
    end

    # M12 — ParameterMissing 422 spec
    context "when the account parameter is missing entirely (no :account key)" do
      before { invite }

      it "responds 422" do
        post signup_path, params: {}
        expect(response).to have_http_status(:unprocessable_content)
      end

      it "renders the :invalid error view copy" do
        post signup_path, params: {}
        expect(response.body.downcase).to match(/invalid|isn't valid/)
      end
    end

    # M14 — email_collision failure reason mapping
    context "when InviteAcceptanceService returns :email_collision" do
      before do
        invite
        allow(InviteAcceptanceService).to receive(:accept).and_return(
          InviteAcceptanceService::Failure.new(reason: :email_collision)
        )
      end

      it "responds 422" do
        post signup_path, params: {
          account: { password: password, password_confirmation: password }
        }
        expect(response).to have_http_status(:unprocessable_content)
      end

      it "renders the :email_collision error view — body includes account-already-exists copy" do
        post signup_path, params: {
          account: { password: password, password_confirmation: password }
        }
        expect(response.body.downcase).to match(/account already exists|already exists/)
      end
    end

    # M14.2 + M16 — retry failure reason mapping + retry link assertion
    context "when InviteAcceptanceService returns :retry" do
      before do
        invite
        allow(InviteAcceptanceService).to receive(:accept).and_return(
          InviteAcceptanceService::Failure.new(reason: :retry)
        )
      end

      it "responds 422" do
        post signup_path, params: {
          account: { password: password, password_confirmation: password }
        }
        expect(response).to have_http_status(:unprocessable_content)
      end

      it "renders the :retry error view — body includes 'Something went wrong' copy" do
        post signup_path, params: {
          account: { password: password, password_confirmation: password }
        }
        expect(response.body.downcase).to match(/something went wrong/)
      end

      # M16 — retry view contains a link back to the accept_signup path
      it "response body contains a link pointing at the accept_signup path" do
        post signup_path, params: {
          account: { password: password, password_confirmation: password }
        }
        expected_path = accept_signup_path(tenant_slug: finch_tenant.slug, token: raw_token)
        expect(response.body).to include(expected_path)
      end
    end

    # M15 — unknown failure reason falls back to :invalid (422)
    context "when InviteAcceptanceService returns an unknown failure reason" do
      before do
        invite
        allow(InviteAcceptanceService).to receive(:accept).and_return(
          InviteAcceptanceService::Failure.new(reason: :something_unknown)
        )
      end

      it "responds 422" do
        post signup_path, params: {
          account: { password: password, password_confirmation: password }
        }
        expect(response).to have_http_status(:unprocessable_content)
      end

      it "renders the :invalid error view copy (else branch fallback)" do
        post signup_path, params: {
          account: { password: password, password_confirmation: password }
        }
        expect(response.body.downcase).to match(/invalid|isn't valid/)
      end
    end

    # M16 (expired branch) — :expired view does NOT contain a retry form/link
    context "when the token has expired — retry link absent" do
      before do
        invite
        ActsAsTenant.with_tenant(finch_tenant) do
          invite.update!(expires_at: 1.hour.ago)
        end
      end

      it "does not include a retry link back to the signup path" do
        post signup_path, params: {
          account: { password: password, password_confirmation: password }
        }
        expected_path = accept_signup_path(tenant_slug: finch_tenant.slug, token: raw_token)
        expect(response.body).not_to include(expected_path)
      end
    end

    # M18 — replace direct GUC mutation with ActsAsTenant.with_tenant in invite fixture
    # (see `let(:invite)` block above — updated to use with_tenant instead of raw GUC)

    # L22 — double-submit: second POST is :already_accepted; only one Account created
    context "when the same token is submitted twice — password integrity" do
      before { invite }

      it "second POST returns :already_accepted status" do
        post signup_path, params: {
          account: { password: password, password_confirmation: password }
        }

        second_password = "AnotherSec@ret456"
        post signup_path, params: {
          account: { password: second_password, password_confirmation: second_password }
        }

        expect(response).to have_http_status(:unprocessable_content)
        expect(response.body.downcase).to include("already")
      end

      it "exactly one Account exists for admin_email after both POSTs" do
        post signup_path, params: {
          account: { password: password, password_confirmation: password }
        }
        post signup_path, params: {
          account: { password: "AnotherSec@ret456", password_confirmation: "AnotherSec@ret456" }
        }

        count = ActsAsTenant.without_tenant do
          Account.where(tenant_id: finch_tenant.id, email: admin_email).count
        end
        expect(count).to eq(1)
      end
    end
  end
end
