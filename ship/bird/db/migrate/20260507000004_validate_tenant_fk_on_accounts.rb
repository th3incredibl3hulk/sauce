class ValidateTenantFkOnAccounts < ActiveRecord::Migration[8.1]
  # Runs in its own transaction, separate from migration 000002.
  # VALIDATE CONSTRAINT acquires ShareUpdateExclusiveLock (allows reads/writes)
  # rather than AccessExclusiveLock (blocks all). This is the correct NOT VALID
  # pattern: ADD CONSTRAINT NOT VALID in one transaction, VALIDATE CONSTRAINT in
  # a second transaction so the row scan never holds an exclusive lock.
  def up
    safety_assured do
      execute "ALTER TABLE accounts VALIDATE CONSTRAINT fk_accounts_tenant_id"
    end
  end

  def down
    # No-op: removing the validated state is not meaningful; drop the
    # constraint itself via migration 000002's down method if needed.
  end
end
