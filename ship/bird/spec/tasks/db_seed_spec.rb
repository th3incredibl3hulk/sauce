# frozen_string_literal: true

require "rails_helper"

# Seeds provision operator@finch.local via find_or_create_by!, with the
# password set ONLY on CREATE. Re-running seeds must:
#   1. Not create a duplicate row (count stays 1)
#   2. Not reset password_hash on the existing row
RSpec.describe "db/seeds.rb operator account idempotency", type: :model do
  let(:seed_path) { Rails.root.join("db/seeds.rb") }

  around do |example|
    saved_pw = ENV["FINCH_OPERATOR_PASSWORD"]
    ENV["FINCH_OPERATOR_PASSWORD"] = "test-operator-#{SecureRandom.hex(4)}"
    # Seeds.rb sets its own current_tenant inside `with_tenant(tenant)`;
    # the spec body's queries (delete_all / find_by!) must run unscoped
    # so they see whatever the seed produced, regardless of what tenant
    # context the surrounding spec runner happens to be in.
    ActsAsTenant.without_tenant { example.run }
  ensure
    ENV["FINCH_OPERATOR_PASSWORD"] = saved_pw
  end

  before do
    # Ensure no operator from a leaked prior run.
    Account.where(email: "operator@finch.local").delete_all
  end

  it "creates exactly one operator@finch.local on first seed" do
    expect {
      load seed_path.to_s
    }.to change { Account.where(email: "operator@finch.local").count }.from(0).to(1)
  end

  it "running seeds twice yields exactly one operator@finch.local row" do
    load seed_path.to_s
    load seed_path.to_s
    expect(Account.where(email: "operator@finch.local").count).to eq(1)
  end

  it "running seeds a second time does NOT change password_hash" do
    load seed_path.to_s
    first_hash = Account.find_by!(email: "operator@finch.local").password_hash

    load seed_path.to_s
    second_hash = Account.find_by!(email: "operator@finch.local").password_hash

    expect(second_hash).to eq(first_hash),
      "second seed mutated password_hash — find_or_create_by block must not run on existing rows"
  end

  it "the seeded operator account is :verified (not :unverified)" do
    load seed_path.to_s
    expect(Account.find_by!(email: "operator@finch.local").status).to eq("verified")
  end

  # ──────────────────────────────────────────────────────────────────────────
  # ADR-005: the seeded operator account is :admin and belongs to finch.
  # ──────────────────────────────────────────────────────────────────────────
  it "the seeded operator account has role :admin" do
    load seed_path.to_s
    expect(Account.find_by!(email: "operator@finch.local").role).to eq("admin")
  end

  it "the seeded operator account belongs to the finch tenant" do
    load seed_path.to_s
    operator = Account.find_by!(email: "operator@finch.local")
    expect(operator.tenant).not_to be_nil
    expect(operator.tenant.slug).to eq("finch")
  end

  it "the seeded operator account's tenant_id matches the finch tenant id" do
    load seed_path.to_s
    operator = Account.find_by!(email: "operator@finch.local")
    finch    = Tenant.find_by!(slug: "finch")
    expect(operator.tenant_id).to eq(finch.id)
  end

  # mutation-guard: catches removal of the production-env FINCH_OPERATOR_PASSWORD
  # raise. Without this guard, prod could silently seed an operator account
  # with a no-op password (or the dev default), opening a critical auth bypass.
  describe "production environment guardrail" do
    around do |example|
      saved_env = Rails.env
      saved_pw  = ENV["FINCH_OPERATOR_PASSWORD"]
      ENV.delete("FINCH_OPERATOR_PASSWORD")
      Rails.env = "production"
      example.run
    ensure
      Rails.env = saved_env
      ENV["FINCH_OPERATOR_PASSWORD"] = saved_pw if saved_pw
    end

    it "raises when FINCH_OPERATOR_PASSWORD is unset in production" do
      expect { load seed_path.to_s }.to raise_error(/FINCH_OPERATOR_PASSWORD/)
    end

    it "does NOT create an operator account when FINCH_OPERATOR_PASSWORD is missing in production" do
      Account.where(email: "operator@finch.local").delete_all
      expect { load seed_path.to_s }.to raise_error(/FINCH_OPERATOR_PASSWORD/)
      expect(Account.where(email: "operator@finch.local").count).to eq(0)
    end
  end
end
