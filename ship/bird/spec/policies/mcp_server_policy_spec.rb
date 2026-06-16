# frozen_string_literal: true

# McpServerPolicy spec.
#
# Any member of the tenant may show or update MCP servers.
# Cross-tenant access is denied by ensure_tenant_match pre_check.
# The policy operates on BrainResource::McpServer structs.
require "rails_helper"

RSpec.describe McpServerPolicy, type: :policy do
  include FinchTenantSetup
  include_context "member actor"

  let(:same_tenant_server) do
    BrainResource::McpServer.new(
      id:         SecureRandom.uuid,
      tenant_id:  actor.tenant_id,
      project_id: SecureRandom.uuid
    )
  end

  let(:foreign_server) do
    BrainResource::McpServer.new(
      id:         SecureRandom.uuid,
      tenant_id:  SecureRandom.uuid,
      project_id: SecureRandom.uuid
    )
  end

  # ---------------------------------------------------------------------------
  # show?
  # ---------------------------------------------------------------------------
  describe "#show?" do
    context "when server belongs to same tenant" do
      it "allows show?" do
        expect(described_class.new(same_tenant_server, account: actor)).to be_allowed_to(:show?)
      end
    end

    context "when server belongs to a different tenant" do
      it "denies show?" do
        expect(described_class.new(foreign_server, account: actor)).not_to be_allowed_to(:show?)
      end
    end
  end

  # ---------------------------------------------------------------------------
  # update?
  # ---------------------------------------------------------------------------
  describe "#update?" do
    context "when server belongs to same tenant" do
      it "allows update?" do
        expect(described_class.new(same_tenant_server, account: actor)).to be_allowed_to(:update?)
      end
    end

    context "when server belongs to a different tenant" do
      it "denies update?" do
        expect(described_class.new(foreign_server, account: actor)).not_to be_allowed_to(:update?)
      end
    end
  end
end
