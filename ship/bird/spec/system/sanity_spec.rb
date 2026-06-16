# frozen_string_literal: true

# Smoke test: proves the full Capybara + Cuprite + Puma + Rails chain works.
# Visits Bird's /up route (rails/health#show — already in config/routes.rb).
#
# CONTRACT:
#   - Must be :type => :system (uses a real browser, not rack-test)
#   - HTTP 200 from the /up health endpoint
#   - No JS errors on page load (enforced by Cuprite's js_errors: true — raises
#     Ferrum::JavaScriptError on Runtime.exceptionThrown)
#   - Capybara.current_driver is :cuprite (the driver that provides the guard)
#
# IMPORTANT: rspec-rails aborts the suite when `type: :system` is loaded
# without capybara in the bundle. This file therefore skips gracefully in that
# case. Run via `make test-system` (bundle exec rspec spec/system/).
# The capybara_spec.rb (type: :unit) pins the gem-presence assertions
# for the default test suite run.
require "rails_helper"

capybara_available = begin
  require "capybara"
  true
rescue Gem::LoadError, LoadError
  false
end

unless capybara_available
  RSpec.describe "Browser smoke test — GET /up (SKIPPED: capybara not bundled)", type: :unit do
    it "is skipped because capybara is not in the Gemfile" do
      skip "capybara and cuprite are not in the Gemfile's test group"
    end
  end
else
  RSpec.describe "Browser smoke test — GET /up", type: :system do
    it "returns HTTP 200 for GET /up" do
      visit "/up"
      expect(page.status_code).to eq(200)
    end

    it "the page body is not empty" do
      visit "/up"
      expect(page.body).not_to be_empty
    end

    it "Capybara.current_driver is :cuprite inside a system spec" do
      # Pins the driver identity — :cuprite is what activates js_errors: true,
      # which is the load-bearing JS-error guard for this test suite.
      expect(Capybara.current_driver).to eq(:cuprite)
    end

    it "the javascript_driver is configured as :cuprite" do
      expect(Capybara.javascript_driver).to eq(:cuprite)
    end
  end
end
