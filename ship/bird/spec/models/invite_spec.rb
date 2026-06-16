# frozen_string_literal: true

require "rails_helper"

# Invite model spec.
#
# Contract this fails on (RED):
#   - `Invite` class does not exist
#   - `EmailFormat::REGEXP` constant does not exist
#   - `invites` table not yet migrated
#
# Once GREEN ships the model + migrations, every example below pins a
# behavior the implementation must satisfy.
RSpec.describe Invite, type: :model do
  include FinchTenantSetup

  let(:finch_tenant) { Tenant.find_by!(slug: Tenant::FINCH_SLUG) }
  let(:inviter)      { create(:account, tenant: finch_tenant, role: :admin) }

  describe "validations" do
    it "requires email" do
      invite = build(:invite, tenant: finch_tenant, invited_by: inviter, email: nil)
      expect(invite).not_to be_valid
      expect(invite.errors[:email]).to be_present
    end

    it "rejects malformed email values per EmailFormat::REGEXP" do
      invite = build(:invite, tenant: finch_tenant, invited_by: inviter, email: "not-an-email")
      expect(invite).not_to be_valid
      expect(invite.errors[:email]).to be_present
    end

    it "accepts a well-formed email" do
      invite = build(:invite, tenant: finch_tenant, invited_by: inviter, email: "new-hire@finch.local")
      expect(invite).to be_valid
    end

    it "requires token_digest" do
      invite = build(:invite, tenant: finch_tenant, invited_by: inviter, token_digest: nil)
      expect(invite).not_to be_valid
      expect(invite.errors[:token_digest]).to be_present
    end

    it "rejects duplicate token_digest values" do
      existing = create(:invite, tenant: finch_tenant, invited_by: inviter)
      dup = build(:invite, tenant: finch_tenant, invited_by: inviter, token_digest: existing.token_digest)
      expect(dup).not_to be_valid
      expect(dup.errors[:token_digest]).to be_present
    end

    it "requires expires_at" do
      invite = build(:invite, tenant: finch_tenant, invited_by: inviter, expires_at: nil)
      expect(invite).not_to be_valid
      expect(invite.errors[:expires_at]).to be_present
    end

    # C22 #56: exercise the explicit-nil tenant_id guard without depending on
    # the post-build `invite.tenant_id = nil` reassignment ordering quirk.
    # Building inside `without_tenant` ensures acts_as_tenant doesn't stamp
    # current_tenant on the row, so tenant_id remains nil through validation.
    it "requires tenant_id" do
      invite = ActsAsTenant.without_tenant do
        build(:invite, tenant: nil, invited_by: inviter)
      end
      expect(invite).not_to be_valid
      expect(invite.errors[:tenant_id]).to be_present
    end

    it "rejects a role value not in the enum mapping" do
      # ActiveRecord raises ArgumentError at assignment time for any value
      # outside the enum's declared mapping — surface that contract directly.
      expect {
        build(:invite, tenant: finch_tenant, invited_by: inviter, role: 99)
      }.to raise_error(ArgumentError)
    end
  end

  # C22 #51: pin EmailFormat::REGEXP boundary behavior. These tests are about
  # the regex contract itself — not full RFC compliance. The intent is mutation
  # resistance: if anyone rewrites the regex without realizing it accepts
  # `a@b.c` or rejects `user@localhost`, this group breaks.
  describe "EmailFormat::REGEXP edges" do
    let(:re) { EmailFormat::REGEXP }

    it "rejects '@domain.com' (empty local part)" do
      expect(re.match?("@domain.com")).to be(false)
    end

    it "rejects 'user@' (no domain at all)" do
      expect(re.match?("user@")).to be(false)
    end

    it "rejects 'user@localhost' (no TLD dot)" do
      expect(re.match?("user@localhost")).to be(false)
    end

    it "accepts 'a@b.c' (minimal valid per current regex)" do
      expect(re.match?("a@b.c")).to be(true)
    end

    it "accepts unicode-domain 'user@bücher.de' (regex is not ASCII-anchored)" do
      # Pin current contract: regex uses [^,;@ \n] negated classes which match
      # any non-excluded char incl. multibyte. Changing this to e.g. \w+ would
      # silently regress IDN handling.
      expect(re.match?("user@bücher.de")).to be(true)
    end
  end

  describe "#email_not_inviter" do
    it "rejects exact match against inviter email" do
      invite = build(:invite, tenant: finch_tenant, invited_by: inviter, email: inviter.email)
      expect(invite).not_to be_valid
      expect(invite.errors[:email]).to include(/own/i)
    end

    it "rejects case-variant match against inviter email" do
      # Validator normalizes both sides via casecmp, so an upcased inviter
      # email should still collide with the lowercased original.
      invite = build(:invite, tenant: finch_tenant, invited_by: inviter, email: inviter.email.upcase)
      expect(invite).not_to be_valid
      expect(invite.errors[:email]).to include(/own/i)
    end

    it "rejects whitespace-padded match against inviter email" do
      invite = build(:invite, tenant: finch_tenant, invited_by: inviter, email: "  #{inviter.email}  ")
      expect(invite).not_to be_valid
      expect(invite.errors[:email]).to include(/own/i)
    end

    it "accepts a different email" do
      invite = build(:invite, tenant: finch_tenant, invited_by: inviter, email: "someone-else@finch.local")
      expect(invite).to be_valid
    end
  end

  describe ".pending scope" do
    it "includes invites with accepted_at: nil and expires_at in the future" do
      keeper = create(:invite, tenant: finch_tenant, invited_by: inviter, expires_at: 1.day.from_now)
      expect(described_class.pending).to include(keeper)
    end

    it "excludes invites that have been accepted (accepted_at present)" do
      accepted = create(:invite, :accepted, tenant: finch_tenant, invited_by: inviter)
      expect(described_class.pending).not_to include(accepted)
    end

    it "excludes invites whose expires_at is in the past" do
      expired = create(:invite, :expired, tenant: finch_tenant, invited_by: inviter)
      expect(described_class.pending).not_to include(expired)
    end
  end

  describe ".consumed scope" do
    it "includes invites with accepted_at set" do
      accepted = create(:invite, :accepted, tenant: finch_tenant, invited_by: inviter)
      expect(described_class.consumed).to include(accepted)
    end

    it "excludes invites with accepted_at nil" do
      pending = create(:invite, tenant: finch_tenant, invited_by: inviter)
      expect(described_class.consumed).not_to include(pending)
    end
  end

  describe "#pending?" do
    it "returns true when accepted_at is nil and expires_at is in the future" do
      invite = build(:invite, tenant: finch_tenant, invited_by: inviter, expires_at: 1.day.from_now)
      expect(invite.pending?).to be(true)
    end

    it "returns false when accepted_at is set" do
      invite = build(:invite, :accepted, tenant: finch_tenant, invited_by: inviter)
      expect(invite.pending?).to be(false)
    end

    it "returns false when expires_at is in the past" do
      invite = build(:invite, :expired, tenant: finch_tenant, invited_by: inviter)
      expect(invite.pending?).to be(false)
    end
  end

  describe "enum sharing with Account" do
    # Drift guard: Invite reuses Account's enum mapping so adding a role to
    # Account.roles automatically updates Invite without a parallel migration.
    it "Invite.roles equals Account.roles" do
      expect(described_class.roles).to eq(Account.roles)
    end
  end

  describe "pending uniqueness per (tenant_id, email)" do
    # Critique findings #20 + #39: double-submit must not create two pending
    # invites for the same teammate under the same tenant. Uniqueness is
    # scoped to pending rows only — once accepted, the address frees up.
    context "with a pending invite already issued" do
      it "rejects a second pending invite with the same tenant_id and email" do
        create(:invite, tenant: finch_tenant, invited_by: inviter, email: "dup@finch.local")
        expect {
          create(:invite, tenant: finch_tenant, invited_by: inviter, email: "dup@finch.local")
        }.to raise_error(ActiveRecord::RecordInvalid, /email/i)
      end

      it "rejects a second pending invite whose email differs only in case" do
        # Pins the case_sensitive: false flag on the uniqueness validator.
        # Email column is citext so the DB-level partial index also enforces
        # this, but the validator-level contract is what surfaces a friendly
        # :taken error instead of a RecordNotUnique on insert.
        create(:invite, tenant: finch_tenant, invited_by: inviter, email: "Mixed@finch.local")
        expect {
          create(:invite, tenant: finch_tenant, invited_by: inviter, email: "mixed@finch.local")
        }.to raise_error(ActiveRecord::RecordInvalid, /email/i)
      end

      it "allows a new pending invite once the prior invite has been accepted" do
        first = create(:invite, tenant: finch_tenant, invited_by: inviter, email: "rehire@finch.local")
        first.update!(accepted_at: Time.current)
        expect {
          create(:invite, tenant: finch_tenant, invited_by: inviter, email: "rehire@finch.local")
        }.not_to raise_error
      end
    end

    context "with scoping sanity" do
      it "permits a pending invite for a different email under the same tenant" do
        create(:invite, tenant: finch_tenant, invited_by: inviter, email: "alice@finch.local")
        expect {
          create(:invite, tenant: finch_tenant, invited_by: inviter, email: "bob@finch.local")
        }.not_to raise_error
      end

      it "permits a pending invite for the same email under a different tenant" do
        create(:invite, tenant: finch_tenant, invited_by: inviter, email: "shared@finch.local")

        other_tenant = ActsAsTenant.without_tenant { create(:tenant) }
        other_inviter = ActsAsTenant.without_tenant do
          create(:account, tenant: other_tenant, role: :admin)
        end

        expect {
          ActsAsTenant.with_tenant(other_tenant) do
            create(:invite, tenant: other_tenant, invited_by: other_inviter, email: "shared@finch.local")
          end
        }.not_to raise_error
      end
    end
  end

  describe "inviter tenant match (C18 — red-team #37)" do
    # Defense-in-depth at the model layer: InviteService.create_invite already
    # rejects cross-tenant inviters with ArgumentError, but the model has no
    # equivalent guard. Any future caller that bypasses the service (console
    # session, sauce-f8xj revoke/resend flow, background job) could persist an
    # Invite whose tenant_id points at tenant A while invited_by_id points at
    # an account in tenant B. The IndexView then leaks the foreign account's
    # email via `invite.invited_by&.email` under tenant A's session — Account
    # lookup is FK-id-based and bypasses RLS, so this is a cross-tenant info
    # leak. Model-level validation closes the gap.
    let(:other_tenant)         { ActsAsTenant.without_tenant { create(:tenant) } }
    let(:account_other_tenant) { ActsAsTenant.without_tenant { create(:account, tenant: other_tenant, role: :admin) } }

    it "is invalid when invited_by belongs to a different tenant than tenant_id" do
      invite = build(:invite, tenant: finch_tenant, invited_by: account_other_tenant, email: "leak@finch.local")
      expect(invite).not_to be_valid
      expect(invite.errors[:invited_by].join(" ")).to match(/tenant/i)
    end

    it "is valid (w.r.t. this rule) when invited_by belongs to the same tenant" do
      invite = build(:invite, tenant: finch_tenant, invited_by: inviter, email: "ok@finch.local")
      expect(invite).to be_valid
      expect(invite.errors[:invited_by]).to be_empty
    end

    it "compares tenant_id (not inviter_id) — same tenant + different inviter_id is valid" do
      # Mutation guard: if the validation compared inviter_id == tenant_id instead
      # of invited_by.tenant_id == tenant_id, this same-tenant case would fail.
      second_inviter = create(:account, tenant: finch_tenant, role: :admin)
      invite = build(:invite, tenant: finch_tenant, invited_by: second_inviter, email: "ok2@finch.local")
      expect(invite).to be_valid
      expect(invite.errors[:invited_by]).to be_empty
    end

    it "does not fail the inviter-tenant-match rule when invited_by is nil" do
      # FK is nullable per the migration's on_delete: :nullify; the new
      # validation must not regress that path.
      invite = build(:invite, tenant: finch_tenant, invited_by: nil, email: "noinviter@finch.local")
      invite.valid?
      expect(invite.errors[:invited_by]).to be_empty
    end
  end

  describe "acts_as_tenant scoping" do
    it "hides invites created under tenant A when reading under tenant B's scope" do
      other_tenant = ActsAsTenant.without_tenant { create(:tenant) }
      other_inviter = ActsAsTenant.without_tenant { create(:account, tenant: other_tenant, role: :admin) }

      # Create an invite under the default (finch) tenant.
      invite_a = create(:invite, tenant: finch_tenant, invited_by: inviter)

      # Switch scope to tenant B — invite_a must not be visible.
      visible = ActsAsTenant.with_tenant(other_tenant) { described_class.where(id: invite_a.id).to_a }
      expect(visible).to be_empty

      # And confirm tenant B's own invite is visible under tenant B.
      invite_b = ActsAsTenant.with_tenant(other_tenant) do
        create(:invite, tenant: other_tenant, invited_by: other_inviter)
      end
      visible_b = ActsAsTenant.with_tenant(other_tenant) { described_class.where(id: invite_b.id).to_a }
      expect(visible_b).to contain_exactly(invite_b)
    end
  end

  # ── sauce-nj1r Phase 2.A — seed_admin column + predicate ────────────────────
  #
  # RED phase: the `seed_admin` boolean column does not exist yet.
  # All examples in this group fail until GREEN ships the migration.

  describe "#seed_admin? predicate" do
    # Rails auto-generates a `<column>?` boolean predicate for every boolean
    # column.  This pin verifies the column is wired correctly so the predicate
    # works on persisted AND in-memory records.

    it "returns false on a regular (non-seed-admin) invite built in memory" do
      invite = build(:invite, tenant: finch_tenant, invited_by: inviter)
      expect(invite.seed_admin?).to be(false)
    end

    it "returns true on a seed-admin invite built in memory" do
      invite = build(:invite, tenant: finch_tenant, invited_by: nil, seed_admin: true)
      expect(invite.seed_admin?).to be(true)
    end

    it "returns false on a freshly persisted regular invite (column default)" do
      invite = create(:invite, tenant: finch_tenant, invited_by: inviter)
      expect(invite.reload.seed_admin?).to be(false)
    end
  end

  describe "partial unique index — index_invites_one_pending_seed_admin_per_tenant" do
    # The partial unique index constrains (tenant_id, seed_admin) WHERE
    # seed_admin = true AND accepted_at IS NULL.  Behavioral tests below
    # exercise all three branch combinations:
    #   1. REJECT: second pending seed-admin invite for the same tenant
    #   2. PERMIT: one pending seed-admin + N non-seed-admin pending invites
    #   3. PERMIT: multiple seed-admin invites once the first is accepted
    #              (accepted_at IS NOT NULL falls outside the predicate)

    context "when a pending seed-admin invite already exists for the tenant" do
      before do
        # Create the first seed-admin invite without going through the service so
        # the factory's to_create block handles the RLS GUC directly.
        create(:invite, tenant: finch_tenant, invited_by: nil, seed_admin: true,
               email: "seed@finch.local")
      end

      it "raises ActiveRecord::RecordNotUnique on a second pending seed-admin invite for the same tenant" do
        # Bypass ActiveRecord validations to exercise the DB-level index directly.
        expect {
          create(:invite, tenant: finch_tenant, invited_by: nil, seed_admin: true,
                 email: "seed2@finch.local")
        }.to raise_error(ActiveRecord::RecordNotUnique)
      end
    end

    context "when a pending seed-admin invite coexists with non-seed-admin pending invites" do
      it "permits one pending seed-admin invite alongside any number of regular pending invites" do
        # Creating the seed-admin invite must not interfere with regular invites.
        expect {
          create(:invite, tenant: finch_tenant, invited_by: nil, seed_admin: true,
                 email: "seed@finch.local")
          create(:invite, tenant: finch_tenant, invited_by: inviter, email: "regular1@finch.local")
          create(:invite, tenant: finch_tenant, invited_by: inviter, email: "regular2@finch.local")
        }.not_to raise_error
      end
    end

    context "when the first seed-admin invite has been accepted (accepted_at IS NOT NULL)" do
      it "permits a second seed-admin invite because the accepted row falls outside the partial predicate" do
        first = create(:invite, tenant: finch_tenant, invited_by: nil, seed_admin: true,
                       email: "seed@finch.local")
        # Mark as accepted — the partial index predicate (accepted_at IS NULL) no
        # longer covers this row, so the slot is free again.
        first.update_column(:accepted_at, Time.current)

        expect {
          create(:invite, tenant: finch_tenant, invited_by: nil, seed_admin: true,
                 email: "seed2@finch.local")
        }.not_to raise_error
      end
    end
  end
end
