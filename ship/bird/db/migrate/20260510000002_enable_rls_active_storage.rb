# frozen_string_literal: true

# Enable Row-Level Security on active_storage_attachments and
# active_storage_blobs, keyed on the session GUC `app.tenant_id` set
# per request by ApplicationController.
#
# Without this, a connection scoped to tenant B can read tenant A's blobs
# and file bytes via service_url.
class EnableRlsActiveStorage < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  def up
    safety_assured do
      # NULLIF(...,'')::uuid → NULL when the GUC is unset/empty, so the policy
      # fails closed (returns no rows / blocks writes) rather than raising
      # "invalid input syntax for type uuid".
      #
      # FORCE ROW LEVEL SECURITY applies the policy to all table owners. The
      # migration role must be BYPASSRLS (e.g. finch superuser); the application
      # role is subject to the policy.
      execute <<~SQL
        ALTER TABLE active_storage_attachments ENABLE ROW LEVEL SECURITY;
        ALTER TABLE active_storage_attachments FORCE ROW LEVEL SECURITY;
        CREATE POLICY tenant_isolation ON active_storage_attachments
          USING (tenant_id = NULLIF(current_setting('app.tenant_id', true), '')::uuid)
          WITH CHECK (tenant_id = NULLIF(current_setting('app.tenant_id', true), '')::uuid);

        ALTER TABLE active_storage_blobs ENABLE ROW LEVEL SECURITY;
        ALTER TABLE active_storage_blobs FORCE ROW LEVEL SECURITY;
        CREATE POLICY tenant_isolation ON active_storage_blobs
          USING (tenant_id = NULLIF(current_setting('app.tenant_id', true), '')::uuid)
          WITH CHECK (tenant_id = NULLIF(current_setting('app.tenant_id', true), '')::uuid);
      SQL
    end
  end

  def down
    safety_assured do
      execute <<~SQL
        DROP POLICY IF EXISTS tenant_isolation ON active_storage_blobs;
        ALTER TABLE active_storage_blobs NO FORCE ROW LEVEL SECURITY;
        ALTER TABLE active_storage_blobs DISABLE ROW LEVEL SECURITY;

        DROP POLICY IF EXISTS tenant_isolation ON active_storage_attachments;
        ALTER TABLE active_storage_attachments NO FORCE ROW LEVEL SECURITY;
        ALTER TABLE active_storage_attachments DISABLE ROW LEVEL SECURITY;
      SQL
    end
  end
end
