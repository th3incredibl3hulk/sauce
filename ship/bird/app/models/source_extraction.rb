# frozen_string_literal: true

# Tenant scoping deferred per i2y demo anonymous-principal posture.
class SourceExtraction < ApplicationRecord
  include TenantGucSync

  ALLOWED_STATUSES = %w[pending running completed failed skipped].freeze

  belongs_to :source_document
  belongs_to :tenant, optional: true

  # Auto-derive tenant_id from the parent source_document when not
  # explicitly set — keeps callers concise (the parent is the only legal
  # value) and ensures the NOT NULL + RLS WITH CHECK constraints pass.
  before_validation :inherit_tenant_id_from_source_document

  attribute :status, :string, default: "pending"
  attribute :note_count, :integer, default: 0

  scope :live, -> { where(deleted_at: nil) }

  validates :extractor_version, presence: true
  validates :status, inclusion: { in: ALLOWED_STATUSES }

  # Normalize symbol-key hashes to string keys before persistence so JSONB
  # round-trips deterministically. Non-Hash values (including nil) pass
  # through untouched.
  def error_payload=(value)
    if value.is_a?(Hash)
      super(value.deep_stringify_keys)
    else
      super
    end
  end

  def start!
    assert_status_in!("pending")
    update!(status: "running", started_at: Time.current)
  end

  def finish!(note_count:)
    assert_status_in!("running")
    update!(status: "completed", finished_at: Time.current, note_count: note_count)
  end

  def fail!(error:)
    raise ArgumentError, "error must be a Hash, got #{error.class}" unless error.is_a?(Hash)

    assert_status_in!("pending", "running")
    update!(status: "failed", finished_at: Time.current, error_payload: error)
  end

  private

  def inherit_tenant_id_from_source_document
    return if tenant_id.present?
    self.tenant_id = source_document&.tenant_id
  end

  def assert_status_in!(*allowed)
    return if allowed.include?(status)

    errors.add(:status, "must be one of #{allowed.inspect} for this transition (current: #{status.inspect})")
    raise ActiveRecord::RecordInvalid, self
  end
end
