# frozen_string_literal: true

require "rails_helper"

# ---------------------------------------------------------------------------
# WHY THIS SPEC EXISTS
#
# config/environments/production.rb is never loaded during the test suite
# (RAILS_ENV=test). This spec guards the BIRD_PUBLIC_URL boot validation
# added in sauce-odip: a missing or malformed env var must raise at startup
# rather than silently shipping broken invite links.
#
# Four raise paths are tested:
#   1. ENV key absent               → KeyError     (/BIRD_PUBLIC_URL/)
#   2. Non-HTTPS scheme or          → RuntimeError (/scheme and host/)
#      empty host (incl. http://)
#   3. Non-root path component      → RuntimeError (/must not include a path/)
#   4. Syntactically malformed URI  → RuntimeError (/BIRD_PUBLIC_URL.*not a valid URI/)
#
# APPROACH
#
# The same intercept technique used by spec/config/development_environment_spec.rb:
# shadow Rails.application.configure to capture the block, then replay
# it against a lightweight stub. Because the BIRD_PUBLIC_URL validation
# runs as bare statements inside the block (not via config.*), the raises
# propagate out of instance_exec naturally.
#
# Rails.application.routes.default_url_options= is called directly on the
# application object (outside the configure block proxy), so we stub
# Rails.application.routes with a double as well.
# ---------------------------------------------------------------------------

RSpec.describe "config/environments/production.rb — BIRD_PUBLIC_URL validation" do
  # Deep auto-vivifying config stub (same pattern as spec/config/development_environment_spec.rb).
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

  # Capture the production.rb configure block once (without executing it),
  # then replay it under a specific BIRD_PUBLIC_URL ENV value.
  #
  # We separate "load the file to capture the block" from "execute the block"
  # because ENV.fetch("BIRD_PUBLIC_URL") runs during instance_exec (execution),
  # not during load (capture). ENV stubbing must therefore wrap instance_exec.
  let(:captured_production_block) do
    captured_block = nil
    Rails.application.define_singleton_method(:configure) do |&blk|
      captured_block = blk
    end

    begin
      load Rails.root.join("config/environments/production.rb")
    ensure
      Rails.application.singleton_class.remove_method(:configure)
    end

    captured_block
  end

  # Captured fake_routes from the last run_production_configure invocation,
  # so examples can assert on what default_url_options= was called with.
  attr_accessor :last_fake_routes

  # Replay the captured block against a fake_app stub with BIRD_PUBLIC_URL set.
  def run_production_configure(env_hash)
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

    fake_app.define_singleton_method(:routes) { fake_routes }

    # Stub Rails.application.routes during block execution so that
    # `Rails.application.routes.default_url_options=` inside production.rb
    # does not touch the live app.
    Rails.application.define_singleton_method(:routes) { fake_routes }

    begin
      with_env(env_hash) { fake_app.instance_exec(&captured_production_block) }
    ensure
      Rails.application.singleton_class.remove_method(:routes)
    end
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

  # ---------------------------------------------------------------------------
  # Raise path 1: BIRD_PUBLIC_URL is unset
  # ---------------------------------------------------------------------------
  describe "when BIRD_PUBLIC_URL is not set" do
    it "raises KeyError mentioning BIRD_PUBLIC_URL" do
      expect { run_production_configure("BIRD_PUBLIC_URL" => nil) }
        .to raise_error(KeyError, /BIRD_PUBLIC_URL/)
    end
  end

  # ---------------------------------------------------------------------------
  # Raise path 2: non-HTTP scheme or empty host
  # ---------------------------------------------------------------------------
  describe "when BIRD_PUBLIC_URL has a non-HTTP/HTTPS scheme" do
    it "raises RuntimeError about scheme and host" do
      expect { run_production_configure("BIRD_PUBLIC_URL" => "ftp://x.example.com") }
        .to raise_error(RuntimeError, /scheme and host/)
    end
  end

  describe "when BIRD_PUBLIC_URL uses http:// (not https)" do
    it "raises RuntimeError about scheme and host" do
      expect { run_production_configure("BIRD_PUBLIC_URL" => "http://app.example.com") }
        .to raise_error(RuntimeError, /scheme and host/)
    end
  end

  describe "when BIRD_PUBLIC_URL has an empty host (e.g. 'https://')" do
    it "raises RuntimeError about scheme and host" do
      expect { run_production_configure("BIRD_PUBLIC_URL" => "https://") }
        .to raise_error(RuntimeError, /scheme and host/)
    end
  end

  # ---------------------------------------------------------------------------
  # Raise path 4: syntactically malformed URI (URI::InvalidURIError wrapping)
  # ---------------------------------------------------------------------------
  describe "when BIRD_PUBLIC_URL is syntactically malformed" do
    it "wraps URI::InvalidURIError as RuntimeError mentioning BIRD_PUBLIC_URL and 'not a valid URI'" do
      expect { run_production_configure("BIRD_PUBLIC_URL" => "https://[bad") }
        .to raise_error(RuntimeError, /BIRD_PUBLIC_URL.*not a valid URI/im)
    end

    it "forwards the upstream URI error detail in the message (e.message is not dropped)" do
      # Pin Bird-owned framing (BIRD_PUBLIC_URL + "not a valid URI:") AND
      # assert that *some* upstream detail follows the colon — without
      # pinning the exact Ruby URI library wording, which can shift across
      # Ruby releases.
      expect { run_production_configure("BIRD_PUBLIC_URL" => "https://[bad") }
        .to raise_error(RuntimeError) do |err|
          expect(err.message).to include("BIRD_PUBLIC_URL")
          expect(err.message).to match(/not a valid URI:\s*\S+/)
        end
    end
  end

  # ---------------------------------------------------------------------------
  # Raise path 3: non-root path component
  # ---------------------------------------------------------------------------
  describe "when BIRD_PUBLIC_URL includes a path component" do
    it "raises RuntimeError about path component" do
      expect { run_production_configure("BIRD_PUBLIC_URL" => "https://app.example.com/finch") }
        .to raise_error(RuntimeError, /must not include a path/)
    end
  end

  # ---------------------------------------------------------------------------
  # Happy paths
  # ---------------------------------------------------------------------------
  describe "when BIRD_PUBLIC_URL is a bare host URL" do
    it "does not raise for 'https://app.example.com'" do
      expect { run_production_configure("BIRD_PUBLIC_URL" => "https://app.example.com") }
        .not_to raise_error
      expect(last_fake_routes).to have_received(:default_url_options=)
        .with(hash_including(host: "app.example.com", protocol: "https"))
    end

    it "does not raise for 'https://app.example.com/' (trailing slash)" do
      expect { run_production_configure("BIRD_PUBLIC_URL" => "https://app.example.com/") }
        .not_to raise_error
      expect(last_fake_routes).to have_received(:default_url_options=)
        .with(hash_including(host: "app.example.com", protocol: "https"))
    end
  end

  # ---------------------------------------------------------------------------
  # Port propagation: non-default port is forwarded
  # ---------------------------------------------------------------------------
  describe "when BIRD_PUBLIC_URL has a non-default port" do
    it "does not raise and propagates the port to default_url_options" do
      expect { run_production_configure("BIRD_PUBLIC_URL" => "https://app.example.com:8443") }
        .not_to raise_error
      expect(last_fake_routes).to have_received(:default_url_options=)
        .with(hash_including(host: "app.example.com", protocol: "https", port: 8443))
    end
  end

  # ---------------------------------------------------------------------------
  # Port propagation: default port is omitted
  # ---------------------------------------------------------------------------
  describe "when BIRD_PUBLIC_URL port equals the scheme default" do
    it "does not raise and omits the :port key from default_url_options" do
      expect { run_production_configure("BIRD_PUBLIC_URL" => "https://app.example.com:443") }
        .not_to raise_error
      expect(last_fake_routes).to have_received(:default_url_options=)
        .with(hash_excluding(:port))
    end
  end
end
