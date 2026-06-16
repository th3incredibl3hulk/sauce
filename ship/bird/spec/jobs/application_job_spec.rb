# frozen_string_literal: true

# ApplicationJob — RED specs for the around_perform tenant context callback.
#
# Pins the contract: every ApplicationJob descendant runs inside
# ActsAsTenant.with_tenant(tenant), where tenant is resolved from
# `arguments.last[:tenant_id]` if present, else `ActsAsTenant.current_tenant`.
# Missing tenant -> ApplicationJob::MissingTenantError (and discard_on).
# Unknown tenant id -> ActiveRecord::RecordNotFound.
# Raises inside perform must restore current_tenant via with_tenant's ensure.
# The Postgres `app.tenant_id` GUC must be set inside perform (mirrored by
# BirdActsAsTenantGucSync via the with_tenant -> current_tenant= prepend).
#
# These specs deliberately do NOT include FinchTenantSetup because the
# cross-tenant-leak test must control the outer-tenant context itself
# (current_tenant = B while kwarg = A).
require "rails_helper"

RSpec.describe ApplicationJob, type: :job do
  # Reset thread-local current_tenant after each example so a raise inside
  # the with_tenant block (which we test) cannot leak across examples.
  around do |example|
    ActsAsTenant.without_tenant { example.run }
  end

  let!(:tenant_a) do
    Tenant.find_or_create_by!(slug: "app-job-spec-a") do |t|
      t.id   = SecureRandom.uuid
      t.name = "Spec Tenant A"
    end
  end

  let!(:tenant_b) do
    Tenant.find_or_create_by!(slug: "app-job-spec-b") do |t|
      t.id   = SecureRandom.uuid
      t.name = "Spec Tenant B"
    end
  end

  # rubocop:disable RSpec/LetSetup
  let!(:account_a) do
    ActsAsTenant.with_tenant(tenant_a) do
      Account.create!(
        email:    "a-#{SecureRandom.hex(4)}@finch.local",
        status:   :verified,
        tenant:   tenant_a
      ).tap { |a| a.set_password("operator-password-change-me") if a.respond_to?(:set_password) }
    end
  end

  let!(:account_b) do
    ActsAsTenant.with_tenant(tenant_b) do
      Account.create!(
        email:    "b-#{SecureRandom.hex(4)}@finch.local",
        status:   :verified,
        tenant:   tenant_b
      ).tap { |a| a.set_password("operator-password-change-me") if a.respond_to?(:set_password) }
    end
  end
  # rubocop:enable RSpec/LetSetup

  let(:probe_class) do
    Class.new(ApplicationJob) do
      cattr_accessor :captured

      def perform(tenant_id: nil) # rubocop:disable Lint/UnusedMethodArgument
        self.class.captured = {
          account_count:     Account.count,
          account_tenant_id: Account.first&.tenant_id,
          guc:               ActiveRecord::Base.connection.select_value(
            "SELECT current_setting('app.tenant_id', true)"
          ),
          current_tenant_id: ActsAsTenant.current_tenant&.id
        }
      end
    end
  end

  let(:boom_error_class) { Class.new(StandardError) }

  let(:raising_probe_class) do
    boom = boom_error_class
    Class.new(ApplicationJob) do
      cattr_accessor :inside_tenant_id
      define_method(:perform) do |tenant_id: nil| # rubocop:disable Lint/UnusedMethodArgument
        self.class.inside_tenant_id = ActsAsTenant.current_tenant&.id
        raise boom, "kaboom"
      end
    end
  end

  before do
    stub_const("TenantProbeJob", probe_class)
    stub_const("RaisingProbeJob", raising_probe_class)
    probe_class.captured = nil
    raising_probe_class.inside_tenant_id = nil
  end

  # ---------------------------------------------------------------------------
  # 1. Cross-tenant leak (acceptance criterion)
  # ---------------------------------------------------------------------------
  describe "cross-tenant isolation" do
    it "scopes queries to the kwarg tenant even when current_tenant is a different tenant" do
      ActsAsTenant.with_tenant(tenant_b) do
        TenantProbeJob.perform_now(tenant_id: tenant_a.id)
      end

      captured = TenantProbeJob.captured
      expect(captured).not_to be_nil, "probe job did not run"
      expect(captured[:account_count]).to eq(1)
      expect(captured[:account_tenant_id]).to eq(tenant_a.id)
      expect(captured[:current_tenant_id]).to eq(tenant_a.id)
    end

    it "switches current_tenant to the kwarg tenant inside perform and restores outer after return" do
      # Inside perform, current_tenant must be tenant_a (the kwarg). After
      # perform_now returns, with_tenant's ensure block must restore tenant_b.
      # Today (no callback) the inside-current_tenant remains tenant_b, so
      # the first assertion fails — proving the test isn't a no-op.
      ActsAsTenant.with_tenant(tenant_b) do
        TenantProbeJob.perform_now(tenant_id: tenant_a.id)
        expect(TenantProbeJob.captured[:current_tenant_id]).to eq(tenant_a.id)
        expect(ActsAsTenant.current_tenant).to eq(tenant_b)
      end
    end
  end

  # ---------------------------------------------------------------------------
  # 2. MissingTenantError when no tenant resolvable
  # ---------------------------------------------------------------------------
  describe "missing tenant" do
    it "raises MissingTenantError inside wrap_in_tenant_context when no kwarg and no current_tenant" do
      # discard_on swallows the raise at perform_now's outer edge, so we
      # exercise wrap_in_tenant_context directly to pin the error class and
      # message. The discard_on registration is asserted separately below.
      ActsAsTenant.without_tenant do
        job = TenantProbeJob.new
        expect {
          job.wrap_in_tenant_context { :should_not_yield }
        }.to raise_error(ApplicationJob::MissingTenantError, /tenant context/)
      end
    end

    it "does not invoke perform when tenant is missing (discard_on swallows the raise)" do
      ActsAsTenant.without_tenant do
        TenantProbeJob.perform_now
      end
      expect(TenantProbeJob.captured).to be_nil
    end
  end

  # ---------------------------------------------------------------------------
  # 3. Unknown tenant id -> ActiveRecord::RecordNotFound
  # ---------------------------------------------------------------------------
  describe "unknown tenant id" do
    it "raises ActiveRecord::RecordNotFound when kwarg tenant_id does not exist" do
      unknown_id = SecureRandom.uuid
      ActsAsTenant.without_tenant do
        expect {
          TenantProbeJob.perform_now(tenant_id: unknown_id)
        }.to raise_error(ActiveRecord::RecordNotFound)
      end
    end

    it "raises MissingTenantError when kwarg tenant_id is not a UUID (defends future jobs without rescue_from StandardError from PG::StatementInvalid)" do
      ActsAsTenant.without_tenant do
        expect {
          job = TenantProbeJob.new(tenant_id: "not-a-uuid")
          job.send(:wrap_in_tenant_context) { job.perform(tenant_id: "not-a-uuid") }
        }.to raise_error(ApplicationJob::MissingTenantError, /malformed/)
      end
    end
  end

  # ---------------------------------------------------------------------------
  # 4. Raise inside perform restores current_tenant
  # ---------------------------------------------------------------------------
  describe "exception safety" do
    it "switches current_tenant to A inside perform, then restores B after raise" do
      # The probe captures current_tenant inside perform BEFORE raising, so
      # without the callback the captured value is tenant_b (outer) — and
      # the kwarg never took effect. Once the callback is in place, the
      # captured value is tenant_a (proves with_tenant ran) AND tenant_b is
      # restored on raise (proves with_tenant's ensure ran).
      ActsAsTenant.with_tenant(tenant_b) do
        expect {
          RaisingProbeJob.perform_now(tenant_id: tenant_a.id)
        }.to raise_error(StandardError, /kaboom/)
        expect(RaisingProbeJob.inside_tenant_id).to eq(tenant_a.id)
        expect(ActsAsTenant.current_tenant).to eq(tenant_b)
      end
    end
  end

  # ---------------------------------------------------------------------------
  # 4b. Raise inside perform also clears the GUC (finding #22)
  #
  # The success path (#8 below) pins GUC clearing after wrap_in_tenant_context
  # returns. The raise path is a distinct code path: with_tenant's ensure
  # block runs on raise too. Verify GUC reverts when perform raises a
  # non-MissingTenant error and the raise propagates out of perform_now.
  # ---------------------------------------------------------------------------
  describe "GUC reverts after a raise from perform" do
    def current_guc
      ActiveRecord::Base.connection.select_value("SELECT current_setting('app.tenant_id', true)")
    end

    it "clears app.tenant_id when perform raises a non-MissingTenant error" do
      ActiveRecord::Base.connection_pool.with_connection do
        ActsAsTenant.without_tenant do
          Bird.sync_tenant_guc(nil)
          expect(current_guc).to eq("")

          expect {
            RaisingProbeJob.perform_now(tenant_id: tenant_a.id)
          }.to raise_error(StandardError, /kaboom/)

          # Sanity: probe ran inside tenant_a's context (so we know the
          # raise originated from inside with_tenant, not before it).
          expect(RaisingProbeJob.inside_tenant_id).to eq(tenant_a.id)

          # with_tenant's ensure must restore current_tenant to nil, and
          # BirdActsAsTenantGucSync must mirror that into the GUC.
          expect(ActsAsTenant.current_tenant).to be_nil
          expect(current_guc).to eq(""),
            "GUC must revert to empty after a raise propagates out of with_tenant"
        end
      end
    end
  end

  # ---------------------------------------------------------------------------
  # 4c. Ambient ActsAsTenant.current_tenant fallback (finding #23)
  #
  # tenant_for_perform falls back to ActsAsTenant.current_tenant when no
  # kwarg is provided. Every other success-path spec passes a kwarg, so
  # the fallback branch is unexercised in the happy path. Pin it directly.
  # ---------------------------------------------------------------------------
  describe "ambient current_tenant fallback (no kwarg)" do
    it "resolves tenant from ActsAsTenant.current_tenant when no tenant_id kwarg is provided" do
      ActsAsTenant.with_tenant(tenant_a) do
        TenantProbeJob.perform_now
      end

      captured = TenantProbeJob.captured
      expect(captured).not_to be_nil, "probe job did not run — fallback branch did not resolve tenant"
      expect(captured[:current_tenant_id]).to eq(tenant_a.id)
      expect(captured[:account_tenant_id]).to eq(tenant_a.id)
      expect(captured[:account_count]).to eq(1)
    end
  end

  # ---------------------------------------------------------------------------
  # 4d. String-keyed kwarg hash resolves correctly (finding #24)
  #
  # arguments_tenant_id has a `last[:tenant_id] || last["tenant_id"]` branch.
  # The symbol-key path is covered by every kwarg spec. The string-key
  # branch is reachable via direct perform_now with a ruby2_keywords-flagged
  # hash that happens to have string keys — not a hypothetical, since the
  # branch exists. Pin it as a regression guard.
  # ---------------------------------------------------------------------------
  describe "string-keyed tenant_id in a kwarg-flagged hash" do
    it "resolves tenant when arguments.last has a string-keyed tenant_id and the ruby2_keywords flag" do
      job = TenantProbeJob.new
      kwargs_hash = Hash.ruby2_keywords_hash({ "tenant_id" => tenant_a.id })
      allow(job).to receive(:arguments).and_return([ kwargs_hash ])

      ActsAsTenant.without_tenant do
        expect(job.tenant_for_perform).to eq(tenant_a)
      end
    end

    it "returns nil from arguments_tenant_id when the string-keyed hash is NOT ruby2_keywords-flagged" do
      # Defends the gate: a positional Hash with string keys must not be
      # treated as a tenant-bearing kwarg, mirroring the symbol-key spec
      # in section 7.
      job = TenantProbeJob.new
      plain_hash = { "tenant_id" => tenant_a.id }
      allow(job).to receive(:arguments).and_return([ plain_hash ])

      expect(job.send(:arguments_tenant_id)).to be_nil
    end
  end

  # ---------------------------------------------------------------------------
  # 5. GUC is set inside perform
  # ---------------------------------------------------------------------------
  describe "Postgres GUC" do
    it "sets app.tenant_id GUC to the resolved tenant UUID inside perform" do
      ActsAsTenant.without_tenant do
        TenantProbeJob.perform_now(tenant_id: tenant_a.id)
      end
      expect(TenantProbeJob.captured[:guc]).to eq(tenant_a.id)
    end
  end

  # ---------------------------------------------------------------------------
  # 6. discard_on MissingTenantError introspection
  # ---------------------------------------------------------------------------
  describe "discard_on configuration" do
    it "discards MissingTenantError instead of retrying" do
      handlers = described_class.rescue_handlers
      missing = handlers.find { |klass, _| klass == "ApplicationJob::MissingTenantError" }
      expect(missing).not_to be_nil,
        "expected ApplicationJob to discard_on MissingTenantError, got handlers: #{handlers.inspect}"
    end
  end

  # ---------------------------------------------------------------------------
  # 7. Positional Hash with :tenant_id MUST NOT be treated as the tenant kwarg
  #    (findings #3, #16)
  #
  # arguments_tenant_id currently fires on ANY Hash in arguments.last. That
  # lets an attacker pass `perform_later(doc_id, {tenant_id: uuid})` as a
  # positional Hash and steer the job into a tenant they should not have
  # access to. The fix: gate on the ActiveJob kwarg marker. In-process
  # (perform_now) the kwarg-flagged Hash is detectable via
  # Hash.ruby2_keywords_hash?(last) — ActiveJob's job_or_instantiate is
  # declared `ruby2_keywords`, so calling `perform_now(tenant_id: uuid)`
  # produces a ruby2_keywords-flagged Hash in arguments. A plain positional
  # Hash is not flagged. For the serialized path, ActiveJob roundtrips with
  # `_aj_symbol_keys` / `_aj_ruby2_keywords` markers; the deserialized
  # ruby2_keywords path also yields a flagged Hash (see
  # ActiveJob::Arguments#deserialize_hash, activejob 8.1.3).
  # ---------------------------------------------------------------------------
  describe "positional Hash with :tenant_id is not treated as kwarg" do
    let(:positional_hash_probe_class) do
      Class.new(ApplicationJob) do
        cattr_accessor :captured

        # Accept a positional Hash deliberately (no **kwargs splat). The
        # caller passes a plain {tenant_id: ...} Hash as the SECOND positional
        # argument — not as Ruby kwargs.
        def perform(_doc_id, _opts = {})
          self.class.captured = {
            current_tenant_id: ActsAsTenant.current_tenant&.id
          }
        end
      end
    end

    before do
      stub_const("PositionalHashProbeJob", positional_hash_probe_class)
      positional_hash_probe_class.captured = nil
    end

    it "does NOT use a positional Hash's :tenant_id as the tenant scope" do
      # Build a job whose arguments.last is a plain Hash (NOT
      # ruby2_keywords_hash flagged). Today, arguments_tenant_id picks this
      # up and the job runs scoped to tenant_a's id even though no kwarg
      # was passed. After the fix, the job sees no kwarg, falls back to
      # ActsAsTenant.current_tenant — which is nil here — and raises
      # MissingTenantError. We assert on tenant_for_perform directly so
      # this spec is robust to discard_on swallowing the raise.
      job = PositionalHashProbeJob.new("doc-123", { tenant_id: tenant_a.id })
      last = job.arguments.last
      expect(last).to be_a(Hash)
      # Sanity-check that the test fixture really represents a positional
      # Hash, not a kwarg. If this fails the test is invalid, not the SUT.
      expect(Hash.ruby2_keywords_hash?(last)).to be(false),
        "fixture invalid: last arg unexpectedly flagged as ruby2_keywords"

      ActsAsTenant.without_tenant do
        expect(job.tenant_for_perform).to be_nil
      end
    end

    it "does NOT use a serialized-then-deserialized positional Hash's :tenant_id" do
      # Drive the full serialize/deserialize roundtrip to mirror the Sidekiq
      # path. A positional Hash, when serialized, does NOT get the
      # `_aj_symbol_keys` marker added. After deserialize the Hash is plain
      # (string-keyed if originally string-keyed, no ruby2_keywords flag).
      job = PositionalHashProbeJob.new("doc-123", { tenant_id: tenant_a.id })
      job_data = job.serialize
      restored = described_class.deserialize(job_data)
      restored.send(:deserialize_arguments_if_needed)
      last = restored.arguments.last
      # The deserialized positional Hash must NOT carry the kwargs marker.
      expect(Hash.ruby2_keywords_hash?(last)).to be(false),
        "serialized positional Hash unexpectedly came back kwarg-flagged"

      ActsAsTenant.without_tenant do
        expect(restored.tenant_for_perform).to be_nil
      end
    end

    it "still resolves the tenant when :tenant_id is passed as a real kwarg via perform_now" do
      # Regression guard: the fix must not break the existing
      # `perform_now(tenant_id: uuid)` path. Because job_or_instantiate is
      # `ruby2_keywords`, the kwarg hash is flagged and tenant_for_perform
      # must still resolve tenant_a.
      ActsAsTenant.without_tenant do
        TenantProbeJob.perform_now(tenant_id: tenant_a.id)
      end
      expect(TenantProbeJob.captured).not_to be_nil
      expect(TenantProbeJob.captured[:current_tenant_id]).to eq(tenant_a.id)
    end

    it "still resolves the tenant after serialize/deserialize of a kwarg call" do
      # Regression guard for the serialized path: the kwarg-flagged Hash
      # must survive serialize/deserialize and tenant_for_perform must
      # still find tenant_a.
      job = TenantProbeJob.new(tenant_id: tenant_a.id)
      job_data = job.serialize
      restored = described_class.deserialize(job_data)
      restored.send(:deserialize_arguments_if_needed)
      last = restored.arguments.last
      expect(Hash.ruby2_keywords_hash?(last)).to be(true),
        "serialized kwarg-hash lost its ruby2_keywords flag after roundtrip"

      ActsAsTenant.without_tenant do
        expect(restored.tenant_for_perform).to eq(tenant_a)
      end
    end
  end

  # ---------------------------------------------------------------------------
  # 8. GUC reverts to empty after a successful job (finding #14, #17)
  #
  # On a fresh worker, ActsAsTenant.current_tenant is nil and the GUC is
  # empty. After a job runs and wrap_in_tenant_context returns, the GUC
  # must revert to empty — not stay pointing at the just-completed
  # tenant's UUID. with_tenant's ensure block does
  # `self.current_tenant = old_tenant`, which routes through
  # BirdActsAsTenantGucSync when old_tenant is nil and clears the GUC.
  # This may pass-on-arrival; if so, keep as a regression guard.
  # ---------------------------------------------------------------------------
  describe "GUC reverts after successful job" do
    def current_guc
      ActiveRecord::Base.connection.select_value("SELECT current_setting('app.tenant_id', true)")
    end

    it "clears app.tenant_id after wrap_in_tenant_context returns" do
      ActiveRecord::Base.connection_pool.with_connection do
        ActsAsTenant.without_tenant do
          # Seed GUC to empty so the assertion has a baseline.
          Bird.sync_tenant_guc(nil)
          expect(current_guc).to eq("")

          TenantProbeJob.perform_now(tenant_id: tenant_a.id)
          # Inside the job, GUC should have been tenant_a.id — pinned by
          # existing spec #5. After return, it must revert to empty.
          expect(current_guc).to eq(""),
            "GUC must revert to empty after wrap_in_tenant_context returns"
        end
      end
    end
  end

  # ---------------------------------------------------------------------------
  # 9. GUC is cleared on between-jobs CurrentAttributes reset (finding #14)
  #
  # Rails wraps each ActiveJob#perform in Rails.application.executor, which
  # calls ActiveSupport::CurrentAttributes.reset_all between jobs.
  # CurrentAttributes#reset uses the raw `attributes=` ivar writer — NOT
  # the public `current_tenant=` setter — so BirdActsAsTenantGucSync does
  # NOT fire. After job A finishes and the executor resets, the GUC still
  # points at A's tenant on the next checkout of the same connection. The
  # fix: hook the between-jobs reset path (e.g. an after_perform that
  # clears the GUC, or a CurrentAttributes#reset override that mirrors).
  # ---------------------------------------------------------------------------
  describe "GUC after CurrentAttributes reset between jobs" do
    def current_guc
      ActiveRecord::Base.connection.select_value("SELECT current_setting('app.tenant_id', true)")
    end

    it "clears app.tenant_id when CurrentAttributes.reset_all fires between jobs" do
      # BirdActsAsTenantCurrentReset skips the GUC clear in the test env
      # (transactional-fixture connections must not lose their GUC mid-example).
      # Stub to false so this spec exercises the production path.
      allow(Rails.env).to receive(:test?).and_return(false)

      ActiveRecord::Base.connection_pool.with_connection do
        ActsAsTenant.without_tenant do
          Bird.sync_tenant_guc(nil)
          expect(current_guc).to eq("")

          # Simulate a job running under tenant_a — push GUC + current_tenant
          # the same way wrap_in_tenant_context would, then have the job
          # exit WITHOUT going through with_tenant's ensure (e.g. simulate
          # the executor running reset_all AFTER perform). The raw ivar
          # write below mimics what CurrentAttributes#reset does.
          ActsAsTenant.current_tenant = tenant_a
          expect(current_guc).to eq(tenant_a.id)

          # This is the between-jobs reset path that the executor runs.
          # It does NOT go through ActsAsTenant.current_tenant=, so the
          # GUC sync prepend never fires.
          ActiveSupport::CurrentAttributes.clear_all

          expect(ActsAsTenant.current_tenant).to be_nil
          expect(current_guc).to eq(""),
            "GUC must be cleared when CurrentAttributes are reset between jobs " \
            "(otherwise the next job on this connection inherits tenant_a's scope)"
        end
      end
    end
  end

  # ---------------------------------------------------------------------------
  # 10. State clean after MissingTenantError raise (finding #17)
  #
  # When tenant_for_perform returns nil, wrap_in_tenant_context raises
  # BEFORE with_tenant opens. Whatever GUC / current_tenant the worker
  # had before must be preserved (or, on a fresh worker, remain empty).
  # discard_on swallows the raise at perform_now's outer edge, so this
  # test exercises wrap_in_tenant_context directly to also assert the
  # raise path independent of the discard handler.
  # ---------------------------------------------------------------------------
  describe "state clean after MissingTenantError" do
    def current_guc
      ActiveRecord::Base.connection.select_value("SELECT current_setting('app.tenant_id', true)")
    end

    it "leaves current_tenant nil and GUC empty when no tenant resolvable" do
      ActiveRecord::Base.connection_pool.with_connection do
        ActsAsTenant.without_tenant do
          Bird.sync_tenant_guc(nil)
          expect(current_guc).to eq("")

          job = TenantProbeJob.new
          expect {
            job.wrap_in_tenant_context { :unreached }
          }.to raise_error(ApplicationJob::MissingTenantError)

          expect(ActsAsTenant.current_tenant).to be_nil
          expect(current_guc).to eq("")
        end
      end
    end

    it "does not invoke perform and leaves GUC empty when perform_now hits MissingTenantError (discard_on path)" do
      ActiveRecord::Base.connection_pool.with_connection do
        ActsAsTenant.without_tenant do
          Bird.sync_tenant_guc(nil)
          expect(current_guc).to eq("")

          # discard_on swallows the raise, so perform_now returns normally.
          TenantProbeJob.perform_now

          expect(TenantProbeJob.captured).to be_nil
          expect(ActsAsTenant.current_tenant).to be_nil
          expect(current_guc).to eq("")
        end
      end
    end
  end
end
