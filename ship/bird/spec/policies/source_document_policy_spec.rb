# frozen_string_literal: true

# SourceDocumentPolicy spec.
#
# SourceDocument is an AR model — instances are passed directly (no BrainResource struct).
# Any member of the tenant may upload_documents?.
# Cross-tenant access is denied by ensure_tenant_match pre_check.
require "rails_helper"

RSpec.describe SourceDocumentPolicy, type: :policy do
  include FinchTenantSetup

  let(:finch_tenant) { Tenant.find_by!(slug: Tenant::FINCH_SLUG) }

  let(:actor) do
    ActsAsTenant.without_tenant { create(:account, tenant: finch_tenant, role: :member) }
  end

  let(:same_tenant_doc) do
    ActsAsTenant.with_tenant(finch_tenant) do
      build(:source_document)
    end
  end

  let(:foreign_tenant) do
    ActsAsTenant.without_tenant { create(:tenant) }
  end

  let(:foreign_doc) do
    ActsAsTenant.without_tenant do
      build(:source_document, tenant: foreign_tenant)
    end
  end

  # ---------------------------------------------------------------------------
  # upload_documents?
  # ---------------------------------------------------------------------------
  describe "#upload_documents?" do
    context "when document belongs to same tenant as actor" do
      it "allows upload_documents?" do
        expect(described_class.new(same_tenant_doc, account: actor)).to be_allowed_to(:upload_documents?)
      end
    end

    context "when document belongs to a different tenant" do
      it "denies upload_documents?" do
        expect(described_class.new(foreign_doc, account: actor)).not_to be_allowed_to(:upload_documents?)
      end
    end
  end
end
