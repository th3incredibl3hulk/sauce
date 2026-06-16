# frozen_string_literal: true

require "rails_helper"

# Schema contract for the AddSeedAdminFlagToInvites migration.
#
# Contract this fails on (RED phase — sauce-nj1r Phase 2.A):
#   - `invites.seed_admin` column does not exist yet
#   - `index_invites_one_pending_seed_admin_per_tenant` index does not exist yet
#
# Once GREEN ships the migration these examples pin:
#   1. Column type, NOT NULL constraint, and default `false`.
#   2. Partial unique index name, columns, and WHERE predicate.
RSpec.describe "seed_admin migration (invites.seed_admin + partial unique index)", type: :model do
  let(:conn) { ActiveRecord::Base.connection }

  # ── Column contract ──────────────────────────────────────────────────────────

  describe "invites.seed_admin column" do
    it "exists on the invites table" do
      expect(conn.column_exists?(:invites, :seed_admin)).to be(true)
    end

    it "has type :boolean" do
      col = conn.columns(:invites).find { |c| c.name == "seed_admin" }
      expect(col).not_to be_nil
      expect(col.type).to eq(:boolean)
    end

    it "is NOT NULL (null: false)" do
      col = conn.columns(:invites).find { |c| c.name == "seed_admin" }
      expect(col).not_to be_nil
      expect(col.null).to be(false), "expected invites.seed_admin to be NOT NULL"
    end

    it "defaults to false at the DB level" do
      col = conn.columns(:invites).find { |c| c.name == "seed_admin" }
      expect(col).not_to be_nil
      # Normalize via ActiveRecord's boolean caster so that both the string "false"
      # (returned by some AR introspection paths) and the Ruby literal false pass.
      # The assertion is that the effective boolean value is false, not truthy.
      cast_default = ActiveRecord::Type::Boolean.new.cast(col.default)
      expect(cast_default).to be(false),
        "expected invites.seed_admin default to cast to false, got: #{col.default.inspect} (cast: #{cast_default.inspect})"
    end
  end

  # ── Partial unique index contract ────────────────────────────────────────────

  describe "index_invites_one_pending_seed_admin_per_tenant" do
    let(:index) do
      conn.indexes(:invites).find { |i| i.name == "index_invites_one_pending_seed_admin_per_tenant" }
    end

    it "exists" do
      expect(index).not_to be_nil,
        "expected index 'index_invites_one_pending_seed_admin_per_tenant' to exist on invites"
    end

    it "is unique" do
      expect(index&.unique).to be(true)
    end

    it "covers the tenant_id and seed_admin columns" do
      expect(index&.columns).to eq(%w[tenant_id seed_admin])
    end

    it "carries the partial WHERE predicate (seed_admin = true AND accepted_at IS NULL)" do
      # Postgres surfaces the predicate with normalised whitespace; squish before
      # matching so minor formatting differences don't cause spurious failures.
      # The `= true` assertion is load-bearing: a mutation swapping to
      # `seed_admin = false` would change which rows the slot-limit applies to.
      predicate = index&.where.to_s.squish
      expect(predicate).to include("seed_admin = true").and include("accepted_at IS NULL")
    end
  end
end
