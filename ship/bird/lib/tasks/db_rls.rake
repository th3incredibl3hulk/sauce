# frozen_string_literal: true

require "socket"

# RLS operator runbook task.
#
# Disables row-level security on a single table as an emergency rollback.
# Runs as the connection's current role (configured by BIRD_DB_USER /
# BIRD_DB_PASSWORD). Disabling RLS requires the table owner role — in
# practice this means running with `BIRD_DB_USER=finch`.
#
# Usage:
#
#   DISABLE_TENANT_ISOLATION=1 BIRD_DB_USER=finch BIRD_DB_PASSWORD=finch \
#     bin/rails 'db:rls:disable[source_documents]'
#
# After the incident is resolved, re-enable by running the relevant
# migration's `up` method or applying the equivalent ALTER TABLE manually.
module Bird
  module Rls
    # Tables protected by Row-Level Security. Used by the emergency rollback
    # rake task to validate the caller-supplied table name. Namespaced here
    # (not top-level) to avoid colliding with the Hash constant of the same
    # name defined in spec/models/tenant_isolation_spec.rb.
    PROTECTED_TABLES = %w[
      source_documents
      source_extractions
      active_storage_blobs
      active_storage_attachments
      active_storage_postgresql_files
      active_storage_variant_records
    ].freeze
  end
end

namespace :db do
  namespace :rls do
    desc "Disable RLS on TABLE (emergency rollback). Run as BIRD_DB_USER=finch."
    task :disable, [ :table ] => :environment do |_, args|
      table = args[:table]
      raise ArgumentError, "table name required (usage: db:rls:disable[table_name])" if table.blank?

      unless Bird::Rls::PROTECTED_TABLES.include?(table)
        raise ArgumentError, "unknown table '#{table}'; allowed: #{Bird::Rls::PROTECTED_TABLES.join(', ')}"
      end

      unless ENV["DISABLE_TENANT_ISOLATION"] == "1"
        raise "Set DISABLE_TENANT_ISOLATION=1 to confirm you intend to disable tenant isolation on #{table}"
      end

      conn = ActiveRecord::Base.connection
      qualified = conn.quote_table_name(table)
      Rails.logger.warn("[RLS][EMERGENCY] Disabling RLS on #{table} by #{ENV.fetch('USER', 'unknown')}@#{Socket.gethostname}")
      conn.execute("ALTER TABLE #{qualified} DISABLE ROW LEVEL SECURITY")
      conn.execute("ALTER TABLE #{qualified} NO FORCE ROW LEVEL SECURITY")
      Rails.logger.warn("[RLS][EMERGENCY] RLS disabled on #{table} — re-enable after incident resolved")
      puts "RLS disabled on #{table}."
    end
  end
end
