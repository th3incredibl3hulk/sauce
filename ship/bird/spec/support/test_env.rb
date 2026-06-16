# frozen_string_literal: true

# Default ENV for the test environment. Loaded automatically via the
# spec/support/**/*.rb glob in rails_helper.rb. Use ||= so individual
# specs can override per-example via stub_const, around blocks, or .env files.
#
# Without these defaults, BrainClient.new raises MissingSecret on construction,
# which would break every UI system spec that instantiates a client.
ENV["BIRD_BRAIN_SHARED_SECRET"] ||= "test-secret"
ENV["FINCH_BRAIN_ADDR"]         ||= "127.0.0.1:8080"
