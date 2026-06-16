# frozen_string_literal: true

require "rails_helper"
require "rake"

# Rake specs for:
#   tenants:create_signup_link[name,slug,admin_email]
#   tenants:delete_orphan[slug]
#
# Setup mirrors spec/tasks/tenants_create_spec.rb:
#   - Rails.application.load_tasks in before to ensure tasks are registered.
#   - Rake::Task#reenable between examples so the task body runs each time.
#   - ActsAsTenant.without_tenant wrapping — the rake tasks manage tenant GUC
#     alignment internally; specs must not pre-set a tenant.
#
# URL helper stub:
#   accept_signup_url does not exist until Phase 2.D adds the route.
#   We replace Rails.application.routes.url_helpers with a plain double
#   (same pattern as spec/services/tenants/create_empty_spec.rb) so the
#   create_signup_link task can delegate to Tenants::CreateEmpty without
#   the route being live.
#
# Prime Zeitwerk autoloading (see create_empty_spec.rb note) — referencing
# Invite before any stubbing prevents double-require of rodauth-rails inside
# a stubbed-url_helpers context.
RSpec.describe "tenants:create_signup_link and tenants:delete_orphan rake tasks", type: :task do
  let(:name)        { "Acme Inc" }
  let(:slug)        { "acme-#{SecureRandom.hex(4)}" }
  let(:admin_email) { "admin-#{SecureRandom.hex(4)}@acme.test" }

  # rubocop:disable RSpec/VerifiedDoubles
  # Plain double required: accept_signup_url does not exist until Phase 2.D.
  # instance_double would fail "does not implement" here.
  def stub_accept_signup_url(tenant_slug: slug, raises: false)
    fake_helpers = double("url_helpers")
    if raises
      allow(fake_helpers).to receive(:accept_signup_url)
        .and_raise(ActionController::UrlGenerationError, "No route matches")
    else
      allow(fake_helpers).to receive(:accept_signup_url)
        .and_return("http://test.example.com/signup/#{tenant_slug}/RAWTOKEN")
    end
    allow(Rails.application.routes).to receive(:url_helpers).and_return(fake_helpers)
  end
  # rubocop:enable RSpec/VerifiedDoubles

  # Prime Zeitwerk autoloading — see create_empty_spec.rb for rationale.
  before do
    Invite
    Rails.application.load_tasks if Rake::Task.tasks.empty?
  end

  around do |example|
    ActsAsTenant.without_tenant { example.run }
  end

  # ────────────────────────────────────────────────────────────────────────────
  # tenants:create_signup_link
  # ────────────────────────────────────────────────────────────────────────────
  describe "tenants:create_signup_link" do
    let(:task_name) { "tenants:create_signup_link" }

    before do
      Rake::Task[task_name].reenable if Rake::Task.task_defined?(task_name)
    end

    # ──────────────────────────────────────────────────────────────────────────
    # Happy path
    # ──────────────────────────────────────────────────────────────────────────
    describe "happy path — valid args" do
      it "creates exactly one new Tenant row with the correct name and slug" do
        stub_accept_signup_url
        expect {
          Rake::Task[task_name].invoke(name, slug, admin_email)
        }.to change { Tenant.where(slug: slug).count }.from(0).to(1)

        tenant = Tenant.find_by!(slug: slug)
        expect(tenant.name).to eq(name)
      end

      it "creates exactly one new Invite row with seed_admin: true and the correct email" do
        stub_accept_signup_url
        Rake::Task[task_name].invoke(name, slug, admin_email)

        # Read-back under the new tenant's GUC: the rake creates the Invite
        # inside ActsAsTenant.with_tenant(tenant) in production, so the GUC
        # is reset by the time we get here. RLS requires re-scoping.
        tenant = Tenant.find_by!(slug: slug)
        ActsAsTenant.with_tenant(tenant) do
          expect(Invite.where(email: admin_email).count).to eq(1)
          invite = Invite.find_by!(email: admin_email)
          expect(invite.seed_admin).to be(true)
        end
      end

      it "stdout contains the ===== SIGNUP LINK ===== banner" do
        stub_accept_signup_url
        expect {
          Rake::Task[task_name].invoke(name, slug, admin_email)
        }.to output(/={5} SIGNUP LINK ={5}/).to_stdout
      end

      it "stdout contains an absolute URL matching the signup URL shape" do
        stub_accept_signup_url
        expect {
          Rake::Task[task_name].invoke(name, slug, admin_email)
        }.to output(%r{https?://\S+/signup/\S+}).to_stdout
      end

      it "stdout prints the URL between the SIGNUP LINK banner delimiters (URL on its own line)" do
        stub_accept_signup_url
        expect {
          Rake::Task[task_name].invoke(name, slug, admin_email)
        }.to output(/={5} SIGNUP LINK ={5}\n(https?:\/\/\S+)\n/m).to_stdout
      end

      it "stdout contains a 'shown once' / 'copy it now' warning line" do
        stub_accept_signup_url
        expect {
          Rake::Task[task_name].invoke(name, slug, admin_email)
        }.to output(/shown once|copy it now/i).to_stdout
      end

      it "exits 0 (does not raise SystemExit)" do
        stub_accept_signup_url
        expect {
          Rake::Task[task_name].invoke(name, slug, admin_email)
        }.not_to raise_error
      end
    end

    # ──────────────────────────────────────────────────────────────────────────
    # Missing / blank arguments
    # ──────────────────────────────────────────────────────────────────────────
    describe "missing arguments — aborts with clear error message per missing arg" do
      context "when name is blank" do
        it "raises SystemExit" do
          expect {
            Rake::Task[task_name].invoke("", slug, admin_email)
          }.to raise_error(SystemExit)
        end

        it "writes a message mentioning 'name' to stderr before aborting" do
          expect {
            begin
              Rake::Task[task_name].invoke("", slug, admin_email)
            rescue SystemExit
              # expected — abort raises SystemExit after writing to stderr
            end
          }.to output(/name/i).to_stderr
        end

        it "does not create any Tenant row" do
          expect {
            begin
              Rake::Task[task_name].invoke("", slug, admin_email)
            rescue SystemExit
              nil
            end
          }.not_to change { Tenant.where(slug: slug).count }
        end

        it "does not create any Invite row" do
          expect {
            begin
              Rake::Task[task_name].invoke("", slug, admin_email)
            rescue SystemExit
              nil
            end
          }.not_to change { Invite.unscoped.where(email: admin_email).count }
        end
      end

      context "when slug is blank" do
        it "raises SystemExit" do
          expect {
            Rake::Task[task_name].invoke(name, "", admin_email)
          }.to raise_error(SystemExit)
        end

        it "writes a message mentioning 'slug' to stderr before aborting" do
          expect {
            begin
              Rake::Task[task_name].invoke(name, "", admin_email)
            rescue SystemExit
              nil
            end
          }.to output(/slug/i).to_stderr
        end

        it "does not create any Tenant row" do
          expect {
            begin
              Rake::Task[task_name].invoke(name, "", admin_email)
            rescue SystemExit
              nil
            end
          }.not_to change(Tenant, :count)
        end
      end

      context "when admin_email is blank" do
        it "raises SystemExit" do
          expect {
            Rake::Task[task_name].invoke(name, slug, "")
          }.to raise_error(SystemExit)
        end

        it "writes a message mentioning 'admin_email' or 'email' to stderr before aborting" do
          expect {
            begin
              Rake::Task[task_name].invoke(name, slug, "")
            rescue SystemExit
              nil
            end
          }.to output(/email/i).to_stderr
        end

        it "does not create any Tenant row" do
          expect {
            begin
              Rake::Task[task_name].invoke(name, slug, "")
            rescue SystemExit
              nil
            end
          }.not_to change { Tenant.where(slug: slug).count }
        end

        it "does not create any Invite row" do
          expect {
            begin
              Rake::Task[task_name].invoke(name, slug, "")
            rescue SystemExit
              nil
            end
          }.not_to change { Invite.unscoped.count }
        end
      end
    end

    # ──────────────────────────────────────────────────────────────────────────
    # Slug collision — Tenant already exists with that slug
    # ──────────────────────────────────────────────────────────────────────────
    describe "slug collision — Tenant with same slug already exists" do
      let!(:existing_tenant) { Tenant.create!(name: "Existing Co", slug: slug) }

      it "raises SystemExit (task aborts)" do
        stub_accept_signup_url
        expect {
          Rake::Task[task_name].invoke(name, slug, admin_email)
        }.to raise_error(SystemExit)
      end

      it "does not create a second Tenant row (count unchanged)" do
        stub_accept_signup_url
        before_count = Tenant.where(slug: slug).count
        begin
          Rake::Task[task_name].invoke(name, slug, admin_email)
        rescue SystemExit
          nil
        end
        expect(Tenant.where(slug: slug).count).to eq(before_count)
      end

      it "does not create an orphan Invite row (transaction rolled back)" do
        stub_accept_signup_url
        before_count = Invite.unscoped.where(email: admin_email).count
        begin
          Rake::Task[task_name].invoke(name, slug, admin_email)
        rescue SystemExit
          nil
        end
        expect(Invite.unscoped.where(email: admin_email).count).to eq(before_count)
      end

      it "leaves the pre-existing Tenant row untouched (name unchanged)" do
        stub_accept_signup_url
        begin
          Rake::Task[task_name].invoke(name, slug, admin_email)
        rescue SystemExit
          nil
        end
        expect(existing_tenant.reload.name).to eq("Existing Co")
      end
    end

    # ──────────────────────────────────────────────────────────────────────────
    # RecordNotUnique — slug DB-level collision (M6)
    # ──────────────────────────────────────────────────────────────────────────
    describe "RecordNotUnique from Tenants::CreateEmpty — aborts with operator-friendly message" do
      before do
        stub_accept_signup_url
        service_double = instance_double(Tenants::CreateEmpty)
        allow(service_double).to receive(:call)
          .and_raise(ActiveRecord::RecordNotUnique.new("PG::UniqueViolation: duplicate key"))
        allow(Tenants::CreateEmpty).to receive(:new).and_return(service_double)
      end

      it "raises SystemExit" do
        expect {
          Rake::Task[task_name].invoke(name, slug, admin_email)
        }.to raise_error(SystemExit)
      end

      it "writes an operator-friendly message to stderr" do
        expect {
          begin
            Rake::Task[task_name].invoke(name, slug, admin_email)
          rescue SystemExit
            nil
          end
        }.to output(/tenants:create_signup_link failed/).to_stderr
      end
    end

    # ──────────────────────────────────────────────────────────────────────────
    # ActionController::UrlGenerationError — misconfigured BIRD_PUBLIC_URL /
    # default_url_options (M7). Note: the service is stubbed rather than
    # exercising the real accept_signup_url failure path (flagged LOW in
    # round-2 review); this covers the rake rescue clause directly.
    # ──────────────────────────────────────────────────────────────────────────
    describe "ActionController::UrlGenerationError from URL helper — aborts with operator-friendly message" do
      before do
        stub_accept_signup_url
        service_double = instance_double(Tenants::CreateEmpty)
        allow(service_double).to receive(:call)
          .and_raise(ActionController::UrlGenerationError.new("Missing host to link to!"))
        allow(Tenants::CreateEmpty).to receive(:new).and_return(service_double)
      end

      it "raises SystemExit" do
        expect {
          Rake::Task[task_name].invoke(name, slug, admin_email)
        }.to raise_error(SystemExit)
      end

      it "writes an operator-friendly message to stderr" do
        expect {
          begin
            Rake::Task[task_name].invoke(name, slug, admin_email)
          rescue SystemExit
            nil
          end
        }.to output(/tenants:create_signup_link failed/).to_stderr
      end
    end

    # ──────────────────────────────────────────────────────────────────────────
    # Delegation — task delegates correctly to Tenants::CreateEmpty
    # ──────────────────────────────────────────────────────────────────────────
    describe "delegation to Tenants::CreateEmpty" do
      it "calls Tenants::CreateEmpty with the provided name, slug, and admin_email" do
        stub_accept_signup_url

        # Capture the service call — fake a result that satisfies the rake task's
        # stdout printing requirements.
        fake_result = instance_double(
          Tenants::CreateEmpty::Result,
          accept_url: "http://test.example.com/signup/#{slug}/RAWTOKEN"
        )
        service_double = instance_double(
          Tenants::CreateEmpty,
          call: fake_result
        )
        allow(Tenants::CreateEmpty).to receive(:new)
          .with(hash_including(name: name, slug: slug, admin_email: admin_email))
          .and_return(service_double)

        begin
          Rake::Task[task_name].invoke(name, slug, admin_email)
        rescue SystemExit
          nil
        end

        expect(Tenants::CreateEmpty).to have_received(:new)
          .with(hash_including(name: name, slug: slug, admin_email: admin_email))
      end
    end
  end

  # ────────────────────────────────────────────────────────────────────────────
  # tenants:delete_orphan
  # ────────────────────────────────────────────────────────────────────────────
  describe "tenants:delete_orphan" do
    let(:task_name) { "tenants:delete_orphan" }

    before do
      Rake::Task[task_name].reenable if Rake::Task.task_defined?(task_name)
    end

    # ──────────────────────────────────────────────────────────────────────────
    # Happy path — zero-account tenant with a pending Invite
    # ──────────────────────────────────────────────────────────────────────────
    describe "happy path — orphan tenant (zero accounts) with a pending Invite" do
      let!(:orphan_tenant) { Tenant.create!(name: "Orphan Co", slug: slug) }
      let!(:pending_invite) do
        conn = ActiveRecord::Base.connection
        conn.execute("SELECT set_config('app.tenant_id', #{conn.quote(orphan_tenant.id.to_s)}, false)")
        Invite.create!(
          tenant:       orphan_tenant,
          invited_by:   nil,
          email:        admin_email,
          role:         :admin,
          seed_admin:   true,
          token_digest: Digest::SHA256.hexdigest(SecureRandom.urlsafe_base64(32)),
          expires_at:   7.days.from_now
        )
      end

      it "destroys the Tenant row" do
        expect {
          Rake::Task[task_name].invoke(slug)
        }.to change { Tenant.where(slug: slug).count }.from(1).to(0)
      end

      it "cascade-deletes the pending Invite (FK ON DELETE CASCADE)" do
        invite_id = pending_invite.id
        Rake::Task[task_name].invoke(slug)
        expect(Invite.unscoped.where(id: invite_id).exists?).to be(false)
      end

      it "prints a confirmation containing 'deleted tenant', the slug, and the UUID" do
        expect {
          Rake::Task[task_name].invoke(slug)
        }.to output(/deleted tenant #{Regexp.escape(slug)} \([0-9a-f-]{36}\)/).to_stdout
      end

      it "exits 0 (does not raise SystemExit)" do
        expect {
          Rake::Task[task_name].invoke(slug)
        }.not_to raise_error
      end
    end

    # ──────────────────────────────────────────────────────────────────────────
    # Tenant has accounts — must abort, not destroy
    # ──────────────────────────────────────────────────────────────────────────
    describe "tenant has accounts — task aborts, data preserved" do
      let!(:existing_tenant) do
        Tenant.create!(name: "Populated Co", slug: slug)
      end
      let!(:existing_account) do
        conn = ActiveRecord::Base.connection
        conn.execute("SELECT set_config('app.tenant_id', #{conn.quote(existing_tenant.id.to_s)}, false)")
        acct = Account.new(email: admin_email, role: :admin, status: :verified)
        acct.set_password("twelve-chars!!")
        ActsAsTenant.with_tenant(existing_tenant) { acct.save! }
        acct
      end

      it "raises SystemExit or RuntimeError (task aborts — tenant is not an orphan)" do
        expect {
          Rake::Task[task_name].invoke(slug)
        }.to raise_error(SystemExit)
      end

      it "does not destroy the Tenant row" do
        begin
          Rake::Task[task_name].invoke(slug)
        rescue SystemExit
          nil
        end
        expect(Tenant.where(slug: slug).count).to eq(1)
      end

      it "does not destroy the Account row" do
        account_id = existing_account.id
        begin
          Rake::Task[task_name].invoke(slug)
        rescue SystemExit
          nil
        end
        expect(Account.unscoped.where(id: account_id).exists?).to be(true)
      end

      it "writes a message mentioning 'accounts' or 'not orphan' to stderr before aborting" do
        expect {
          begin
            Rake::Task[task_name].invoke(slug)
          rescue SystemExit
            nil
          end
        }.to output(/accounts|not orphan/i).to_stderr
      end
    end

    # ──────────────────────────────────────────────────────────────────────────
    # Blank slug — aborts before touching the database
    # ──────────────────────────────────────────────────────────────────────────
    describe "blank slug argument — aborts before hitting the database" do
      it "raises SystemExit" do
        expect {
          Rake::Task[task_name].invoke("")
        }.to raise_error(SystemExit)
      end

      it "writes a message mentioning 'slug' to stderr before aborting" do
        expect {
          begin
            Rake::Task[task_name].invoke("")
          rescue SystemExit
            nil
          end
        }.to output(/slug/i).to_stderr
      end

      it "does not change the Tenant count" do
        expect {
          begin
            Rake::Task[task_name].invoke("")
          rescue SystemExit
            nil
          end
        }.not_to change(Tenant, :count)
      end
    end

    # ──────────────────────────────────────────────────────────────────────────
    # Tenant not found — aborts with clear error
    # ──────────────────────────────────────────────────────────────────────────
    describe "tenant not found — non-existent slug" do
      let(:nonexistent_slug) { "never-existed-#{SecureRandom.hex(8)}" }

      it "raises SystemExit (task aborts)" do
        expect {
          Rake::Task[task_name].invoke(nonexistent_slug)
        }.to raise_error(SystemExit)
      end

      it "writes a message referencing the missing slug to stderr" do
        expect {
          begin
            Rake::Task[task_name].invoke(nonexistent_slug)
          rescue SystemExit
            nil
          end
        }.to output(/#{Regexp.escape(nonexistent_slug)}|not found|couldn't find/i).to_stderr
      end

      it "does not change the Tenant count" do
        expect {
          begin
            Rake::Task[task_name].invoke(nonexistent_slug)
          rescue SystemExit
            nil
          end
        }.not_to change(Tenant, :count)
      end
    end
  end
end
