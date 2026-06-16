# frozen_string_literal: true

require "rails_helper"

# Migration contract for rodauth-browser tables.
# Verifies that the migration adds the tables required by enabled features:
#   - :remember          → account_remember_keys (id, key, deadline)
#   - :verify_account    → account_verification_keys (id, key, requested_at, email_last_sent)
RSpec.describe "auth migration (account_remember_keys + account_verification_keys)", type: :model do
  let(:conn) { ActiveRecord::Base.connection }

  describe "account_remember_keys table" do
    it "exists" do
      expect(conn.table_exists?(:account_remember_keys)).to be(true)
    end

    it "has an id column referencing accounts" do
      expect(conn.column_exists?(:account_remember_keys, :id)).to be(true)
    end

    it "has a string key column" do
      expect(conn.column_exists?(:account_remember_keys, :key)).to be(true)
    end

    it "has a deadline timestamp column" do
      expect(conn.column_exists?(:account_remember_keys, :deadline)).to be(true)
    end
  end

  describe "account_verification_keys table" do
    it "exists" do
      expect(conn.table_exists?(:account_verification_keys)).to be(true)
    end

    it "has an id column referencing accounts" do
      expect(conn.column_exists?(:account_verification_keys, :id)).to be(true)
    end

    it "has a string key column" do
      expect(conn.column_exists?(:account_verification_keys, :key)).to be(true)
    end

    it "has a requested_at timestamp column" do
      expect(conn.column_exists?(:account_verification_keys, :requested_at)).to be(true)
    end

    it "has an email_last_sent timestamp column" do
      expect(conn.column_exists?(:account_verification_keys, :email_last_sent)).to be(true)
    end
  end

  # mutation-guard: catches dropping NOT NULL on the `key` column. Rodauth
  # treats key as the cookie's verification token; a NULL key would silently
  # auth-bypass any client that presents a NULL token via session forgery.
  describe "NOT NULL constraints" do
    it "account_remember_keys.key is NOT NULL" do
      col = conn.columns(:account_remember_keys).find { |c| c.name == "key" }
      expect(col.null).to be(false), "expected account_remember_keys.key NOT NULL"
    end

    it "account_remember_keys.deadline is NOT NULL" do
      col = conn.columns(:account_remember_keys).find { |c| c.name == "deadline" }
      expect(col.null).to be(false), "expected account_remember_keys.deadline NOT NULL"
    end

    it "account_verification_keys.key is NOT NULL" do
      col = conn.columns(:account_verification_keys).find { |c| c.name == "key" }
      expect(col.null).to be(false), "expected account_verification_keys.key NOT NULL"
    end
  end

  # mutation-guard: catches dropping the foreign key on accounts. Without the
  # FK an orphan remember/verification row could survive an account delete
  # and leak across re-issued account ids.
  describe "foreign key to accounts" do
    it "account_remember_keys.id references accounts" do
      fk = conn.foreign_keys(:account_remember_keys).find { |f| f.to_table == "accounts" }
      expect(fk).not_to be_nil, "expected an FK from account_remember_keys to accounts"
    end

    it "account_verification_keys.id references accounts" do
      fk = conn.foreign_keys(:account_verification_keys).find { |f| f.to_table == "accounts" }
      expect(fk).not_to be_nil, "expected an FK from account_verification_keys to accounts"
    end
  end
end
