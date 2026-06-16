# frozen_string_literal: true

# SourceDocumentExtractionJob — per-document pass-through orchestrator.
#
# Persists each uploaded source_document as a single ce:Page note in Brain
# via BrainClient, and broadcasts progress events to the project's upload
# channel. Concept extraction is handled by Brain's distill pipeline
# (triggered by ApplyOverlayJob after all pages are created).
#
# Public enqueue surface:
#
#   SourceDocumentExtractionJob.perform_later(source_document_id)
#
#   Gracefully skips (logs and returns early) when an atomic UPDATE ...
#   WHERE deleted_at IS NULL claims zero rows — handles soft-deleted
#   documents without discarding or retrying (T3-AtomicClaim, sauce-tcen).
#   Requires source_document.tenant_id and source_document.upload_batch_id to
#   be set before enqueue; raises ConfigurationError otherwise.
#
# Action Cable contract:
#
#   channel name: "project_upload_progress:<project_id>:<upload_batch_id>"
#
#     doc_extracting → { source_document_id: <uuid>, filename: <string> }
#     doc_completed  → { source_document_id: <uuid>, notes_created: <int>, notes_failed: <int> }
#     doc_failed     → { source_document_id: <uuid>, error_summary: <string> }
#
#   NOTE: `notes_created` in the doc_completed broadcast intentionally differs
#   from the `note_count` column on source_extractions — they carry the same
#   value but are named for their respective contexts (broadcast field vs DB
#   column). Do not rename either to match the other.
#
# Subscribe race: doc_extracting may fire before the WebSocket subscriber has
# connected (especially for fast pass-through docs that complete in <100ms).
# ActionCable does not buffer events. Subscribers MUST initialize
# their UI state by querying source_documents.status on subscribe — DO NOT rely
# on doc_extracting alone to flip the UI from 'pending'.
#
# Author identity (Bird-set, never derived from Claude output):
#
#   author_type: "ce:AgentAuthor"
#   author_id:   "finch-extractor:claude-haiku-4-5:1.0.0"
#
# Bird-set frontmatter keys (override any Claude-supplied values):
#
#   path             — directory of source_document.relative_path
#   sourcedFrom      — source_document.id (UUID string)
#   extractorRun     — source_extraction.id (UUID string)
#   extractorVersion — AUTHOR_ID
#
# Idempotency: NON-idempotent for re-runnable statuses, terminal-guarded
# for completed. The T3 atomic claim only re-claims docs in status
# pending|failed|extracting (the last covers mid-flight crash recovery);
# a re-enqueue on a completed doc is a silent no-op (logged at info, no
# new extraction row, no Brain notes, no broadcast). Operators forcing a
# fresh extraction (e.g. after a prompt change) must reset the doc's
# status to pending or failed first. Within a re-runnable status, each
# perform creates a NEW source_extractions row and new Brain notes —
# runs co-exist by design (no supersession).
class SourceDocumentExtractionJob < ApplicationJob
  class ConfigurationError < StandardError; end

  AUTHOR_TYPE = "ce:AgentAuthor"
  AUTHOR_ID   = "finch-extractor:pass-through:1.0.0"

  MAX_CONCURRENCY = 5

  MAX_ATTEMPTS = 3

  RETRY_ON_SERVER_ERROR_ATTEMPTS = 2

  queue_as :extraction

  limits_concurrency to: MAX_CONCURRENCY, key: "extraction"

  rescue_from StandardError do |error|
    handle_extractor_failure(error)
    raise error
  end

  discard_on ApplicationJob::MissingTenantError

  discard_on ActiveRecord::RecordNotFound

  def perform(source_document_id, tenant_id: nil) # rubocop:disable Lint/UnusedMethodArgument
    # tenant_id kwarg is consumed by ApplicationJob#wrap_in_tenant_context (around_perform)
    # for tenant resolution and GUC setup; not used inside perform itself.
    # T3-AtomicClaim (sauce-tcen): atomic liveness-check + status claim in a
    # single UPDATE ... WHERE deleted_at IS NULL. PostgreSQL evaluates the
    # WHERE predicate and the SET in one statement under a row-level lock,
    # so the liveness check and the status flip are inseparable. A concurrent
    # soft_delete! either commits BEFORE this UPDATE (rows_claimed == 0; we
    # abort cleanly with no broadcast, no extraction row, no status write)
    # or AFTER (we have a coherent claim; tombstone wins for subsequent ops).
    rows_claimed = SourceDocument.where(id: source_document_id, deleted_at: nil, status: %w[pending failed extracting])
                                 .update_all(status: "extracting")
    if rows_claimed.zero?
      Rails.logger.info(
        "[SourceDocumentExtractionJob] source_document #{source_document_id} not live at job entry, skipping"
      )
      return
    end
    @source_document = SourceDocument.find_by(id: source_document_id)
    if @source_document.nil?
      Rails.logger.warn(
        "[SourceDocumentExtractionJob] source_document #{source_document_id} disappeared after atomic claim (hard-deleted?), skipping"
      )
      return
    end

    @channel_name = "project_upload_progress:#{@source_document.project_id}:#{@source_document.upload_batch_id}"

    if @source_document.upload_batch_id.blank?
      raise ConfigurationError, "source_document #{@source_document.id} has no upload_batch_id"
    end

    # Validate tenant_id before any further DB writes (a SourceExtraction row
    # or any per-note Brain call). Raises ConfigurationError fast. Note: the
    # atomic claim above has already flipped status='extracting'; rescue_from
    # drives it to 'failed' so the doc is not stuck in an intermediate state.
    # Tenant resolution and scope enter via ApplicationJob#wrap_in_tenant_context before
    # this method runs; this body assumes ActsAsTenant.current_tenant is set.
    tenant_id_for_client

    @source_extraction = SourceExtraction.create!(
      source_document_id: @source_document.id,
      status: "running",
      started_at: Time.current,
      extractor_version: AUTHOR_ID,
      note_count: 0
    )

    broadcast(event: "doc_extracting",
              source_document_id: @source_document.id,
              filename: @source_document.filename)

    body = @source_document.file.download
    note = build_pass_through_note(body)
    process_notes([ note ])
  end

  def brain_client
    @brain_client ||= BrainClient.new(tenant_id: tenant_id_for_client)
  end

  def tenant_id_for_client
    tid = @source_document.tenant_id
    raise ConfigurationError, "source_document #{@source_document.id} has no tenant_id" if tid.blank?

    tid
  end

  def broadcast(payload)
    ActionCable.server.broadcast(@channel_name, payload)
  end

  def build_pass_through_note(body)
    fm = @source_document.yaml_frontmatter || {}
    title = fm["title"] || fm[:title] || File.basename(@source_document.filename, ".*")
    aliases = Array(fm["aliases"] || fm[:aliases])
    stripped_body = body.sub(/\A---\s*\n.*?\n---\s*\n/m, "").lstrip
    {
      title: title.to_s,
      body: stripped_body,
      type: Ontology::PAGE,
      aliases: aliases,
      frontmatter: fm
    }
  end

  def process_notes(notes)
    successes = 0
    failures = []
    created_note_ids = []

    notes.each do |note|
      result = create_note_with_retry(note)
      if result[:ok]
        successes += 1
        created_note_ids << result[:note_id] if result[:note_id]
      else
        failures << result[:error_record]
      end
    end

    finalize(successes: successes, failures: failures, total: notes.size, created_note_ids: created_note_ids)
  end

  # BrainClient::ServerError (5xx) is retried once (RETRY_ON_SERVER_ERROR_ATTEMPTS)
  # before being recorded as a per-note failure. ValidationError / NotFound
  # (4xx) are treated as permanent and recorded immediately. Anything else
  # (e.g. network/transport errors) bubbles up to rescue_from at the job level,
  # marking the whole extraction failed.
  def create_note_with_retry(note)
    attempts = 0
    begin
      attempts += 1
      result = brain_client.create_note(@source_document.project_id, **build_create_note_kwargs(note))
      { ok: true, note_id: result&.dig("id") }
    rescue BrainClient::ServerError => e
      retry if attempts < RETRY_ON_SERVER_ERROR_ATTEMPTS
      { ok: false, error_record: error_record_for(note, e) }
    rescue BrainClient::TenantMismatch => e
      BrainClient::Telemetry.log_tenant_mismatch(
        error: e,
        account: nil,
        tenant: @source_document.tenant_id,
        source_document: @source_document.id,
        project: @source_document.project_id
      )
      { ok: false, error_record: error_record_for(note, e) }
    rescue BrainClient::UpstreamError => e
      # All non-5xx Brain failures (4xx, network, transport, and any future
      # UpstreamError subclass) — capture without retry; let the per-note
      # error path proceed. ServerError is handled above with one in-job retry.
      { ok: false, error_record: error_record_for(note, e) }
    end
  end

  def error_record_for(note, error)
    {
      "title" => note[:title],
      "error" => error.message,
      "brain_status" => error.upstream_status
    }
  end

  def build_create_note_kwargs(note)
    claude_fm = note[:frontmatter] || {}
    dir = File.dirname(@source_document.relative_path)
    dir = "" if dir == "."
    merged_fm = claude_fm.merge(
      "path"             => dir,
      "sourcedFrom"      => @source_document.id,
      "extractorRun"     => @source_extraction.id,
      "extractorVersion" => AUTHOR_ID,
      "overlay"          => @source_document.overlay
    ).compact

    {
      title: note[:title],
      body: note[:body],
      type: note[:type],
      aliases: note[:aliases],
      frontmatter: merged_fm,
      author_type: AUTHOR_TYPE,
      author_id: AUTHOR_ID
    }
  end

  def finalize(successes:, failures:, total:, created_note_ids: [])
    error_payload = failures.empty? ? nil : { "notes" => failures }

    if successes.zero? && total.positive?
      Rails.logger.error(
        "[SourceDocumentExtractionJob] all #{total} notes failed for " \
        "source_document=#{@source_document.id} project=#{@source_document.project_id} " \
        "tenant=#{@source_document.tenant_id} batch=#{@source_document.upload_batch_id}"
      )
      @source_extraction.update!(
        status: "failed",
        finished_at: Time.current,
        note_count: 0,
        error_payload: error_payload
      )
      @source_document.update_column(:status, "failed")
      broadcast(event: "doc_failed",
                source_document_id: @source_document.id,
                error_summary: "all #{total} notes failed to persist")
    else
      @source_extraction.update!(
        status: "completed",
        finished_at: Time.current,
        note_count: successes,
        error_payload: error_payload
      )
      @source_document.update_column(:status, "completed")

      run_distill(created_note_ids)

      broadcast(event: "doc_completed",
                source_document_id: @source_document.id,
                notes_created: successes,
                notes_failed: failures.size)
    end
  end

  def run_distill(note_ids)
    overlay = @source_document.overlay
    return if overlay.blank? || note_ids.empty?

    brain_client.distill_batch(@source_document.project_id, note_ids, ontology: overlay)
  rescue BrainClient::UpstreamError => e
    Rails.logger.error(
      "[SourceDocumentExtractionJob] distill failed for " \
      "source_document=#{@source_document.id} overlay=#{overlay}: #{e.message}"
    )
  end

  def skip_document!(reason)
    @source_document.update_columns(status: "skipped", skip_reason: reason)
    @source_extraction = SourceExtraction.create!(
      source_document_id: @source_document.id,
      status: "skipped",
      started_at: Time.current,
      finished_at: Time.current,
      extractor_version: AUTHOR_ID,
      note_count: 0,
      error_payload: { skip_reason: reason }
    )
    broadcast(event: "doc_failed",
              source_document_id: @source_document.id,
              error_summary: reason)
  end

  def handle_extractor_failure(error)
    return if %w[completed skipped].include?(@source_extraction&.status)

    summary = safe_error_summary(error)

    @source_extraction&.update!(
      status: "failed",
      finished_at: Time.current,
      error_payload: (@source_extraction.error_payload || {}).merge("fatal" => summary)
    )
    # Safe-navigation is intentional: rescue_from StandardError fires for any
    # StandardError, including errors raised before @source_document is assigned
    # (e.g. a DB or network error during the find that follows the atomic
    # claim). The atomic-UPDATE rows_claimed.zero? guard at the top of perform
    # handles the soft-deleted case before we get here, but other pre-assign
    # failures can reach this handler. If @source_document is nil the job
    # silently terminates.
    @source_document&.update_column(:status, "failed")
    broadcast(event: "doc_failed",
              source_document_id: @source_document.id,
              error_summary: summary) if @channel_name
  end

  # Returns a safe, loggable error summary for broadcast and DB persistence.
  # Strips any message that embeds API URLs, auth tokens, or raw response bodies
  # to prevent credential leakage. Plain messages (e.g. "max_tokens exceeded")
  # are passed through unchanged.
  SENSITIVE_PATTERN = /https?:\/\/|Authorization:|Bearer\s+\S+|api[-.]key/i

  def safe_error_summary(error)
    case error
    when BrainClient::TenantMismatch, BrainClient::UpstreamError
      "#{error.class.name.demodulize}: status=#{error.upstream_status || 'unknown'}"
    else
      msg = error.message.to_s
      if msg.match?(SENSITIVE_PATTERN)
        "#{error.class.name.demodulize}: see logs"
      else
        msg
      end
    end
  ensure
    Rails.logger.error("[SourceDocumentExtractionJob] #{error.class}: #{error.message}")
  end
end
