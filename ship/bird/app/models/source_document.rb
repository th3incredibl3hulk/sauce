# frozen_string_literal: true

# Tenant scoping deferred per i2y demo anonymous-principal posture; will be
# wired in a follow-up bead.
class SourceDocument < ApplicationRecord
  include TenantGucSync
  ALLOWED_EXTENSIONS = Set.new(
    %w[.md .markdown .mdown .mkd .txt .text .rst .org .adoc .asciidoc .tex
       .json .yaml .yml .toml .csv .tsv .log .html .htm .xml]
  ).freeze

  # Maps ALLOWED_EXTENSIONS-shaped uploads to MIME types the extractor
  # accepts. Browsers and the JS uploader infer mime_type heuristically,
  # so the set is intentionally wide. Single source of truth — the job
  # references this constant rather than maintaining a parallel list.
  EXTRACTABLE_MIME_TYPES = Set.new(%w[
    text/markdown text/x-markdown text/plain text/html text/htm text/csv
    text/tab-separated-values text/x-rst text/x-org text/x-asciidoc text/x-tex
    application/json application/yaml application/x-yaml application/xml
    application/toml application/x-toml application/octet-stream
  ]).freeze

  # 900 KB decimal — bead literal; KiB convention would be 900 * 1024 = 921_600.
  MAX_BYTE_SIZE = 900_000

  # Number of leading bytes inspected by `.binary_content?`. Bumped from 1024
  # to 8192 (T1) so the head-sniff window is large enough to catch most
  # binary payloads whose magic bytes are not at offset 0.
  BINARY_SNIFF_BYTES = 8192

  # Number of trailing bytes inspected when tail-sniff engages — matches the
  # legacy head-window size, which proved sufficient for catching binaries
  # whose first 8 KiB look text-shaped (e.g. ASCII headers / wrapper formats).
  BINARY_TAIL_BYTES = 1024

  # Tail-sniff fires only when total IO size strictly exceeds this threshold.
  # Below it, head + remaining < 2 * window, so head-only is sufficient.
  BINARY_TAIL_THRESHOLD = 2 * BINARY_SNIFF_BYTES

  ALLOWED_STATUSES = %w[pending extracting completed failed skipped].freeze

  # SHA-256 lower-hex shape — 64 chars in [a-f0-9]. Single source of truth
  # used by the `:content_hash` format validator AND the query-layer
  # short-circuit in `.find_by_hash_in_project`.
  CONTENT_HASH_FORMAT = /\A[a-f0-9]{64}\z/

  # AS stores record_type as the literal class name string (e.g. "SourceDocument").
  # Namespacing or STI rename requires a migration to update active_storage_attachments.record_type.
  has_one_attached :file

  attribute :status, :string, default: "pending"

  scope :live, -> { where(deleted_at: nil) }

  belongs_to :tenant, optional: true
  # No `dependent:` option is intentional. Soft-delete cascade is handled
  # explicitly in `soft_delete!` (stamping `deleted_at` on children inside
  # the same transaction). Hard-delete cascade is handled at the DB level
  # by the FK's ON DELETE CASCADE. Adding `dependent: :destroy` or
  # `:delete_all` here would double-delete on hard-destroy and run an
  # extra round-trip on soft-delete.
  has_many :source_extractions

  validates :project_id, presence: true
  validates :tenant_id, presence: true
  validates :filename, presence: true
  validates :filename, format: { without: /\x00/, message: "must not contain NUL byte" }
  validates :relative_path, presence: true
  validates :relative_path,
            length:  { maximum: 1024 },
            format:  { without: /[\x00-\x1f\x7f]/, message: "must not contain control characters" },
            allow_blank: true
  validates :mime_type, presence: true
  validates :mime_type,
            format: {
              with: /\A[\w.-]+\/[\w.+-]+\z/,
              message: "must look like type/subtype"
            },
            allow_blank: true
  validates :byte_size, presence: true,
                       numericality: { greater_than_or_equal_to: 0, only_integer: true }
  validates :content_hash, format: { with: CONTENT_HASH_FORMAT }, allow_nil: true
  validates :status, inclusion: { in: ALLOWED_STATUSES }

  def self.extension_allowed?(filename_or_path)
    ext = File.extname(filename_or_path.to_s).downcase
    return false if ext.empty?

    ALLOWED_EXTENSIONS.include?(ext)
  end

  # The curdir token "." (length == 1) is intentionally excluded so paths
  # like "./readme.md" are still considered visible.
  def self.hidden_path?(relative_path)
    relative_path.to_s.split("/").any? do |segment|
      segment.start_with?(".") && segment.length > 1
    end
  end

  # Strictly exceeds: byte_size == MAX_BYTE_SIZE is NOT too large.
  def self.too_large?(byte_size)
    byte_size.to_i > MAX_BYTE_SIZE
  end

  # Sniffs `io` for a NUL byte to determine whether it should be treated as
  # binary. Inspects the first BINARY_SNIFF_BYTES (8 KiB); for IOs whose
  # total size strictly exceeds BINARY_TAIL_THRESHOLD (16 KiB), also samples
  # the trailing BINARY_TAIL_BYTES (1 KiB). Rewinds `io` afterward
  # regardless of result.
  def self.binary_content?(io)
    head = io.read(BINARY_SNIFF_BYTES) || ""
    return true if head.include?("\x00")

    return false unless io.respond_to?(:size)

    total_size = io.size
    return false unless total_size > BINARY_TAIL_THRESHOLD

    io.seek(total_size - BINARY_TAIL_BYTES)
    tail = io.read(BINARY_TAIL_BYTES) || ""
    tail.include?("\x00")
  ensure
    io.rewind if io.respond_to?(:rewind)
  end

  # Project-scoped; soft-deleted rows are filtered via the `.live` scope.
  # Short-circuits to nil on blank/invalid inputs BEFORE issuing SQL — closes
  # the bypass where `content_hash: nil` (or any non-hex / wrong-length
  # string) could collapse into a SQL match against unrelated rows.
  def self.find_by_hash_in_project(project_id:, content_hash:, tenant_id:)
    return nil if project_id.blank?
    return nil if content_hash.blank?
    return nil unless content_hash.match?(CONTENT_HASH_FORMAT)

    live.where(tenant_id: tenant_id, project_id: project_id, content_hash: content_hash).first
  end

  # Idempotent. Stamps deleted_at, cascades to extraction children, and purges
  # the attached blob atomically.
  #
  # NOTE (audit-trail tradeoff, papercuts-group-H MED): `updated_at` is NOT
  # bumped on soft-delete. Rationale: callers that observe `updated_at`
  # currently treat it as "row mutated" and not "row tombstoned." Bumping it
  # would conflate the two and silently change behaviour for any existing
  # ETag/cache-key consumer. Callers that need a tombstone-time signal must
  # read `deleted_at` directly. Revisit if a downstream surface requires it.
  #
  # NOTE (concurrency, papercuts-group-H F26): the parent UPDATE uses a
  # `WHERE deleted_at IS NULL` predicate via `update_all`, so concurrent
  # callers (including stale in-memory instances loaded before the first
  # commit) atomically race at the DB. Only the first caller observes
  # `rows_updated == 1`; subsequent callers get 0 and the body is skipped,
  # preserving the original `deleted_at` timestamp instead of re-stamping.
  def soft_delete!
    transaction do
      rows_updated = self.class.where(id: id, deleted_at: nil)
                               .update_all(deleted_at: Time.current)
      if rows_updated > 0
        # Read back the authoritative timestamp the DB just stamped, then
        # sync the in-memory record via assign_attributes + clear_changes_information.
        # This avoids a redundant UPDATE (update_columns would issue a second DB write
        # with the same value) while preserving dirty-tracking cleanliness.
        now = self.class.where(id: id).pick(:deleted_at)
        assign_attributes(deleted_at: now)
        clear_changes_information
        source_extractions.where(deleted_at: nil).update_all(deleted_at: now)
        purge_attached_file if file.attached?
      end
    end
  end

  private

  # ActiveStorage backend predicate. The Postgresql backend's `purge` does a
  # synchronous `lo_unlink` inside the surrounding transaction (per ADR-004),
  # which is what we want for atomicity with the metadata tombstone.
  # Off-Postgres backends (Disk, S3, GCS) do network/disk I/O outside the DB
  # transaction, so we hand them off to the queue via `purge_later` to avoid
  # holding a DB connection during external I/O.
  def active_storage_postgresql?
    ActiveStorage::Blob.service.is_a?(ActiveStorage::Service::PostgreSQLService)
  end

  def purge_attached_file
    if active_storage_postgresql?
      file.purge
    else
      file.purge_later
    end
  end
end
