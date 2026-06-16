# frozen_string_literal: true

# A Tenant row may exist with zero Account rows during the signup-link
# redemption window.  See docs/signup-link-onboarding.md §3.
class Tenant < ApplicationRecord
  FINCH_SLUG = "finch"
  MAX_NAME_LENGTH = 200

  has_many :accounts, dependent: :restrict_with_error
  has_many :invites,  dependent: :destroy
  validates :slug, presence: true, uniqueness: true,
                  format: { with: /\A[a-z0-9][a-z0-9-]{0,62}\z/, message: "must be lowercase alphanumeric with optional dashes (max 63 chars)" }
  validates :name, presence: { message: "Workspace name is required" }, length: { maximum: MAX_NAME_LENGTH }
end
