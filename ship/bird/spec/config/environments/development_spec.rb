# frozen_string_literal: true

require "rails_helper"

# ---------------------------------------------------------------------------
# WHY THIS SPEC EXISTS
#
# config/environments/development.rb is never loaded during the test suite
# (RAILS_ENV=test). This spec guards the dev-mode default_url_options port
# binding (sauce-jgx2): the dev process may bind to a non-default port via
# ENV["PORT"] (e.g. when running multiple Bird instances or behind a port
# proxy), and the URL helpers + ActionMailer host must follow.
#
# Three behaviors are pinned:
#   1. ENV["PORT"] unset      → port == 3000 (legacy default preserved).
#   2. ENV["PORT"] = "4000"   → port == 4000 on both routes and mailer.
#   3. ENV["PORT"] = "abc"    → port == 0 (documents .to_i coercion on
#                                 non-numeric input; explicit, not a guard).
#
# In all cases host: "localhost" is preserved; on routes, protocol: "http"
# is preserved.
#
# APPROACH
#
# Same intercept technique as spec/config/environments/production_spec.rb:
# shadow Rails.application.configure to capture the block, then replay it
# against a lightweight auto-vivifying config stub and a stubbed
# Rails.application.routes double. ENV must be stubbed around instance_exec
# (execution), not around `load` (capture).
# ---------------------------------------------------------------------------

RSpec.describe "config/environments/development.rb — default_url_options[:port]" do
  # Deep auto-vivifying config stub. Reads create nested options instances;
  # writes (foo=) fall through to InheritableOptions/OpenStruct semantics
  # so we can later read them back to assert on action_mailer settings.
  let(:auto_config_class) do
    Class.new(ActiveSupport::InheritableOptions) do
      def initialize
        super({})
      end

      def method_missing(name, *args, &block)
        if name.to_s.end_with?("=")
          super
        elsif args.empty? && !block
          self[name] ||= self.class.new
        else
          super
        end
      end

      def respond_to_missing?(*)
        true
      end
    end
  end

  # Capture the development.rb configure block once (without executing it),
  # then replay it under a specific ENV. Separating capture from execution
  # is necessary because ENV reads happen during instance_exec.
  let(:captured_development_block) do
    captured_block = nil
    Rails.application.define_singleton_method(:configure) do |&blk|
      captured_block = blk
    end

    begin
      load Rails.root.join("config/environments/development.rb")
    ensure
      Rails.application.singleton_class.remove_method(:configure)
    end

    captured_block
  end

  # Captured fakes from the last run_development_configure invocation, so
  # examples can assert on what default_url_options= was called with.
  attr_accessor :last_fake_routes, :last_fake_config

  # Replay the captured block against a fake_app stub with ENV overrides.
  def run_development_configure(env_hash)
    auto_config_ref = auto_config_class

    fake_routes = instance_double(ActionDispatch::Routing::RouteSet)
    allow(fake_routes).to receive(:default_url_options=)
    self.last_fake_routes = fake_routes

    fake_app = Class.new do
      attr_reader :config

      define_method(:initialize) do
        @config = auto_config_ref.new
      end

      def root
        Rails.root
      end

      def method_missing(name, *args, **kwargs, &block)
        nil
      end

      def respond_to_missing?(*)
        true
      end
    end.new

    # Stub Rails.application.routes during block execution so that
    # `Rails.application.routes.default_url_options=` inside development.rb
    # does not touch the live app.
    Rails.application.define_singleton_method(:routes) { fake_routes }

    begin
      with_env(env_hash) { fake_app.instance_exec(&captured_development_block) }
    ensure
      Rails.application.singleton_class.remove_method(:routes)
    end

    self.last_fake_config = fake_app.config
  end

  # Temporarily override ENV keys for the duration of a block.
  def with_env(hash, &block)
    old_values = hash.keys.each_with_object({}) do |k, h|
      h[k] = ENV[k]
    end
    hash.each { |k, v| v.nil? ? ENV.delete(k) : ENV[k] = v }
    block.call
  ensure
    old_values.each { |k, v| v.nil? ? ENV.delete(k) : ENV[k] = v }
  end

  # Helper: read the action_mailer.default_url_options the dev block set on
  # the fake config stub.
  def captured_mailer_options
    last_fake_config.action_mailer.default_url_options
  end

  describe "when ENV['PORT'] is unset" do
    it "uses port 3000 for Rails.application.routes.default_url_options" do
      run_development_configure("PORT" => nil)
      expect(last_fake_routes).to have_received(:default_url_options=)
        .with(hash_including(host: "localhost", protocol: "http", port: 3000))
    end

    it "uses port 3000 for ActionMailer.default_url_options" do
      run_development_configure("PORT" => nil)
      expect(captured_mailer_options).to include(host: "localhost", port: 3000)
    end
  end

  describe "when ENV['PORT'] = '4000'" do
    it "uses port 4000 for Rails.application.routes.default_url_options" do
      run_development_configure("PORT" => "4000")
      expect(last_fake_routes).to have_received(:default_url_options=)
        .with(hash_including(host: "localhost", protocol: "http", port: 4000))
    end

    it "uses port 4000 for ActionMailer.default_url_options" do
      run_development_configure("PORT" => "4000")
      expect(captured_mailer_options).to include(host: "localhost", port: 4000)
    end
  end

  describe "when ENV['PORT'] is non-numeric (e.g. 'abc')" do
    # Documents accepted behavior: String#to_i on a non-numeric prefix returns
    # 0. This is not a guard against bad input — it pins the coercion.
    it "uses port 0 for Rails.application.routes.default_url_options" do
      run_development_configure("PORT" => "abc")
      expect(last_fake_routes).to have_received(:default_url_options=)
        .with(hash_including(host: "localhost", protocol: "http", port: 0))
    end

    it "uses port 0 for ActionMailer.default_url_options" do
      run_development_configure("PORT" => "abc")
      expect(captured_mailer_options).to include(host: "localhost", port: 0)
    end
  end
end
