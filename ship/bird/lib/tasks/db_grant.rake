# frozen_string_literal: true

# Must be run AFTER all migrations so that auto-created tables (Solid Queue,
# Solid Cable, Active Storage) exist at grant time. GRANT ON ALL TABLES IN
# SCHEMA public covers every table present at the moment the task runs,
# including those created by framework migrations — which is why ordering
# relative to migrations matters.
#
# Connection model: this task connects with the ADMIN credentials
# (BIRD_DB_ADMIN_USER/PASSWORD), NOT BIRD_DB_USER. Only the table owner or
# a superuser can issue GRANT — the runtime role (bird_app) cannot grant
# privileges to itself. The previous version derived the target role from
# the current BIRD_DB_USER env, which silently no-op'd when CI ran the step
# with BIRD_DB_USER=finch (granting finch → finch instead of finch → bird_app).
namespace :db do
  desc "Grant runtime privileges on all existing public tables and sequences in all configured databases"
  task grant_app_role: :environment do
    # Hardcoded target role: this is the contract of the RLS design — the
    # runtime role IS bird_app. Don't derive it from BIRD_DB_USER (which
    # the previous version did, silently no-op'ing when CI ran with
    # BIRD_DB_USER=finch).
    runtime_role = "bird_app"
    admin_user = ENV.fetch("BIRD_DB_ADMIN_USER")
    admin_password = ENV.fetch("BIRD_DB_ADMIN_PASSWORD")

    configs = ActiveRecord::Base.configurations.configs_for(env_name: Rails.env)

    grant_on = lambda do |base_config, database:|
      config_hash = base_config.configuration_hash.merge(
        database: database,
        username: admin_user,
        password: admin_password
      )
      ActiveRecord::Base.establish_connection(config_hash)
      conn = ActiveRecord::Base.connection
      role = conn.quote_column_name(runtime_role)
      # USAGE ON SCHEMA public is required since PG15 (default schema USAGE
      # was revoked from PUBLIC). Without this the table grants below are
      # effectively unreachable.
      conn.execute("GRANT USAGE ON SCHEMA public TO #{role}")
      conn.execute("GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA public TO #{role}")
      conn.execute("GRANT USAGE, SELECT ON ALL SEQUENCES IN SCHEMA public TO #{role}")
      puts "Granted #{runtime_role} privileges on #{database}."
    rescue ActiveRecord::NoDatabaseError
      # Database hasn't been created yet — skip silently.
    end

    configs.each { |c| grant_on.call(c, database: c.database) }

    # In test env, parallel_tests creates bird_testN databases that aren't in
    # the Rails config. Discover them by querying pg_database directly.
    # Naming assumption: parallel_tests worker 1 uses the unsuffixed DB
    # (already covered by the configs loop above); workers 2..N use
    # "#{base}2", "#{base}3", … which the regex below matches. If
    # parallel_tests ever changes its naming convention, update the regex.
    if Rails.env.test? && (primary = configs.find { |c| c.name == "primary" })
      base = primary.database
      pattern = /\A#{Regexp.escape(base)}\d+\z/
      parallel_dbs = ActiveRecord::Base.connection.select_values(
        "SELECT datname FROM pg_database WHERE datname LIKE '#{ActiveRecord::Base.connection.quote_string(base)}%' AND datname ~ '[0-9]+$' ORDER BY datname"
      ).select { |db| db.match?(pattern) }
      parallel_dbs.each { |db| grant_on.call(primary, database: db) }
    end
  ensure
    ActiveRecord::Base.establish_connection(:primary)
  end
end
