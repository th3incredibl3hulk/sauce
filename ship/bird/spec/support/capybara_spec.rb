# frozen_string_literal: true

# Pins the contract for spec/support/capybara.rb — Capybara + Cuprite driver
# wiring that system specs depend on.
#
# NOTE: this file intentionally does NOT use `type: :system` because rspec-rails
# aborts the entire suite if capybara is not in the Gemfile when that type is
# loaded. The :type => :system driver-wiring assertion lives in
# spec/system/sanity_spec.rb (run via `make test-system`).
require "rails_helper"

RSpec.describe "Capybara + Cuprite driver configuration", type: :unit do
  it "capybara gem is present in the Gemfile (test group)" do
    expect { Gem::Specification.find_by_name("capybara") }.not_to raise_error
  end

  it "cuprite gem is present in the Gemfile (test group)" do
    expect { Gem::Specification.find_by_name("cuprite") }.not_to raise_error
  end

  it "Capybara constant is defined (gem is in bundle)" do
    expect(defined?(Capybara)).to eq("constant"),
      "Capybara is not defined — ensure capybara gem is in the Gemfile and the autoload glob is enabled"
  end

  it "registers :cuprite as the javascript_driver" do
    # spec/support/capybara.rb must set Capybara.javascript_driver = :cuprite.
    # Fails with NameError on Capybara until gem + support file are present.
    expect(Capybara.javascript_driver).to eq(:cuprite)
  end

  it "sets the default max wait time to >= 2 seconds" do
    expect(Capybara.default_max_wait_time).to be >= 2
  end

  it ":cuprite driver is registered in Capybara.drivers" do
    # Capybara 3.40 deprecated `has_key?` on the registration container.
    # Use the modern `names` accessor instead.
    expect(Capybara.drivers.names).to include(:cuprite)
  end

  it "spec/support/capybara.rb exists" do
    support_file = Rails.root.join("spec/support/capybara.rb")
    expect(File).to exist(support_file),
      "spec/support/capybara.rb does not exist"
  end

  it "window_size [1280, 800] is declared in spec/support/capybara.rb" do
    support_file = Rails.root.join("spec/support/capybara.rb")
    expect(File).to exist(support_file)
    content = File.read(support_file)
    expect(content).to include("1280"),
      "Expected window_size [1280, 800] in spec/support/capybara.rb"
    expect(content).to include("800")
  end

  it "js_errors: true is declared in spec/support/capybara.rb" do
    support_file = Rails.root.join("spec/support/capybara.rb")
    expect(File).to exist(support_file)
    content = File.read(support_file)
    expect(content).to match(/js_errors.*true/),
      "Expected js_errors: true in spec/support/capybara.rb"
  end

  it "HEADFUL env var override is present in spec/support/capybara.rb" do
    support_file = Rails.root.join("spec/support/capybara.rb")
    expect(File).to exist(support_file)
    content = File.read(support_file)
    expect(content).to include("HEADFUL"),
      "Expected HEADFUL env var check in spec/support/capybara.rb"
  end

  it "spec/support/capybara.rb saves and restores prior WebMock allow_localhost (not hardcoded false)" do
    # Pins that the around-block reads WebMock::Config.instance.allow_localhost
    # before the spec runs and restores it after — not hardcoded to false.
    support_file = Rails.root.join("spec/support/capybara.rb")
    expect(File).to exist(support_file)
    content = File.read(support_file)
    expect(content).to include("WebMock::Config.instance.allow_localhost"),
      "Expected save/restore of WebMock::Config.instance.allow_localhost in the around-block"
    expect(content).not_to match(/ensure\s*\n\s*WebMock\.disable_net_connect!\(allow_localhost: false\)/),
      "The around-block must not hardcode allow_localhost: false on restore — use the saved prior value"
  end
end
