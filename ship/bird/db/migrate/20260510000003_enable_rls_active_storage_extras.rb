# frozen_string_literal: true

# Close the gap left by the initial Active Storage RLS migration by
# adding tenant_id + FORCE RLS to the remaining Active-Storage tables:
#
#   - active_storage_postgresql_files: holds the actual file bytes as
#     Postgres large objects (oid). Without RLS, a connection scoped to
#     tenant B can read tenant A's bytes by SELECTing the row and
#     dereferencing the oid. Most severe of the four AS tables.
#   - active_storage_variant_records: derived image variants. Metadata
#     leak via variation_digest + blob_id correlation.
#
# Backfill strategy mirrors the blobs migration:
#   - postgresql_files joins active_storage_blobs on the shared `key`
#     namespace.
#   - variant_records joins active_storage_blobs on blob_id.
#
# safety_assured: tables are small (single-tenant demo posture); backfills
# run quickly with no concurrent writers.
class EnableRlsActiveStorageExtras < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  # Shared policy predicate. Keeping the expression as a constant means
  # the USING and WITH CHECK clauses are byte-identical across every
  # table we enable RLS on in this migration — a mutation that diverges
  # the two (e.g. dropping the WITH CHECK guard or weakening it to
  # `(true)`) would have to edit the constant in one place, making the
  # drift visible at review time. NULLIF(...,'')::uuid → NULL when the
  # GUC is unset/empty, so the policy fails closed rather than raising
  # "invalid input syntax for type uuid".
  TENANT_PREDICATE = "tenant_id = NULLIF(current_setting('app.tenant_id', true), '')::uuid"

  def up
    add_column :active_storage_postgresql_files, :tenant_id, :uuid unless column_exists?(:active_storage_postgresql_files, :tenant_id)
    add_column :active_storage_variant_records,  :tenant_id, :uuid unless column_exists?(:active_storage_variant_records, :tenant_id)

    safety_assured do
      # Backfill via the shared `key` namespace (no FK between the two tables).
      execute <<~SQL
        UPDATE active_storage_postgresql_files f
        SET tenant_id = b.tenant_id
        FROM active_storage_blobs b
        WHERE b.key = f.key
          AND b.tenant_id IS NOT NULL
      SQL

      # Backfill via blob_id FK.
      execute <<~SQL
        UPDATE active_storage_variant_records v
        SET tenant_id = b.tenant_id
        FROM active_storage_blobs b
        WHERE b.id = v.blob_id
          AND b.tenant_id IS NOT NULL
      SQL
    end

    add_index :active_storage_postgresql_files, :tenant_id, algorithm: :concurrently, if_not_exists: true
    add_index :active_storage_variant_records,  :tenant_id, algorithm: :concurrently, if_not_exists: true

    # Assert no orphaned rows before locking down RLS.  Any NULL
    # tenant_id at this point would become permanently invisible to tenant
    # connections once FORCE RLS is enabled — silent data loss.
    pf_nulls = exec_query("SELECT COUNT(*) FROM active_storage_postgresql_files WHERE tenant_id IS NULL").first["count"].to_i
    vr_nulls = exec_query("SELECT COUNT(*) FROM active_storage_variant_records WHERE tenant_id IS NULL").first["count"].to_i
    raise "orphaned rows after backfill: postgresql_files=#{pf_nulls}, variant_records=#{vr_nulls}" if pf_nulls.positive? || vr_nulls.positive?

    # Enforce NOT NULL now that the backfill is verified complete.
    safety_assured do
      change_column_null :active_storage_postgresql_files, :tenant_id, false
      change_column_null :active_storage_variant_records,  :tenant_id, false
      add_foreign_key :active_storage_postgresql_files, :tenants, on_delete: :restrict
      add_foreign_key :active_storage_variant_records,  :tenants, on_delete: :restrict
      enable_force_rls(:active_storage_postgresql_files)
      enable_force_rls(:active_storage_variant_records)
    end
  end

  # FORCE ROW LEVEL SECURITY applies the policy to all table owners. The
  # migration role must be BYPASSRLS (e.g. finch superuser); the application
  # role is subject to the policy.
  def enable_force_rls(table)
    execute <<~SQL
      ALTER TABLE #{table} ENABLE ROW LEVEL SECURITY;
      ALTER TABLE #{table} FORCE ROW LEVEL SECURITY;
      CREATE POLICY tenant_isolation ON #{table}
        USING (#{TENANT_PREDICATE})
        WITH CHECK (#{TENANT_PREDICATE});
    SQL
  end

  def down
    safety_assured do
      execute <<~SQL
        DROP POLICY IF EXISTS tenant_isolation ON active_storage_variant_records;
        ALTER TABLE active_storage_variant_records NO FORCE ROW LEVEL SECURITY;
        ALTER TABLE active_storage_variant_records DISABLE ROW LEVEL SECURITY;

        DROP POLICY IF EXISTS tenant_isolation ON active_storage_postgresql_files;
        ALTER TABLE active_storage_postgresql_files NO FORCE ROW LEVEL SECURITY;
        ALTER TABLE active_storage_postgresql_files DISABLE ROW LEVEL SECURITY;
      SQL
    end

    remove_foreign_key :active_storage_variant_records,  :tenants, if_exists: true
    remove_foreign_key :active_storage_postgresql_files, :tenants, if_exists: true
    remove_index  :active_storage_variant_records,  :tenant_id, algorithm: :concurrently, if_exists: true
    remove_index  :active_storage_postgresql_files, :tenant_id, algorithm: :concurrently, if_exists: true
    remove_column :active_storage_variant_records,  :tenant_id
    remove_column :active_storage_postgresql_files, :tenant_id
  end
end
