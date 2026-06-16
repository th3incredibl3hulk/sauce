# frozen_string_literal: true

# InviteAcceptanceService — accepts an invite and creates an Account.
#
# Accepts a SHA-256 token digest (computed by the controller from the raw URL
# token), resolves it to an Invite, validates the invite state, creates the
# Account, and marks the invite accepted — all in a single transaction with
# FOR UPDATE row lock.
#
# Returns Success(account:) or Failure(reason:). Callers handle session setup
# and redirects.
class InviteAcceptanceService
  Success = Data.define(:account)
  Failure = Data.define(:reason)

  def self.accept(tenant:, token_digest:, password:)
    invite_id = nil
    result = nil

    ActsAsTenant.with_tenant(tenant) do
      ApplicationRecord.transaction do
        invite = begin
          Invite.lock("FOR UPDATE").find_by!(token_digest: token_digest)
        rescue ActiveRecord::RecordNotFound
          result = Failure.new(reason: :invalid)
          raise ActiveRecord::Rollback
        end

        invite_id = invite.id

        # Validate invite state. Each failure captures the reason then raises
        # ActiveRecord::Rollback so the enclosing transaction unwinds cleanly.
        # Bare `return` from inside ApplicationRecord.transaction commits
        # (does not roll back), so the explicit rollback is load-bearing for
        # any future edit that adds writes before these checks.
        if invite.tenant_id != tenant.id
          result = Failure.new(reason: :invalid)
          raise ActiveRecord::Rollback
        end
        unless invite.expires_at&.future?
          result = Failure.new(reason: :expired)
          raise ActiveRecord::Rollback
        end
        if invite.accepted_at.present?
          result = Failure.new(reason: :already_accepted)
          raise ActiveRecord::Rollback
        end

        account = Account.new(
          email: invite.email,
          status: :verified,
          role: invite.seed_admin? ? :admin : invite.role,
          tenant_id: tenant.id
        )
        account.password = password
        account.save!

        invite.update!(accepted_at: Time.current)

        Rails.logger.info(
          "[invite_acceptance] tenant=#{tenant.id} invite=#{invite.id} " \
          "account=#{account.id} role=#{account.role} invite_role=#{invite.role}"
        )

        result = Success.new(account: account)
      end
    end

    result
  rescue ActiveRecord::RecordInvalid => e
    reason = if e.record.errors[:email].present?
      :email_collision
    elsif e.record.errors[:password].present?
      :password_invalid
    else
      :invalid
    end
    log_rescue("RecordInvalid", tenant: tenant, invite_id: invite_id, detail: e.record.errors.full_messages.join("; "))
    Failure.new(reason: reason)
  rescue ActiveRecord::RecordNotUnique => e
    log_rescue("RecordNotUnique", tenant: tenant, invite_id: invite_id, detail: e.message.truncate(120))
    Failure.new(reason: :email_collision)
  rescue ActiveRecord::Deadlocked => e
    log_rescue("Deadlocked", tenant: tenant, invite_id: invite_id, detail: e.message.truncate(120))
    Failure.new(reason: :retry)
  end

  # Shared log line for rescue branches. Single prefix + identical tenant/invite
  # interpolation keeps the audit format consistent and prevents drift between
  # the three rescue blocks (one for each error class).
  def self.log_rescue(error_class, tenant:, invite_id:, detail:)
    Rails.logger.warn(
      "[invite_acceptance] #{error_class} tenant=#{tenant.id} invite=#{invite_id}: #{detail}"
    )
  end
  private_class_method :log_rescue
end
