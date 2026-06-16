# frozen_string_literal: true

require "rails_helper"

# InvitePolicy spec.
#
# Mirrors AccountPolicy spec shape (spec/policies/account_policy_spec.rb).
# InvitePolicy gates :create?, :show?, :index? on `account.admin?`.
# Cross-tenant denial is inherited from ApplicationPolicy#ensure_tenant_match
# pre_check; it fires for record-bearing authorize calls.
RSpec.describe InvitePolicy, type: :policy do
  include FinchTenantSetup

  let(:finch_tenant) { Tenant.find_by!(slug: Tenant::FINCH_SLUG) }

  let(:admin_actor) do
    ActsAsTenant.without_tenant { create(:account, tenant: finch_tenant, role: :admin) }
  end

  let(:member_actor) do
    ActsAsTenant.without_tenant { create(:account, tenant: finch_tenant, role: :member) }
  end

  describe "#create?" do
    context "when actor is admin" do
      it "allows create? at the class level (no record)" do
        expect(described_class.new(Invite, account: admin_actor)).to be_allowed_to(:create?)
      end
    end

    context "when actor is member" do
      it "denies create? at the class level (no record)" do
        expect(described_class.new(Invite, account: member_actor)).not_to be_allowed_to(:create?)
      end
    end
  end

  describe "#show?" do
    context "when actor is admin" do
      it "allows show? at the class level" do
        expect(described_class.new(Invite, account: admin_actor)).to be_allowed_to(:show?)
      end
    end

    context "when actor is member" do
      it "denies show? at the class level" do
        expect(described_class.new(Invite, account: member_actor)).not_to be_allowed_to(:show?)
      end
    end
  end

  describe "#index?" do
    context "when actor is admin" do
      it "allows index? at the class level" do
        expect(described_class.new(Invite, account: admin_actor)).to be_allowed_to(:index?)
      end
    end

    context "when actor is member" do
      it "denies index? at the class level" do
        expect(described_class.new(Invite, account: member_actor)).not_to be_allowed_to(:index?)
      end
    end
  end

  describe "#destroy?" do
    context "when actor is admin" do
      it "allows destroy? at the class level (no record)" do
        expect(described_class.new(Invite, account: admin_actor)).to be_allowed_to(:destroy?)
      end
    end

    context "when actor is member" do
      it "denies destroy? at the class level (no record)" do
        expect(described_class.new(Invite, account: member_actor)).not_to be_allowed_to(:destroy?)
      end
    end
  end

  describe "instance-level checks (record passed)" do
    let(:invite_same_tenant) do
      create(:invite, tenant: finch_tenant, invited_by: admin_actor)
    end

    let(:invite_cross_tenant) do
      foreign_tenant  = ActsAsTenant.without_tenant { create(:tenant) }
      foreign_admin   = ActsAsTenant.without_tenant { create(:account, tenant: foreign_tenant, role: :admin) }
      ActsAsTenant.with_tenant(foreign_tenant) do
        create(:invite, tenant: foreign_tenant, invited_by: foreign_admin)
      end
    end

    context "with an invite in the same tenant as the actor" do
      it "allows admin to show?" do
        expect(described_class.new(invite_same_tenant, account: admin_actor)).to be_allowed_to(:show?)
      end

      it "denies member from show?" do
        expect(described_class.new(invite_same_tenant, account: member_actor)).not_to be_allowed_to(:show?)
      end
    end

    context "with an invite in a different tenant than the actor" do
      it "denies admin (ensure_tenant_match pre_check fires first)" do
        expect(described_class.new(invite_cross_tenant, account: admin_actor)).not_to be_allowed_to(:show?)
      end

      it "denies member" do
        expect(described_class.new(invite_cross_tenant, account: member_actor)).not_to be_allowed_to(:show?)
      end
    end
  end
end
