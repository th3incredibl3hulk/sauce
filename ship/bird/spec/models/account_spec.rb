# frozen_string_literal: true

require "rails_helper"

# Pins the status enum integers — rodauth relies on these exact values:
# unverified=1, verified=2, closed=3.
RSpec.describe Account, type: :model do
  describe "ActiveRecord identity" do
    it "is an ApplicationRecord subclass" do
      expect(described_class.ancestors).to include(ApplicationRecord)
    end
  end

  describe "status enum" do
    it "exposes :unverified" do
      expect(described_class.statuses).to include("unverified" => 1)
    end

    it "exposes :verified" do
      expect(described_class.statuses).to include("verified" => 2)
    end

    it "exposes :closed" do
      expect(described_class.statuses).to include("closed" => 3)
    end

    it "has exactly 3 status values (no orphans, no extras)" do
      expect(described_class.statuses.keys).to contain_exactly("unverified", "verified", "closed")
    end
  end

  describe "set_password (rodauth-rails model mixin)" do
    include FinchTenantSetup

    it "responds to set_password" do
      expect(described_class.new).to respond_to(:set_password)
    end

    it "set_password sets a password_hash that authenticates with the same plaintext" do
      tenant = Tenant.find_by!(slug: "finch")
      account = ActsAsTenant.with_tenant(tenant) do
        described_class.new(email: "auth-#{SecureRandom.hex(4)}@finch.local", status: :verified)
      end
      account.set_password("first-password")
      ActsAsTenant.with_tenant(tenant) { account.save! }
      # Rodauth's password_hash column is set; the value is non-blank.
      expect(account.reload.password_hash.to_s).not_to be_empty
    end
  end

  # ──────────────────────────────────────────────────────────────────────────
  # ADR-005: Account ↔ Tenant migration
  # An Account belongs to a Tenant; the role enum pins the integers so future
  # migrations and other services can rely on the on-disk encoding.
  # ──────────────────────────────────────────────────────────────────────────
  describe "tenant association" do
    include FinchTenantSetup

    # `belong_to(:tenant)` with the default `required: true` matcher tries to
    # nil out the association and expect a presence error — but acts_as_tenant
    # auto-stamps tenant_id back to the current_tenant on validation, so the
    # matcher never sees the nil-tenant_id state it's trying to assert. Same
    # for shoulda's `validate_presence_of(:tenant_id)`. Pin the contract
    # directly: a belongs_to reflection AND the validator's existence.
    it "declares a belongs_to :tenant reflection" do
      reflection = described_class.reflect_on_association(:tenant)
      expect(reflection).not_to be_nil
      expect(reflection.macro).to eq(:belongs_to)
    end

    it "declares a presence validator on :tenant_id" do
      validator = described_class.validators_on(:tenant_id).find do |v|
        v.is_a?(ActiveRecord::Validations::PresenceValidator)
      end
      expect(validator).not_to be_nil,
        "expected Account to declare `validates :tenant_id, presence: true`"
    end

    it "exposes #tenant returning a Tenant instance" do
      tenant = Tenant.find_by!(slug: "finch")
      account = ActsAsTenant.with_tenant(tenant) do
        described_class.create!(
          email: "acct-#{SecureRandom.hex(4)}@finch.local",
          status: :verified
        ).tap { |a| a.set_password("pw-#{SecureRandom.hex(8)}") }.tap(&:save!)
      end
      expect(account.reload.tenant).to be_a(Tenant)
      expect(account.reload.tenant.slug).to eq("finch")
    end

    it "persists tenant_id matching the with_tenant block's tenant" do
      tenant = Tenant.find_by!(slug: "finch")
      account = ActsAsTenant.with_tenant(tenant) do
        described_class.create!(
          email: "acct-#{SecureRandom.hex(4)}@finch.local",
          status: :verified
        ).tap { |a| a.set_password("pw-#{SecureRandom.hex(8)}") }.tap(&:save!)
      end
      expect(account.reload.tenant_id).to eq(tenant.id)
    end
  end

  describe "acts_as_tenant configuration" do
    it "is configured as a multi-tenant model via acts_as_tenant" do
      # acts_as_tenant injects scoped_by_tenant? on the class.
      expect(described_class).to respond_to(:scoped_by_tenant?)
      expect(described_class.scoped_by_tenant?).to be(true)
    end

    it "scopes the tenant association to the :tenant reflection" do
      reflection = described_class.reflect_on_association(:tenant)
      expect(reflection).not_to be_nil
      expect(reflection.macro).to eq(:belongs_to)
      expect(reflection.klass).to eq(Tenant)
    end
  end

  describe "role enum" do
    # `Account.new` triggers acts_as_tenant's NoTenantSet guard
    # (require_tenant=true is on in every env) — wrap each example in the
    # finch tenant so the constructor-level enum assertions can run.
    include FinchTenantSetup

    it "exposes :admin pinned to integer 0" do
      expect(described_class.roles).to include("admin" => 0)
    end

    it "exposes :member pinned to integer 1" do
      expect(described_class.roles).to include("member" => 1)
    end

    it "has exactly 2 role values (no orphans, no extras)" do
      expect(described_class.roles.keys).to contain_exactly("admin", "member")
    end

    it "defaults newly-built accounts to :member" do
      expect(described_class.new.role).to eq("member")
    end

    it "defaults role to :member" do
      expect(described_class.new).to be_member
    end

    it "permits assigning :admin via the enum" do
      account = described_class.new(role: :admin)
      expect(account.role).to eq("admin")
    end

    it "rejects an unknown role value" do
      expect { described_class.new(role: :superadmin) }.to raise_error(ArgumentError)
    end
  end

  # ──────────────────────────────────────────────────────────────────────────
  # TenantIsolation: explicit tenant_id MUST NOT be silently overwritten.
  #
  # acts_as_tenant installs a `before_validation` that overwrites the row's
  # tenant_id with `ActsAsTenant.current_tenant.id`. That is correct for the
  # common path (caller never sets tenant_id), but it silently corrupts the
  # uncommon path (caller deliberately set a different tenant_id) — the row
  # ends up under the WRONG tenant with no error raised. Cross-tenant write
  # leakage is a security boundary; the model must defend it loudly.
  #
  # Acceptable behaviors GREEN may pick from:
  #   1. Raise (e.g. ActsAsTenant::Errors::TenantIsImmutable, or a custom
  #      cross-tenant error) when current_tenant != explicit tenant_id.
  #   2. Persist the EXPLICIT tenant_id (caller's intent wins; do not silently
  #      rewrite it to the current tenant).
  #
  # The one outcome we will NOT accept: silently saving with current_tenant.id
  # when the caller passed a different tenant_id. That is the bug.
  # ──────────────────────────────────────────────────────────────────────────
  describe "explicit tenant_id when ActsAsTenant.current_tenant differs" do
    include FinchTenantSetup

    it "does NOT silently overwrite explicit tenant_id with the current tenant" do
      tenant_a = Tenant.find_by!(slug: Tenant::FINCH_SLUG)
      tenant_b = Tenant.create!(
        id:   SecureRandom.uuid,
        slug: "other-#{SecureRandom.hex(4)}",
        name: "Other"
      )

      attempt = lambda do
        ActsAsTenant.with_tenant(tenant_a) do
          account = described_class.new(
            email:     "cross-#{SecureRandom.hex(4)}@finch.local",
            tenant_id: tenant_b.id,
            status:    :verified
          )
          account.set_password("pw-#{SecureRandom.hex(8)}")
          account.save!
          account
        end
      end

      # Either the save raises (defensive failure), or it succeeds while
      # honoring the caller's explicit tenant_id. The forbidden outcome is
      # silent rewrite to tenant_a.
      begin
        account = attempt.call
        expect(account.reload.tenant_id).to eq(tenant_b.id),
          "explicit tenant_id #{tenant_b.id} was silently overwritten to #{account.reload.tenant_id} (current_tenant)"
      rescue ActiveRecord::RecordInvalid, ActiveRecord::RecordNotSaved, ArgumentError, RuntimeError => e
        # A defensive raise is also an acceptable outcome — the contract is
        # "do not silently corrupt", not "must succeed". Pin a non-empty
        # message so a bare `raise` doesn't slip through silently.
        expect(e.message.to_s).not_to be_empty
      end
    end
  end

  # ──────────────────────────────────────────────────────────────────────────
  # _explicit_tenant_id_for_create must not bleed across instances.
  #
  # The before_validation that captures an explicit tenant_id stores the value
  # in `attr_accessor :_explicit_tenant_id_for_create`. Without an `ensure`
  # reset, the marker stays set on the instance and a second save (e.g. user
  # then updates the same record) could resurface the original explicit value.
  # The fix: reset to nil in an `ensure` block so the next validation cycle
  # starts clean.
  # ──────────────────────────────────────────────────────────────────────────
  describe "_explicit_tenant_id_for_create reset (instance-state hygiene)" do
    include FinchTenantSetup

    it "clears the explicit-tenant marker after the create-validation cycle" do
      finch = Tenant.find_by!(slug: Tenant::FINCH_SLUG)
      other = Tenant.create!(
        id: SecureRandom.uuid, slug: "bleed-#{SecureRandom.hex(4)}", name: "Bleed"
      )

      account = ActsAsTenant.with_tenant(finch) do
        described_class.new(
          email:     "bleed-#{SecureRandom.hex(4)}@finch.local",
          tenant_id: other.id,
          status:    :verified
        )
      end
      account.set_password("pw-#{SecureRandom.hex(8)}")
      ActsAsTenant.with_tenant(finch) { account.save! }

      # The marker should be unset after the create cycle finishes — otherwise
      # the value lingers as instance state across re-validations / saves.
      expect(account.send(:_explicit_tenant_id_for_create)).to be_nil
    end
  end

  # ──────────────────────────────────────────────────────────────────────────
  # DB-level role default
  #
  # The existing role-enum specs assert `Account.new.role == "member"`, which
  # only verifies the Ruby-side enum default. The migration (and schema.rb)
  # set `default: 1` at the column level. Pin BOTH layers so a future schema
  # change (`default: 0` for admin, `null` default, etc.) is caught even if
  # the model's `enum :role` keeps the same Ruby default by accident.
  # ──────────────────────────────────────────────────────────────────────────
  describe "role default at the DB layer" do
    include FinchTenantSetup

    it "persists role :member when no role is specified" do
      account = described_class.create!(
        email: "rdb-#{SecureRandom.hex(4)}@finch.local",
        status: :verified
      ) { |a| a.set_password("pw-#{SecureRandom.hex(8)}") }
      expect(account.reload.role).to eq("member")
    end

    it "stores the integer 1 in the role column (rodauth/enum invariant)" do
      account = described_class.create!(
        email: "rdb-int-#{SecureRandom.hex(4)}@finch.local",
        status: :verified
      ) { |a| a.set_password("pw-#{SecureRandom.hex(8)}") }
      raw_role = described_class.connection.select_value(
        described_class.sanitize_sql([ "SELECT role FROM accounts WHERE id = ?", account.id ])
      )
      expect(raw_role).to eq(1)
    end

    it "the accounts.role column declares default: 1 in the AR schema" do
      column = described_class.columns_hash["role"]
      expect(column).not_to be_nil
      # Postgres returns the default as a string literal; coerce for the assert.
      expect(column.default.to_i).to eq(1)
    end

    it "the accounts.role column is NOT NULL" do
      column = described_class.columns_hash["role"]
      expect(column.null).to be(false)
    end
  end

  # ──────────────────────────────────────────────────────────────────────────
  # `validates :tenant_id, presence: true` fires
  #
  # The existing spec asserts the validator is *declared*, not that it actually
  # rejects a nil tenant_id. acts_as_tenant's auto-stamp before_validation
  # rewrites tenant_id under a current_tenant, so to exercise the presence
  # validator we need to drop into `without_tenant` and then build the account
  # without setting tenant_id. The validator should mark the record invalid
  # with an error on :tenant_id.
  # ──────────────────────────────────────────────────────────────────────────
  describe "tenant_id presence validation actually fires" do
    include FinchTenantSetup

    it "is invalid when tenant_id is nil and current_tenant is also nil" do
      account = ActsAsTenant.without_tenant do
        described_class.new(
          email:  "tip-#{SecureRandom.hex(4)}@finch.local",
          status: :verified
        )
      end
      ActsAsTenant.without_tenant { account.valid? }
      expect(account.errors[:tenant_id]).to include("can't be blank")
    end

    it "fails to save when tenant_id is nil with no current_tenant" do
      account = ActsAsTenant.without_tenant do
        described_class.new(
          email:  "tip-save-#{SecureRandom.hex(4)}@finch.local",
          status: :verified
        )
      end
      account.set_password("pw-#{SecureRandom.hex(8)}")
      ActsAsTenant.without_tenant do
        expect(account.save).to be(false)
      end
    end

    it "raises RecordInvalid on save! when tenant_id is nil with no current_tenant" do
      account = ActsAsTenant.without_tenant do
        described_class.new(
          email:  "tip-bang-#{SecureRandom.hex(4)}@finch.local",
          status: :verified
        )
      end
      account.set_password("pw-#{SecureRandom.hex(8)}")
      expect {
        ActsAsTenant.without_tenant { account.save! }
      }.to raise_error(ActiveRecord::RecordInvalid, /tenant.*can't be blank/i)
    end
  end

  # ──────────────────────────────────────────────────────────────────────────
  # acts_as_tenant ACTUALLY scopes queries
  #
  # Existing specs assert the configuration (scoped_by_tenant?, reflection).
  # Pin the runtime contract too: under `with_tenant(tenant_a)`, default scope
  # MUST hide tenant_b's accounts. If acts_as_tenant were ever removed or its
  # scope misconfigured, those specs would still pass but cross-tenant rows
  # would silently leak through `Account.all`.
  # ──────────────────────────────────────────────────────────────────────────
  describe "acts_as_tenant default scope actually filters" do
    include FinchTenantSetup

    let(:tenant_a) { Tenant.find_by!(slug: Tenant::FINCH_SLUG) }
    let(:tenant_b) do
      ActsAsTenant.without_tenant do
        Tenant.create!(
          id:   SecureRandom.uuid,
          slug: "scope-#{SecureRandom.hex(4)}",
          name: "Scope Other"
        )
      end
    end

    let!(:account_a) do
      ActsAsTenant.with_tenant(tenant_a) do
        described_class.create!(
          email:  "scope-a-#{SecureRandom.hex(4)}@finch.local",
          status: :verified
        ) { |a| a.set_password("pw-#{SecureRandom.hex(8)}") }
      end
    end

    let!(:account_b) do
      ActsAsTenant.with_tenant(tenant_b) do
        described_class.create!(
          email:  "scope-b-#{SecureRandom.hex(4)}@finch.local",
          status: :verified
        ) { |a| a.set_password("pw-#{SecureRandom.hex(8)}") }
      end
    end

    it "Account.all under with_tenant(a) does NOT return tenant_b's accounts" do
      ActsAsTenant.with_tenant(tenant_a) do
        ids = described_class.all.pluck(:id)
        expect(ids).to include(account_a.id)
        expect(ids).not_to include(account_b.id)
      end
    end

    it "Account.all under with_tenant(b) does NOT return tenant_a's accounts" do
      ActsAsTenant.with_tenant(tenant_b) do
        ids = described_class.all.pluck(:id)
        expect(ids).to include(account_b.id)
        expect(ids).not_to include(account_a.id)
      end
    end

    it "Account.find_by(email:) under tenant_a cannot find tenant_b's account" do
      ActsAsTenant.with_tenant(tenant_a) do
        expect(described_class.find_by(email: account_b.email)).to be_nil
      end
    end

    it "Account.exists? under tenant_a cannot see tenant_b's account by id" do
      ActsAsTenant.with_tenant(tenant_a) do
        expect(described_class.exists?(account_b.id)).to be(false)
      end
    end

    it "without_tenant DOES return both accounts (escape hatch works)" do
      ActsAsTenant.without_tenant do
        ids = described_class.where(id: [ account_a.id, account_b.id ]).pluck(:id)
        expect(ids).to contain_exactly(account_a.id, account_b.id)
      end
    end
  end

  # ──────────────────────────────────────────────────────────────────────────
  # Email format validation
  #
  # Account should validate email presence + format using EmailFormat::REGEXP,
  # mirroring how Invite validates email.
  # ──────────────────────────────────────────────────────────────────────────
  describe "email format validation" do
    include FinchTenantSetup

    let(:finch) { Tenant.find_by!(slug: Tenant::FINCH_SLUG) }

    def build_account(email:)
      ActsAsTenant.with_tenant(finch) do
        described_class.new(
          email:  email,
          status: :verified
        ).tap { |a| a.set_password("twelve-chars!") }
      end
    end

    context "with valid email addresses (accepted)" do
      it "accepts 'user@example.com'" do
        account = build_account(email: "user@example.com")
        ActsAsTenant.with_tenant(finch) { account.valid? }
        expect(account.errors[:email]).to be_empty
      end
    end

    context "with invalid email addresses (rejected)" do
      it "rejects 'not-an-email' (no @ sign)" do
        account = build_account(email: "not-an-email")
        ActsAsTenant.with_tenant(finch) { account.valid? }
        expect(account.errors[:email]).not_to be_empty
      end

      it "rejects '@foo.com' (no local part)" do
        account = build_account(email: "@foo.com")
        ActsAsTenant.with_tenant(finch) { account.valid? }
        expect(account.errors[:email]).not_to be_empty
      end

      it "rejects 'foo@' (no domain part)" do
        account = build_account(email: "foo@")
        ActsAsTenant.with_tenant(finch) { account.valid? }
        expect(account.errors[:email]).not_to be_empty
      end

      it "rejects blank email" do
        account = build_account(email: "")
        ActsAsTenant.with_tenant(finch) { account.valid? }
        expect(account.errors[:email]).not_to be_empty
      end

      it "rejects nil email (presence validator fires before format)" do
        account = build_account(email: nil)
        ActsAsTenant.with_tenant(finch) { account.valid? }
        expect(account.errors[:email]).not_to be_empty
      end
    end
  end

  # ──────────────────────────────────────────────────────────────────────────
  # Password length validation
  #
  # `validates :password, length: { minimum: 12 }, if: -> { password.present? }`
  # - Accepts 12-char password (at boundary)
  # - Rejects 11-char password (just below boundary)
  # - Does NOT fire when password attribute is not being set (regression guard
  #   for existing rows that go through validation without a plaintext password)
  # ──────────────────────────────────────────────────────────────────────────
  describe "password length validation" do
    include FinchTenantSetup

    let(:finch) { Tenant.find_by!(slug: Tenant::FINCH_SLUG) }

    it "accepts a 12-character password (at minimum boundary)" do
      account = ActsAsTenant.with_tenant(finch) do
        described_class.new(email: "pw12-#{SecureRandom.hex(4)}@finch.local", status: :verified)
      end
      account.set_password("a" * 12)
      ActsAsTenant.with_tenant(finch) { account.valid? }
      expect(account.errors[:password]).to be_empty
    end

    it "rejects an 11-character password (just below minimum)" do
      account = ActsAsTenant.with_tenant(finch) do
        described_class.new(email: "pw11-#{SecureRandom.hex(4)}@finch.local", status: :verified)
      end
      account.set_password("a" * 11)
      ActsAsTenant.with_tenant(finch) { account.valid? }
      expect(account.errors[:password]).not_to be_empty
      expect(account.errors[:password]).to include(
        a_string_matching(/minimum/i)
          .or(a_string_matching(/too short/i))
          .or(a_string_matching(/is too short/i))
          .or(a_string_matching(/minimum is 12/i))
      )
    end

    it "does NOT add a password error when password attribute is not set (regression guard for existing rows)" do
      # Simulate a persisted account being re-validated without assigning password.
      # This guard ensures the conditional `if: -> { password.present? }` is in place.
      account = ActsAsTenant.with_tenant(finch) do
        # Build without calling set_password at all
        described_class.new(email: "no-pw-#{SecureRandom.hex(4)}@finch.local", status: :verified)
      end
      # Do NOT call account.set_password — password attribute should be nil/blank
      ActsAsTenant.with_tenant(finch) { account.valid? }
      # The only errors should be from other validations (tenant_id etc), NOT password length
      expect(account.errors[:password]).to be_empty
    end

    # ── sauce-qome C2: empty-string password MUST fire the length validator ──
    # Currently `if: -> { password.present? }` treats "" as absent, silently
    # bypassing the minimum-12 guard. After GREEN the guard must fire on any
    # non-nil assignment, including empty string.

    it "rejects empty-string password (empty string must not bypass the 12-char validator)" do
      account = ActsAsTenant.with_tenant(finch) do
        described_class.new(email: "empty-pw-#{SecureRandom.hex(4)}@finch.local", status: :verified)
      end
      account.set_password("")
      ActsAsTenant.with_tenant(finch) { account.valid? }
      expect(account.valid?).to be(false)
      expect(account.errors[:password]).not_to be_empty
      expect(account.errors[:password]).to include(
        a_string_matching(/too short|minimum is 12/i)
      )
    end

    it "does NOT save with empty-string password" do
      account = ActsAsTenant.with_tenant(finch) do
        described_class.new(email: "empty-pw-save-#{SecureRandom.hex(4)}@finch.local", status: :verified)
      end
      account.set_password("")
      result = ActsAsTenant.with_tenant(finch) { account.save }
      expect(result).to be(false)
      expect(account.persisted?).to be(false)
    end

    it "regression guard: does NOT add password error when password was never assigned (nil)" do
      # This is the existing protection — pin it explicitly so GREEN cannot
      # over-correct and start validating nil (nil means no password change, not empty).
      account = ActsAsTenant.with_tenant(finch) do
        described_class.new(email: "nil-pw-#{SecureRandom.hex(4)}@finch.local", status: :verified)
      end
      # password attribute stays nil — never called set_password
      ActsAsTenant.with_tenant(finch) { account.valid? }
      expect(account.errors[:password]).to be_empty
    end
  end

  # ──────────────────────────────────────────────────────────────────────────
  # C7a: email_unique_globally must NOT fire on non-email saves
  #
  # Currently `validate :email_unique_globally` has no guard, so a role change
  # or status flip triggers an extra `SELECT ... FROM accounts WHERE email = ...`
  # on every save. After GREEN adds `if: :will_save_change_to_email?` (or
  # equivalent), that SELECT must be absent from non-email writes.
  #
  # RED expectation: the query DOES fire today (≥1 matching query) — this
  # example will fail once GREEN scopes the validation.
  # ──────────────────────────────────────────────────────────────────────────
  describe "email_unique_globally fires on email-change writes only" do
    include FinchTenantSetup

    let(:finch) { Tenant.find_by!(slug: Tenant::FINCH_SLUG) }

    it "does NOT execute an email-uniqueness SELECT when only role changes (no email change)" do
      account = ActsAsTenant.with_tenant(finch) do
        described_class.create!(email: "role-change-#{SecureRandom.hex(4)}@finch.local", status: :verified) do |a|
          a.set_password("longpassword1")
        end
      end
      fresh = ActsAsTenant.without_tenant { described_class.find(account.id) }

      email_queries = []
      subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") do |*, payload|
        sql = payload[:sql].to_s
        # Match the uniqueness SELECT: SELECT 1 ... FROM "accounts" WHERE "accounts"."email" = ...
        email_queries << sql if sql.match?(/"accounts"\."email"\s*=/i)
      end

      begin
        ActsAsTenant.with_tenant(finch) do
          fresh.role = :admin
          fresh.save!
        end
      ensure
        ActiveSupport::Notifications.unsubscribe(subscriber)
      end

      expect(email_queries).to be_empty,
        "expected zero email-uniqueness queries on a role-only save, but got: #{email_queries.inspect}"
    end
  end

  # ──────────────────────────────────────────────────────────────────────────
  # C7b: RLS canary — accounts table must have no pg_policy rows
  #
  # The email_unique_globally comment asserts "accounts has no RLS policy" as
  # the justification for using Account.unscoped instead of
  # ActsAsTenant.without_tenant. If a future migration adds an RLS policy,
  # Account.unscoped would silently become per-tenant-scoped, turning the
  # global uniqueness check into a tenant-local check with no error raised.
  #
  # This canary PASSES today (no RLS). It will FAIL as soon as any RLS policy
  # lands on the accounts table, forcing re-design of email_unique_globally.
  # ──────────────────────────────────────────────────────────────────────────
  describe "email_unique_globally RLS invariant canary" do
    it "accounts table has zero pg_policy rows (no RLS policies)" do
      result = ActiveRecord::Base.connection.execute(
        "SELECT polname FROM pg_policy WHERE polrelid = 'public.accounts'::regclass"
      )
      expect(result.to_a).to be_empty,
        "accounts table has RLS policies: #{result.to_a.inspect}. " \
        "If this fails, accounts gained an RLS policy. The email_unique_globally " \
        "validation will silently scope to current tenant. Re-design needed."
    end
  end

  describe "email global uniqueness (NOT scoped per tenant)" do
    include FinchTenantSetup

    it "is invalid when a duplicate email exists in another tenant" do
      finch = Tenant.find_by!(slug: "finch")
      other = Tenant.create!(
        id: SecureRandom.uuid, slug: "other-#{SecureRandom.hex(4)}", name: "Other"
      )
      shared_email = "dup-#{SecureRandom.hex(4)}@finch.local"

      ActsAsTenant.with_tenant(finch) do
        described_class.create!(email: shared_email, status: :verified) do |a|
          a.set_password("pw-#{SecureRandom.hex(8)}")
        end
      end

      duplicate = ActsAsTenant.with_tenant(other) do
        described_class.new(email: shared_email, status: :verified)
      end

      # Email is GLOBALLY unique per ADR-005. The duplicate must fail —
      # either via model validation or DB unique index — but it MUST NOT save.
      # `.or raise_error` matchers cannot be compounded (RSpec call-stack jump
      # limitation), so match either error class via a single rescue + assertion.
      expect {
        ActsAsTenant.with_tenant(other) { duplicate.save! }
      }.to raise_error do |e|
        expect(e).to be_a(ActiveRecord::RecordInvalid).or be_a(ActiveRecord::RecordNotUnique)
      end
    end
  end

  # ──────────────────────────────────────────────────────────────────────────
  # Cross-tenant email uniqueness at the model validation layer
  #
  # The model validation must catch cross-tenant duplicates BEFORE the DB
  # raises ActiveRecord::RecordNotUnique, so we get a clean RecordInvalid
  # with errors[:email] — not an unhandled 500.
  # ──────────────────────────────────────────────────────────────────────────
  describe "email_unique_globally validation (cross-tenant)" do
    include FinchTenantSetup

    let(:tenant_a) { Tenant.find_by!(slug: Tenant::FINCH_SLUG) }
    let(:tenant_b) do
      ActsAsTenant.without_tenant do
        Tenant.create!(
          id: SecureRandom.uuid,
          slug: "global-uniq-#{SecureRandom.hex(4)}",
          name: "Global Uniq Other"
        )
      end
    end
    let(:shared_email) { "global-uniq-#{SecureRandom.hex(4)}@finch.local" }

    before do
      ActsAsTenant.with_tenant(tenant_a) do
        described_class.create!(email: shared_email, status: :verified) do |a|
          a.password = "longpassword1"
        end
      end
    end

    it "raises RecordInvalid (not RecordNotUnique) with errors[:email] for cross-tenant duplicate" do
      duplicate = ActsAsTenant.with_tenant(tenant_b) do
        described_class.new(email: shared_email, status: :verified)
      end
      duplicate.password = "longpassword2"
      expect {
        ActsAsTenant.with_tenant(tenant_b) { duplicate.save! }
      }.to raise_error(ActiveRecord::RecordInvalid) do |e|
        expect(e.record.errors[:email]).to be_present
      end
    end

    it "permits saving the SAME account when its email is unchanged (self-collision excluded)" do
      # Update path: persisted account re-validates without colliding with itself.
      # If `where.not(id: id)` were dropped or inverted, this would fail because
      # the account would find its own row as a duplicate.
      account = ActsAsTenant.with_tenant(tenant_a) do
        described_class.find_by!(email: shared_email)
      end
      ActsAsTenant.with_tenant(tenant_a) do
        account.role = :admin
        expect { account.save! }.not_to raise_error
      end
    end

    it "permits an account changing its email to a NEW unused address (passes uniqueness)" do
      # Update path actually exercises the validation (will_save_change_to_email?
      # fires). Pin that a clean target email succeeds.
      account = ActsAsTenant.with_tenant(tenant_a) do
        described_class.find_by!(email: shared_email)
      end
      fresh_email = "fresh-#{SecureRandom.hex(4)}@finch.local"
      ActsAsTenant.with_tenant(tenant_a) do
        account.email = fresh_email
        expect(account.save).to be(true)
        expect(account.errors[:email]).to be_empty
      end
    end

    # ── C24: positive :unverified collision ────────────────────────────────
    #
    # The existing `:closed` exemption spec proves closed accounts do NOT block.
    # This spec proves the inverse: an :unverified account DOES block a new
    # registration with the same email. ACTIVE_STATUSES_FOR_EMAIL_UNIQUENESS
    # includes :unverified; a regression that removes it would let unverified
    # accounts be silently shadowed with no error raised.
    #
    # The `before` block in this describe creates a :verified account with
    # shared_email in tenant_a. Rewrite its status to :unverified — the
    # validation query must still find it and raise RecordInvalid for the
    # new :verified account in tenant_b.
    it "blocks when a colliding account in another tenant has status :unverified" do
      # Downgrade the tenant_a account to :unverified (bypassing callbacks).
      ActsAsTenant.without_tenant do
        described_class.where(email: shared_email)
          .update_all(status: described_class.statuses[:unverified])
      end

      blocker = ActsAsTenant.with_tenant(tenant_b) do
        described_class.new(email: shared_email, status: :verified)
      end
      blocker.password = "longpassword2"
      expect {
        ActsAsTenant.with_tenant(tenant_b) { blocker.save! }
      }.to raise_error(ActiveRecord::RecordInvalid) do |e|
        expect(e.record.errors[:email]).to be_present
      end
    end

    it "does NOT block when the colliding account has status :closed" do
      # Closed accounts (status=3) are excluded from the partial unique index and
      # should not block new accounts with the same email.
      ActsAsTenant.without_tenant do
        described_class.where(email: shared_email).update_all(status: described_class.statuses[:closed])
      end

      new_account = ActsAsTenant.with_tenant(tenant_b) do
        described_class.new(email: shared_email, status: :verified)
      end
      new_account.password = "longpassword3"
      expect {
        ActsAsTenant.with_tenant(tenant_b) { new_account.save! }
      }.not_to raise_error
    end
  end

  # ---------------------------------------------------------------------------
  # Finding #46: `not_demoting_last_admin` early-returns when tenant_id is
  # blank. Without that guard, an unsaved Account with no tenant would trigger
  # a SQL count that selects the global pool of admins keyed off `nil` and
  # could produce a false-positive RecordInvalid. The early return makes the
  # validator safe to call on tenantless drafts (e.g. console builds, factory
  # objects mid-construction).
  # ---------------------------------------------------------------------------
  describe "not_demoting_last_admin — tenant_id.blank? early return" do
    it "does not invoke the guard when tenant_id is nil (no false-positive)" do
      account = ActsAsTenant.without_tenant do
        described_class.new(
          email:      "tenantless-#{SecureRandom.hex(4)}@finch.local",
          role:       :admin,
          tenant_id:  nil
        )
      end
      # Mutate role to :member (the demotion case). The guard must early-
      # return on tenant_id.blank?. valid? may still be false (tenant_id
      # presence validation will fire) but :role must not carry the
      # :last_admin error injected by not_demoting_last_admin.
      account.role = :member
      ActsAsTenant.without_tenant { account.valid? }
      expect(account.errors[:role]).to be_empty
    end
  end
end
