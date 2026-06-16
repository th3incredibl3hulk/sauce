# frozen_string_literal: true

module Tenants
  class Provision
    Result = Data.define(:tenant, :account, :created_tenant, :created_admin)

    def initialize(name:, slug:, admin_email:, admin_password:)
      @name           = name
      @slug           = slug.to_s.strip.downcase
      @admin_email    = admin_email.to_s.strip.downcase
      @admin_password = admin_password
    end

    def call
      ActiveRecord::Base.transaction do
        tenant_existed = Tenant.exists?(slug: @slug)
        tenant = if tenant_existed
                   Tenant.find_by!(slug: @slug)
        else
                   Tenant.create!(name: @name, slug: @slug)
        end

        # Cross-tenant email collision: if the email exists globally but NOT in this tenant, reject it.
        globally_exists = ActsAsTenant.without_tenant { Account.unscoped.where(email: @admin_email).exists? }
        same_tenant_exists = ActsAsTenant.with_tenant(tenant) { Account.exists?(email: @admin_email) }

        if globally_exists && !same_tenant_exists
          acct = Account.new
          acct.errors.add(:base, "Admin email already taken by an account in another tenant")
          raise ActiveRecord::RecordInvalid.new(acct)
        end

        admin_existed = same_tenant_exists
        account = ActsAsTenant.with_tenant(tenant) do
          if admin_existed
            existing = Account.find_by!(email: @admin_email)
            unless existing.role.to_s == "admin" && existing.status.to_s == "verified"
              acct = Account.new
              if existing.role.to_s != "admin"
                acct.errors.add(:base, "Existing account #{@admin_email} has role :#{existing.role}, not :admin")
              else
                acct.errors.add(:base, "Existing account #{@admin_email} has status :#{existing.status}, not :verified")
              end
              raise ActiveRecord::RecordInvalid.new(acct)
            end
            existing
          else
            acct = Account.new(email: @admin_email, role: :admin, status: :verified)
            acct.password = @admin_password
            acct.save!
            acct
          end
        end

        Result.new(
          tenant:         tenant,
          account:        account,
          created_tenant: !tenant_existed,
          created_admin:  !admin_existed
        )
      end
    end
  end
end
