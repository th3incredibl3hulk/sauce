# frozen_string_literal: true

# McpLogPolicy spec.
#
# Any member of the tenant may index or show MCP logs.
# Cross-tenant access is denied by ensure_tenant_match pre_check.
# The policy operates on BrainResource::McpLog structs (or the class for index?).
require "rails_helper"

RSpec.describe McpLogPolicy, type: :policy do
  include FinchTenantSetup
  include_context "member actor"

  let(:same_tenant_log) do
    BrainResource::McpLog.new(
      id:         SecureRandom.uuid,
      tenant_id:  actor.tenant_id,
      project_id: SecureRandom.uuid
    )
  end

  let(:foreign_log) do
    BrainResource::McpLog.new(
      id:         SecureRandom.uuid,
      tenant_id:  SecureRandom.uuid,
      project_id: SecureRandom.uuid
    )
  end

  # ---------------------------------------------------------------------------
  # index? — uses McpLog class as subject (no tenant_id check applies)
  # ---------------------------------------------------------------------------
  describe "#index?" do
    it "allows index? for any member (class as subject)" do
      expect(described_class.new(BrainResource::McpLog, account: actor)).to be_allowed_to(:index?)
    end
  end

  # ---------------------------------------------------------------------------
  # show?
  # ---------------------------------------------------------------------------
  describe "#show?" do
    context "when log belongs to same tenant" do
      it "allows show?" do
        expect(described_class.new(same_tenant_log, account: actor)).to be_allowed_to(:show?)
      end
    end

    context "when log belongs to a different tenant" do
      it "denies show?" do
        expect(described_class.new(foreign_log, account: actor)).not_to be_allowed_to(:show?)
      end
    end
  end
end
