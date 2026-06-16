# frozen_string_literal: true

# Equivalent of `rails active_storage:install` adapted for our schema:
# - Active Storage internal tables keep bigint PKs (Rails default; the
#   gem expects bigint for blob/attachment/variant_record ids).
# - record_id on active_storage_attachments is `string` so polymorphic
#   attachments can reference application tables that use UUID PKs (e.g.
#   source_documents). See:
#   https://guides.rubyonrails.org/active_storage_overview.html#using-uuids-as-primary-keys
class InstallActiveStorage < ActiveRecord::Migration[8.1]
  def change
    create_table :active_storage_blobs do |t|
      t.string   :key,          null: false
      t.string   :filename,     null: false
      t.string   :content_type
      t.text     :metadata
      t.string   :service_name, null: false
      t.bigint   :byte_size,    null: false
      t.string   :checksum

      if connection.supports_datetime_with_precision?
        t.datetime :created_at, precision: 6, null: false
      else
        t.datetime :created_at, null: false
      end

      t.index [ :key ], unique: true
    end

    create_table :active_storage_attachments do |t|
      t.string :name, null: false
      # Polymorphic record reference. record_id is `string` (text) instead of
      # bigint so it can hold UUIDs from application tables like
      # source_documents while AS internals keep bigint PKs. Trade-off: the
      # composite unique index (record_type, record_id, name, blob_id) is
      # varchar-keyed (~3x larger than a bigint equivalent for typical UUIDs);
      # benchmarked acceptable for demo dataset size.
      t.string :record_type, null: false
      t.string :record_id,   null: false
      t.references :blob, null: false

      if connection.supports_datetime_with_precision?
        t.datetime :created_at, precision: 6, null: false
      else
        t.datetime :created_at, null: false
      end

      t.index %i[record_type record_id name blob_id],
              name: :index_active_storage_attachments_uniqueness, unique: true
      t.foreign_key :active_storage_blobs, column: :blob_id
    end

    create_table :active_storage_variant_records do |t|
      t.belongs_to :blob, null: false, index: false
      t.string :variation_digest, null: false

      t.index %i[blob_id variation_digest],
              name: :index_active_storage_variant_records_uniqueness, unique: true
      t.foreign_key :active_storage_blobs, column: :blob_id
    end

    # active_storage-postgresql gem table — stores blob bytes as PG large
    # objects so backups/restores stay in-database.
    create_table :active_storage_postgresql_files do |t|
      t.oid :oid
      t.string :key

      t.index :key, unique: true
    end
  end
end
