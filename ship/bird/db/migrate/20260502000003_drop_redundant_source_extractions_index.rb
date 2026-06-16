# frozen_string_literal: true

class DropRedundantSourceExtractionsIndex < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  def up
    if index_exists?(:source_extractions, :source_document_id, name: "index_source_extractions_on_source_document_id")
      safety_assured do
        remove_index :source_extractions,
                     name: "index_source_extractions_on_source_document_id",
                     algorithm: :concurrently
      end
    end
  end

  def down
    unless index_exists?(:source_extractions, :source_document_id, name: "index_source_extractions_on_source_document_id")
      safety_assured do
        add_index :source_extractions, :source_document_id,
                  name: "index_source_extractions_on_source_document_id",
                  algorithm: :concurrently
      end
    end
  end
end
