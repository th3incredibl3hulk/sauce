# frozen_string_literal: true

# Default :verified so factory accounts can log in without a verification step.
# Status integers (unverified=1, verified=2, closed=3) must match rodauth's conventions.
#
# The :tenant association resolves via the seeded finch tenant; `FinchTenantSetup`
# (which any spec calling this factory must include) ensures the row exists and
# wraps the example in `ActsAsTenant.with_tenant(finch)`. Resolving by slug
# avoids hardcoding a UUID or depending implicitly on `ActsAsTenant.current_tenant`.
FactoryBot.define do
  factory :account do
    tenant           { Tenant.find_by!(slug: Tenant::FINCH_SLUG) }
    sequence(:email) { |n| "user-#{n}-#{SecureRandom.hex(4)}@finch.local" }
    status           { :verified }

    transient do
      password { "operator-password-change-me" }
    end

    # respond_to? defers resolution — set_password isn't defined until the model loads.
    after(:build) do |account, evaluator|
      account.set_password(evaluator.password) if account.respond_to?(:set_password)
    end
  end
end
