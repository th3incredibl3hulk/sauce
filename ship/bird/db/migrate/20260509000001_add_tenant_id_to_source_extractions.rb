# frozen_string_literal: true

# Add tenant_id to source_extractions so RLS can key on it.
# Backfilled from the parent source_document.tenant_id, then promoted NOT NULL.
#
# safety_assured: source_extractions is small (single-tenant demo posture);
# the backfill UPDATE and change_column_null run quickly with no concurrent
# writers in this phase. RLS lands in a follow-up migration.
class AddTenantIdToSourceExtractions < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  def up
    add_column :source_extractions, :tenant_id, :uuid

    safety_assured do
      execute <<~SQL
        UPDATE source_extractions se
        SET tenant_id = sd.tenant_id
        FROM source_documents sd
        WHERE se.source_document_id = sd.id
      SQL

      # Pre-check: abort if any rows still have NULL after backfill (e.g. parent
      # source_document had NULL tenant_id). A NULL here would cause the NOT NULL
      # promotion below to fail with a cryptic PG error.
      # TOCTOU note: disable_ddl_transaction! means count and promotion run in
      # separate transactions. A concurrent writer could insert a NULL between them.
      # This check is best-effort and safe only when writers are quiesced (i.e. demo
      # single-tenant, no concurrent app processes writing during migration).
      null_count = exec_query("SELECT COUNT(*) FROM source_extractions WHERE tenant_id IS NULL").first["count"].to_i
      raise "Cannot promote to NOT NULL: #{null_count} source_extractions have NULL tenant_id after backfill. Ensure all source_documents have tenant_id set first." if null_count > 0

      # Lock note: change_column_null acquires a full table lock. This is
      # acceptable at demo scale (single-tenant, small table, no concurrent
      # writers). For production, replace with a NOT VALID check constraint
      # (ADD CONSTRAINT … NOT VALID + VALIDATE CONSTRAINT) to avoid a long lock.
      change_column_null :source_extractions, :tenant_id, false
    end

    add_index :source_extractions, :tenant_id, algorithm: :concurrently
  end

  def down
    remove_index :source_extractions, :tenant_id, algorithm: :concurrently, if_exists: true
    # NOTE: backfilled tenant_id data is not reverted; rows will have tenant_id
    # populated even after rolling back to the nullable state.
    change_column_null :source_extractions, :tenant_id, true
    remove_column :source_extractions, :tenant_id
  end
end
