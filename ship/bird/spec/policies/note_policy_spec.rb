# frozen_string_literal: true

# NotePolicy spec.
#
# Any member of the tenant may show, update, or destroy notes.
# Cross-tenant access is denied by ensure_tenant_match pre_check.
# The policy operates on BrainResource::Note structs.
require "rails_helper"

RSpec.describe NotePolicy, type: :policy do
  include FinchTenantSetup
  include_context "member actor"

  let(:same_tenant_note) do
    BrainResource::Note.new(
      id:         SecureRandom.uuid,
      tenant_id:  actor.tenant_id,
      project_id: SecureRandom.uuid
    )
  end

  let(:foreign_note) do
    BrainResource::Note.new(
      id:         SecureRandom.uuid,
      tenant_id:  SecureRandom.uuid,
      project_id: SecureRandom.uuid
    )
  end

  # ---------------------------------------------------------------------------
  # show?
  # ---------------------------------------------------------------------------
  describe "#show?" do
    context "when note belongs to same tenant" do
      it "allows show?" do
        expect(described_class.new(same_tenant_note, account: actor)).to be_allowed_to(:show?)
      end
    end

    context "when note belongs to a different tenant" do
      it "denies show?" do
        expect(described_class.new(foreign_note, account: actor)).not_to be_allowed_to(:show?)
      end
    end
  end

  # ---------------------------------------------------------------------------
  # update?
  # ---------------------------------------------------------------------------
  describe "#update?" do
    context "when note belongs to same tenant" do
      it "allows update?" do
        expect(described_class.new(same_tenant_note, account: actor)).to be_allowed_to(:update?)
      end
    end

    context "when note belongs to a different tenant" do
      it "denies update?" do
        expect(described_class.new(foreign_note, account: actor)).not_to be_allowed_to(:update?)
      end
    end
  end

  # ---------------------------------------------------------------------------
  # destroy?
  # ---------------------------------------------------------------------------
  describe "#destroy?" do
    context "when note belongs to same tenant" do
      it "allows destroy?" do
        expect(described_class.new(same_tenant_note, account: actor)).to be_allowed_to(:destroy?)
      end
    end

    context "when note belongs to a different tenant" do
      it "denies destroy?" do
        expect(described_class.new(foreign_note, account: actor)).not_to be_allowed_to(:destroy?)
      end
    end
  end
end
