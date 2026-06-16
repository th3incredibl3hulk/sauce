# frozen_string_literal: true

class InviteForm
  include ActiveModel::Model
  include ActiveModel::Attributes

  attribute :email, :string
  attribute :role,  :string

  validates :email, presence: true, format: { with: EmailFormat::REGEXP }
  validates :role,  presence: true, inclusion: { in: Account.roles.keys.map(&:to_s) }
end
