# frozen_string_literal: true

# ProjectPolicy spec.
#
# Any member of the tenant may perform all project actions (today).
# Cross-tenant access is denied by ensure_tenant_match pre_check.
# The policy operates on BrainResource::Project structs (not AR models).
require "rails_helper"

RSpec.describe ProjectPolicy, type: :policy do
  include FinchTenantSetup
  include_context "member actor"

  let(:same_tenant_project) do
    BrainResource::Project.new(id: SecureRandom.uuid, tenant_id: actor.tenant_id)
  end

  let(:foreign_project) do
    BrainResource::Project.new(id: SecureRandom.uuid, tenant_id: SecureRandom.uuid)
  end

  # ---------------------------------------------------------------------------
  # index? — uses Project class as subject (no tenant_id check applies)
  # ---------------------------------------------------------------------------
  describe "#index?" do
    it "allows index? for any member (class as subject)" do
      expect(described_class.new(BrainResource::Project, account: actor)).to be_allowed_to(:index?)
    end
  end

  # ---------------------------------------------------------------------------
  # create? — uses Project class as subject
  # ---------------------------------------------------------------------------
  describe "#create?" do
    it "allows create? for any member (class as subject)" do
      expect(described_class.new(BrainResource::Project, account: actor)).to be_allowed_to(:create?)
    end
  end

  # ---------------------------------------------------------------------------
  # show?
  # ---------------------------------------------------------------------------
  describe "#show?" do
    context "when project belongs to same tenant" do
      it "allows show?" do
        expect(described_class.new(same_tenant_project, account: actor)).to be_allowed_to(:show?)
      end
    end

    context "when project belongs to a different tenant" do
      it "denies show?" do
        expect(described_class.new(foreign_project, account: actor)).not_to be_allowed_to(:show?)
      end
    end
  end

  # ---------------------------------------------------------------------------
  # destroy?
  # ---------------------------------------------------------------------------
  describe "#destroy?" do
    context "when project belongs to same tenant" do
      it "allows destroy?" do
        expect(described_class.new(same_tenant_project, account: actor)).to be_allowed_to(:destroy?)
      end
    end

    context "when project belongs to a different tenant" do
      it "denies destroy?" do
        expect(described_class.new(foreign_project, account: actor)).not_to be_allowed_to(:destroy?)
      end
    end
  end
end
