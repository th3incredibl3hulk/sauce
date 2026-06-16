# frozen_string_literal: true

# F27 — ActiveStorage::PurgeJob transaction safety.
#
# Solid Queue uses a separate database (bird_<env>_queue), so job INSERTs are
# not part of the main app transaction. Without this, `purge_later` enqueued
# inside `SourceDocument#soft_delete!` fires even if the surrounding
# transaction rolls back, permanently orphaning the Postgres Large Object
# while the metadata row is still alive.
ActiveSupport.on_load(:active_job) do
  ActiveStorage::PurgeJob.enqueue_after_transaction_commit = :always
end
