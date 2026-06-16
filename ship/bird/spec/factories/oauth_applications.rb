# frozen_string_literal: true

FactoryBot.define do
  factory :oauth_application do
    # `client_secret` is a transient input — specs pass the plaintext they
    # want the app to accept; the factory bcrypt-hashes it into
    # `client_secret_hash`. The plaintext value is NOT persisted (no column).
    transient do
      client_secret { "client-secret-#{SecureRandom.hex(8)}" }
    end

    sequence(:name)         { |n| "test-app-#{n}" }
    sequence(:client_id)    { |n| "client-id-#{n}-#{SecureRandom.hex(4)}" }
    client_secret_hash      { BCrypt::Password.create(client_secret) }
    redirect_uri            { "https://example.test/callback" }
    scopes                  { "mcp" }
    post_logout_redirect_uris { "https://example.test/logout" }

    # Trait giving the app access to all three Bird scopes.
    trait :all_scopes do
      scopes { "mcp admin explore" }
    end

    trait :admin_only do
      scopes { "admin" }
    end
  end
end
