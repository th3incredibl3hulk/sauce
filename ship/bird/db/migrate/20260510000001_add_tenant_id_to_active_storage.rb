# frozen_string_literal: true

# Add tenant_id to active_storage_attachments and active_storage_blobs so RLS
# can key on it. Backfilled from the owning source_document for attachments,
# and via the attachment join for blobs.
#
# Kept nullable: ActiveStorage variants and previews can create blobs without
# going through a tenanted domain model. Promoting to NOT NULL would block
# those code paths until the full ownership story is worked out.
#
# safety_assured: tables are small (single-tenant demo posture); the backfill
# UPDATEs run quickly with no concurrent writers.
class AddTenantIdToActiveStorage < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  def up
    add_column :active_storage_attachments, :tenant_id, :uuid unless column_exists?(:active_storage_attachments, :tenant_id)
    add_column :active_storage_blobs,       :tenant_id, :uuid unless column_exists?(:active_storage_blobs, :tenant_id)

    safety_assured do
      # Backfill attachments from the owning SourceDocument. record_id is a
      # character varying in the AS schema, so cast to uuid for the join.
      execute <<~SQL
        UPDATE active_storage_attachments a
        SET tenant_id = sd.tenant_id
        FROM source_documents sd
        WHERE a.record_type = 'SourceDocument'
          AND a.record_id ~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
          AND a.record_id::uuid = sd.id
          AND sd.tenant_id IS NOT NULL
      SQL

      # Backfill blobs via the attachment join. A blob can technically be
      # referenced by more than one attachment, but in this app every blob is
      # attached to exactly one SourceDocument so the assignment is stable.
      execute <<~SQL
        UPDATE active_storage_blobs b
        SET tenant_id = a.tenant_id
        FROM active_storage_attachments a
        WHERE a.blob_id = b.id
          AND a.tenant_id IS NOT NULL
      SQL
    end

    add_index :active_storage_attachments, :tenant_id, algorithm: :concurrently, if_not_exists: true
    add_index :active_storage_blobs,       :tenant_id, algorithm: :concurrently, if_not_exists: true
  end

  def down
    remove_index  :active_storage_blobs,       :tenant_id, algorithm: :concurrently, if_exists: true
    remove_index  :active_storage_attachments, :tenant_id, algorithm: :concurrently, if_exists: true
    remove_column :active_storage_blobs,       :tenant_id
    remove_column :active_storage_attachments, :tenant_id
  end
end
