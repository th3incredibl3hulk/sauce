# frozen_string_literal: true

class DistillNoteJob < ApplicationJob
  queue_as :extraction

  RETRY_ATTEMPTS = 2

  def perform(project_id, note_id, tenant_id)
    client = BrainClient.new(tenant_id: tenant_id)
    client.distill_note(project_id, note_id)
  rescue BrainClient::ServerError => e
    raise if executions < RETRY_ATTEMPTS

    Rails.logger.warn(
      "[DistillNoteJob] giving up after #{RETRY_ATTEMPTS} attempts " \
      "note=#{note_id} project=#{project_id}: #{e.message}"
    )
  rescue BrainClient::UpstreamError => e
    Rails.logger.warn(
      "[DistillNoteJob] distill failed note=#{note_id} project=#{project_id}: #{e.message}"
    )
  end
end
