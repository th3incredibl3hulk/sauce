# frozen_string_literal: true

class CreateInvites < ActiveRecord::Migration[8.1]
  def up
    create_table :invites, id: false do |t|
      t.column :id, :uuid, primary_key: true, null: false, default: -> { "gen_random_uuid()" }
      t.references :tenant, type: :uuid, null: false,
                            foreign_key: { on_delete: :cascade },
                            index: false
      t.references :invited_by, type: :bigint, null: true,
                                foreign_key: { to_table: :accounts, on_delete: :nullify }
      t.citext   :email,        null: false
      t.string   :token_digest, null: false
      t.integer  :role,         null: false
      t.datetime :accepted_at,  null: true
      t.datetime :expires_at,   null: false
      t.timestamps
    end

    add_index :invites, :token_digest, unique: true
    add_index :invites, [ :tenant_id, :accepted_at ]
    add_index :invites, :expires_at
    add_index :invites, [ :tenant_id, :expires_at ], where: "accepted_at IS NULL", name: "index_invites_pending"
    add_index :invites, [ :tenant_id, :email ], unique: true, where: "accepted_at IS NULL", name: "index_invites_one_pending_per_email_per_tenant"

    safety_assured do
      execute <<~SQL
        ALTER TABLE invites ENABLE ROW LEVEL SECURITY;
        ALTER TABLE invites FORCE ROW LEVEL SECURITY;
        CREATE POLICY tenant_isolation ON invites
          USING (tenant_id = NULLIF(current_setting('app.tenant_id', true), '')::uuid)
          WITH CHECK (tenant_id = NULLIF(current_setting('app.tenant_id', true), '')::uuid);
      SQL
    end
  end

  def down
    safety_assured do
      execute <<~SQL
        DROP POLICY IF EXISTS tenant_isolation ON invites;
        ALTER TABLE invites NO FORCE ROW LEVEL SECURITY;
        ALTER TABLE invites DISABLE ROW LEVEL SECURITY;
      SQL
    end

    drop_table :invites
  end
end
