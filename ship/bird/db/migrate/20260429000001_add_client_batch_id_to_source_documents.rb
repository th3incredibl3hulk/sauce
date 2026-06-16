# frozen_string_literal: true

# Adds client_batch_id UUID column + lookup index to source_documents.
#
# Stores the client-minted idempotency UUID injected by the JS upload form.
# The controller uses (project_id, client_batch_id) to detect replayed POSTs
# and short-circuit to the original batch's results page.
#
# Non-unique: a single upload submission produces many source_documents rows
# that share the same client_batch_id (one row per file in the batch), so a
# unique constraint would reject every file after the first.
# Partial: rows that omit client_batch_id don't bloat the index.
#
# disable_ddl_transaction! + algorithm: :concurrently required by strong_migrations.
class AddClientBatchIdToSourceDocuments < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  def change
    add_column :source_documents, :client_batch_id, :uuid

    add_index :source_documents,
              %i[project_id client_batch_id],
              where:     "client_batch_id IS NOT NULL",
              name:      "index_source_documents_on_project_id_and_client_batch_id",
              algorithm: :concurrently
  end
end
