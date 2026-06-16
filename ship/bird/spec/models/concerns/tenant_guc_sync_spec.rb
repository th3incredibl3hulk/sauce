# frozen_string_literal: true

require "rails_helper"

# Specs for TenantGucSyncReentrancy.
#
# These specs pin the contract that the TenantGucSync concern must satisfy:
#
#   * GUC reentrancy — must not overwrite the connection GUC in before_save
#     without restoring the prior value after the save returns.
#   * Malformed tenant_id — must raise or emit a `[Bird]`-prefixed warn
#     rather than silently returning on misconfiguration.
#   * Bulk-save dedup — must not issue a fresh `SELECT set_config(...)` on
#     every save; defer to `Bird.sync_tenant_guc`'s connection-keyed dedup.
RSpec.describe TenantGucSync, type: :model do
  let(:conn) { ActiveRecord::Base.connection }

  # Reads the current Postgres GUC. `current_setting(name, true)` returns
  # NULL (not an error) when the GUC has never been set in the session.
  def current_guc
    row = conn.exec_query("SELECT current_setting('app.tenant_id', true) AS tid").first
    row && row["tid"]
  end

  def set_guc(value)
    conn.execute("SELECT set_config('app.tenant_id', #{conn.quote(value.to_s)}, false)")
  end

  describe "GUC reentrancy / restore-after-save" do
    let!(:tenant_a) { create(:tenant) }
    let!(:tenant_b) { create(:tenant) }

    # Anchor the in-process tenant scope to tenant_a so the row's RLS
    # WITH CHECK passes when we save under that scope. The concern's
    # before_save then has the opportunity to either (a) leave the GUC
    # alone (because it already matches) or (b) overwrite it and restore.
    before do
      ActsAsTenant.test_tenant = tenant_a
      set_guc(tenant_a.id)
    end

    it "skips the redundant set_config when the row's tenant matches the GUC already in place" do
      # Pre-condition asserted via a probe-and-count: a save under the same
      # tenant that's already in the GUC must defer to Bird.sync_tenant_guc's
      # connection-level dedup (no fresh `SELECT set_config`). Today the
      # concern bypasses that path and runs raw SQL on every save.
      set_config_calls = 0
      original_execute = conn.method(:execute)
      allow(conn).to receive(:execute) do |sql, *rest|
        set_config_calls += 1 if sql.is_a?(String) && sql.include?("set_config('app.tenant_id'")
        original_execute.call(sql, *rest)
      end

      prior = current_guc
      doc = build(:source_document, tenant_id: tenant_a.id)
      doc.save!

      expect(current_guc).to eq(prior)
      expect(set_config_calls).to eq(0),
        "expected 0 set_config calls when GUC already matches the row's tenant, got #{set_config_calls}"
    end

    it "does not leave the GUC pointing at a different tenant_id than the surrounding scope after save" do
      # Pre-condition: GUC set to tenant_a (the active scope).
      expect(current_guc).to eq(tenant_a.id.to_s)

      # Build a row that *claims* tenant_b. Under correct RLS this insert
      # would be rejected, but we are exercising the concern's callback
      # path, not the RLS policy. We invoke the private callback directly
      # so we observe its GUC side-effect in isolation from the INSERT.
      doc = build(:source_document, tenant_id: tenant_b.id)
      doc.send(:sync_tenant_guc_for_save)

      # After the callback completes, the GUC must NOT be left clobbered
      # at tenant_b — the concern is responsible for keeping the
      # surrounding scope intact (either by deferring to
      # Bird.sync_tenant_guc which the rails_helper around-block restores,
      # or by snapshotting + restoring locally).
      expect(current_guc).to eq(tenant_a.id.to_s)
    end
  end

  describe "malformed tenant_id surfaces loudly" do
    let!(:tenant_a) { create(:tenant) }

    before do
      ActsAsTenant.test_tenant = tenant_a
      set_guc(tenant_a.id)
    end

    it "either raises a ConfigurationError or emits a `[Bird]`-prefixed warn for a non-UUID tenant_id" do
      doc = build(:source_document, tenant_id: tenant_a.id)
      # Force the in-memory tenant_id past the factory's UUID guard by
      # mutating the attribute directly — the concern is meant to be the
      # final defense, so it must not silently swallow this.
      doc.tenant_id = "not-a-uuid"

      warned = false
      allow(Rails.logger).to receive(:warn) do |msg|
        warned = true if msg.to_s.start_with?("[Bird]")
      end

      raised_config_error = false
      begin
        doc.send(:sync_tenant_guc_for_save)
      rescue StandardError => e
        # Accept any class named ConfigurationError — the concern may
        # define its own or reuse the one in source_document_extraction_job.
        raised_config_error = e.class.name.end_with?("ConfigurationError")
        raise unless raised_config_error
      end

      expect(raised_config_error || warned).to be(true),
        "expected malformed tenant_id to either raise ConfigurationError or log a `[Bird]` warn, but neither happened"
    end
  end

  describe "bulk-save dedup (same tenant, many rows)" do
    let!(:tenant_a) { create(:tenant) }

    before do
      ActsAsTenant.test_tenant = tenant_a
      set_guc(tenant_a.id)
    end

    it "issues at most one set_config for `app.tenant_id` across 3 saves of the same tenant" do
      set_config_calls = 0
      original_execute = conn.method(:execute)
      allow(conn).to receive(:execute) do |sql, *rest|
        set_config_calls += 1 if sql.is_a?(String) && sql.include?("set_config('app.tenant_id'")
        original_execute.call(sql, *rest)
      end

      3.times { create(:source_document, tenant_id: tenant_a.id) }

      expect(set_config_calls).to be <= 1
    end
  end

  # Positive-path coverage (refactor pass).
  #
  # The examples above all pin behavior under an active
  # ActsAsTenant scope, so the concern's primary job — defensively writing
  # the GUC for callers that have NO scope (background jobs, demo
  # bootstrap, raw model-layer specs) — was uncovered. Without this,
  # mutations that turn the positive write into a no-op slip past the
  # suite. We invoke the private callback directly so we observe the GUC
  # side-effect in isolation from any RLS WITH CHECK on the INSERT.
  describe "positive path — no in-process scope" do
    let!(:tenant_a) { create(:tenant) }

    around do |example|
      ActsAsTenant.without_tenant do
        # without_tenant nils out both current_tenant and test_tenant for
        # the duration of the block (acts_as_tenant 1.0.1 internals). Pair
        # with an explicitly-cleared GUC and connection cache so we observe
        # the concern doing the write fresh.
        conn.execute("SELECT set_config('app.tenant_id', '', false)")
        conn.instance_variable_set(:@bird_guc_last_tenant_id, nil)
        conn.instance_variable_set(:@bird_guc_dirty, false)
        example.run
      end
    end

    it "writes the row's tenant_id into the GUC, primes the connection cache, and marks the connection dirty" do
      doc = build(:source_document, tenant_id: tenant_a.id)
      doc.send(:sync_tenant_guc_for_save)

      expect(current_guc).to eq(tenant_a.id.to_s)
      expect(conn.instance_variable_get(:@bird_guc_last_tenant_id)).to eq(tenant_a.id.to_s)
      expect(conn.instance_variable_get(:@bird_guc_dirty)).to be(true)
    end

    it "is a no-op (no fresh set_config) when the connection cache already matches the row's tenant" do
      conn.instance_variable_set(:@bird_guc_last_tenant_id, tenant_a.id.to_s)

      set_config_calls = 0
      original_execute = conn.method(:execute)
      allow(conn).to receive(:execute) do |sql, *rest|
        set_config_calls += 1 if sql.is_a?(String) && sql.include?("set_config('app.tenant_id'")
        original_execute.call(sql, *rest)
      end

      doc = build(:source_document, tenant_id: tenant_a.id)
      doc.send(:sync_tenant_guc_for_save)

      expect(set_config_calls).to eq(0)
    end
  end

  # `scope_tenant_set?` defers when EITHER ActsAsTenant.current_tenant or
  # ActsAsTenant.test_tenant is set. In acts_as_tenant 1.0.1 the
  # `current_tenant` reader cascades to `test_tenant`, so the
  # `Rails.env.test?` branch is belt-and-suspenders against future gem
  # changes. Pin both branches so a refactor that drops the test branch
  # without re-checking the cascade fails loudly.
  describe "scope detection (#scope_tenant_set?)" do
    let!(:tenant_a) { create(:tenant) }

    it "treats ActsAsTenant.test_tenant alone as an active scope (concern defers, GUC untouched)" do
      ActsAsTenant.without_tenant do
        ActsAsTenant.test_tenant = tenant_a
        set_guc(tenant_a.id)

        set_config_calls = 0
        original_execute = conn.method(:execute)
        allow(conn).to receive(:execute) do |sql, *rest|
          set_config_calls += 1 if sql.is_a?(String) && sql.include?("set_config('app.tenant_id'")
          original_execute.call(sql, *rest)
        end

        # Build for a different tenant so any failure to defer would be
        # observable as a GUC clobber, not a same-value no-op.
        other = create(:tenant)
        doc = build(:source_document, tenant_id: other.id)
        doc.send(:sync_tenant_guc_for_save)

        expect(current_guc).to eq(tenant_a.id.to_s)
        expect(set_config_calls).to eq(0)
      end
    ensure
      ActsAsTenant.test_tenant = nil
    end
  end
end
