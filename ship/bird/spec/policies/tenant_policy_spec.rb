# frozen_string_literal: true

# TenantPolicy spec.
#
# TenantPolicy overrides the pre_check to compare record.id to
# account.tenant_id (because Tenant has no tenant_id column of its own).
# Rules: update? is admin-only; show? allows any member.
require "rails_helper"

RSpec.describe TenantPolicy, type: :policy do
  include FinchTenantSetup

  let(:finch_tenant) { Tenant.find_by!(slug: Tenant::FINCH_SLUG) }

  let(:admin_actor) do
    ActsAsTenant.without_tenant { create(:account, tenant: finch_tenant, role: :admin) }
  end

  let(:member_actor) do
    ActsAsTenant.without_tenant { create(:account, tenant: finch_tenant, role: :member) }
  end

  let(:foreign_tenant) do
    ActsAsTenant.without_tenant { create(:tenant) }
  end

  # ---------------------------------------------------------------------------
  # update?
  # ---------------------------------------------------------------------------
  describe "#update?" do
    context "when actor is admin of the same tenant" do
      it "allows update?" do
        expect(described_class.new(finch_tenant, account: admin_actor)).to be_allowed_to(:update?)
      end
    end

    context "when actor is member of the same tenant" do
      it "denies update?" do
        expect(described_class.new(finch_tenant, account: member_actor)).not_to be_allowed_to(:update?)
      end
    end

    context "when record is a different tenant (cross-tenant via overridden pre_check)" do
      it "denies update?" do
        expect(described_class.new(foreign_tenant, account: admin_actor)).not_to be_allowed_to(:update?)
      end
    end
  end

  # ---------------------------------------------------------------------------
  # show?
  # ---------------------------------------------------------------------------
  describe "#show?" do
    context "when actor is member of the same tenant" do
      it "allows show?" do
        expect(described_class.new(finch_tenant, account: member_actor)).to be_allowed_to(:show?)
      end
    end

    context "when actor is admin of the same tenant" do
      it "allows show?" do
        expect(described_class.new(finch_tenant, account: admin_actor)).to be_allowed_to(:show?)
      end
    end

    context "when record is a different tenant (cross-tenant)" do
      it "denies show?" do
        expect(described_class.new(foreign_tenant, account: member_actor)).not_to be_allowed_to(:show?)
      end
    end
  end
end
