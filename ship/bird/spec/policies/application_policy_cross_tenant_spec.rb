# frozen_string_literal: true

# Cross-tenant regression spec.
#
# For every concrete ApplicationPolicy subclass, assert that the inherited
# ensure_tenant_match pre_check denies access on a fabricated foreign-tenant
# record. The list is hardcoded (not `ApplicationPolicy.descendants`) to avoid
# load-order surprises in CI.
#
# Each entry is:
#   [PolicyClass, record_or_proc, sample_rule]
#
# For policies that operate on classes as subjects (index?, create?), a sample
# instance-level rule is used instead (show? / read? / etc.) because the class
# subject has no tenant_id to compare.
require "rails_helper"

RSpec.describe ApplicationPolicy, type: :policy do
  include FinchTenantSetup

  let(:finch_tenant) { Tenant.find_by!(slug: Tenant::FINCH_SLUG) }
  let(:foreign_tenant_id) { SecureRandom.uuid }

  let(:actor) do
    ActsAsTenant.without_tenant { create(:account, tenant: finch_tenant, role: :admin) }
  end

  let(:cross_tenant_cases) do
    [
      {
        policy: "NotePolicy",
        rule:   :show?,
        record: ->(foreign_id) { BrainResource::Note.new(id: SecureRandom.uuid, tenant_id: foreign_id, project_id: SecureRandom.uuid) }
      },
      {
        policy: "ProjectPolicy",
        rule:   :show?,
        record: ->(foreign_id) { BrainResource::Project.new(id: SecureRandom.uuid, tenant_id: foreign_id) }
      },
      {
        policy: "McpServerPolicy",
        rule:   :show?,
        record: ->(foreign_id) { BrainResource::McpServer.new(id: SecureRandom.uuid, tenant_id: foreign_id, project_id: SecureRandom.uuid) }
      },
      {
        policy: "McpLogPolicy",
        rule:   :show?,
        record: ->(foreign_id) { BrainResource::McpLog.new(id: SecureRandom.uuid, tenant_id: foreign_id, project_id: SecureRandom.uuid) }
      },
      {
        policy: "SourceDocumentPolicy",
        rule:   :upload_documents?,
        record: ->(foreign_id) {
          doc = SourceDocument.new
          allow(doc).to receive(:tenant_id).and_return(foreign_id)
          doc
        }
      },
      {
        policy: "AccountPolicy",
        rule:   :invite?,
        record: ->(foreign_id) {
          # Account.tenant_id is used by the pre_check — use a verifying double.
          instance_double(Account, id: SecureRandom.uuid, tenant_id: foreign_id)
        }
      },
      {
        policy: "TenantPolicy",
        rule:   :show?,
        # TenantPolicy overrides the pre_check to use record.id vs account.tenant_id.
        # A Tenant whose id != actor.tenant_id is the "cross-tenant" case.
        record: ->(_foreign_id) {
          instance_double(Tenant, id: SecureRandom.uuid)
        }
      }
    ]
  end

  describe "cross-tenant denial regression" do
    it "denies access for all resource policies when record belongs to a different tenant" do
      cross_tenant_cases.each do |kase|
        policy_class = kase[:policy].constantize
        record       = instance_exec(foreign_tenant_id, &kase[:record])
        expect(policy_class.new(record, account: actor))
          .not_to be_allowed_to(kase[:rule]),
          "expected #{kase[:policy]}##{kase[:rule]} to deny cross-tenant access but it allowed it"
      end
    end
  end
end
