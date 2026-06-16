# frozen_string_literal: true

FactoryBot.define do
  factory :tenant do
    id   { SecureRandom.uuid }
    sequence(:slug) { |n| "tenant-#{n}-#{SecureRandom.hex(4)}" }
    sequence(:name) { |n| "Test Tenant #{n}" }
  end
end
