# frozen_string_literal: true

require "rails_helper"

# Pins the ApplicationController rescue_from ActiveRecord::StatementInvalid path.
#
# When the error message matches /row-level security/i (or cause is
# PG::InsufficientPrivilege), the controller logs at error level with a
# "[RLS]" prefix and renders JSON 403. Any other StatementInvalid is re-raised.
#
# We stub `set_current_tenant` (a private before_action on
# ApplicationController) to raise StatementInvalid with an RLS message.
# This fires before any controller action and is guaranteed to hit the rescue.
RSpec.describe "ApplicationController RLS StatementInvalid rescue", type: :request do
  include BrainStub
  include FinchTenantSetup

  let(:rls_message) do
    "ERROR:  new row violates row-level security policy for table \"source_documents\""
  end

  before do
    sign_in
    allow_any_instance_of(ApplicationController) # rubocop:disable RSpec/AnyInstance
      .to receive(:set_current_tenant)
      .and_raise(ActiveRecord::StatementInvalid.new(rls_message))
  end

  it "responds with 403 Forbidden" do
    get "/projects"
    expect(response).to have_http_status(:forbidden)
  end

  it "renders tenant_isolation_violation in the response body" do
    get "/projects"
    expect(response.body).to include("tenant_isolation_violation")
  end

  it "logs the violation at error level with the [RLS] prefix" do
    allow(Rails.logger).to receive(:error).and_call_original

    get "/projects"

    expect(Rails.logger).to have_received(:error).with(a_string_matching(/\[RLS\]/))
  end

  # ---------------------------------------------------------------------------
  # Exercises the rescue against a REAL Postgres RLS
  # violation, not a stubbed StatementInvalid. The test connection must run
  # as `bird_app` (NOBYPASSRLS) for these examples to actually exercise the
  # WITH CHECK policy on source_documents. config/database.yml defaults
  # BIRD_DB_USER to `bird_app` so this is the expected posture.
  #
  # If the test connection happens to be running as a BYPASSRLS role (e.g.
  # `finch`), the WITH CHECK policy is skipped and the writes here will
  # SUCCEED rather than raise. In that case these examples must fail loudly
  # rather than silently pass — see the explicit role assertion in the
  # `before` block below.
  # ---------------------------------------------------------------------------
  describe "real Postgres RLS violation" do
    # RLS WITH CHECK fires at INSERT time, before any transaction-wrap rollback
    # could mask the error. Verified empirically: this block runs green under
    # transactional fixtures. Leave true so we inherit the suite-wide default
    # (DB cleanup, no test pollution).
    self.use_transactional_tests = true

    # The before_save symbol on TenantGucSync that aligns app.tenant_id with
    # the row's tenant_id. Centralized so a rename in the concern fails the
    # callback-existence guard below loudly, instead of silently no-op'ing
    # `skip_callback` and leaving the GUC corrected (which would defeat the
    # whole point of these tests).
    let(:guc_sync_callback) { :sync_tenant_guc_for_save }

    # A UUID that is NOT the finch tenant id. Bound into `app.tenant_id` so
    # the WITH CHECK policy on source_documents
    # (tenant_id = current_setting('app.tenant_id')::uuid) fails closed.
    let(:wrong_tenant_uuid) { "00000000-0000-4000-8000-000000000001" }

    # Triggers a real PG RLS violation by binding the WRONG GUC then INSERTing
    # a row whose tenant_id mismatches. Used both in the direct-DB example and
    # in the controller-rescue examples (via `and_wrap_original`).
    def trigger_real_violation
      conn = ActiveRecord::Base.connection
      conn.execute(
        "SELECT set_config('app.tenant_id', #{conn.quote(wrong_tenant_uuid)}, false)"
      )
      ActsAsTenant.without_tenant do
        SourceDocument.create!(
          id:              SecureRandom.uuid,
          tenant_id:       BrainStub::DEFAULT_TENANT_ID,
          project_id:      SecureRandom.uuid,
          upload_batch_id: SecureRandom.uuid,
          filename:        "rls-real.md",
          relative_path:   "rls-real.md",
          mime_type:       "text/markdown",
          byte_size:       10,
          content_hash:    Digest::SHA256.hexdigest("rls-real-#{SecureRandom.hex(4)}"),
          status:          "pending"
        )
      end
    end

    before do
      sign_in

      # Sanity check: the test connection must be a NOBYPASSRLS role for any
      # of this to mean anything. If a future change flips the test user to
      # a BYPASSRLS role, this fails fast with a clear message instead of
      # every example silently passing for the wrong reason.
      role_row = ActiveRecord::Base.connection.exec_query(<<~SQL).first
        SELECT current_user AS role, rolbypassrls
        FROM pg_roles
        WHERE rolname = current_user
      SQL
      raise "Test DB connection runs as #{role_row['role']} which has BYPASSRLS — " \
            "real RLS violations cannot be exercised. Configure BIRD_DB_USER=bird_app for the test env." \
        if role_row["rolbypassrls"]
    end

    around do |ex|
      # Hard-fail if the callback this block depends on has been renamed or
      # removed. `skip_callback` for an unknown name silently no-ops, which
      # would let TenantGucSync re-align the GUC and silently neuter every
      # example in this describe block. Run the check HERE rather than in
      # the `before` block: the `before` block runs INSIDE this `around`,
      # AFTER skip_callback has already removed the callback, so the check
      # would always find it missing and raise spuriously.
      registered = SourceDocument._save_callbacks.any? do |cb|
        cb.kind == :before && cb.filter == guc_sync_callback
      end
      raise "TenantGucSync before_save :#{guc_sync_callback} not registered on " \
            "SourceDocument — rename or refactor likely broke this spec's invariants" \
        unless registered

      # SourceDocument includes TenantGucSync, which overwrites app.tenant_id
      # with the row's tenant_id in a before_save callback. That defeats the
      # whole point of these tests, which is to bind a WRONG GUC and watch
      # RLS reject the write. Skip the callback for the duration of these
      # examples so the GUC the spec sets actually reaches PG. Production is
      # unaffected.
      SourceDocument.skip_callback(:save, :before, guc_sync_callback)
      ex.run
    ensure
      SourceDocument.set_callback(:save, :before, guc_sync_callback)

      begin
        # Best-effort cleanup of any row that did slip through (it shouldn't
        # have — the whole point is that PG rejects the write).
        ActsAsTenant.without_tenant do
          SourceDocument.where(tenant_id: BrainStub::DEFAULT_TENANT_ID).delete_all
        end
      rescue ActiveRecord::StatementInvalid
        # If cleanup itself trips RLS, ignore — the row didn't get persisted.
      end
    end

    # Direct DB-layer proof that the test connection actually enforces RLS.
    # This pins the infrastructure: if this example fails, every other
    # real-DB example in this block is meaningless.
    it "raises StatementInvalid with PG::InsufficientPrivilege cause when GUC mismatches row tenant_id" do
      expect { trigger_real_violation }
        .to raise_error(ActiveRecord::StatementInvalid) { |err|
          expect(err.cause).to be_a(PG::InsufficientPrivilege),
            "expected cause PG::InsufficientPrivilege but got #{err.cause.class}: #{err.cause&.message}"
          expect(err.message).to match(/row-level security/i)
        }
    end

    # Request-level proof that the controller rescue handler fires on a real
    # (non-stubbed) PG::InsufficientPrivilege. We override set_current_tenant
    # to bind the WRONG tenant GUC (not raise) and then perform a real write
    # against an RLS-protected table. The write raises a real PG error with
    # PG::InsufficientPrivilege as the cause.
    describe "controller rescue against a real PG error" do
      before do
        allow_any_instance_of(ApplicationController) # rubocop:disable RSpec/AnyInstance
          .to receive(:set_current_tenant)
          .and_wrap_original { |_orig| trigger_real_violation }
      end

      it "responds 403 Forbidden" do
        get "/projects"
        expect(response).to have_http_status(:forbidden)
      end

      it "renders tenant_isolation_violation in the body" do
        get "/projects"
        expect(response.body).to include("tenant_isolation_violation")
      end

      it "logs the violation at error level with the [RLS] prefix" do
        allow(Rails.logger).to receive(:error).and_call_original

        get "/projects"

        expect(Rails.logger).to have_received(:error).with(a_string_matching(/\[RLS\]/))
      end
    end

    # Pins the cause-based branch of the rescue. The rescue has two
    # disjuncts: (a) `e.cause.is_a?(PG::InsufficientPrivilege)` and
    # (b) `Rails.env.test? && e.message.match?(/row-level security/i)`.
    # If a mutation drops disjunct (a), the message-match fallback would
    # still rescue this real error in test env and the request-level
    # examples above would silently pass. Force `Rails.env.test?` to false
    # for this example so ONLY disjunct (a) can produce the 403 — that
    # gives us a test that genuinely pins the cause check, not the
    # test-env fallback.
    it "matches via PG::InsufficientPrivilege cause, not the test-env message fallback" do
      raised_error = nil
      allow(Rails.env).to receive(:test?).and_return(false)
      allow_any_instance_of(ApplicationController) # rubocop:disable RSpec/AnyInstance
        .to receive(:set_current_tenant).and_wrap_original do |_orig|
          begin
            trigger_real_violation
          rescue ActiveRecord::StatementInvalid => e
            raised_error = e
            raise
          end
        end

      get "/projects"

      expect(raised_error).to be_a(ActiveRecord::StatementInvalid)
      expect(raised_error.cause).to be_a(PG::InsufficientPrivilege)
      expect(response).to have_http_status(:forbidden)
      expect(response.body).to include("tenant_isolation_violation")
    end
  end

  # Pin the *negative* branch of the rescue.
  # A StatementInvalid that is NOT an RLS violation (no PG::InsufficientPrivilege
  # cause AND no /row-level security/ message) must re-raise — never silently
  # become a 403. A mutation that drops the `raise unless rls_violation` line
  # would otherwise turn every DB outage into a tenant_isolation_violation
  # response, masking real failures.
  describe "non-RLS StatementInvalid is not rescued" do
    let(:non_rls_message) { 'ERROR:  relation "nonexistent_table" does not exist' }

    before do
      sign_in
      allow_any_instance_of(ApplicationController) # rubocop:disable RSpec/AnyInstance
        .to receive(:set_current_tenant)
        .and_raise(ActiveRecord::StatementInvalid.new(non_rls_message))
    end

    it "does not respond with 403 Forbidden" do
      # Rails request specs in test env let unhandled exceptions escape via
      # ActionDispatch::DebugExceptions; the contract under test is simply
      # "the RLS rescue did not absorb this error".
      begin
        get "/projects"
        expect(response).not_to have_http_status(:forbidden)
      rescue ActiveRecord::StatementInvalid => e
        # Acceptable outcome: the error propagated past the rescue chain
        # entirely, which is the strongest possible signal that the RLS
        # handler correctly declined to swallow it.
        expect(e.message).to eq(non_rls_message)
      end
    end

    it "does not render tenant_isolation_violation" do
      begin
        get "/projects"
        expect(response.body).not_to include("tenant_isolation_violation")
      rescue ActiveRecord::StatementInvalid
        # Same acceptable outcome as above — error propagated, no body to check.
      end
    end
  end
end
