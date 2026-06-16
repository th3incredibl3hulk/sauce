# DEPLOY ORDER: Run this migration BEFORE deploying the new Bird code.
# The new RodauthBrowser config references account_remember_keys and
# account_verification_keys at boot time. Deploying code first causes
# PG::UndefinedTable on /login and crashes the auth middleware.
#
# Safe sequence: 1) deploy migration  2) deploy Bird code

class CreateRodauthRememberVerifyAccount < ActiveRecord::Migration[8.1]
  def change
    # Used by the remember me feature
    create_table :account_remember_keys, id: false do |t|
      t.bigint :id, primary_key: true
      t.foreign_key :accounts, column: :id
      t.string :key, null: false
      t.datetime :deadline, null: false
    end

    # Used by the account verification feature
    create_table :account_verification_keys, id: false do |t|
      t.bigint :id, primary_key: true
      t.foreign_key :accounts, column: :id
      t.string :key, null: false
      t.datetime :requested_at, null: false, default: -> { "CURRENT_TIMESTAMP" }
      t.datetime :email_last_sent, null: false, default: -> { "CURRENT_TIMESTAMP" }
    end
  end
end
