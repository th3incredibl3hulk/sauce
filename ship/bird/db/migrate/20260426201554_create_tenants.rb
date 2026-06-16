# frozen_string_literal: true

class CreateTenants < ActiveRecord::Migration[8.1]
  def change
    reversible do |dir|
      dir.up do
        enable_extension "pgcrypto" unless extension_enabled?("pgcrypto")
        enable_extension "citext"   unless extension_enabled?("citext")
      end
    end

    create_table :tenants, id: false do |t|
      t.column :id, :uuid, primary_key: true, null: false, default: -> { "gen_random_uuid()" }
      t.citext :slug, null: false
      t.text :name, null: false
      t.timestamps
    end

    add_index :tenants, :slug, unique: true
  end
end
