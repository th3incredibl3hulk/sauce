# frozen_string_literal: true

require "rails_helper"

# Tenants::Provision service spec.
#
# Public API:
#   Tenants::Provision.new(name:, slug:, admin_email:, admin_password:).call
#
# Returns:
#   Data.define(:tenant, :account, :created_tenant, :created_admin)
#
# All examples run inside ActsAsTenant.without_tenant per spec/tasks/db_seed_spec.rb:19
# pattern — the service manages its own with_tenant context internally.
RSpec.describe "Tenants::Provision", type: :service do
  # Unique-per-run values so parallel test runs and re-runs don't collide.
  let(:name)           { "Acme Corp #{SecureRandom.hex(4)}" }
  let(:slug)           { "acme-#{SecureRandom.hex(4)}" }
  let(:admin_email)    { "admin-#{SecureRandom.hex(4)}@acme.test" }
  let(:admin_password) { "twelve-chars!!" }

  def provision(**overrides)
    params = { name: name, slug: slug, admin_email: admin_email, admin_password: admin_password }
    Tenants::Provision.new(**params.merge(overrides)).call
  end

  around do |example|
    ActsAsTenant.without_tenant { example.run }
  end

  # ──────────────────────────────────────────────────────────────────────────
  # Happy path — tenant new, admin new
  # ──────────────────────────────────────────────────────────────────────────
  describe "happy path — both tenant and admin are new" do
    subject(:result) { provision }

    it "returns a result that responds to :tenant, :account, :created_tenant, :created_admin" do
      expect(result).to respond_to(:tenant, :account, :created_tenant, :created_admin)
    end

    it "returns created_tenant == true" do
      expect(result.created_tenant).to be(true)
    end

    it "returns created_admin == true" do
      expect(result.created_admin).to be(true)
    end

    it "persists a Tenant with the given slug" do
      expect(result.tenant).to be_a(Tenant)
      expect(result.tenant).to be_persisted
      expect(result.tenant.slug).to eq(slug)
    end

    it "persists a Tenant with the given name" do
      expect(result.tenant.name).to eq(name)
    end

    it "persists an Account with the given email" do
      expect(result.account).to be_a(Account)
      expect(result.account).to be_persisted
      expect(result.account.email).to eq(admin_email)
    end

    it "sets account.tenant_id == tenant.id (auto-stamp landmine guard)" do
      expect(result.account.tenant_id).to eq(result.tenant.id)
    end

    it "sets account.role == 'admin'" do
      expect(result.account.role).to eq("admin")
    end

    it "sets account.status == 'verified'" do
      expect(result.account.status).to eq("verified")
    end

    it "sets password_hash on the created admin account (rodauth wrote a hash)" do
      expect(result.account.password_hash).to be_present
    end

    it "creates exactly one tenant row" do
      expect { result }.to change { Tenant.where(slug: slug).count }.from(0).to(1)
    end

    it "creates exactly one account row" do
      expect { result }.to change { Account.where(email: admin_email).count }.from(0).to(1)
    end
  end

  # ──────────────────────────────────────────────────────────────────────────
  # Idempotency — existed tenant + existed admin
  # ──────────────────────────────────────────────────────────────────────────
  describe "idempotency — tenant exists and admin email exists" do
    subject(:result) { provision }

    before { provision }


    it "returns created_tenant == false" do
      expect(result.created_tenant).to be(false)
    end

    it "returns created_admin == false" do
      expect(result.created_admin).to be(false)
    end

    it "does not create a second Tenant row" do
      expect { result }.not_to change { Tenant.where(slug: slug).count }
    end

    it "does not create a second Account row" do
      expect { result }.not_to change { Account.where(email: admin_email).count }
    end

    it "returns the existing tenant" do
      first = Tenant.where(slug: slug).first
      expect(result.tenant.id).to eq(first.id)
    end

    it "returns the existing account" do
      first = Account.where(email: admin_email).first
      expect(result.account.id).to eq(first.id)
    end
  end

  # ──────────────────────────────────────────────────────────────────────────
  # Partial state — existed tenant + new admin
  # ──────────────────────────────────────────────────────────────────────────
  describe "partial state — tenant exists but admin email is new" do
    subject(:result) { provision(admin_email: second_email) }

    let(:second_email) { "other-admin-#{SecureRandom.hex(4)}@acme.test" }

    before { provision }


    it "returns created_tenant == false" do
      expect(result.created_tenant).to be(false)
    end

    it "returns created_admin == true" do
      expect(result.created_admin).to be(true)
    end

    it "does not create a new Tenant row" do
      expect { result }.not_to change { Tenant.where(slug: slug).count }
    end

    it "creates exactly one new Account row for the second email" do
      expect { result }.to change { Account.where(email: second_email).count }.from(0).to(1)
    end

    it "sets new admin's tenant_id to the existing tenant's id" do
      existing_tenant_id = Tenant.where(slug: slug).first.id
      expect(result.account.tenant_id).to eq(existing_tenant_id)
    end

    it "sets new admin's role to 'admin'" do
      expect(result.account.role).to eq("admin")
    end

    it "sets new admin's status to 'verified'" do
      expect(result.account.status).to eq("verified")
    end
  end

  # ──────────────────────────────────────────────────────────────────────────
  # Validation gates — invalid inputs must not write any rows
  # ──────────────────────────────────────────────────────────────────────────
  describe "invalid slug raises and writes nothing" do
    it "raises ActiveRecord::RecordInvalid" do
      expect {
        provision(slug: "BAD_SLUG")
      }.to raise_error(ActiveRecord::RecordInvalid)
    end

    it "does not create any Tenant row" do
      expect {
        provision(slug: "BAD_SLUG") rescue nil
      }.not_to change { Tenant.where(slug: "BAD_SLUG").count }
    end

    it "does not create any Account row" do
      expect {
        provision(slug: "BAD_SLUG") rescue nil
      }.not_to change { Account.where(email: admin_email).count }
    end
  end

  describe "invalid email raises and writes nothing" do
    it "raises ActiveRecord::RecordInvalid" do
      expect {
        provision(admin_email: "not-an-email")
      }.to raise_error(ActiveRecord::RecordInvalid)
    end

    it "does not create any Tenant row" do
      expect {
        provision(admin_email: "not-an-email") rescue nil
      }.not_to change(Tenant, :count)
    end

    it "does not create any Account row" do
      expect {
        provision(admin_email: "not-an-email") rescue nil
      }.not_to change(Account, :count)
    end
  end

  describe "password shorter than 12 characters raises and writes nothing" do
    it "raises ActiveRecord::RecordInvalid" do
      expect {
        provision(admin_password: "short")
      }.to raise_error(ActiveRecord::RecordInvalid)
    end

    it "does not create any Tenant row" do
      expect {
        provision(admin_password: "short") rescue nil
      }.not_to change(Tenant, :count)
    end

    it "does not create any Account row" do
      expect {
        provision(admin_password: "short") rescue nil
      }.not_to change(Account, :count)
    end
  end

  describe "blank name raises and writes nothing" do
    it "raises ActiveRecord::RecordInvalid" do
      expect {
        provision(name: "")
      }.to raise_error(ActiveRecord::RecordInvalid)
    end

    it "does not create any Tenant row" do
      expect {
        provision(name: "") rescue nil
      }.not_to change { Tenant.where(slug: slug).count }
    end

    it "does not create any Account row" do
      expect {
        provision(name: "") rescue nil
      }.not_to change { Account.where(email: admin_email).count }
    end
  end

  # ──────────────────────────────────────────────────────────────────────────
  # Cross-tenant email collision — must raise RecordInvalid with clear message
  # (was: raised RecordNotUnique; updated in sauce-qome to raise RecordInvalid
  # so the rake task's existing rescue catches it cleanly)
  # ──────────────────────────────────────────────────────────────────────────
  context "when admin_email is globally taken by an account in another tenant" do
    let(:other_tenant) { Tenant.create!(name: "Other", slug: "other-#{SecureRandom.hex(4)}") }
    let(:taken_email)  { "taken-#{SecureRandom.hex(4)}@example.com" }
    let(:new_slug)     { "newco-#{SecureRandom.hex(4)}" }

    before do
      ActsAsTenant.with_tenant(other_tenant) do
        acct = Account.new(email: taken_email, role: :admin, status: :verified)
        acct.password = "twelve-chars!!"
        acct.save!
      end
    end

    it "raises ActiveRecord::RecordInvalid (not RecordNotUnique)" do
      expect {
        Tenants::Provision.new(
          name: "NewCo",
          slug: new_slug,
          admin_email: taken_email,
          admin_password: "twelve-chars!!"
        ).call
      }.to raise_error(ActiveRecord::RecordInvalid)
    end

    it "raises with a message mentioning 'another tenant'" do
      expect {
        Tenants::Provision.new(
          name: "NewCo",
          slug: new_slug,
          admin_email: taken_email,
          admin_password: "twelve-chars!!"
        ).call
      }.to raise_error(ActiveRecord::RecordInvalid, /another tenant/i)
    end

    it "does NOT create the new tenant row" do
      Tenants::Provision.new(
        name: "NewCo",
        slug: new_slug,
        admin_email: taken_email,
        admin_password: "twelve-chars!!"
      ).call rescue nil
      expect(Tenant.where(slug: new_slug).count).to eq(0)
    end
  end

  # ──────────────────────────────────────────────────────────────────────────
  # Role/status guard on the existing-admin branch
  # ──────────────────────────────────────────────────────────────────────────
  context "when admin_email exists in the target tenant but with wrong role or status" do
    let(:target_tenant) { Tenant.create!(name: "Target #{SecureRandom.hex(4)}", slug: slug) }

    def build_account(role:, status:)
      ActsAsTenant.with_tenant(target_tenant) do
        acct = Account.new(email: admin_email, role: role, status: status)
        acct.password = "twelve-chars!!"
        acct.save!
      end
    end

    context "when account has role :member (not :admin)" do
      before { build_account(role: :member, status: :verified) }

      it "raises ActiveRecord::RecordInvalid" do
        expect { provision }.to raise_error(ActiveRecord::RecordInvalid)
      end

      it "raises with a message mentioning role" do
        expect { provision }.to raise_error(ActiveRecord::RecordInvalid, /role/i)
      end

      it "does not create a second account row" do
        expect {
          provision rescue nil
        }.not_to change { Account.where(email: admin_email).count }
      end
    end

    context "when account has status :closed" do
      before { build_account(role: :admin, status: :closed) }

      it "raises ActiveRecord::RecordInvalid" do
        expect { provision }.to raise_error(ActiveRecord::RecordInvalid)
      end

      it "raises with a message mentioning closed or status" do
        expect { provision }.to raise_error(ActiveRecord::RecordInvalid, /closed|status/i)
      end

      it "does not create a second account row" do
        expect {
          provision rescue nil
        }.not_to change { Account.where(email: admin_email).count }
      end
    end

    context "when account has status :unverified" do
      before { build_account(role: :admin, status: :unverified) }

      it "raises ActiveRecord::RecordInvalid" do
        expect { provision }.to raise_error(ActiveRecord::RecordInvalid)
      end

      it "raises with a message mentioning unverified or status" do
        expect { provision }.to raise_error(ActiveRecord::RecordInvalid, /unverified|status/i)
      end

      it "does not create a second account row" do
        expect {
          provision rescue nil
        }.not_to change { Account.where(email: admin_email).count }
      end
    end

    context "when account is :admin and :verified (happy idempotent path)" do
      before { build_account(role: :admin, status: :verified) }

      it "returns created_admin == false without raising" do
        result = provision
        expect(result.created_admin).to be(false)
      end

      it "does not create a second account row" do
        expect {
          provision
        }.not_to change { Account.where(email: admin_email).count }
      end
    end
  end

  # ──────────────────────────────────────────────────────────────────────────
  # Input normalization — slug and email must be stripped and downcased
  # ──────────────────────────────────────────────────────────────────────────
  describe "input normalization" do
    it "accepts a whitespace-padded slug and stores it stripped/downcased" do
      result = provision(slug: "  Acme-Norm-#{SecureRandom.hex(4)}  ")
      expect(result.tenant.slug).to eq(result.tenant.slug.strip.downcase)
      expect(result.created_tenant).to be(true)
    end

    it "normalizes a mixed-case email to all-lowercase" do
      mixed = "Admin-#{SecureRandom.hex(4)}@Example.COM"
      result = provision(admin_email: mixed)
      expect(result.account.email).to eq(mixed.downcase)
    end

    it "treats slug 'acme' and ' Acme ' as the same tenant (normalization + dedup)" do
      base = "dedup-#{SecureRandom.hex(4)}"
      result1 = provision(slug: base)
      result2 = provision(slug: "  #{base.capitalize}  ")
      expect(result2.created_tenant).to be(false)
      expect(result2.tenant.id).to eq(result1.tenant.id)
    end
  end

  # ──────────────────────────────────────────────────────────────────────────
  # Result struct usability outside with_tenant scope
  # These specs are defensive: they assert that result.account attributes are
  # frozen onto the returned struct (not live queries requiring with_tenant),
  # AND that they reflect normalized values.
  # ──────────────────────────────────────────────────────────────────────────
  describe "result struct is self-contained outside with_tenant scope" do
    subject(:result) { provision(admin_email: mixed_email, slug: padded_slug) }

    let(:mixed_email)  { "ADMIN-#{SecureRandom.hex(4)}@Example.COM" }
    let(:padded_slug)  { "  struct-#{SecureRandom.hex(4)}  " }


    it "result.account.email returns the normalized (downcased) email without re-entering with_tenant" do
      # Normalization must happen inside the service so the stored value is downcased.
      # This test fails today because: (a) normalization is not implemented so the
      # stored email is the mixed-case original, AND (b) the slug is invalid without stripping.
      expect(result.account.email).to eq(mixed_email.downcase)
    end

    it "result.account.tenant_id matches result.tenant.id without re-entering with_tenant" do
      expect(result.account.tenant_id).to eq(result.tenant.id)
    end

    it "result.account.role is 'admin' without re-entering with_tenant" do
      expect(result.account.role).to eq("admin")
    end
  end
end
