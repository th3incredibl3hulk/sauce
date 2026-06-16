class AddTenantConstraintToAccounts < ActiveRecord::Migration[8.1]
  # Wrapped in safety_assured: migration A backfilled all existing rows with
  # the finch tenant UUID, and accounts is small (operator + a handful of
  # demo users) in every environment that has run migrations to date. The
  # locking concerns strong_migrations guards against don't apply at this
  # scale, and ADR-005 requires NOT NULL + FK as the next step.
  #
  # Safety notes:
  #   - NOT NULL constraint set, then index added before the FK so
  #     lookups/cascades don't full-scan.
  #   - FK added NOT VALID; VALIDATE CONSTRAINT moved to migration 000004
  #     so it runs in its own transaction with only ShareUpdateExclusiveLock.
  #     Keeping both in the same transaction would negate the NOT VALID
  #     benefit — VALIDATE would still hold AccessExclusiveLock for the scan.
  #   - explicit up/down so rollback is unambiguous.
  def up
    safety_assured do
      change_column_null :accounts, :tenant_id, false

      # Lock note: CREATE INDEX (non-concurrent) holds AccessExclusiveLock for
      # the index build. Acceptable here: accounts is bounded to operator +
      # demo users; see migration header.
      #
      # DO NOT COPY this pattern to future tenant-scoping migrations on tables
      # that may be populated post-open-signup (BIRD_OPEN_SIGNUP=1, see
      # rodauth_browser.rb open-signup TODO). For populated tables, use:
      #   disable_ddl_transaction!  (at the top of the migration class)
      #   add_index :table, :col, algorithm: :concurrently
      add_index :accounts, :tenant_id

      execute <<~SQL
        ALTER TABLE accounts
          ADD CONSTRAINT fk_accounts_tenant_id
          FOREIGN KEY (tenant_id) REFERENCES tenants(id)
          NOT VALID
      SQL
    end
  end

  def down
    safety_assured do
      execute "ALTER TABLE accounts DROP CONSTRAINT IF EXISTS fk_accounts_tenant_id"

      remove_index :accounts, :tenant_id, if_exists: true

      change_column_null :accounts, :tenant_id, true
    end
  end
end
