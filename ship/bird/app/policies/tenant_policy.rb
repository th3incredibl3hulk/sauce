# frozen_string_literal: true

class TenantPolicy < ApplicationPolicy
  # Tenant has no tenant_id column — override the pre_check to compare
  # record.id (the tenant's own id) against account.tenant_id.
  pre_check :ensure_same_tenant

  def update?
    account.admin?
  end

  def show?
    true
  end

  private

  def ensure_same_tenant
    deny! unless record.id.to_s.downcase == account.tenant_id.to_s.downcase
  end
end
