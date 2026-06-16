# frozen_string_literal: true

namespace :tenants do
  desc "Provision a new tenant with an initial admin account"
  task :create, %i[name slug admin_email admin_password] => :environment do |_, args|
    %i[name slug admin_email admin_password].each do |arg|
      if args[arg].to_s.strip.empty?
        abort "tenants:create failed — #{arg} is required (got blank)"
      end
    end

    result = Tenants::Provision.new(
      name:           args[:name],
      slug:           args[:slug],
      admin_email:    args[:admin_email],
      admin_password: args[:admin_password]
    ).call

    if result.created_tenant
      puts "Created tenant '#{result.tenant.slug}' (#{result.tenant.id})"
    else
      puts "Tenant '#{result.tenant.slug}' already exists (#{result.tenant.id})"
    end

    if result.created_admin
      puts "Created admin account '#{result.account.email}' (#{result.account.id})"
    else
      puts "Admin account '#{result.account.email}' already exists (#{result.account.id}) — no-op"
    end
  rescue ActiveRecord::RecordInvalid, ActiveRecord::RecordNotUnique => e
    abort "tenants:create failed — #{e.message}"
  end

  # Provision a tenant with a single-use signup link so the admin can set their
  # own password without the operator knowing it.  See docs/signup-link-onboarding.md.
  desc "Create a new tenant with a single-use signup link for the admin to set their own password (see docs/signup-link-onboarding.md)"
  task :create_signup_link, %i[name slug admin_email] => :environment do |_, args|
    name        = args[:name].to_s.strip
    slug        = args[:slug].to_s.strip
    admin_email = args[:admin_email].to_s.strip

    missing = []
    missing << "name"        if name.empty?
    missing << "slug"        if slug.empty?
    missing << "admin_email" if admin_email.empty?
    abort "tenants:create_signup_link failed — missing required args: #{missing.join(', ')}" if missing.any?

    result = Tenants::CreateEmpty.new(
      name: name,
      slug: slug,
      admin_email: admin_email,
      issued_by_label: ENV["OPERATOR_LABEL"].presence || ENV["USER"].presence
    ).call

    puts "===== SIGNUP LINK ====="
    puts result.accept_url
    puts "this URL will only be shown once — copy it now"
    puts "===== END ====="
  rescue ActiveRecord::RecordInvalid, ActiveRecord::RecordNotUnique, ActionController::UrlGenerationError => e
    abort "tenants:create_signup_link failed — #{e.message}"
  end

  # Delete an orphan Tenant (zero Accounts) that was created by create_signup_link
  # but whose signup link was never redeemed.  See docs/signup-link-onboarding.md §4.
  desc "Delete a Tenant that has zero Accounts (orphan from an unredeemed signup link)"
  task :delete_orphan, [ :slug ] => :environment do |_, args|
    slug = args[:slug].to_s.strip
    abort "tenants:delete_orphan failed — slug is required (got blank)" if slug.empty?

    tenant = Tenant.find_by!(slug: slug)
    # Wrap tenant-scoped queries in with_tenant(tenant): acts_as_tenant's
    # require_tenant guard raises NoTenantSet on `tenant.accounts.exists?`
    # and on `tenant.destroy!`'s cascade in the rake context (no request,
    # no current_tenant). with_tenant also drives the RLS GUC so the
    # cascade DELETEs on dependent rows pass the WITH CHECK predicate.
    ActsAsTenant.with_tenant(tenant) do
      ActiveRecord::Base.transaction do
        if tenant.accounts.exists?
          abort "tenants:delete_orphan failed — tenant #{slug} has accounts; not orphan"
        end
        tenant.destroy!
      end
    end
    puts "deleted tenant #{slug} (#{tenant.id})"
  rescue ActiveRecord::RecordNotFound
    abort "tenants:delete_orphan failed — tenant not found: #{slug}"
  end
end
