# frozen_string_literal: true

class ApplyOverlayJob < ApplicationJob
  queue_as :extraction

  def perform(project_id, ontology_name, tenant_id:)
    client = BrainClient.new(tenant_id: tenant_id)

    notes = client.list_notes(project_id)
    page_ids = Array(notes.is_a?(Hash) ? notes["notes"] : notes)
      .select { |n| n["type"] == Ontology::PAGE }
      .map { |n| n["id"] }

    return if page_ids.empty?

    client.distill_batch(project_id, page_ids, ontology: ontology_name)
  rescue BrainClient::UpstreamError => e
    Rails.logger.warn("[ApplyOverlayJob] batch distill failed: #{e.message}")
  end
end
