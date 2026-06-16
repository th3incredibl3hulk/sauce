# frozen_string_literal: true

class AddDeletedAtToSourceExtractions < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  def up
    add_column :source_extractions, :deleted_at, :timestamptz unless column_exists?(:source_extractions, :deleted_at)
    unless index_exists?(:source_extractions, :source_document_id, name: "idx_source_extractions_live_by_document")
      add_index :source_extractions, :source_document_id,
                where: "deleted_at IS NULL",
                name: "idx_source_extractions_live_by_document",
                algorithm: :concurrently
    end
  end

  def down
    if index_exists?(:source_extractions, :source_document_id, name: "idx_source_extractions_live_by_document")
      remove_index :source_extractions,
                   name: "idx_source_extractions_live_by_document",
                   algorithm: :concurrently
    end
    remove_column :source_extractions, :deleted_at if column_exists?(:source_extractions, :deleted_at)
  end
end
