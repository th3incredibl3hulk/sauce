# frozen_string_literal: true

class NotesController < ApplicationController
  NOTE_GONE_MSG               = "Note no longer exists."
  NOTE_DELETED_MSG            = "Note deleted."
  NOTE_DELETE_FAILED_MSG      = "Could not delete note — Brain is currently unavailable. Try again."
  NOTE_UPDATE_FAILED_MSG      = "Save failed — Brain is currently unavailable. Try again."
  NOTE_VERSION_CONFLICT_MSG   = "Save conflict — this note was edited by another session. Please reload and re-apply your changes."

  # Strict UUID guard for the project_id param. Brain project ids are UUIDs;
  # anything else is rejected and we fall back to /projects. The route helper
  # then percent-encodes the validated value into the redirect target.
  PROJECT_ID_FORMAT = /\A\h{8}-\h{4}-\h{4}-\h{4}-\h{12}\z/

  def show
    # Class-level authorize satisfies verify_authorized for error-path rescues
    # (BrainClient::NotFound, UpstreamError). Always passes for any tenant member.
    authorize! BrainResource::Note, to: :show?, with: NotePolicy
    @note = brain_client.get_note(params[:id])
    # Instance-level authorize enforces tenant isolation: cross-tenant notes
    # (Brain stubbed in tests to return foreign-tenant records) are denied here.
    authorize! brain_note_resource(@note), to: :show?
    overlays = fetch_overlays_for(@note)
    edges, all_notes = fetch_edges_and_notes_for(@note)
    render Notes::NotePaneComponent.new(note: @note, overlays: overlays, edges: edges, all_notes: all_notes)
  rescue BrainClient::NotFound
    # Identical to the cross-tenant policy-denial path so probes cannot
    # distinguish "note absent" from "note belongs to another tenant".
    render_resource_not_found
  rescue BrainClient::TenantMismatch => e
    log_tenant_mismatch_for_note(e)
    render Notes::NotePaneComponent.new(note: nil, unavailable: true),
           status: :service_unavailable
  rescue BrainClient::TenantRequired, BrainClient::UpstreamError
    # TenantRequired (< ArgumentError, NOT < UpstreamError) must be rescued
    # explicitly or it surfaces as a 500. Treat it the same as Brain being
    # unreachable — render the styled unavailable pane so the user sees a
    # proper recovery surface rather than an internal-server-error page.
    render Notes::NotePaneComponent.new(note: nil, unavailable: true),
           status: :service_unavailable
  end

  def update
    @existing = brain_client.get_note(params[:id])
    authorize! brain_note_resource(@existing), to: :update?
    kwargs = note_kwargs_from_params
    @note = brain_client.replace_note(params[:id], **kwargs)
    overlays = fetch_overlays_for(@note)
    edges, all_notes = fetch_edges_and_notes_for(@note)
    render Notes::NotePaneComponent.new(note: @note, overlays: overlays, edges: edges, all_notes: all_notes)
  rescue BrainClient::NotFound
    redirect_back_to_project(notice: NOTE_GONE_MSG)
  rescue BrainClient::VersionConflict
    pending_note = pending_note_from_params(params[:id])
    pending_note.delete("version")
    render Notes::NotePaneComponent.new(note: pending_note, error_message: NOTE_VERSION_CONFLICT_MSG),
           status: :unprocessable_content
  rescue BrainClient::ValidationError => e
    # Re-render the editor with the user's typed values preserved + an
    # inline error message. 422 is the standard form-rerender status.
    pending_note = pending_note_from_params(params[:id])
    render Notes::NotePaneComponent.new(note: pending_note, error_message: e.message),
           status: :unprocessable_content
  rescue BrainClient::TenantMismatch => e
    log_tenant_mismatch_for_note(e)
    pending_note = pending_note_from_params(params[:id])
    render Notes::NotePaneComponent.new(note: pending_note, error_message: NOTE_UPDATE_FAILED_MSG),
           status: :service_unavailable
  rescue BrainClient::TenantRequired, BrainClient::UpstreamError
    # TenantRequired (< ArgumentError) is not a subclass of UpstreamError —
    # rescue both so a missing tenant_id during PATCH does not escape as 500.
    # Don't discard the user's typing — re-render the editor with the
    # mid-edit values preserved + an inline error so they can retry.
    pending_note = pending_note_from_params(params[:id])
    render Notes::NotePaneComponent.new(note: pending_note, error_message: NOTE_UPDATE_FAILED_MSG),
           status: :service_unavailable
  end

  def update_domain
    authorize! BrainResource::Note, to: :update?, with: NotePolicy
    note = brain_client.get_note(params[:id])
    fm = (note["frontmatter"] || {}).merge("domain" => params[:domain].to_s.strip)
    brain_client.replace_note(
      params[:id],
      title: note["title"],
      body: note["body"],
      type: note["type"],
      aliases: note["aliases"],
      frontmatter: fm,
      if_match: note["version"] ? "\"#{note['version']}\"" : nil
    )
    head :ok
  rescue BrainClient::NotFound
    head :not_found
  rescue BrainClient::VersionConflict
    head :conflict
  rescue BrainClient::UpstreamError
    head :service_unavailable
  end

  def destroy
    # Phase-0 destroy posture: tenant scoping enforced by Brain's X-Finch-Tenant
    # header, not by a Ruby-side instance authorize (cf. show/update). If Brain
    # trust softens, switch to fetch-then-authorize-then-delete. See ADR-005.
    authorize! BrainResource::Note, to: :destroy?, with: NotePolicy
    brain_client.delete_note(params[:id])
    redirect_back_to_project(notice: NOTE_DELETED_MSG)
  rescue BrainClient::NotFound
    redirect_back_to_project(notice: NOTE_GONE_MSG)
  rescue BrainClient::TenantMismatch => e
    log_tenant_mismatch_for_note(e)
    redirect_back_to_project(alert: NOTE_DELETE_FAILED_MSG)
  rescue BrainClient::TenantRequired, BrainClient::UpstreamError
    redirect_back_to_project(alert: NOTE_DELETE_FAILED_MSG)
  end

  private

  # Build the BrainClient#replace_note kwargs from the form params. The form
  # sends comma-separated lists for aliases and frontmatter[tags]; both are
  # split + trimmed here so Brain receives JSON arrays.
  def note_kwargs_from_params
    note_params = safe_note_params
    kwargs = {
      title: note_params[:title].to_s,
      body:  note_params[:body].to_s
    }
    type_value = note_params[:type]
    # Empty/whitespace type is treated the same as missing — omit
    # the key so Brain's DefaultNoteType applies on the server side.
    kwargs[:type] = type_value.to_s unless type_value.nil? || type_value.to_s.strip.empty?
    kwargs[:aliases] = split_csv(note_params[:aliases])
    fm = note_params[:frontmatter]
    if fm
      tags = split_csv(fm[:tags])
      kwargs[:frontmatter] = { "tags" => tags }
    end
    version = note_params[:version].is_a?(String) ? note_params[:version].to_i : 0
    kwargs[:if_match] = "\"#{version}\"" if version > 0
    kwargs
  end

  # Reconstruct a note hash from the just-submitted form params so the editor
  # can re-render with the user's mid-edit values preserved after a 422.
  def pending_note_from_params(id)
    note_params = safe_note_params
    pending = {
      "id"      => id,
      "title"   => note_params[:title].to_s,
      "body"    => note_params[:body].to_s,
      "aliases" => split_csv(note_params[:aliases])
    }
    # Only include the "type" key when the client actually sent one.
    # Writing "" silently squashes "user cleared it" vs "client never sent it".
    type_value = note_params[:type]
    pending["type"] = type_value.to_s unless type_value.nil?
    # Mirror note_kwargs_from_params — only include "frontmatter" when the
    # client actually sent note[frontmatter]. The view guards with
    # `fm.is_a?(Hash) ? @note["frontmatter"] : {}` so omitting the key when
    # not sent is safe (falls through the same {} path as nil/non-Hash).
    fm = note_params[:frontmatter]
    pending["frontmatter"] = { "tags" => split_csv(fm[:tags]) } if fm
    pid = params[:project_id].to_s
    pending["project_id"] = pid if pid.match?(PROJECT_ID_FORMAT)
    version = note_params[:version].is_a?(String) ? note_params[:version].to_i : 0
    pending["version"] = version if version > 0
    pending
  end

  # Defend against malformed `note` params (raw scalar / array). When
  # the value is not a Parameters/Hash, treat it as no-params instead of
  # crashing on `[:title]` / `[:frontmatter]` lookups.
  def safe_note_params
    raw = params[:note]
    return ActionController::Parameters.new unless raw.is_a?(ActionController::Parameters)
    raw.permit(:title, :body, :type, :aliases, :version, frontmatter: [ :tags ])
  end

  # Split a comma-separated string into an array of trimmed, non-empty values.
  # Returns [] for nil, blank, or all-whitespace/comma input.
  def split_csv(value)
    value.to_s.split(",").map(&:strip).reject(&:empty?)
  end

  # Accepts exactly one of `notice:` or `alert:`. Uses the named route helper
  # so the project_id can never be interpolated into an open redirect — a
  # malformed value falls back to /projects.
  def redirect_back_to_project(notice: nil, alert: nil)
    raw = params[:project_id].to_s
    target = raw.match?(PROJECT_ID_FORMAT) ? project_path(raw, tab: "notes") : projects_path
    flash_args = {}
    flash_args[:notice] = notice if notice
    flash_args[:alert]  = alert  if alert
    redirect_to target, status: :see_other, **flash_args
  end

  def brain_note_resource(note_hash)
    BrainResource::Note.new(
      id:         note_hash["id"],
      tenant_id:  note_hash["tenant_id"],
      project_id: note_hash["project_id"]
    )
  end

  def fetch_edges_and_notes_for(note)
    pid = note["project_id"]
    return [ [], [] ] if pid.nil?

    edge_payload = brain_client.list_edges(pid)
    edges = edge_payload.is_a?(Hash) ? Array(edge_payload["edges"]) : Array(edge_payload)

    note_payload = brain_client.list_notes(pid)
    all_notes = note_payload.is_a?(Hash) ? Array(note_payload["notes"]) : Array(note_payload)

    [ edges, all_notes ]
  rescue BrainClient::UpstreamError => e
    Rails.logger.warn("[NotesController] fetch_edges_and_notes_for failed: #{e.message}")
    [ [], [] ]
  end

  def fetch_overlays_for(note)
    pid = note["project_id"]
    return [] if pid.nil?

    payload = brain_client.list_notes(pid, type: Ontology::CONCEPT_NOTE)
    all = payload.is_a?(Hash) ? Array(payload["notes"]) : Array(payload)
    Rails.logger.info("[NotesController] overlays for note=#{note['id']}: #{all.size} concepts")
    all
  rescue BrainClient::UpstreamError => e
    Rails.logger.warn("[NotesController] fetch_overlays_for failed: #{e.message}")
    []
  end

  def brain_client
    @brain_client ||= BrainClient.new(tenant_id: current_tenant_id)
  end

  # Shared structured-log emission for the three TenantMismatch rescues in
  # #show/#update/#destroy. Pins `note: params[:id]` as the action-surface
  # identifier so on-call can distinguish notes-pane TenantMismatch events
  # from sibling controllers (projects, mcp_servers, source_documents).
  def log_tenant_mismatch_for_note(error)
    BrainClient::Telemetry.log_tenant_mismatch(
      error:   error,
      account: current_account&.id,
      tenant:  current_account&.tenant_id,
      note:    params[:id]
    )
  end
end
