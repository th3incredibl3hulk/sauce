class AddTenantToAccounts < ActiveRecord::Migration[8.1]
  def up
    add_column :accounts, :tenant_id, :uuid, null: true
    add_column :accounts, :role, :integer, null: false, default: 1

    # Backfill all existing rows with the finch tenant UUID.
    # tenant_id is nullable here so no FK violation during backfill.
    # Wrapped in safety_assured because strong_migrations cannot introspect
    # raw execute calls; this is a one-shot UPDATE on a table whose row
    # count is bounded (operator + a handful of demo users).
    #
    # Skip the backfill entirely when the table has no rows (fresh DB,
    # `db:migrate` against an empty test/CI DB): there's nothing to update
    # and the finch tenant may not be seeded yet.
    safety_assured do
      next if execute("SELECT COUNT(*) FROM accounts").first["count"].to_i.zero?

      result = connection.execute("SELECT id FROM tenants WHERE slug = 'finch' LIMIT 1").first
      raise "finch tenant not found — run seeds first (rails db:seed)" unless result
      tenant_id = result["id"]

      # `sanitize_sql_array` is private on ActiveRecord::Base; reach in via
      # `connection.quote` which is the public API available inside migrations.
      quoted = connection.quote(tenant_id)
      execute "UPDATE accounts SET tenant_id = #{quoted} WHERE tenant_id IS NULL"

      # Operator role backfill — `add_column ... default: 1` stamps every existing
      # row with role=1 (member). The seed only sets admin on CREATE, so a pre-existing
      # operator row would silently lose admin. WHERE role = 1 makes this idempotent
      # and safe to re-run.
      execute "UPDATE accounts SET role = 0 WHERE email = 'operator@finch.local' AND role = 1"
    end
  end

  # WARNING: rollback is destructive and irreversible — drops role and tenant_id columns
  # and permanently discards all tenant association data for existing accounts.
  def down
    remove_column :accounts, :role
    remove_column :accounts, :tenant_id
  end
end
