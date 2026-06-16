# frozen_string_literal: true

# Allow NULL byte_size on source_documents so the job's pass_through? guard
# can gracefully handle legacy/stale rows that were persisted without a size
# (e.g. ActiveStorage metadata not yet populated). The guard returns false
# (falls through to Claude) when byte_size is nil.
class AllowNullByteSizeOnSourceDocuments < ActiveRecord::Migration[8.0]
  def change
    change_column_null :source_documents, :byte_size, true
  end
end
