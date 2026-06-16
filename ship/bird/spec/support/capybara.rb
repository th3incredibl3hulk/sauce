# frozen_string_literal: true

require "capybara/rspec"
require "capybara/cuprite"

# Cuprite's `js_errors: true` is the JS-error guard — no shim needed.
# It raises `Ferrum::JavaScriptError` via CDP `Runtime.exceptionThrown`
# whenever the browser emits a JS exception, failing the spec mid-run.

# Locate a Chrome/Chromium binary at runtime so CI and developer machines work
# without extra config. Override with the BROWSER_PATH env var (highest priority).
#
# Each path serves a specific environment:
#   - BROWSER_PATH                 explicit override (CI, custom installs)
#   - /Applications/...            macOS default app bundle locations
#   - which chromium-browser       Debian/Ubuntu default (e.g. CI containers)
#   - which chromium               Arch / generic Linux
#   - which google-chrome-stable   official Google Chrome RPM/DEB on Linux
#   - which google-chrome          legacy alias on some distros
def discover_chromium_binary
  candidates = [
    ENV["BROWSER_PATH"],
    "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
    "/Applications/Chromium.app/Contents/MacOS/Chromium",
    `which chromium-browser 2>/dev/null`.strip,
    `which chromium 2>/dev/null`.strip,
    `which google-chrome-stable 2>/dev/null`.strip,
    `which google-chrome 2>/dev/null`.strip
  ]
  candidates.find { |path| path && !path.empty? && File.executable?(path) }
end

DETECTED_BROWSER_PATH = discover_chromium_binary

Capybara.register_driver(:cuprite) do |app|
  options = {
    headless: !ENV["HEADFUL"],
    window_size: [ 1280, 800 ],
    js_errors: true,
    # Ferrum's default timeout is 5 s and process_timeout is 10 s. In CI,
    # parallel_rspec workers compete for CPU; page-loads and Chrome startup
    # can far exceed the defaults on a busy runner (observed: folder_upload
    # spec at 5 s, search_tab_spec at 15 s, search_tab_spec again at 25 s).
    # 45 s / 30 s gives enough headroom without masking genuine hangs.
    timeout: 45,
    process_timeout: 30,
    # Block external font CDN — layouts load fonts.bunny.net which is
    # inaccessible or slow in CI, causing Ferrum::PendingConnectionsError.
    # Tests do not depend on font rendering so blocking is safe.
    url_blocklist: %w[fonts.bunny.net fonts.googleapis.com]
  }
  options[:browser_path] = DETECTED_BROWSER_PATH if DETECTED_BROWSER_PATH

  # On Linux (CI containers), Chrome requires --no-sandbox because the runner
  # process does not have the kernel namespacing privileges the sandbox needs.
  # --disable-dev-shm-usage prevents Chrome from crashing when /dev/shm is
  # too small (the default 64 MB on GitHub Actions runners is often exhausted
  # when two Chrome processes run in the same job).
  # These flags are no-ops on macOS and do not affect test semantics.
  if RUBY_PLATFORM.include?("linux")
    options[:browser_options] = { "no-sandbox": nil, "disable-dev-shm-usage": nil }
  end

  Capybara::Cuprite::Driver.new(app, **options)
end

Capybara.javascript_driver    = :cuprite
Capybara.default_max_wait_time = 5
Capybara.server               = :puma, { Silent: true }

# System specs (type: :system) automatically use the JS driver.
# WebMock must allow localhost so Cuprite can communicate with the Puma test
# server and the Chrome DevTools Protocol endpoint (127.0.0.1 / localhost).
#
# The toggle is scoped tightly: it ONLY fires for `type: :system` examples.
# Request specs and unit specs keep `allow_localhost: false` from rails_helper.rb
# so accidental real-network calls still fail loudly.
#
# We use `around` rather than before/after to guarantee restoration on spec
# failure: if `driven_by` raises, the after-hook would otherwise be skipped
# and a polluted WebMock state would leak into subsequent (non-system) examples.
#
# The prior allow_localhost setting is saved and restored (not hardcoded to false)
# so that any outer context's setting survives across the system spec boundary.
RSpec.configure do |config|
  config.around(:each, type: :system) do |example|
    prior_allow_localhost = WebMock::Config.instance.allow_localhost
    WebMock.disable_net_connect!(allow_localhost: true)
    example.run
  ensure
    WebMock.disable_net_connect!(allow_localhost: prior_allow_localhost)
  end

  config.before(:each, type: :system) do
    driven_by :cuprite
  end
end
