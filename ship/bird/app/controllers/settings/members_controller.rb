# frozen_string_literal: true

module Settings
  class MembersController < ApplicationController
    # Single source of truth: the Account model's enum is the canonical role
    # set. Hardcoding %w[admin member] here would let a new enum value (e.g.
    # :owner) drift out of sync with what the controller accepts.
    ALLOWED_ROLES = Account.roles.keys.freeze

    # Symbol error code emitted by Account#not_demoting_last_admin via
    # `errors.add(:role, :last_admin, ...)`. Used to distinguish the
    # last-admin RecordInvalid from a generic role-invalid RecordInvalid
    # when the controller's FOR UPDATE pre-check is bypassed (e.g. a
    # concurrent peer demotion lands between lock-pluck and row-update).
    # Matching on `errors.details` (symbol) rather than the user-visible
    # message keeps the controller robust to copy changes.
    LAST_ADMIN_ERROR_CODE = :last_admin

    # User-visible copy. Centralized so the two render paths can't drift.
    LAST_ADMIN_ALERT  = "Cannot leave the tenant without an admin."
    ROLE_INVALID_ALERT = "Could not update member role."

    class LastAdminError < StandardError; end

    rescue_from ActionController::InvalidAuthenticityToken do |_e|
      redirect_to "/settings/team", flash: { alert: SESSION_EXPIRED_MSG }
    end

    def update
      # Class-level authorize satisfies verify_authorized even when the
      # subsequent find raises RecordNotFound (cross-tenant or missing id).
      authorize! Account, to: :index?
      target = current_tenant.accounts.find(params[:id])
      # Per-record authorize FIRST so an unauthorized member posting garbage
      # role still gets 403, not 422. (eng-reviewer #4)
      authorize! target, to: :change_role?

      new_role = params[:role].to_s
      return render_role_invalid unless ALLOWED_ROLES.include?(new_role)

      begin
        Account.transaction do
          admin_ids = lock_admin_ids
          # Demoting an admin away — would this leave 0 admins?
          if target.role == "admin" && new_role == "member" && admin_ids == [ target.id ]
            raise LastAdminError
          end
          target.update!(role: new_role)
        end
      rescue LastAdminError
        return render_last_admin_violation(target)
      rescue ActiveRecord::RecordInvalid => e
        if last_admin_validator_error?(e.record)
          return render_last_admin_violation(target)
        end
        return render_role_invalid
      end

      render turbo_stream: turbo_stream.replace(
        "team_member_#{target.id}",
        Settings::Team::MemberRowComponent.new(account: target, current_account: current_account, only_admin: only_admin?(target), viewer_is_admin: current_account.admin?)
      )
    rescue ActiveRecord::RecordNotFound
      head :not_found
    end

    def destroy
      authorize! Account, to: :index?
      target = current_tenant.accounts.find(params[:id])
      authorize! target, to: :remove_member?

      begin
        Account.transaction do
          admin_ids = lock_admin_ids
          if target.role == "admin" && admin_ids == [ target.id ]
            raise LastAdminError
          end
          target.destroy!
        end
      rescue LastAdminError
        return render_last_admin_violation(target)
      rescue ActiveRecord::RecordNotDestroyed => e
        # Model's prevent_destroying_last_admin callback threw :abort — backstop
        # for cases where the FOR UPDATE pre-check is bypassed. Guard by
        # inspecting the error message so unexpected RecordNotDestroyed raises
        # (e.g. a future before_destroy that aborts for unrelated reasons) surface
        # as 500 rather than misleading the user with the last-admin copy.
        if e.record.errors[:base].any? { |msg| msg == Account::LAST_ADMIN_DESTROY_MESSAGE }
          return render_last_admin_violation(target)
        end
        raise
      end

      render turbo_stream: turbo_stream.remove(
        "team_member_#{target.id}"
      )
    rescue ActiveRecord::RecordNotFound
      render_resource_not_found
    end

    private

    # Acquires a FOR UPDATE row-lock on all admin accounts in the current tenant
    # and returns their ids. Used by both #update and #destroy to enforce the
    # last-admin invariant within a serializable transaction window.
    def lock_admin_ids
      Account.where(tenant_id: current_tenant.id, role: :admin)
             .lock("FOR UPDATE")
             .pluck(:id)
    end

    # Detects the model's `not_demoting_last_admin` validator firing on a
    # RecordInvalid record by inspecting the symbol error code attached via
    # `errors.add(:role, :last_admin, ...)`. Scans every attribute so the
    # check still works if the validator is moved (e.g. to :base).
    def last_admin_validator_error?(record)
      details = record&.errors&.details
      return false if details.blank?
      details.values.flatten.any? { |d| d[:error] == LAST_ADMIN_ERROR_CODE }
    end

    def only_admin?(account)
      account.role == "admin" &&
        Account.where(tenant_id: current_tenant.id, role: :admin).count == 1
    end

    def render_role_invalid
      flash.now[:alert] = ROLE_INVALID_ALERT
      render turbo_stream: turbo_stream.replace(
        "flash-alert",
        Settings::Team::FlashAlertComponent.new(message: ROLE_INVALID_ALERT)
      ), status: :unprocessable_content
    end

    def render_last_admin_violation(_target)
      flash.now[:alert] = LAST_ADMIN_ALERT
      render turbo_stream: turbo_stream.replace(
        "flash-alert",
        Settings::Team::FlashAlertComponent.new(message: LAST_ADMIN_ALERT)
      ), status: :unprocessable_content
    end
  end
end
