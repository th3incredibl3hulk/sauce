# frozen_string_literal: true

# Tenant-scope the live content_hash uniqueness guard.
#
# The original index `index_source_documents_on_project_id_and_content_hash_live`
# enforced (project_id, content_hash) uniqueness without considering tenant_id,
# which caused cross-tenant content_hash collisions to fire RecordNotUnique on
# tenant B's insert when tenant A had a row with the same content_hash. The
# controller rescue path then converted the new row into a "duplicate
# content_hash" tombstone, leaking tenant A's existence to tenant B.
#
# Re-adding the index as (tenant_id, project_id, content_hash) keeps the
# same dedup semantics for the (tenant, project) tuple — which is the only
# scope dedup is meaningful in — and removes the cross-tenant interference.
#
# Addresses F28 from /critique PR #95.
class ScopeSourceDocumentsContentHashUniqueIndexToTenant < ActiveRecord::Migration[8.1]
  # safety_assured: source_documents is still small in every environment;
  # there is no large-table re-index risk that would warrant the concurrent
  # add/remove dance. Index name stays stable so future references in code
  # comments and migrations don't need to be touched.
  def change
    safety_assured do
      remove_index :source_documents,
                   name: "index_source_documents_on_project_id_and_content_hash_live",
                   if_exists: true

      add_index :source_documents,
                [ :tenant_id, :project_id, :content_hash ],
                unique: true,
                where: "deleted_at IS NULL AND content_hash IS NOT NULL",
                name: "index_source_documents_on_project_id_and_content_hash_live"
    end
  end
end
