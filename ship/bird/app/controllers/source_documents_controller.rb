# frozen_string_literal: true

# SourceDocumentsController
#
# Single action: POST /projects/:project_id/notes/upload — receives a
# multipart batch of files plus a parallel relative_paths[] array, applies
# the skip-rule chain, persists one source_documents row per file, and
# enqueues SourceDocumentExtractionJob for the survivors.
#
# Auth posture: verifies the authenticated tenant owns the requested project
# by calling Brain before processing any files. BrainClient::NotFound →
# redirect with alert; BrainClient::UpstreamError → 503.
#
# TODO: designer pass on the upload UX.
class SourceDocumentsController < ApplicationController
  # Frontmatter parsing only fires on these filename extensions. The wider
  # ALLOWED_EXTENSIONS set on SourceDocument permits .txt/.json/.yaml/etc.,
  # but YAML frontmatter is a Markdown convention.
  MARKDOWN_EXTS = %w[.md .markdown .mdown .mkd].freeze

  # Hard ceiling on files processed per POST. Rack's multipart_part_limit
  # defaults to 128 (parts = files + non-file params), so any value much
  # higher than 100 is unreachable — Rack rejects the request first with
  # Rack::Multipart::MultipartPartLimitError. 100 leaves comfortable headroom
  # for non-file params (project_id, relative_paths, authenticity_token, etc.)
  # while staying below Rack's hard wall.
  MAX_FILES_PER_BATCH = 100

  # UUID format validator for client_batch_id. Strict lowercase
  # 8-4-4-4-12 hex pattern (case-insensitive). Any param that doesn't match
  # is treated as absent to avoid 500s on malformed input.
  CLIENT_BATCH_ID_FORMAT = /\A[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\z/i

  def create
    project_id     = params[:project_id]
    tenant_id      = current_tenant_id

    # Class-level authorize satisfies verify_authorized for the early-return
    # rescue paths below (BrainClient::NotFound, ValidationError, UpstreamError).
    authorize! BrainResource::Project, to: :upload_documents?, with: SourceDocumentPolicy

    # Verify the project exists and belongs to this tenant before accepting
    # any file data. Brain scopes the lookup by tenant header, so a 404 here
    # means either the project doesn't exist or it belongs to a different
    # tenant — both cases should be rejected.
    begin
      project = brain_client.get_project(project_id)
      authorize! BrainResource::Project.new(id: project["id"], tenant_id: project["tenant_id"]), to: :upload_documents?, with: SourceDocumentPolicy
    rescue BrainClient::NotFound
      # Identical to the cross-tenant policy-denial path so probes cannot
      # distinguish "project absent" from "project belongs to another tenant".
      render_resource_not_found
      return
    rescue BrainClient::ValidationError
      # Brain rejected the request as invalid (e.g. malformed project_id format
      # that passed routing but Brain still rejected). Treat as not found.
      render_resource_not_found
      return
    rescue BrainClient::TenantMismatch => e
      BrainClient::Telemetry.log_tenant_mismatch(
        error: e,
        account: current_account&.id,
        tenant: current_account&.tenant_id,
        project: project_id
      )
      redirect_to projects_path, alert: ApplicationController::TENANT_MISMATCH_MSG
      return
    rescue BrainClient::TenantRequired, BrainClient::UpstreamError # TenantRequired (< ArgumentError) is not a subclass of UpstreamError — rescue both.
      # Form POST → redirect with flash is more user-friendly than returning 503
      # directly. Compare: ProjectsController#show (GET) returns 503 because it
      # can surface an error page inline; a POST caller has no page to surface.
      redirect_to projects_path, alert: "Brain is currently unavailable. Please try again later."
      return
    end

    # --- client_batch_id idempotency guard ---
    # Validate and normalise the client-minted UUID. The param is untrusted user
    # input; treat anything that doesn't look like a UUID as absent so a bad value
    # never triggers a 500 and never collides with a legitimate UUID.
    client_batch_id = params[:client_batch_id].to_s.strip.presence
    client_batch_id = nil unless client_batch_id&.match?(CLIENT_BATCH_ID_FORMAT)

    # Replay detection: if a row with (project_id, client_batch_id) already
    # exists the POST is a replay — redirect to the original batch results page
    # without touching the DB further. Backed by the non-unique partial index
    # index_source_documents_on_project_id_and_client_batch_id (see migration
    # 20260429000001) so this stays a fast point lookup as docs-per-project
    # grows. Best-effort: a tiny TOCTOU window exists for two truly-concurrent
    # identical-UUID POSTs (microseconds), which is acceptable for the
    # user-facing double-submit / refresh-mid-submit cases this guards against;
    # content_hash dedup catches duplicate file content if the race ever fires.
    if client_batch_id
      # The controller always sets upload_batch_id on every persisted row
      # (see build_and_persist), so we don't need a `.where.not(upload_batch_id: nil)`
      # filter here — it would be redundant and confuses the query plan.
      # tenant_id is included for defense-in-depth: today the preceding Brain
      # authz check guards against cross-tenant escape, but the SourceDocument
      # query itself must also be scoped by tenant so that two tenants sharing
      # a project_id + cbid don't interfere with each other's replay detection.
      # The supporting index is index_source_documents_on_project_id_and_client_batch_id
      # (migration 20260429000001).
      existing = SourceDocument
                   .live
                   .where(tenant_id: tenant_id, project_id: project_id, client_batch_id: client_batch_id)
                   .order(created_at: :asc)
                   .first
      if existing
        redirect_to project_path(project_id, batch: existing.upload_batch_id),
                    notice: "Upload already received.",
                    status: :see_other
        return
      end
    end

    overlay        = params[:overlay].to_s.strip.presence
    raw_files      = Array(params[:notes])
    files          = raw_files.first(MAX_FILES_PER_BATCH)
    relative_paths = Array(params[:relative_paths])

    # Filter to genuine UploadedFile objects. Array() on a Hash param produces
    # an array of [key, value] pairs which fail this check; a plain String or
    # nil collapses to []. Either way, zero survivors surfaces an alert when the
    # client sent something non-empty (likely invalid payload) or a notice when
    # notes was genuinely absent / empty.
    actual_files = files.select { |f| f.is_a?(ActionDispatch::Http::UploadedFile) }
    if actual_files.empty?
      if params[:notes].present?
        flash[:alert] = "Invalid upload payload."
      else
        flash[:notice] = "No files were uploaded."
      end
      redirect_to project_path(project_id), status: :see_other
      return
    end

    alerts = []

    # Warn when truncation occurred (raw count exceeded the per-batch cap).
    if raw_files.length > MAX_FILES_PER_BATCH
      dropped = raw_files.length - MAX_FILES_PER_BATCH
      alerts << "Only the first #{MAX_FILES_PER_BATCH} files were processed; #{dropped} #{"file".pluralize(dropped)} were dropped."
    end

    # Pre-fetch all non-null content_hashes already recorded for this project.
    # Avoids an N+1 query: one SELECT per batch instead of one per file.
    # Note: TOCTOU trade-off — if another request completes a file between this
    # pre-fetch and any individual file's save, the new hash won't appear in
    # existing_hashes. The per-batch cap (MAX_FILES_PER_BATCH) reduces the
    # exposure window; a true distributed dedup would require advisory locks.
    # tenant_id is part of the scope so a content_hash collision across tenants
    # (same bytes uploaded by tenant A and tenant B) does not falsely skip
    # tenant B's row. Dedup is intentionally per-(tenant, project).
    existing_hashes = SourceDocument
                        .live
                        .where(tenant_id: tenant_id, project_id: project_id)
                        .where.not(content_hash: nil)
                        .pluck(:content_hash)
                        .to_set

    upload_batch_id = SecureRandom.uuid
    seen_hashes    = Set.new
    save_failures  = 0

    files.each_with_index do |uploaded, idx|
      next if uploaded.blank?
      # Guard against a buggy or malicious client sending non-file values
      # (e.g. notes[]=foo as a plain String). original_filename and tempfile
      # are only defined on ActionDispatch::Http::UploadedFile.
      next unless uploaded.is_a?(ActionDispatch::Http::UploadedFile)

      relative_path = relative_paths[idx].presence || uploaded.original_filename
      saved = build_and_persist(
        uploaded:        uploaded,
        relative_path:   relative_path,
        tenant_id:       tenant_id,
        project_id:      project_id,
        upload_batch_id: upload_batch_id,
        client_batch_id: client_batch_id,
        seen_hashes:     seen_hashes,
        existing_hashes: existing_hashes,
        overlay:         overlay
      )
      save_failures += 1 if saved == false
    end

    alerts << "#{save_failures} #{"file".pluralize(save_failures)} could not be saved — check the application logs." if save_failures > 0
    flash[:alert] = alerts.join(" ") if alerts.any?

    overlay_name = params[:overlay].to_s.strip.presence
    if overlay_name
      flash[:notice] = "Upload started — extraction and #{overlay_name} overlay will run per document."
    end

    if request.headers["Accept"]&.include?("application/json")
      render json: {
        upload_batch_id: upload_batch_id,
        project_id: project_id,
        redirect_url: project_path(project_id, batch: upload_batch_id)
      }
    else
      redirect_to project_path(project_id, batch: upload_batch_id), status: :see_other
    end
  end

  def status
    authorize! BrainResource::Project, to: :show?, with: ProjectPolicy
    project_id = params[:project_id]
    batch_id   = params[:batch].to_s.strip
    unless batch_id.match?(CLIENT_BATCH_ID_FORMAT)
      render json: { error: "invalid batch" }, status: :bad_request
      return
    end

    docs = SourceDocument
             .where(tenant_id: current_tenant_id, project_id: project_id, upload_batch_id: batch_id)
             .where(deleted_at: nil)

    counts     = docs.group(:status).count
    total      = counts.values.sum
    completed  = counts.fetch("completed", 0)
    failed     = counts.fetch("failed", 0)
    skipped    = counts.fetch("skipped", 0)
    extracting = counts.fetch("extracting", 0)
    finished   = completed + failed + skipped

    render json: {
      total: total,
      completed: completed,
      failed: failed,
      skipped: skipped,
      extracting: extracting,
      done: finished == total
    }
  end

  # Value object carrying the per-file derived attributes needed by
  # build_and_persist. Extracted from the method to reduce its arity.
  FileAttrs = Struct.new(:filename, :mime_type, :byte_size, :content_hash, keyword_init: true)

  private

  # Derives the file-level attributes from an UploadedFile. Computes the
  # SHA-256 only when pre_skip is nil (no hash wasted on doomed files).
  def compute_file_attrs(uploaded, pre_skip)
    filename  = uploaded.original_filename
    mime_type = detect_mime_type(uploaded, filename)
    byte_size = uploaded.size
    hash      = pre_skip.nil? ? Digest::SHA256.file(uploaded.tempfile.path).hexdigest : nil
    FileAttrs.new(filename: filename, mime_type: mime_type, byte_size: byte_size, content_hash: hash)
  end

  # Returns true on success, false when record.save fails, nil when a
  # per-file rescue fires. The caller aggregates false returns to build a
  # user-visible save-failure count.
  def build_and_persist(uploaded:, relative_path:, tenant_id:, project_id:, upload_batch_id:, client_batch_id:, seen_hashes:, existing_hashes:, overlay: nil)
    tempfile = uploaded.tempfile
    # Keep a local alias so rescue blocks (which are outside attrs scope) can
    # log the filename even when compute_file_attrs has not yet run.
    filename = uploaded.original_filename

    # Cheap pre-checks (no I/O beyond tempfile rewind) run before SHA-256.
    # Skip rule order: hidden → ext → size → binary → hash → dedup.
    # Doomed files short-circuit here — no hash wasted.
    pre_skip = pre_hash_skip_reason(relative_path: relative_path,
                                    filename: uploaded.original_filename,
                                    byte_size: uploaded.size, tempfile: tempfile)

    attrs = compute_file_attrs(uploaded, pre_skip)

    # Compute SHA-256 only when pre-checks pass. Dedup needs the hash; pre-
    # skipped rows store nil content_hash (no unique-index conflict possible).
    skip_reason = pre_skip || dedup_skip_reason(content_hash: attrs.content_hash,
                                                 seen_hashes: seen_hashes,
                                                 existing_hashes: existing_hashes)

    # Only parse YAML frontmatter for eligible (non-skipped) Markdown files.
    # Parsing reads the entire file into RAM; running it on skipped rows
    # (including oversized files) would waste memory before the skip is
    # recorded. The byte_size check in pre_hash_skip_reason runs first,
    # so by this point a skip_reason of "file too large" is already set.
    yaml_frontmatter = skip_reason.nil? ? parse_frontmatter(attrs.filename, tempfile) : nil

    # Unique index `(project_id, content_hash) WHERE deleted_at IS NULL AND
    # content_hash IS NOT NULL` would block writing a second row with the
    # same hash. For the dedup-skip case we drop content_hash to NULL so the
    # tombstone row coexists with the original — the duplicate identity is
    # captured in skip_reason, not in the hash column.
    persisted_hash = skip_reason == "duplicate content_hash" ? nil : attrs.content_hash

    record = SourceDocument.new(
      tenant_id:        tenant_id,
      project_id:       project_id,
      filename:         attrs.filename,
      relative_path:    relative_path,
      mime_type:        attrs.mime_type,
      byte_size:        attrs.byte_size,
      content_hash:     persisted_hash,
      yaml_frontmatter: yaml_frontmatter,
      upload_batch_id:  upload_batch_id,
      client_batch_id:  client_batch_id,
      overlay:          overlay,
      status:           skip_reason ? "skipped" : "pending",
      skip_reason:      skip_reason
    )

    # Track the hash before saving so intra-batch dedup catches duplicates
    # even if an earlier file's save is still in-flight (seen_hashes is checked
    # by dedup_skip_reason on the next iteration).
    seen_hashes << attrs.content_hash if attrs.content_hash

    if record.save
      if skip_reason.nil?
        attach_file(record, uploaded)
        SourceDocumentExtractionJob.perform_later(record.id, tenant_id: record.tenant_id)
      end
      true
    else
      Rails.logger.warn("[SourceDocumentsController] save failed for #{attrs.filename.to_s.gsub(/[\r\n\x00]/, "?")}: #{record.errors.full_messages.join(', ')}")
      false
    end
  # Per-file rescue is intentionally narrow: a single bad file (unique-index
  # race on the dedup column, tempfile I/O hiccup, ActiveStorage upload
  # blip) shouldn't abort the rest of the batch. Connection errors, broken
  # queries, and programmer bugs (NoMethodError etc.) escape by design so
  # they surface in logs / error tracking instead of being silently dropped.
  rescue ActiveRecord::RecordNotUnique => e
    # Cross-batch race: two concurrent POSTs with the same content_hash both
    # pass the pre-fetch dedup check (pre-fetch snapshot is stale) and hit the
    # unique index simultaneously. Retry as a tombstone row so the batch still
    # produces a record (matches dedup semantics: duplicate identity captured
    # in skip_reason, content_hash nil'd to avoid colliding with the winner).
    if record.content_hash.present?
      Rails.logger.info("[SourceDocumentsController] content_hash race on #{filename.to_s.gsub(/[\r\n\x00]/, "?")} — retrying as tombstone")
      record.assign_attributes(
        content_hash:    nil,
        client_batch_id: nil,
        skip_reason:     "duplicate content_hash",
        status:          "skipped"
      )
      if record.save
        true
      else
        sanitized = filename.to_s.gsub(/[\r\n\x00]/, "?")
        Rails.logger.warn("[SourceDocumentsController] tombstone retry save failed for #{sanitized}: #{record.errors.full_messages.join(', ')}")
        false
      end
    else
      Rails.logger.warn("[SourceDocumentsController] RecordNotUnique (non-hash) for #{filename.to_s.gsub(/[\r\n\x00]/, "?")}: #{e.message}")
      nil
    end
  rescue ActiveRecord::RecordInvalid,
         IOError,
         Errno::EIO,
         Errno::EACCES => e
    # Errno::EIO (physical I/O error) and Errno::EACCES (permission denied) are
    # genuine per-file errors we can isolate. Broader syscall errors — ENOSPC,
    # ENOMEM, ECONNREFUSED — indicate node-level failures that should surface
    # immediately; they bubble up by design.
    Rails.logger.warn("[SourceDocumentsController] error processing #{filename.to_s.gsub(/[\r\n\x00]/, "?")}: #{e.class}: #{e.message}")
  end

  def brain_client
    @brain_client ||= BrainClient.new(tenant_id: current_tenant_id)
  end

  # Cheap pre-checks that do not require a SHA-256 hash. Runs before the hash
  # is computed so we skip the digest entirely for hidden/extension/size rejects.
  # Returns a skip_reason string or nil if all pre-checks pass.
  def pre_hash_skip_reason(relative_path:, filename:, byte_size:, tempfile:)
    return "hidden file"           if SourceDocument.hidden_path?(relative_path) || SourceDocument.hidden_path?(filename)
    return "extension not allowed" unless SourceDocument.extension_allowed?(filename)
    return "file too large"        if SourceDocument.too_large?(byte_size)
    tempfile.rewind
    return "binary content"        if SourceDocument.binary_content?(tempfile)
    nil
  end

  # Dedup check using pre-fetched set (existing_hashes) + intra-batch set
  # (seen_hashes). No DB query — O(1) set membership on both checks.
  # Intra-batch dedup (seen_hashes) catches repeated SHA-256 within this POST
  # before any row commits; existing_hashes handles cross-batch duplicates.
  def dedup_skip_reason(content_hash:, seen_hashes:, existing_hashes:)
    return "duplicate content_hash" if seen_hashes.include?(content_hash) ||
                                       existing_hashes.include?(content_hash)
    nil
  end

  def parse_frontmatter(filename, tempfile)
    ext = File.extname(filename).downcase
    return nil unless MARKDOWN_EXTS.include?(ext)
    tempfile.rewind
    # Read only the first 4 KB — frontmatter must appear at the file head, so
    # a partial read is sufficient. Prevents slurping multi-MB markdown into RAM.
    content = tempfile.read(4_096)
    fm = FrontMatterParser::Parser.new(:md).call(content).front_matter
    fm.is_a?(Hash) ? fm : {}
  rescue StandardError
    {}
  ensure
    tempfile.rewind if tempfile.respond_to?(:rewind)
  end

  def detect_mime_type(uploaded, filename)
    Marcel::MimeType.for(name: filename, declared_type: uploaded.content_type)
  end

  def attach_file(record, uploaded)
    uploaded.tempfile.rewind
    record.file.attach(
      io:           uploaded.tempfile,
      filename:     uploaded.original_filename,
      content_type: record.mime_type
    )
  end
end
