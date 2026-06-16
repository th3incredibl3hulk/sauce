# frozen_string_literal: true

class AddOverlayToSourceDocuments < ActiveRecord::Migration[8.0]
  def change
    add_column :source_documents, :overlay, :text
  end
end
