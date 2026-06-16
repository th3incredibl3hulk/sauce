# frozen_string_literal: true

require "rails_helper"

# ---------------------------------------------------------------------------
# WHY THIS SPEC EXISTS
#
# config/environments/development.rb is NOT loaded when specs run under
# RAILS_ENV=test — so the 749-spec suite exercises zero lines of development.rb.
# This file adds mutation-guard assertions for two HIGH-priority config lines:
#
#   development.rb:63  config.active_job.queue_adapter = :solid_queue
#   development.rb:64  config.solid_queue.connects_to  = { database: { writing: :queue } }
#
# And one LOW-priority assertion about the database.yml queue shard.
#
# APPROACH
#
# development.rb calls `Rails.application.configure { ... }` where the block
# is instance_exec'd against the application (so `config` is `Rails.application.config`
# in that context — not a block parameter, but resolved via method_missing on self).
#
# We intercept the `configure` call on Rails.application, capture the block,
# then replay it against a deep auto-vivifying stub built from
# ActiveSupport::InheritableOptions. This lets the full block run without
# actually switching RAILS_ENV or re-booting Rails.
#
# For the database.yml assertion we read and ERB-evaluate the file directly —
# no DB connection is opened.
# ---------------------------------------------------------------------------

RSpec.describe "config/environments/development.rb" do
  # Build a deep auto-vivifying config object so that arbitrary nested setters
  # (config.action_controller.perform_caching = ..., etc.) do not raise.
  # We capture only the values we care about.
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

  # Fake app wrapper whose instance_exec context mimics `Rails.application`
  # so that `config.*` calls inside the development.rb block are routed to
  # our auto_config stub.
  let(:fake_app_class) do
    auto_config_class # capture in closure so it's accessible below
  end

  let(:dev_config) do
    auto_config_class_ref = auto_config_class

    fake_app = Class.new do
      attr_reader :config

      define_method(:initialize) do
        @config = auto_config_class_ref.new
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

    # Intercept Rails.application.configure to capture the block without
    # actually running it in the live (test-env) application context.
    captured_block = nil
    Rails.application.define_singleton_method(:configure) do |&blk|
      captured_block = blk
    end

    begin
      load Rails.root.join("config/environments/development.rb")
    ensure
      # Always restore the real configure — a spec failure must not leave
      # Rails.application in a broken state for the rest of the suite.
      Rails.application.singleton_class.remove_method(:configure)
    end

    # Replay the captured block against our fake app.
    fake_app.instance_exec(&captured_block)

    fake_app.config
  end

  # HIGH — development.rb:63
  # Guards against a silent revert from :solid_queue back to :async.
  # Without this spec, a one-line change in development.rb would pass CI with
  # no failures: dev jobs would silently run inline instead of through Solid Queue,
  # and the demo upload UX would break in a non-obvious way.
  describe "active_job.queue_adapter" do
    it "is :solid_queue (not the default :async)" do
      expect(dev_config.active_job.queue_adapter).to eq(:solid_queue)
    end
  end

  # HIGH — development.rb:64
  # Guards the connects_to wiring. The :queue shard must point to the writing
  # role of the :queue database; without this the Solid Queue supervisor in
  # dev has no connection spec and falls back to the primary database.
  describe "solid_queue.connects_to" do
    it "routes the writing role to the :queue database shard" do
      expect(dev_config.solid_queue.connects_to).to eq({ database: { writing: :queue } })
    end
  end

  # LOW — database.yml:22
  # The queue shard must be present in database.yml for the development env.
  # We read the file directly (ERB-evaluated) rather than querying
  # ActiveRecord::Base.configurations, which only reflects the *current*
  # (test) environment at spec runtime.
  # No DB connection is opened — this is pure config-file introspection.
  describe "database.yml — development queue shard" do
    let(:db_config) do
      raw = ERB.new(File.read(Rails.root.join("config/database.yml"))).result
      YAML.safe_load(raw, aliases: true)
    end

    let(:queue_shard) { db_config.dig("development", "queue") }

    it "defines a :queue shard for the development environment" do
      expect(queue_shard).not_to be_nil
    end

    it "targets the bird_development_queue database" do
      expect(queue_shard["database"]).to eq("bird_development_queue")
    end

    it "specifies a dedicated migrations_paths for queue schema" do
      expect(queue_shard["migrations_paths"]).to eq("db/queue_migrate")
    end
  end
end
