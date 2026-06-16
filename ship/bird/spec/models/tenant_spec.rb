# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Tenant model", type: :model do
  # Use a randomized slug so these specs don't collide with the persistent
  # `finch` tenant that `db:prepare` seeds before the suite runs.
  subject(:tenant) { Tenant.new(slug: unique_slug, name: "Test Tenant") }

  let(:unique_slug) { "tenant-#{SecureRandom.hex(4)}" }

  describe "ActiveRecord identity" do
    it "is defined as a constant" do
      expect(defined?(Tenant)).to eq("constant"),
        "Tenant model is not defined"
    end

    it "is an ApplicationRecord subclass" do
      expect(Tenant.ancestors).to include(ApplicationRecord)
    end

    it "uses a UUID primary key" do
      # The migration specifies id: :uuid. After schema load the column exists.
      expect(Tenant.column_for_attribute(:id).sql_type_metadata.sql_type).to match(/uuid/i)
    end
  end

  describe "validations" do
    context "with valid slug and name" do
      it "is valid" do
        expect(tenant).to be_valid
      end
    end

    context "with the slug attribute" do
      it "is required (validates presence)" do
        tenant.slug = ""
        expect(tenant).not_to be_valid
        expect(tenant.errors[:slug]).not_to be_empty
      end

      it "rejects nil slug" do
        tenant.slug = nil
        expect(tenant).not_to be_valid
        expect(tenant.errors[:slug]).not_to be_empty
      end

      it "validates uniqueness of slug (case-insensitive via citext)" do
        # Persist one record, then try a duplicate with different casing.
        slug = "uniq-#{SecureRandom.hex(4)}"
        Tenant.create!(slug: slug, name: "First", id: SecureRandom.uuid)
        duplicate = Tenant.new(slug: slug.upcase, name: "Second")
        expect(duplicate).not_to be_valid
        expect(duplicate.errors[:slug]).not_to be_empty
      end

      it "allows two tenants with different slugs" do
        Tenant.create!(slug: "alpha", name: "Alpha", id: SecureRandom.uuid)
        other = Tenant.new(slug: "beta", name: "Beta")
        expect(other.errors[:slug]).to be_empty
      end
    end

    context "with the name attribute" do
      it "is required (validates presence)" do
        tenant.name = ""
        expect(tenant).not_to be_valid
        expect(tenant.errors[:name]).not_to be_empty
      end

      it "rejects nil name" do
        tenant.name = nil
        expect(tenant).not_to be_valid
        expect(tenant.errors[:name]).not_to be_empty
      end

      it "is valid at exactly 200 characters" do
        tenant.name = "x" * 200
        expect(tenant).to be_valid
      end

      it "is invalid at 201 characters" do
        tenant.name = "x" * 201
        expect(tenant).not_to be_valid
        expect(tenant.errors[:name]).to include(
          "is too long (maximum is #{Tenant::MAX_NAME_LENGTH} characters)"
        )
      end
    end
  end

  describe "shoulda-matchers one-liners" do
    # Subject must carry valid attributes so the uniqueness matcher can persist
    # a baseline record (slug and name are NOT NULL at the DB level).
    subject { Tenant.new(slug: "shoulda-#{SecureRandom.hex(4)}", name: "Shoulda Tenant") }

    it { is_expected.to validate_presence_of(:slug) }
    it { is_expected.to validate_presence_of(:name).with_message("Workspace name is required") }
    it { is_expected.to validate_length_of(:name).is_at_most(Tenant::MAX_NAME_LENGTH) }
    it { is_expected.to validate_uniqueness_of(:slug).ignoring_case_sensitivity }
  end

  # ──────────────────────────────────────────────────────────────────────────
  # Slug format validation
  #
  # Regex: /\A[a-z0-9][a-z0-9-]{0,62}\z/
  # - Must start with a lowercase letter or digit
  # - May contain lowercase letters, digits, and hyphens
  # - Total length: 1–63 characters
  # ──────────────────────────────────────────────────────────────────────────
  describe "slug format" do
    context "with valid slugs (accepted)" do
      it "accepts 'acme' (letter-only slug)" do
        tenant.slug = "acme"
        expect(tenant).to be_valid
      end

      it "accepts 'foo-bar' (hyphen-separated)" do
        tenant.slug = "foo-bar"
        expect(tenant).to be_valid
      end

      it "accepts single-char slug 'a'" do
        tenant.slug = "a"
        expect(tenant).to be_valid
      end

      it "accepts 'abc-def-ghi' (multiple hyphen segments)" do
        tenant.slug = "abc-def-ghi"
        expect(tenant).to be_valid
      end

      it "accepts '123' (all digits)" do
        tenant.slug = "123"
        expect(tenant).to be_valid
      end

      it "accepts 'acme1' (letter+digit mix)" do
        tenant.slug = "acme1"
        expect(tenant).to be_valid
      end

      it "accepts a 63-char slug (at boundary)" do
        # 1 leading char + 62 trailing chars = 63 chars total
        tenant.slug = "a" + "b" * 62
        expect(tenant).to be_valid
      end
    end

    context "with invalid slugs (rejected)" do
      it "rejects empty string" do
        tenant.slug = ""
        expect(tenant).not_to be_valid
        expect(tenant.errors[:slug]).not_to be_empty
      end

      it "rejects '-foo' (leading hyphen)" do
        tenant.slug = "-foo"
        expect(tenant).not_to be_valid
        expect(tenant.errors[:slug]).not_to be_empty
      end

      it "rejects 'Foo' (uppercase letter)" do
        tenant.slug = "Foo"
        expect(tenant).not_to be_valid
        expect(tenant.errors[:slug]).not_to be_empty
      end

      it "rejects 'foo_bar' (underscore)" do
        tenant.slug = "foo_bar"
        expect(tenant).not_to be_valid
        expect(tenant.errors[:slug]).not_to be_empty
      end

      it "rejects a 64-char slug (just over boundary)" do
        # 1 leading char + 63 trailing chars = 64 chars total — exceeds /\A[a-z0-9][a-z0-9-]{0,62}\z/
        tenant.slug = "a" + "b" * 63
        expect(tenant).not_to be_valid
        expect(tenant.errors[:slug]).not_to be_empty
      end

      it "rejects 'foo bar' (space in slug)" do
        tenant.slug = "foo bar"
        expect(tenant).not_to be_valid
        expect(tenant.errors[:slug]).not_to be_empty
      end

      it "rejects 'foo.bar' (dot in slug)" do
        tenant.slug = "foo.bar"
        expect(tenant).not_to be_valid
        expect(tenant.errors[:slug]).not_to be_empty
      end
    end

    context "with edge-case slugs accepted by the v0 regex (intentional — see follow-up bead to tighten)" do
      it "accepts trailing hyphen 'foo-'" do
        tenant.slug = "foo-"
        expect(tenant).to be_valid
      end

      it "accepts consecutive hyphens 'a--b'" do
        tenant.slug = "a--b"
        expect(tenant).to be_valid
      end

      it "accepts 'acme-'" do
        tenant.slug = "acme-"
        expect(tenant).to be_valid
      end

      it "accepts single-char-then-hyphen 'a-'" do
        tenant.slug = "a-"
        expect(tenant).to be_valid
      end
    end
  end

  # ──────────────────────────────────────────────────────────────────────────
  # ADR-005: Tenant has many Accounts
  # ──────────────────────────────────────────────────────────────────────────
  describe "accounts association" do
    it { is_expected.to have_many(:accounts) }

    it "reflects on :accounts as a has_many association pointing at Account" do
      reflection = Tenant.reflect_on_association(:accounts)
      expect(reflection).not_to be_nil
      expect(reflection.macro).to eq(:has_many)
      expect(reflection.klass).to eq(Account)
    end

    it "returns accounts that were created scoped to this tenant" do
      tenant = Tenant.create!(
        id: SecureRandom.uuid, slug: "ten-#{SecureRandom.hex(4)}", name: "Ten"
      )
      account = ActsAsTenant.with_tenant(tenant) do
        Account.create!(
          email: "ten-#{SecureRandom.hex(4)}@finch.local",
          status: :verified
        ).tap { |a| a.set_password("pw-#{SecureRandom.hex(8)}") }.tap(&:save!)
      end
      # `tenant.accounts` triggers an Account scope query — which acts_as_tenant
      # requires a current_tenant for. Wrap the load so the spec runs under
      # `require_tenant=true` (production-correct guard).
      ActsAsTenant.with_tenant(tenant) do
        expect(tenant.accounts).to include(account)
      end
    end

    it "scopes #accounts so a tenant only sees its own accounts" do
      a_tenant = Tenant.create!(
        id: SecureRandom.uuid, slug: "a-#{SecureRandom.hex(4)}", name: "A"
      )
      b_tenant = Tenant.create!(
        id: SecureRandom.uuid, slug: "b-#{SecureRandom.hex(4)}", name: "B"
      )
      a_account = ActsAsTenant.with_tenant(a_tenant) do
        Account.create!(email: "a-#{SecureRandom.hex(4)}@finch.local", status: :verified) do |acct|
          acct.set_password("pw-#{SecureRandom.hex(8)}")
        end
      end
      b_account = ActsAsTenant.with_tenant(b_tenant) do
        Account.create!(email: "b-#{SecureRandom.hex(4)}@finch.local", status: :verified) do |acct|
          acct.set_password("pw-#{SecureRandom.hex(8)}")
        end
      end

      # Each `tenant.accounts` load is an Account scope query — acts_as_tenant
      # needs a current_tenant. Use `without_tenant` so the relation evaluates
      # purely on the tenant_id FK (which is the contract this spec actually
      # asserts: cross-tenant isolation via the FK, not via implicit scoping).
      ActsAsTenant.without_tenant do
        expect(a_tenant.accounts).to include(a_account)
        expect(a_tenant.accounts).not_to include(b_account)
        expect(b_tenant.accounts).to include(b_account)
        expect(b_tenant.accounts).not_to include(a_account)
      end
    end
  end
end
