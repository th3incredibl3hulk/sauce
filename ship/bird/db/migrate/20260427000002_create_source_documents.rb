# frozen_string_literal: true

class CreateSourceDocuments < ActiveRecord::Migration[8.1]
  def change
    create_table :source_documents, id: false do |t|
      t.column :id, :uuid, primary_key: true, null: false, default: -> { "gen_random_uuid()" }

      # Soft reference to a project — Bird has no projects table; the
      # canonical record lives in Brain. No FK on purpose.
      t.uuid :project_id, null: false

      t.uuid :upload_batch_id

      t.text :filename, null: false
      t.text :relative_path, null: false
      t.text :mime_type, null: false
      t.bigint :byte_size, null: false
      t.text :content_hash

      t.text :status, null: false, default: "pending"
      t.text :skip_reason

      t.jsonb :yaml_frontmatter

      t.timestamptz :deleted_at

      t.timestamps
    end

    add_index :source_documents, :project_id
    add_index :source_documents, :upload_batch_id
    add_index :source_documents, :content_hash
  end
end
