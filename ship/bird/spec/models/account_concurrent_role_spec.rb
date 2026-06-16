# frozen_string_literal: true

require "rails_helper"

# Account — concurrent role-change / last-admin invariant spec.
#
# This spec pins THREE layers of the last-admin guarantee:
#
#  (1) Backstop model validation `not_demoting_last_admin`. This catches non-
#      controller writers (jobs, console) that mutate role directly. The
#      controller's FOR-UPDATE block is the primary defense for HTTP traffic;
#      the validation is the safety net for everything else.
#
#  (2) Backstop `prevent_destroying_last_admin` before_destroy callback. Same
#      principle: console/job callers invoking `destroy!` on the lone admin
#      are halted before the deletion commits.
#
#  (3) Concurrent demote race serializes via `FOR UPDATE` on the admin
#      row-set. Two threads each try to demote a different admin in a
#      2-admin tenant. Without the lock, both can pluck `[A.id, B.id]`,
#      both decide "still safe", and both commit — leaving 0 admins.
#      With the lock + recheck, the second transaction sees only one admin
#      left and must abort.
#
# WHY the concurrent spec uses a stub in request specs instead:
#   The controller guard fires when `admin_ids == [target.id]` — a state that
#   only arises mid-race (after a concurrent txn commits). A sequential HTTP
#   request test cannot produce that state via policy-allowed paths (the actor
#   is always an admin, so both the actor and target are in admin_ids). The
#   thread-based test here IS the canonical lock-serialization proof; request
#   specs stub the pluck result to inject the post-race state so the controller
#   branch can be exercised without full concurrency overhead.
RSpec.describe "Account concurrent role guard", type: :model do
  include FinchTenantSetup

  let(:finch_tenant) { Tenant.find_by!(slug: Tenant::FINCH_SLUG) }

  # Purge all existing admins in the finch tenant before each lone-admin example.
  # CI's db:prepare seeds operator@finch.local as an admin; without this the
  # seeded admin + spec admin = 2 admins → guard correctly allows demote/destroy
  # and the raise_error expectation fails.
  # delete_all is intentional: it bypasses the prevent_destroying_last_admin
  # callback (which is exactly what we're about to test) so we can reach the
  # desired initial state without triggering the very guard under test.
  def purge_finch_admins!
    ActsAsTenant.without_tenant do
      Account.where(tenant_id: finch_tenant.id, role: :admin).delete_all
    end
  end

  describe "backstop validation: Account#not_demoting_last_admin" do
    context "when only one admin remains in the tenant" do
      before { purge_finch_admins! }

      it "rejects demoting that admin to :member with ActiveRecord::RecordInvalid" do
        admin = create_admin(email: "lone-#{SecureRandom.hex(4)}@finch.local")
        admin.role = :member
        expect { admin.save! }.to raise_error(ActiveRecord::RecordInvalid)
      end

      it "adds the error message on the :role attribute (not :base)" do
        admin = create_admin(email: "lone-#{SecureRandom.hex(4)}@finch.local")
        admin.role = :member
        admin.valid?
        expect(admin.errors[:role]).not_to be_empty
      end
    end

    context "when two admins remain in the tenant" do
      it "permits demoting one of them" do
        first  = create_admin(email: "first-#{SecureRandom.hex(4)}@finch.local")
        _second = create_admin(email: "second-#{SecureRandom.hex(4)}@finch.local")
        first.role = :member
        expect { first.save! }.not_to raise_error
        expect(first.reload.role).to eq("member")
      end
    end

    context "when the target is already a member" do
      it "does not invoke the last-admin guard (no false-positive)" do
        # Tenant has one admin and one member; saving the member with any
        # other change must not raise (the member is not being demoted).
        _admin = create_admin(email: "admin-#{SecureRandom.hex(4)}@finch.local")
        member = create_member(email: "member-#{SecureRandom.hex(4)}@finch.local")
        member.email = "renamed-#{SecureRandom.hex(4)}@finch.local"
        expect { member.save! }.not_to raise_error
      end
    end
  end

  describe "backstop before_destroy callback: Account#prevent_destroying_last_admin" do
    context "when only one admin remains in the tenant" do
      before { purge_finch_admins! }

      it "raises ActiveRecord::RecordNotDestroyed" do
        admin = create_admin(email: "lone-destroy-#{SecureRandom.hex(4)}@finch.local")
        expect { admin.destroy! }.to raise_error(ActiveRecord::RecordNotDestroyed)
      end

      it "leaves the admin record intact in the DB" do
        admin = create_admin(email: "lone-intact-#{SecureRandom.hex(4)}@finch.local")
        admin.destroy rescue nil
        expect(Account.unscoped.where(id: admin.id)).to exist
      end

      it "adds an error on :base" do
        admin = create_admin(email: "lone-err-#{SecureRandom.hex(4)}@finch.local")
        admin.destroy
        expect(admin.errors[:base]).not_to be_empty
      end
    end

    context "when two admins remain in the tenant" do
      it "permits destroying one of them" do
        first  = create_admin(email: "destroy-first-#{SecureRandom.hex(4)}@finch.local")
        _second = create_admin(email: "destroy-second-#{SecureRandom.hex(4)}@finch.local")
        expect { first.destroy! }.not_to raise_error
        expect(Account.unscoped.where(id: first.id)).to be_empty
      end
    end

    context "when the target is a member (not admin)" do
      it "does not block the destroy" do
        _admin = create_admin(email: "guard-admin-#{SecureRandom.hex(4)}@finch.local")
        member = create_member(email: "guard-member-#{SecureRandom.hex(4)}@finch.local")
        expect { member.destroy! }.not_to raise_error
      end
    end
  end

  describe "concurrent demote race (FOR UPDATE serialization)" do
    # This spec is intentionally heavyweight; it is the single canonical place
    # that exercises Postgres-level row locking. Request specs stub the lock
    # to avoid this cost on every authorization permutation.
    #
    # Design note: a fully deterministic test of FOR UPDATE serialization would
    # require injecting a context switch *after* lock acquisition but *before*
    # commit. That is hard to achieve without either sleep-based timing (flaky)
    # or application-level barriers (which would require the lock-holder thread
    # to coordinate with the test coordinator while still holding the lock, a
    # pattern that deadlocks when the second thread is blocked on the same lock).
    #
    # Instead we use a pre-transaction barrier: both threads signal "ready" and
    # wait for a coordinator go-signal before entering the transaction. This
    # maximizes the probability of real contention without requiring the threads
    # to communicate across the lock boundary. The serialization outcome is still
    # verified by asserting exactly one admin remains after both threads join.
    it "serializes so exactly one demote succeeds and one is rejected" do
      # Purge the CI-seeded finch admin so we start with exactly 2 admins
      # (admin_a and admin_b). The concurrent spec asserts remaining_admins == 1
      # after one demote succeeds; a third seeded admin would skew that count.
      purge_finch_admins!
      tenant     = finch_tenant
      tenant_id  = tenant.id
      admin_a    = create_admin(email: "race-a-#{SecureRandom.hex(4)}@finch.local")
      admin_b    = create_admin(email: "race-b-#{SecureRandom.hex(4)}@finch.local")
      barrier    = Queue.new

      demote = lambda do |account_id|
        Account.connection_pool.with_connection do |conn|
          conn.execute("SELECT set_config('app.tenant_id', '#{tenant_id}', false)")
          ActsAsTenant.with_tenant(tenant) do
            Account.transaction do
              admins = Account.where(tenant_id: tenant_id, role: :admin)
                              .lock("FOR UPDATE")
                              .pluck(:id)
              # Force a context switch so both threads enter the transaction
              # before either commits. Without the lock, both would see
              # [A.id, B.id] and both would proceed.
              barrier << :ready
              2.times { barrier.pop } rescue nil
              target = Account.find(account_id)
              raise ActiveRecord::Rollback if admins.size <= 1 && admins.include?(target.id)
              target.update!(role: :member)
            end
          end
        end
      rescue ActiveRecord::RecordInvalid
        :rejected
      end

      # Use two threads to hit the race.
      results = []
      mutex   = Mutex.new
      t1 = Thread.new { r = demote.call(admin_a.id); mutex.synchronize { results << r } }
      t2 = Thread.new { r = demote.call(admin_b.id); mutex.synchronize { results << r } }
      # Release the barrier for both threads after both have entered.
      sleep 0.1
      4.times { barrier << :go }
      [ t1, t2 ].each { |t| t.join(10) }

      # Exactly one admin must remain.
      remaining_admins = ActsAsTenant.with_tenant(tenant) do
        Account.where(tenant_id: tenant_id, role: :admin).count
      end
      expect(remaining_admins).to eq(1)

      # And the symmetrical assertion: exactly ONE thread succeeded.
      # `demote` returns `true` for the successful update! path and either
      # `:rejected` (RecordInvalid caught) or `nil` (Rollback raised inside
      # the transaction → transaction block returns nil). Either way, the
      # successful thread is the only one with a truthy result. If both
      # threads had succeeded (lock omitted), we'd have two trues and
      # results.compact.count == 2 — failing this assertion.
      expect(results.compact.count).to eq(1)
    end
  end
end
