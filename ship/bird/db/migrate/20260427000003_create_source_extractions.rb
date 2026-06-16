# frozen_string_literal: true

class CreateSourceExtractions < ActiveRecord::Migration[8.1]
  def change
    create_table :source_extractions, id: false do |t|
      t.column :id, :uuid, primary_key: true, null: false, default: -> { "gen_random_uuid()" }

      t.references :source_document,
                   type: :uuid,
                   null: false,
                   foreign_key: { on_delete: :cascade }

      t.text :extractor_version, null: false
      t.text :status, null: false, default: "pending"

      t.integer :note_count, null: false, default: 0

      t.timestamptz :started_at
      t.timestamptz :finished_at

      t.jsonb :error_payload

      t.timestamps
    end
  end
end
