# frozen_string_literal: true

# Enable Row-Level Security on source_extractions, keyed on the
# session GUC `app.tenant_id` set per request by ApplicationController.
class EnableRlsSourceExtractions < ActiveRecord::Migration[8.1]
  def up
    safety_assured do
      # NULLIF(...,'')::uuid → NULL when GUC is unset/empty, so the policy
      # fails closed (returns no rows / blocks writes) rather than raising
      # "invalid input syntax for type uuid".
      #
      # FORCE ROW LEVEL SECURITY applies the policy to all table owners (including
      # superusers). However, migrations run as a BYPASSRLS role (finch superuser)
      # and are not affected by FORCE RLS. The table owner must be a BYPASSRLS role
      # for the application to read/write normally. This migration must be run by a
      # BYPASSRLS role (e.g., finch superuser); a non-BYPASSRLS migration_username
      # will be blocked by this policy.
      execute <<~SQL
        ALTER TABLE source_extractions ENABLE ROW LEVEL SECURITY;
        ALTER TABLE source_extractions FORCE ROW LEVEL SECURITY;
        CREATE POLICY tenant_isolation ON source_extractions
          USING (tenant_id = NULLIF(current_setting('app.tenant_id', true), '')::uuid)
          WITH CHECK (tenant_id = NULLIF(current_setting('app.tenant_id', true), '')::uuid);
      SQL
    end
  end

  def down
    safety_assured do
      execute <<~SQL
        DROP POLICY IF EXISTS tenant_isolation ON source_extractions;
        ALTER TABLE source_extractions NO FORCE ROW LEVEL SECURITY;
        ALTER TABLE source_extractions DISABLE ROW LEVEL SECURITY;
      SQL
    end
  end
end
