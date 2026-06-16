# frozen_string_literal: true

class Invite < ApplicationRecord
  include TenantGucSync

  # Capture pre-acts_as_tenant tenant_id state on :create so the explicit-nil
  # check below can fire even after acts_as_tenant's before_validation stamps
  # the current scope. The `validate` callback runs within the same validation
  # pass (after `validates :tenant_id, presence: true`), so an error added
  # here surfaces on `valid?` exactly like a standard presence violation —
  # without the indirection of `after_validation`.
  before_validation(on: :create) { @_tenant_id_explicitly_nil = tenant_id.nil? }

  acts_as_tenant :tenant
  belongs_to :invited_by, class_name: "Account", optional: true

  enum :role, Account.roles

  validates :email,        presence: true, format: { with: EmailFormat::REGEXP },
                           uniqueness: { scope: :tenant_id, conditions: -> { where(accepted_at: nil) } }
  validates :token_digest, presence: true, uniqueness: true
  validates :expires_at,   presence: true
  validates :role,         presence: true
  validates :tenant_id,    presence: true
  validate  :reject_explicit_nil_tenant_id, on: :create
  validate  :email_not_inviter
  validate  :invited_by_matches_tenant

  scope :pending,  -> { where(accepted_at: nil).where("expires_at > ?", Time.current) }
  scope :consumed, -> { where.not(accepted_at: nil) }

  def pending?
    accepted_at.nil? && expires_at&.future?
  end

  private

  def reject_explicit_nil_tenant_id
    return unless @_tenant_id_explicitly_nil
    return if errors[:tenant_id].any?
    errors.add(:tenant_id, :blank)
  end

  def email_not_inviter
    return if invited_by.nil? || email.blank?
    return unless email.to_s.strip.casecmp(invited_by.email.to_s.strip).zero?
    errors.add(:email, "cannot be your own address")
  end

  def invited_by_matches_tenant
    # Both guards collapse to one: presence validator owns tenant_id.nil?,
    # and the nullable FK means invited_by may legitimately be absent.
    return unless invited_by && tenant_id
    errors.add(:invited_by, "tenant mismatch") if invited_by.tenant_id != tenant_id
  end
end
