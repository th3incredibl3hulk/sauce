# frozen_string_literal: true

# Denormalize tenant_id directly on source_documents so the
# extraction job can resolve the tenant from the row instead of ENV["FINCH_TENANT_SLUG"].
#
# Nullable for now — promoted to NOT NULL after backfill migrates
# the existing anonymous-principal rows.  No FK constraint by design.
#
# Backfill legacy rows that pre-date this migration.
# The seeded 'finch' tenant is the only tenant in the demo posture; multi-tenant
# scoping lands post-demo.
class AddTenantIdToSourceDocuments < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  def up
    add_column :source_documents, :tenant_id, :uuid, null: true
    add_index  :source_documents, :tenant_id, algorithm: :concurrently

    finch_tenant = exec_query("SELECT id FROM tenants WHERE slug = 'finch' LIMIT 1").first
    if finch_tenant
      quoted_id = connection.quote(finch_tenant["id"])
      execute("UPDATE source_documents SET tenant_id = #{quoted_id} WHERE tenant_id IS NULL")
    end
  end

  def down
    remove_index  :source_documents, :tenant_id, algorithm: :concurrently, if_exists: true
    remove_column :source_documents, :tenant_id
  end
end
