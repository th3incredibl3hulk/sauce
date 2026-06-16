# frozen_string_literal: true

# Shared contexts for action_policy policy specs.

# "member actor" — provides :finch_tenant and :actor (a tenant member account).
# Use in policies where any verified member is the baseline actor.
RSpec.shared_context "member actor" do
  let(:finch_tenant) { Tenant.find_by!(slug: Tenant::FINCH_SLUG) }

  let(:actor) do
    ActsAsTenant.without_tenant { create(:account, tenant: finch_tenant, role: :member) }
  end
end
