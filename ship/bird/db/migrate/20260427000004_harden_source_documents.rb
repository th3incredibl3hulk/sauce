# frozen_string_literal: true

class HardenSourceDocuments < ActiveRecord::Migration[8.1]
  # Wrapped in safety_assured: the source_documents table was created in
  # 20260427000002 and is still empty in every environment, so the locking
  # concerns strong_migrations guards against don't apply here. Doing this
  # work concurrently (and via add_check_constraint validate: false /
  # validate_check_constraint) would be ceremony without payoff at this
  # stage of the bead.
  def change
    safety_assured do
      # Drop the redundant single-column content_hash index — the new composite
      # supersedes it for the dedup query path. Pure single-hash lookups never
      # appear in this app's query catalog.
      remove_index :source_documents, column: :content_hash, if_exists: true

      add_index :source_documents,
                [ :project_id, :content_hash ],
                unique: true,
                where: "deleted_at IS NULL AND content_hash IS NOT NULL",
                name: "index_source_documents_on_project_id_and_content_hash_live"

      add_index :source_documents, :status,
                name: "index_source_documents_on_status"

      add_check_constraint :source_documents,
                           "status IN ('pending','extracting','completed','failed','skipped')",
                           name: "source_documents_status_check"
    end
  end
end
