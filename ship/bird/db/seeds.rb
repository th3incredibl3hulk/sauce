# This file should ensure the existence of records required to run the application in every environment (production,
# development, test). The code here should be idempotent so that it can be executed at any point in every environment.
# The data can then be loaded with the bin/rails db:seed command (or created alongside the database with db:setup).
#
# Example:
#
#   ["Action", "Comedy", "Drama", "Horror"].each do |genre_name|
#     MovieGenre.find_or_create_by!(name: genre_name)
#   end

tenant = Tenant.find_or_create_by!(slug: Tenant::FINCH_SLUG) do |t|
  t.id   = ENV.fetch("FINCH_TENANT_ID", "5e2ef45a-d581-49d4-8c0c-9b8abd5ef784")
  t.name = "Finch"
end

# The block only runs on CREATE, so re-seeding never resets the password.
# Default only in dev/test — staging and production must set FINCH_OPERATOR_PASSWORD
# to avoid seeding with a known credential.
default_operator_password = (Rails.env.development? || Rails.env.test?) ? "operator-password-change-me" : nil

ActsAsTenant.with_tenant(tenant) do
  # RLS: set the GUC so any inserts inside this block satisfy the WITH CHECK policy.
  ActiveRecord::Base.connection.execute(
    "SELECT set_config('app.tenant_id', #{ActiveRecord::Base.connection.quote(tenant.id.to_s)}, false)"
  )

  Account.find_or_create_by!(email: "operator@finch.local") do |a|
    a.status = :verified
    a.role   = :admin
    pw = ENV.fetch("FINCH_OPERATOR_PASSWORD", default_operator_password)
    raise "FINCH_OPERATOR_PASSWORD required in production" if pw.nil?
    a.set_password(pw)
  end
end
