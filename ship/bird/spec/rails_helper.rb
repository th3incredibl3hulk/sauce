# This file is copied to spec/ when you run 'rails generate rspec:install'
require 'spec_helper'
ENV['RAILS_ENV'] ||= 'test'
require_relative '../config/environment'
# Prevent database truncation if the environment is production
abort("The Rails environment is running in production mode!") if Rails.env.production?
# Uncomment the line below in case you have `--require rails_helper` in the `.rspec` file
# that will avoid rails generators crashing because migrations haven't been run yet
# return unless Rails.env.test?
require 'rspec/rails'
# Add additional requires below this line. Rails is not loaded until this point!
require 'factory_bot_rails'
require 'shoulda/matchers'
require 'webmock/rspec'

# Disable all real HTTP in specs. Tests must stub Brain via WebMock.
WebMock.disable_net_connect!(allow_localhost: false)

# Autoload all support files except _spec.rb files (which would be run twice).
Dir[Rails.root.join("spec/support/**/*.rb")].sort.reject { |f| f.end_with?("_spec.rb") }.each { |f| require f }

# Speed up BCrypt in tests — default cost 12 causes 30+ s in throttle spec loops
BCrypt::Engine.cost = BCrypt::Engine::MIN_COST

# Ensures that the test database schema matches the current schema file.
# If there are pending migrations it will invoke `db:test:prepare` to
# recreate the test database by loading the schema.
# If you are not using ActiveRecord, you can remove these lines.
begin
  ActiveRecord::Migration.maintain_test_schema!
rescue ActiveRecord::PendingMigrationError
  # On schema drift, maintain_test_schema! rebuilds the test DB by shelling out
  # to `bin/rails db:test:prepare`. Run as the NOBYPASSRLS runtime role
  # (bird_app), the purge step fails with "must be owner of database bird_test"
  # (printed to stderr above). system() swallows that failure, so all that
  # reaches here is a PendingMigrationError whose stock advice — run
  # `bin/rails db:migrate` — is wrong: db:migrate as bird_app fails too. The
  # real fix is to rebuild as the migration admin.
  abort <<~MSG.strip
    The test database schema is out of date and could not be rebuilt
    automatically: the runtime role bird_app cannot purge and reload bird_test
    (see the "must be owner of database" error above, if present).

    Rebuild it as the migration admin:

        make -C bird test-prepare    # or, from ship/: make test-prepare

    This recreates bird_test from schema, grants bird_app, and builds Tailwind.
  MSG
end
RSpec.configure do |config|
  # Build the Tailwind stylesheet if it's missing. Propshaft serves assets from
  # the load path with no on-the-fly compilation, so layouts that call
  # stylesheet_link_tag "tailwind" raise Propshaft::MissingAssetError unless
  # app/assets/builds/tailwind.css already exists. That artifact is gitignored
  # and only produced as a side effect of `make dev` (the tailwindcss:watch
  # process) or `rails assets:precompile` — so a fresh clone running
  # `bundle exec rspec` directly fails every view-rendering spec. CI builds it
  # explicitly (.github/workflows/ci.yml); this is the local-dev equivalent.
  # The flock serializes the cold-start build across parallel_tests workers so
  # only one process writes the shared file; the double existence check means
  # everyone else no-ops once it's built.
  config.before(:suite) do
    build = Rails.root.join("app/assets/builds/tailwind.css")
    next if build.exist?

    File.open(Rails.root.join("tmp/tailwind-build.lock"), File::RDWR | File::CREAT) do |lock|
      lock.flock(File::LOCK_EX)
      system("bundle exec rails tailwindcss:build", exception: true) unless build.exist?
    end
  end

  # InviteService calls url_helpers directly on the route set (not via a
  # controller), so config.action_controller.default_url_options doesn't reach
  # it. Use before (not before(:suite)) so it fires in every parallel worker
  # and survives any reset that parallel_tests or Capybara server startup
  # may apply between suite setup and example execution.
  config.before do
    Rails.application.routes.default_url_options = { host: "example.com", protocol: "http" }
  end

  # Remove this line if you're not using ActiveRecord or ActiveRecord fixtures
  config.fixture_paths = [
    Rails.root.join('spec/fixtures')
  ]

  # If you're not using ActiveRecord, or you'd prefer not to run each of your
  # examples within a transaction, remove the following line or assign false
  # instead of true.
  config.use_transactional_fixtures = true

  # You can uncomment this line to turn off ActiveRecord support entirely.
  # config.use_active_record = false

  # RSpec Rails uses metadata to mix in different behaviours to your tests,
  # for example enabling you to call `get` and `post` in request specs. e.g.:
  #
  #     RSpec.describe UsersController, type: :request do
  #       # ...
  #     end
  #
  # The different available types are documented in the features, such as in
  # https://rspec.info/features/8-0/rspec-rails
  #
  # You can also infer these behaviours automatically by location, e.g.
  # /spec/models would pull in the same behaviour as `type: :model` but this
  # behaviour is considered legacy and will be removed in a future version.
  #
  # To enable this behaviour uncomment the line below.
  # config.infer_spec_type_from_file_location!

  # Filter lines from Rails gems in backtraces.
  config.filter_rails_from_backtrace!
  # arbitrary gems may also be filtered via:
  # config.filter_gems_from_backtrace("gem name")

  # FactoryBot — expose DSL methods (create, build, etc.) directly in specs.
  config.include FactoryBot::Syntax::Methods

  # Clear Rack::Attack throttle counters before each example so that per-IP /
  # per-client_id counts do not bleed across specs in the suite.
  config.before do
    Rack::Attack.cache.store.clear if Rack::Attack.cache.store.respond_to?(:clear)
  end

  # Faker locale
  Faker::Config.locale = :en

  # Clear Rack::Attack counters between examples so per-example throttle
  # state never leaks across tests.
  config.before do
    Rack::Attack.reset! if defined?(Rack::Attack)
  end

  # Guard against ActsAsTenant.test_tenant mutations (thread-local global)
  # If a test is interrupted (SIGKILL, Ctrl-C) between save and restore,
  # stale pointer can pollute subsequent specs. This around-block ensures
  # we always restore to the saved state.
  config.around do |example|
    saved_test_tenant = ActsAsTenant.test_tenant
    example.run
  ensure
    ActsAsTenant.test_tenant = saved_test_tenant
  end

  # Keep the Postgres `app.tenant_id` GUC in lock-step with
  # whatever tenant the test is operating on (via ActsAsTenant.current_tenant).
  # Many specs use ActsAsTenant.with_tenant or rely on tenant-scoped factories;
  # without the GUC set, RLS WITH CHECK rejects their writes. This hook
  # eliminates the boilerplate of every spec setting the GUC by hand.
  #
  # Note: We check both current_tenant and test_tenant because some specs
  # use ActsAsTenant.test_tenant= directly. The cascade from current_tenant
  # should normally provide the value, but we fallback to test_tenant to
  # ensure GUC sync doesn't silently break if the cascade ever changes.
  config.before do
    t = ActsAsTenant.current_tenant || (Rails.env.test? && ActsAsTenant.test_tenant)
    if t && ActiveRecord::Base.connection_pool.connected?
      conn = ActiveRecord::Base.connection
      conn.execute("SELECT set_config('app.tenant_id', #{conn.quote(t.id.to_s)}, false)")
    end
  end
end

Shoulda::Matchers.configure do |config|
  config.integrate do |with|
    with.test_framework :rspec
    with.library :rails
  end
end
