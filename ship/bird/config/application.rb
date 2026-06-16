require_relative "boot"

require "rails/all"

# Require the gems listed in Gemfile, including any gems
# you've limited to :test, :development, or :production.
Bundler.require(*Rails.groups)

module Bird
  class Application < Rails::Application
    # Initialize configuration defaults for originally generated Rails version.
    config.load_defaults 8.1

    # Please, add to the `ignore` list any other `lib` subdirectories that do
    # not contain `.rb` files, or that should not be reloaded or eager loaded.
    # Common ones are `templates`, `generators`, or `middleware`, for example.
    config.autoload_lib(ignore: %w[assets tasks])

    # Phlex views live in app/views/ as plain Ruby classes — add to autoload paths.
    config.autoload_paths << Rails.root.join("app/views")
    config.eager_load_paths << Rails.root.join("app/views")

    config.active_record.schema_format = :sql

    # Rate limiting on auth endpoints. See config/initializers/rack_attack.rb.
    #
    # DEPLOYMENT TOPOLOGY (Phase 0):
    # Bird is deployed as a single-tenant appliance with a single Puma worker
    # listening on a loopback-only upstream socket via Thruster. req.ip is used
    # for IP-based throttling.
    #
    # Trust ONLY loopback as a forwarding proxy. The Rails default trusted set
    # includes RFC1918 ranges (10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16) plus
    # link-local — any private-network peer can rotate X-Forwarded-For to escape
    # the auth/ip and remember/ip throttle buckets. Pinning to loopback means
    # req.ip always returns REMOTE_ADDR for any non-loopback transport peer, so
    # X-Forwarded-For cannot fragment per-IP buckets.
    #
    # If a reverse proxy is inserted in front of Bird in a future deployment
    # shape, set BIRD_TRUSTED_PROXIES in the environment and update this line
    # with the proxy's exact CIDR. DO NOT set trusted_proxies to '0.0.0.0/0' —
    # this defeats IP-based throttling.
    require "ipaddr"
    config.action_dispatch.trusted_proxies = [
      IPAddr.new("127.0.0.0/8"),
      IPAddr.new("::1/128")
    ]

    # Rack::Request#ip (called by Rack::Attack) consults Rack::Request.ip_filter
    # — a Rack-level class setting that defaults to RFC1918 + loopback. That is
    # SEPARATE from Rails' config.action_dispatch.trusted_proxies above. Without
    # this override, Rack::Attack's req.ip would still treat 10.0.0.0/8 etc. as
    # trusted proxies and walk X-Forwarded-For when REMOTE_ADDR is private — so
    # an attacker on a private-network peer could rotate XFF to fragment per-IP
    # buckets. Restrict the Rack-level filter to loopback only too.
    require "rack/request"
    Rack::Request.ip_filter = lambda do |ip|
      ip == "127.0.0.1" || ip == "::1" || ip.to_s.start_with?("127.")
    end

    # Rack::Attack — manual insertion after ActionDispatch::RemoteIp ensures
    # req.ip honors X-Forwarded-For from trusted proxies. This placement also
    # lands before Rodauth::Rails::Middleware (added by railtie after
    # :load_config_initializers). The rack-attack railtie would otherwise insert
    # a second instance after Rodauth, but it's a no-op on OAuth: Rodauth
    # intercepts /oauth/token without calling next. The throttle spec (26 requests)
    # empirically confirms only one instance is active.
    #
    # Thruster note: under the production Thruster + Unix-socket topology,
    # REMOTE_ADDR is the empty string, so the loopback safelist in
    # config/initializers/rack_attack.rb (which checks REMOTE_ADDR == "127.0.0.1"
    # || "::1") does NOT match Thruster traffic. That is intentional: the
    # safelist is for direct Puma access (request specs and on-host health
    # probes), not production Thruster traffic — production traffic must be
    # subject to the real throttle rules.
    config.middleware.insert_after ActionDispatch::RemoteIp, Rack::Attack

    # Configuration for the application, engines, and railties goes here.
    #
    # These settings can be overridden in specific environments using the files
    # in config/environments, which are processed later.
    #
    # config.time_zone = "Central Time (US & Canada)"
  end
end
