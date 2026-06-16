# frozen_string_literal: true

class ApplicationPolicy < ActionPolicy::Base
  # Replace the default :user context (from ActionPolicy::Policy::Defaults)
  # with :account so all policies receive `account:` as the actor kwarg.
  # We clear inherited targets first to avoid "Missing context: user" errors.
  @authorization_targets = {}
  authorize :account, allow_nil: false

  pre_check :ensure_tenant_match

  private

  def ensure_tenant_match
    return if record.is_a?(Class)             # class-level authorize: skip
    return unless record.respond_to?(:tenant_id) # no tenant_id concept: skip (Tenant has its own pre_check)
    # UUIDs are case-insensitive per RFC 4122; normalize to defend
    # against Brain-vs-PG case-folding drift.
    deny! unless record.tenant_id.present? &&
                 record.tenant_id.to_s.downcase == account.tenant_id.to_s.downcase
  end
end
