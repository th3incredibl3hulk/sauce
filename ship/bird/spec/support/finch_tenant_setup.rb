# frozen_string_literal: true

# FinchTenantSetup — shared RSpec support for ensuring the finch tenant row
# exists and ENV vars are set to point at the test Brain stub.
#
# Include in any spec that exercises the full request stack:
#
#   include FinchTenantSetup
#
# Both a `before` hook (tenant creation) and an `around` hook (ENV save/restore)
# are registered automatically when this module is included.
module FinchTenantSetup
  def self.included(base)
    # Single `around` hook handles tenant seeding, ENV setup, and the
    # `with_tenant(finch)` wrap in one place. Order matters: the tenant
    # row must exist before `with_tenant` is called (otherwise current_tenant
    # is nil and acts_as_tenant — with require_tenant=true — raises on the
    # first scoped query inside the example).
    base.around do |example|
      saved_secret = ENV["BIRD_BRAIN_SHARED_SECRET"]
      saved_addr   = ENV["FINCH_BRAIN_ADDR"]
      ENV["BIRD_BRAIN_SHARED_SECRET"] = "test-secret"
      ENV["FINCH_BRAIN_ADDR"]         = "127.0.0.1:8080"

      finch = Tenant.find_or_create_by!(slug: Tenant::FINCH_SLUG) do |t|
        t.id   = BrainStub::DEFAULT_TENANT_ID
        t.name = "Finch"
      end

      # Wrap the example in `ActsAsTenant.with_tenant(finch)` so factories,
      # model writes, and request stubs all run under the seeded tenant.
      # Specs that need to exercise the no-tenant or alternate-tenant
      # pathways nest their own `ActsAsTenant.with_tenant` /
      # `ActsAsTenant.without_tenant` block inside the example body.
      ActsAsTenant.with_tenant(finch) { example.run }
    ensure
      ENV["BIRD_BRAIN_SHARED_SECRET"] = saved_secret
      ENV["FINCH_BRAIN_ADDR"]         = saved_addr
    end
  end
end
