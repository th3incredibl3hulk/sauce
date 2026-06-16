class Account < ApplicationRecord
  # Bind to :browser config so password hashing matches RodauthBrowser's algorithm.
  include Rodauth::Rails.model(:browser)
  include EmailFormat

  # Capture an explicitly-assigned tenant_id BEFORE acts_as_tenant's
  # auto-stamp before_validation runs, so we can restore it after the gem
  # rewrites the column. acts_as_tenant unconditionally overwrites `tenant_id`
  # with `ActsAsTenant.current_tenant.id` on create — which silently corrupts
  # cross-tenant assignments. Guard the auto-stamp so the caller's explicit
  # value wins.
  private attr_accessor :_explicit_tenant_id_for_create

  before_validation on: :create do
    if tenant_id.present? &&
       (ActsAsTenant.current_tenant.nil? || tenant_id != ActsAsTenant.current_tenant.id)
      self._explicit_tenant_id_for_create = tenant_id
    end
  end

  acts_as_tenant :tenant

  before_validation on: :create do
    # Runs AFTER acts_as_tenant's auto-stamp (registered above). If the caller
    # had explicitly set a different tenant_id, restore it so their intent is
    # honored rather than silently rewritten to current_tenant.
    if _explicit_tenant_id_for_create
      self.tenant_id = _explicit_tenant_id_for_create
    end
  ensure
    # Reset the marker so a re-run of validations on the same instance (e.g.
    # save → fail → assign new attrs → save) does not leak the previous
    # request's explicit value. on: :create only fires once per record, but
    # the instance variable would otherwise stay set indefinitely.
    self._explicit_tenant_id_for_create = nil
  end

  # Single source of truth for the password minimum length. Referenced by the
  # validator below, RodauthBrowser's password_minimum_length, the
  # InviteAcceptancesController error message, and the AcceptView helper copy.
  # Bumping this value updates every surface in lockstep.
  PASSWORD_MIN_LENGTH = 12

  validates :tenant_id, presence: true
  validates :email, presence: true, format: { with: EmailFormat::REGEXP }
  # Guards AR write paths (rake provisioning, console) AND aligns with the
  # Rodauth layer (RodauthBrowser configures password_minimum_length 12).
  # Fires on any non-nil assignment — including empty string — so `""` is
  # rejected (length 0 < 12). Does NOT fire when password was never assigned
  # (nil means no password change, not an empty password).
  validates :password, length: { minimum: PASSWORD_MIN_LENGTH }, if: -> { !password.nil? }

  validate :email_unique_globally, if: :will_save_change_to_email?

  # Backstop guard against the last admin in a tenant being demoted via a
  # non-controller writer (jobs, console). The controller's `FOR UPDATE` row
  # lock is the real defense for HTTP traffic; this validation is race-prone
  # under concurrent saves (a SELECT here is not serialized with another
  # transaction's SELECT) and exists only to keep direct AR writes from
  # silently zeroing out the admin count. Destroy is covered separately by
  # `prevent_destroying_last_admin` (before_destroy callback below).
  validate :not_demoting_last_admin,
           if: -> { persisted? && will_save_change_to_role? && role_was == "admin" && role == "member" }

  before_destroy :prevent_destroying_last_admin

  enum :status, { unverified: 1, verified: 2, closed: 3 }
  enum :role, { admin: 0, member: 1 }

  # Compatibility alias used by factories and seeds. rodauth-model exposes
  # `password=` only — `set_password` reads more like a verb in fixture code.
  def set_password(password)
    self.password = password
  end

  private

  # Active statuses that participate in the global email-uniqueness check.
  # Mirrors the partial unique index on accounts(email) WHERE status IN (1, 2).
  # :closed accounts (status=3) are excluded from both the index and this check
  # so a user who closed their account does not block re-registration.
  ACTIVE_STATUSES_FOR_EMAIL_UNIQUENESS = %i[unverified verified].freeze
  private_constant :ACTIVE_STATUSES_FOR_EMAIL_UNIQUENESS

  def email_unique_globally
    return if email.blank?
    # accounts has no RLS policy, so Account.unscoped bypasses acts_as_tenant's
    # default scope without needing ActsAsTenant.without_tenant (which would
    # clear the app.tenant_id GUC and break RLS enforcement on other tables
    # that ARE protected within the same transaction). The "no RLS policy"
    # invariant is pinned by the RLS canary spec — see
    # spec/models/account_spec.rb "email_unique_globally RLS invariant canary".
    scope = Account.unscoped
      .where(email: email)
      .where(status: ACTIVE_STATUSES_FOR_EMAIL_UNIQUENESS.map { |s| self.class.statuses[s] })
    # Exclude self on update. For new records, id is nil and there is nothing
    # to exclude — skipping the `where.not` avoids the integer-vs-UUID type
    # mix that Postgres tolerates but reads as a smell.
    scope = scope.where.not(id: id) if id.present?
    errors.add(:email, "has already been taken") if scope.exists?
  end

  def not_demoting_last_admin
    return if tenant_id.blank?
    other_admin_count = Account.unscoped
      .where(tenant_id: tenant_id, role: Account.roles[:admin])
      .where.not(id: id)
      .count
    return if other_admin_count.positive?
    errors.add(:role, :last_admin, message: "cannot demote the last admin in the tenant")
  end

  # Error message added to :base by prevent_destroying_last_admin when throw
  # :abort triggers RecordNotDestroyed. Referenced by MembersController to
  # distinguish last-admin aborts from unrelated RecordNotDestroyed raises.
  LAST_ADMIN_DESTROY_MESSAGE = "Cannot destroy the only admin in a tenant"

  def prevent_destroying_last_admin
    return unless admin?
    return if tenant_id.blank?
    remaining = Account.unscoped.where(tenant_id: tenant_id, role: :admin).where.not(id: id).count
    return if remaining.positive?
    errors.add(:base, LAST_ADMIN_DESTROY_MESSAGE)
    throw :abort
  end
end
