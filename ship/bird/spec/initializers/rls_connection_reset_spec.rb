# frozen_string_literal: true

require "rails_helper"

# Pins the BirdRlsConnectionReset prepend on ActiveRecord::ConnectionAdapters::ConnectionPool.
#
# The initializer wraps `checkin` to reset `app.tenant_id` to '' before the
# connection returns to the pool, but ONLY when Rails.env.test? is false (it
# skips in test to avoid clearing the GUC before post-request assertions).
#
# This spec stubs Rails.env.test? to false and drives the reset path directly,
# confirming the GUC is cleared after checkin.
RSpec.describe "BirdRlsConnectionReset" do
  # Cheap smoke that the prepend wired up at all. If the initializer no-ops
  # (e.g. on_load(:active_record) never fires in some future Rails version),
  # every other spec in this file becomes meaningless because checkin still
  # runs the un-prepended implementation.
  describe "module installation" do
    it "is prepended onto ActiveRecord::ConnectionAdapters::ConnectionPool" do
      expect(ActiveRecord::ConnectionAdapters::ConnectionPool.ancestors)
        .to include(BirdRlsConnectionReset)
    end
  end

  # Unit-test BirdRlsConnectionReset#checkin against a stubbed connection
  # rather than pulling a real pool connection. The module is designed to be
  # unit-testable via instance_variable_get/set, so we drive both branches
  # (dirty=true → reset; dirty=false → no-op) without any DB round-trip.
  describe "#checkin — unit-tested branches" do
    # Build a host class that includes a stub `checkin` (the `super` target)
    # and prepend the module under test on top. This isolates the branch
    # logic from ActiveRecord internals.
    let(:host_class) do
      Class.new do
        attr_reader :super_called
        def checkin(_conn)
          @super_called = true
          :super_result
        end
      end.tap { |klass| klass.prepend(BirdRlsConnectionReset) }
    end
    let(:host) { host_class.new }
    let(:fake_conn) { instance_double(ActiveRecord::ConnectionAdapters::AbstractAdapter) }

    before do
      # Drive the non-test branch — the in-test branch short-circuits.
      allow(Rails.env).to receive(:test?).and_return(false)
    end

    context "when @bird_guc_dirty = true" do
      before do
        allow(fake_conn).to receive(:instance_variable_get).with(:@bird_guc_dirty).and_return(true)
        allow(fake_conn).to receive(:instance_variable_set)
        allow(fake_conn).to receive(:execute)
      end

      it "resets the GUC by issuing SELECT set_config('app.tenant_id', '', false)" do
        host.checkin(fake_conn)
        expect(fake_conn).to have_received(:execute)
          .with("SELECT set_config('app.tenant_id', '', false)")
      end

      it "clears @bird_guc_dirty to false" do
        host.checkin(fake_conn)
        expect(fake_conn).to have_received(:instance_variable_set)
          .with(:@bird_guc_dirty, false)
      end

      # Pin that the last-tenant cache is also nilled. Without this, a mutation
      # that drops the `@bird_guc_last_tenant_id = nil` reset would slip through —
      # the GUC would be cleared in Postgres but the in-process cache would still
      # claim the prior tenant is set, suppressing the next sync_tenant_guc call's
      # `set_config` and silently leaving the connection un-scoped.
      it "clears @bird_guc_last_tenant_id to nil so the next sync re-issues set_config" do
        host.checkin(fake_conn)
        expect(fake_conn).to have_received(:instance_variable_set)
          .with(:@bird_guc_last_tenant_id, nil)
      end

      it "calls super (returns control to ConnectionPool#checkin)" do
        host.checkin(fake_conn)
        expect(host.super_called).to be(true)
      end
    end

    # Cover the rescue branches — both StatementInvalid and the generic
    # StandardError path. Only StatementInvalid clears the last-tenant cache
    # (matching the implementation's "give up cleanly" semantics); generic
    # errors leave @bird_guc_dirty=true so checkin retries on the next pass.
    context "when @bird_guc_dirty = true but execute raises ActiveRecord::StatementInvalid" do
      before do
        allow(fake_conn).to receive(:instance_variable_get).with(:@bird_guc_dirty).and_return(true)
        allow(fake_conn).to receive(:instance_variable_set)
        allow(fake_conn).to receive(:execute).and_raise(ActiveRecord::StatementInvalid.new("aborted txn"))
      end

      it "clears @bird_guc_dirty to false so we don't retry indefinitely" do
        host.checkin(fake_conn)
        expect(fake_conn).to have_received(:instance_variable_set)
          .with(:@bird_guc_dirty, false)
      end

      it "clears @bird_guc_last_tenant_id to nil so cache is not stale after a failed reset" do
        host.checkin(fake_conn)
        expect(fake_conn).to have_received(:instance_variable_set)
          .with(:@bird_guc_last_tenant_id, nil)
      end

      it "still calls super so the connection returns to the pool" do
        host.checkin(fake_conn)
        expect(host.super_called).to be(true)
      end
    end

    context "when @bird_guc_dirty = true but execute raises a generic StandardError" do
      before do
        allow(fake_conn).to receive(:instance_variable_get).with(:@bird_guc_dirty).and_return(true)
        allow(fake_conn).to receive(:instance_variable_set)
        allow(fake_conn).to receive(:execute).and_raise(StandardError.new("network blip"))
        allow(Rails.logger).to receive(:error)
      end

      it "leaves @bird_guc_dirty true (does NOT clear it) so checkin retries on the next pass" do
        host.checkin(fake_conn)
        expect(fake_conn).not_to have_received(:instance_variable_set)
          .with(:@bird_guc_dirty, false)
      end

      it "leaves @bird_guc_last_tenant_id alone (does NOT nil it) so the cache stays consistent with the failed reset" do
        host.checkin(fake_conn)
        expect(fake_conn).not_to have_received(:instance_variable_set)
          .with(:@bird_guc_last_tenant_id, nil)
      end

      it "logs the failure at error level" do
        host.checkin(fake_conn)
        expect(Rails.logger).to have_received(:error).with(/BirdRlsConnectionReset/)
      end

      it "still calls super so the connection returns to the pool" do
        host.checkin(fake_conn)
        expect(host.super_called).to be(true)
      end
    end

    context "when @bird_guc_dirty = false" do
      before do
        allow(fake_conn).to receive(:instance_variable_get).with(:@bird_guc_dirty).and_return(false)
        allow(fake_conn).to receive(:execute)
      end

      it "does not issue any SELECT set_config call (no-op fast path)" do
        host.checkin(fake_conn)
        expect(fake_conn).not_to have_received(:execute)
      end

      it "still calls super so the connection actually returns to the pool" do
        host.checkin(fake_conn)
        expect(host.super_called).to be(true)
      end
    end

    context "when @bird_guc_dirty is nil (never set)" do
      before do
        allow(fake_conn).to receive(:instance_variable_get).with(:@bird_guc_dirty).and_return(nil)
        allow(fake_conn).to receive(:execute)
      end

      it "treats nil the same as false (no GUC reset)" do
        host.checkin(fake_conn)
        expect(fake_conn).not_to have_received(:execute)
      end
    end

    context "when Rails.env.test? is true (the live test-env guard)" do
      before do
        allow(Rails.env).to receive(:test?).and_return(true)
        allow(fake_conn).to receive(:instance_variable_get).with(:@bird_guc_dirty).and_return(true)
        allow(fake_conn).to receive(:execute)
      end

      it "skips the reset entirely so transactional fixtures are not corrupted" do
        host.checkin(fake_conn)
        expect(fake_conn).not_to have_received(:execute)
      end
    end
  end

  # BirdActsAsTenantGucSync mirrors current_tenant= and (in test env)
  # test_tenant= into the Postgres GUC. Pin both that the module is prepended
  # and that the test-env-only test_tenant= override is present.
  describe "BirdActsAsTenantGucSync prepend on ActsAsTenant" do
    it "is in ActsAsTenant.singleton_class.ancestors" do
      expect(ActsAsTenant.singleton_class.ancestors).to include(BirdActsAsTenantGucSync)
    end

    it "defines test_tenant= in test env (so spec assignments mirror into the GUC)" do
      expect(BirdActsAsTenantGucSync.instance_methods).to include(:test_tenant=)
    end

    it "defines current_tenant= unconditionally (production-critical mirror)" do
      expect(BirdActsAsTenantGucSync.instance_methods).to include(:current_tenant=)
    end

    # End-to-end: when application code calls
    # `ActsAsTenant.with_tenant(tenant) { ... }`, the Postgres `app.tenant_id`
    # GUC MUST be populated to tenant.id inside the block. If it isn't, RLS
    # policies fail closed against legitimate job/spec writes.
    describe "writes app.tenant_id GUC on the with_tenant path" do
      let(:tenant) { Tenant.find_or_create_by!(slug: "guc-sync-test") { |t| t.name = "guc-sync-test" } }

      def guc_value
        ActiveRecord::Base.connection
          .exec_query("SELECT current_setting('app.tenant_id', true) AS v")
          .first["v"].to_s
      end

      it "sets the GUC to tenant.id inside ActsAsTenant.with_tenant" do
        expect(guc_value).to eq("") # rls_tenant_guc support clears it before each example
        ActsAsTenant.with_tenant(tenant) do
          expect(guc_value).to eq(tenant.id.to_s)
        end
      end

      it "clears the GUC back to '' when the with_tenant block returns" do
        ActsAsTenant.with_tenant(tenant) { _ = guc_value }
        expect(guc_value).to eq("")
      end

      it "sets the GUC on bare ActsAsTenant.current_tenant= assignment (non-block API)" do
        original = ActsAsTenant.current_tenant
        ActsAsTenant.current_tenant = tenant
        begin
          expect(guc_value).to eq(tenant.id.to_s)
        ensure
          ActsAsTenant.current_tenant = original
        end
      end
    end
  end

  describe "@bird_guc_last_tenant_id cache contract (factory dependency)" do
    # spec/factories/source_documents.rb and source_extractions.rb read this
    # instance variable directly on the connection to avoid issuing redundant
    # set_config calls (matches Bird.sync_tenant_guc's own dedup contract).
    # If the cache-key name changes here, those factories silently break.
    # Pin both the name and the value-shape contract.

    let(:tenant_uuid) { "11111111-2222-3333-4444-555555555555" }

    it "primes @bird_guc_last_tenant_id with the tenant id (as a String) after sync_tenant_guc" do
      conn = ActiveRecord::Base.connection
      conn.instance_variable_set(:@bird_guc_last_tenant_id, nil)
      tenant_double = instance_double(Tenant, id: tenant_uuid)
      Bird.sync_tenant_guc(tenant_double)
      expect(conn.instance_variable_get(:@bird_guc_last_tenant_id)).to eq(tenant_uuid)
    end

    it "nils @bird_guc_last_tenant_id when sync_tenant_guc is called with nil tenant" do
      conn = ActiveRecord::Base.connection
      conn.instance_variable_set(:@bird_guc_last_tenant_id, tenant_uuid)
      Bird.sync_tenant_guc(nil)
      expect(conn.instance_variable_get(:@bird_guc_last_tenant_id)).to be_nil
    end
  end

  describe "#checkin — GUC reset" do
    let(:pool) { ActiveRecord::Base.connection_pool }
    let(:tenant_uuid) { "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee" }

    it "resets app.tenant_id to empty after checkin when Rails.env.test? is false" do
      # Stub test? to false so the reset branch fires.
      allow(Rails.env).to receive(:test?).and_return(false)

      # Check out a connection and set a non-empty GUC on it. Also flip
      # @bird_guc_dirty true — that is the trigger BirdRlsConnectionReset
      # checks on checkin (see the next example which pins this contract).
      # Production code paths that write the GUC (Bird.sync_tenant_guc)
      # set the flag for us; this raw-SQL path must do it explicitly.
      conn = pool.checkout
      conn.exec_query("SELECT set_config('app.tenant_id', #{conn.quote(tenant_uuid)}, false)")
      conn.instance_variable_set(:@bird_guc_dirty, true)

      # Verify the GUC is set before checkin.
      result = conn.exec_query("SELECT current_setting('app.tenant_id', true) AS v")
      expect(result.first["v"]).to eq(tenant_uuid)

      # Return the connection to the pool — this should fire the GUC reset.
      pool.checkin(conn)

      # Check out a connection (may be the same one or a different one from the pool).
      conn2 = pool.checkout

      begin
        result2 = conn2.exec_query("SELECT current_setting('app.tenant_id', true) AS v")
        # The GUC was reset to '' on checkin; current_setting returns '' or nil.
        expect(result2.first["v"].to_s).to eq("")
      ensure
        # Clean up: clear the GUC and return conn2 to the pool.
        conn2.exec_query("SELECT set_config('app.tenant_id', '', false)")
        pool.checkin(conn2)
      end
    end

    # Pin the dirty-flag-as-trigger contract. The lifecycle spec above
    # sets the GUC via raw SQL — that path leaves @bird_guc_dirty falsy,
    # which is precisely the no-reset scenario we want to assert here.
    # If a mutation drops the `if conn.instance_variable_get(:@bird_guc_dirty)`
    # guard (i.e. resets on every checkin regardless), the spec above would
    # still pass (raw-SQL GUC gets cleared either way) — this example would
    # be the one that catches it, because here we expect the GUC to SURVIVE
    # checkin specifically because the dirty flag was never set.
    it "does NOT reset the GUC on checkin when @bird_guc_dirty is falsy (pin: dirty flag is the trigger)" do
      allow(Rails.env).to receive(:test?).and_return(false)

      conn = pool.checkout
      # Set the GUC but do not touch @bird_guc_dirty — simulate a connection
      # whose GUC was set by some non-Bird path (or whose dirty flag was
      # already cleared by a prior checkin).
      conn.exec_query("SELECT set_config('app.tenant_id', #{conn.quote(tenant_uuid)}, false)")
      # Belt-and-braces: ensure the flag is explicitly falsy.
      conn.instance_variable_set(:@bird_guc_dirty, false)

      pool.checkin(conn)

      conn2 = pool.checkout
      begin
        if conn2.equal?(conn)
          # Same connection came back: the GUC must still be the value we set,
          # proving the dirty=false branch skipped the reset.
          result = conn2.exec_query("SELECT current_setting('app.tenant_id', true) AS v")
          expect(result.first["v"]).to eq(tenant_uuid)
        else
          # Different connection from the pool — the assertion above doesn't
          # apply (this connection never had its GUC set). Re-run the test by
          # checking the original connection's state directly via its session.
          # In practice with a single-threaded test, checkout returns the same
          # connection; if not, we simply skip rather than assert a false
          # positive.
          skip "pool returned a different connection; cannot pin dirty-flag-as-trigger on this run"
        end
      ensure
        conn2.exec_query("SELECT set_config('app.tenant_id', '', false)")
        conn2.instance_variable_set(:@bird_guc_dirty, false)
        conn2.instance_variable_set(:@bird_guc_last_tenant_id, nil)
        pool.checkin(conn2)
      end
    end
  end
end
