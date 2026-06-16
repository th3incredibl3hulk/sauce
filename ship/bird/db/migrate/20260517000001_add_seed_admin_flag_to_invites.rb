# frozen_string_literal: true

# Adds `invites.seed_admin` (boolean, NOT NULL, default false) and a
# partial unique index that enforces at most one pending seed-admin invite
# per tenant.
#
# Context (sauce-nj1r §2): The signup-link onboarding flow issues a special
# "seed admin" invite to bootstrap a brand-new tenant's first admin user.
# Only one such invite may be pending at a time — if the operator re-issues
# a link before acceptance, the old one must be accepted or expired first.
# The index predicate `seed_admin = true AND accepted_at IS NULL` means the
# slot is automatically freed once the invite is consumed or expires.
#
# `disable_ddl_transaction!` + `algorithm: :concurrently` is required because
# this migration runs against a pre-existing table. A concurrent build avoids
# taking an exclusive table lock that would block all reads and writes during
# the index build on production. See 002-finch-conventions.md §4.
class AddSeedAdminFlagToInvites < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  def change
    add_column :invites, :seed_admin, :boolean, null: false, default: false, if_not_exists: true
    # NOTE: deliberately NO `if_not_exists:` on this unique index. CREATE
    # INDEX CONCURRENTLY can leave an INVALID index on failure that doesn't
    # enforce uniqueness; `IF NOT EXISTS` would silently skip re-creating
    # it, leaving the invariant unenforced. If this migration fails mid-
    # build, drop the INVALID index manually (DROP INDEX CONCURRENTLY IF
    # EXISTS index_invites_one_pending_seed_admin_per_tenant) before retry.
    add_index :invites, [ :tenant_id, :seed_admin ],
              unique: true,
              where: "seed_admin = true AND accepted_at IS NULL",
              name: "index_invites_one_pending_seed_admin_per_tenant",
              algorithm: :concurrently
  end
end
