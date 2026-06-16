#!/usr/bin/env ruby
# frozen_string_literal: true

# Generate PR screenshots for the auth UI.
#
# Usage (run from ship/bird/):
#   RAILS_ENV=development bin/rails runner script/screenshot_auth_ui.rb
#
# Output: PNGs in tmp/screenshots-auth-ui/ at the repo root.
# Cuprite drives a headless Chrome via Capybara's in-process Puma server,
# so no separate `bin/rails server` is needed.

require "capybara/cuprite"
require "fileutils"

abort "screenshot_auth_ui.rb is a dev-only script — aborting in #{Rails.env}" unless Rails.env.development?

OUTPUT_DIR = Rails.root.join("tmp/screenshots-auth-ui").to_s
FileUtils.mkdir_p(OUTPUT_DIR)

# Reuse the project's existing browser-detection logic from spec/support/capybara.rb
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

OPERATOR_EMAIL    = "operator@finch.local"
OPERATOR_PASSWORD = ENV.fetch("FINCH_OPERATOR_PASSWORD", "operator-password-change-me")

# /projects calls BrainClient. Without BIRD_BRAIN_SHARED_SECRET set,
# ApplicationController rescues BrainClient::MissingSecret and emits a
# raw-text 503. Setting the secret to a dummy value lets the
# request proceed; the actual HTTP call to Brain will then fail with
# a connection-refused that the controller catches as UpstreamError,
# rendering the index with the styled "Brain unavailable" alert and
# the full chrome (HeaderComponent above, footer below).
ENV["BIRD_BRAIN_SHARED_SECRET"] ||= "dummy-secret-for-screenshots"

# Seed the operator account so we can sign in.
Account.find_or_create_by!(email: OPERATOR_EMAIL) do |a|
  a.status = :verified
  a.set_password(OPERATOR_PASSWORD)
end

def make_session(width:, height:)
  Capybara.app = Rails.application
  Capybara.server = :puma, { Silent: true }

  driver_name = "cuprite_#{width}x#{height}".to_sym
  unless Capybara.drivers[driver_name]
    Capybara.register_driver(driver_name) do |app|
      options = {
        headless: !ENV["HEADFUL"],
        window_size: [ width, height ],
        js_errors: false # screenshot mode — don't fail on third-party JS noise
      }
      options[:browser_path] = DETECTED_BROWSER_PATH if DETECTED_BROWSER_PATH
      Capybara::Cuprite::Driver.new(app, **options)
    end
  end

  Capybara::Session.new(driver_name, Rails.application)
end

def shoot(session, name)
  path = File.join(OUTPUT_DIR, "#{name}.png")
  # full: true captures the full document height, not just the viewport.
  # Useful for the editorial split-layout, which extends below the fold.
  session.save_screenshot(path, full: true)
  puts "  -> #{path}"
end

puts "[screenshots] desktop pass (1280x800)"
desktop = make_session(width: 1280, height: 800)

# /login (anonymous)
desktop.visit("/login")
shoot(desktop, "login")

# /create-account (signup feature flag on)
ENV["BIRD_OPEN_SIGNUP"] = "1"
desktop.visit("/create-account")
shoot(desktop, "signup")

# Sign in to capture authenticated header + change-password.
desktop.visit("/login")
desktop.fill_in "login", with: OPERATOR_EMAIL
desktop.fill_in "password", with: OPERATOR_PASSWORD
desktop.click_button "Sign in"

# /change-password (authenticated)
desktop.visit("/change-password")
shoot(desktop, "change-password")

# /projects (authenticated header). May 502 if Brain isn't reachable —
# that's fine for the screenshot, the header still renders.
desktop.visit("/projects")
shoot(desktop, "projects-authenticated-header")

# /close-account (authenticated)
desktop.visit("/close-account")
shoot(desktop, "close-account")

puts "[screenshots] mobile pass (375x812)"
mobile = make_session(width: 375, height: 812)

# /login on mobile — single-column collapse of the editorial split layout.
mobile.visit("/login")
shoot(mobile, "login-mobile")

puts "[screenshots] done. files:"
Dir[File.join(OUTPUT_DIR, "*.png")].sort.each { |f| puts "  #{f}" }
