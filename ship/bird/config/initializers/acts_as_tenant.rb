# frozen_string_literal: true

ActsAsTenant.configure do |config|
  # Raise ActsAsTenant::Errors::NoTenantSet on any scoped query made without
  # a tenant set. Unauthenticated requests are rejected by require_browser_account
  # before they reach model queries; this is a defence-in-depth guard.
  #
  # Enabled in every environment (including test) so the same guard exercised
  # in production also covers the spec suite. Specs that touch tenant-scoped
  # records are responsible for setting a current_tenant via FinchTenantSetup
  # (which wraps each example in `ActsAsTenant.with_tenant(finch)`) or by
  # explicitly using `ActsAsTenant.with_tenant` / `ActsAsTenant.without_tenant`.
  config.require_tenant = true
end
