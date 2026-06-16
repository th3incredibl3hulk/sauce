# frozen_string_literal: true

# BatchDistillJob — triggered when the last document in an upload batch
# finishes note creation. Collects all note IDs from completed documents
# and sends them to Brain's batch distill endpoint for concurrent LLM
# extraction with single-pass dedup.
class BatchDistillJob < ApplicationJob
  queue_as :extraction

  def perform(project_id, upload_batch_id, tenant_id, overlay = nil)
    note_ids = SourceExtraction
      .joins(:source_document)
      .where(source_documents: {
        project_id: project_id,
        upload_batch_id: upload_batch_id,
        deleted_at: nil,
        status: "completed"
      })
      .where(status: "completed")
      .where.not(note_count: 0)
      .pluck(:source_document_id)

    brain_note_ids = collect_brain_note_ids(project_id, note_ids, tenant_id)
    return if brain_note_ids.empty?

    client = BrainClient.new(tenant_id: tenant_id)
    result = client.distill_batch(project_id, brain_note_ids, ontology: overlay)

    Rails.logger.info(
      "[BatchDistillJob] project=#{project_id} batch=#{upload_batch_id} " \
      "overlay=#{overlay || 'default'} notes=#{brain_note_ids.size} " \
      "concepts_created=#{result['notes_created']}"
    )

    channel = "project_upload_progress:#{project_id}:#{upload_batch_id}"
    ActionCable.server.broadcast(channel, event: "batch_distill_completed",
                                          concepts_created: result["notes_created"])
  rescue BrainClient::UpstreamError => e
    Rails.logger.error(
      "[BatchDistillJob] distill_batch failed project=#{project_id} " \
      "batch=#{upload_batch_id}: #{e.message}"
    )
  end

  private

  def collect_brain_note_ids(project_id, source_doc_ids, tenant_id)
    return [] if source_doc_ids.empty?

    client = BrainClient.new(tenant_id: tenant_id)
    response = client.list_notes(project_id)
    notes = Array(response.is_a?(Hash) ? response["notes"] : response)
    notes.select { |n| n["type"] == Ontology::PAGE }
         .map { |n| n["id"] }
  end
end
