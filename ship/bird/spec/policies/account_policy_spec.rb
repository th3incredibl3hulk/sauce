# frozen_string_literal: true

# AccountPolicy spec.
#
# AccountPolicy gates admin-only actions: invite?, remove_member?,
# change_role?, transfer_ownership?. Additionally:
#   - remove_member? and change_role? deny when actor == record (self-lockout guard)
#   - All actions deny cross-tenant via ApplicationPolicy#ensure_tenant_match
#
# AccountPolicy ships code+specs only — no controller wiring this PR.
require "rails_helper"

RSpec.describe AccountPolicy, type: :policy do
  include FinchTenantSetup

  let(:finch_tenant) { Tenant.find_by!(slug: Tenant::FINCH_SLUG) }

  let(:admin_actor) do
    ActsAsTenant.without_tenant { create(:account, tenant: finch_tenant, role: :admin) }
  end

  let(:member_actor) do
    ActsAsTenant.without_tenant { create(:account, tenant: finch_tenant, role: :member) }
  end

  # A target account in the same tenant.
  let(:target_account) do
    ActsAsTenant.without_tenant { create(:account, tenant: finch_tenant, role: :member) }
  end

  # ---------------------------------------------------------------------------
  # index? — collection gate for the team-management page
  # ---------------------------------------------------------------------------
  describe "#index?" do
    context "when actor is admin" do
      it "allows index? at the class level (no record)" do
        expect(described_class.new(Account, account: admin_actor)).to be_allowed_to(:index?)
      end
    end

    context "when actor is member" do
      it "denies index? at the class level (no record)" do
        expect(described_class.new(Account, account: member_actor)).not_to be_allowed_to(:index?)
      end
    end
  end

  # ---------------------------------------------------------------------------
  # view_team? — read-only roster gate (any signed-in member of the tenant).
  # Distinct from #index? (admin-only). sauce-x9y0.
  # ---------------------------------------------------------------------------
  describe "#view_team?" do
    context "when actor is admin" do
      it "allows view_team? at the class level (no record)" do
        expect(described_class.new(Account, account: admin_actor)).to be_allowed_to(:view_team?)
      end
    end

    context "when actor is member" do
      it "allows view_team? at the class level (no record) — members can read the roster" do
        expect(described_class.new(Account, account: member_actor)).to be_allowed_to(:view_team?)
      end
    end

    context "when actor is admin but record is cross-tenant" do
      it "denies view_team? on a cross-tenant record (pre_check fires first)" do
        foreign_tenant  = ActsAsTenant.without_tenant { create(:tenant) }
        foreign_account = ActsAsTenant.without_tenant { create(:account, tenant: foreign_tenant) }
        expect(described_class.new(foreign_account, account: admin_actor)).not_to be_allowed_to(:view_team?)
      end
    end
  end

  # ---------------------------------------------------------------------------
  # invite?
  # ---------------------------------------------------------------------------
  describe "#invite?" do
    context "when actor is admin in the same tenant" do
      it "allows invite?" do
        expect(described_class.new(target_account, account: admin_actor)).to be_allowed_to(:invite?)
      end
    end

    context "when actor is member in the same tenant" do
      it "denies invite?" do
        expect(described_class.new(target_account, account: member_actor)).not_to be_allowed_to(:invite?)
      end
    end

    context "when actor is admin but record is cross-tenant" do
      it "denies invite? (pre_check fires first)" do
        foreign_tenant  = ActsAsTenant.without_tenant { create(:tenant) }
        foreign_account = ActsAsTenant.without_tenant { create(:account, tenant: foreign_tenant) }
        expect(described_class.new(foreign_account, account: admin_actor)).not_to be_allowed_to(:invite?)
      end
    end
  end

  # ---------------------------------------------------------------------------
  # remove_member?
  # ---------------------------------------------------------------------------
  describe "#remove_member?" do
    context "when actor is admin and target is a different account (same tenant)" do
      it "allows remove_member?" do
        expect(described_class.new(target_account, account: admin_actor)).to be_allowed_to(:remove_member?)
      end
    end

    context "when actor is member (same tenant)" do
      it "denies remove_member?" do
        expect(described_class.new(target_account, account: member_actor)).not_to be_allowed_to(:remove_member?)
      end
    end

    context "when actor is admin but tries to remove themselves (self-lockout guard)" do
      it "denies remove_member? when record.id == account.id" do
        expect(described_class.new(admin_actor, account: admin_actor)).not_to be_allowed_to(:remove_member?)
      end
    end

    context "when actor is admin but record is cross-tenant" do
      it "denies remove_member? (pre_check fires first)" do
        foreign_tenant  = ActsAsTenant.without_tenant { create(:tenant) }
        foreign_account = ActsAsTenant.without_tenant { create(:account, tenant: foreign_tenant) }
        expect(described_class.new(foreign_account, account: admin_actor)).not_to be_allowed_to(:remove_member?)
      end
    end
  end

  # ---------------------------------------------------------------------------
  # change_role?
  # ---------------------------------------------------------------------------
  describe "#change_role?" do
    context "when actor is admin and target is a different account (same tenant)" do
      it "allows change_role?" do
        expect(described_class.new(target_account, account: admin_actor)).to be_allowed_to(:change_role?)
      end
    end

    context "when actor is member (same tenant)" do
      it "denies change_role?" do
        expect(described_class.new(target_account, account: member_actor)).not_to be_allowed_to(:change_role?)
      end
    end

    context "when actor tries to change their own role (self-lockout guard)" do
      it "denies change_role? when record.id == account.id" do
        expect(described_class.new(admin_actor, account: admin_actor)).not_to be_allowed_to(:change_role?)
      end
    end

    context "when actor is admin but record is cross-tenant" do
      it "denies change_role? (pre_check fires first)" do
        foreign_tenant  = ActsAsTenant.without_tenant { create(:tenant) }
        foreign_account = ActsAsTenant.without_tenant { create(:account, tenant: foreign_tenant) }
        expect(described_class.new(foreign_account, account: admin_actor)).not_to be_allowed_to(:change_role?)
      end
    end
  end

  # ---------------------------------------------------------------------------
  # transfer_ownership?
  # ---------------------------------------------------------------------------
  describe "#transfer_ownership?" do
    context "when actor is admin and target is a different account (same tenant)" do
      it "allows transfer_ownership?" do
        expect(described_class.new(target_account, account: admin_actor)).to be_allowed_to(:transfer_ownership?)
      end
    end

    context "when actor is member (same tenant)" do
      it "denies transfer_ownership?" do
        expect(described_class.new(target_account, account: member_actor)).not_to be_allowed_to(:transfer_ownership?)
      end
    end

    context "when actor is admin but record is cross-tenant" do
      it "denies transfer_ownership? (pre_check fires first)" do
        foreign_tenant  = ActsAsTenant.without_tenant { create(:tenant) }
        foreign_account = ActsAsTenant.without_tenant { create(:account, tenant: foreign_tenant) }
        expect(described_class.new(foreign_account, account: admin_actor)).not_to be_allowed_to(:transfer_ownership?)
      end
    end
  end
end
