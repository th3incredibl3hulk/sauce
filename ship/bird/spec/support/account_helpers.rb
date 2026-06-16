# frozen_string_literal: true

# AccountHelpers — extracted from spec/system/invite_flow_spec.rb to be reusable
# by team-management specs (and any future per-role spec). All emails are
# randomized with SecureRandom.hex(4) to avoid index_accounts_on_email
# collisions under parallel workers (TEST_ENV_NUMBER).
module AccountHelpers
  DEFAULT_PASSWORD = "team-password-change-me"

  def create_admin(email: nil, password: DEFAULT_PASSWORD)
    create_account(role: :admin, email: email, password: password)
  end

  def create_member(email: nil, password: DEFAULT_PASSWORD)
    create_account(role: :member, email: email, password: password)
  end

  def create_account(role:, email: nil, password: DEFAULT_PASSWORD)
    address = email || "#{role}-#{SecureRandom.hex(4)}@finch.local"
    tenant  = Tenant.find_by!(slug: Tenant::FINCH_SLUG)
    ActsAsTenant.without_tenant do
      Account.find_or_create_by!(email: address, tenant_id: tenant.id) do |a|
        a.status = :verified
        a.role   = role
        a.tenant = tenant
        a.set_password(password)
      end.tap do |a|
        a.update_columns(status: Account.statuses[:verified], role: Account.roles[role])
      end
    end
  end
end

RSpec.configure do |config|
  config.include AccountHelpers, type: :request
  config.include AccountHelpers, type: :system
  config.include AccountHelpers, type: :model
end
