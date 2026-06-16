# frozen_string_literal: true

class SettingsController < ApplicationController
  # Override CSRF rescue to redirect back to settings (not projects_path).
  rescue_from ActionController::InvalidAuthenticityToken do |_e|
    redirect_back fallback_location: settings_path,
                  flash: { alert: SESSION_EXPIRED_MSG }
  end

  rescue_from ActionPolicy::Unauthorized do |e|
    # Only swallow TenantPolicy denials here; propagate any other policy to
    # the app-wide handler in ApplicationController (which routes role
    # denials to render_forbidden and cross-tenant denials to 404).
    # Normalize e.policy — action_policy 0.7.6 passes the policy CLASS, but a
    # future gem bump or a manually-constructed Unauthorized may carry an
    # instance. Mirror the normalization in ApplicationController#cross_tenant_failure?.
    #
    # IMPORTANT: uses == (not <=) so a future TenantPolicy subclass will NOT
    # silently inherit this 303-to-/settings override — subclassing must be an
    # explicit design decision (api-contract:83, critic:11, security:8).
    # The CSRF rescue at the top of this controller (line ~5) is also part of
    # this local divergence from ApplicationController's default rescue contract.
    # When a third controller needs the same pattern, extract a SettingsLikeRescue concern.
    policy_class = e.policy.is_a?(Class) ? e.policy : e.policy.class
    unless policy_class == TenantPolicy
      if cross_tenant_failure?(e)
        render_resource_not_found
      else
        render_forbidden
      end
      next
    end

    # audit log mirrors render_forbidden's warn format (single call site each;
    # don't extract a helper until a third site appears — see CLAUDE.md).
    # If a third controller needs this same local rescue contract, extract
    # into a SettingsLikeRescue concern at that point.
    Rails.logger.warn(
      "[authz] account=#{current_account&.id} tenant=#{current_tenant_id} " \
      "denied: #{request.method} #{request.path} " \
      "(ActionPolicy #{policy_class}##{e.rule})"
    )
    redirect_to settings_path,
                alert: "You do not have permission to change workspace settings.",
                status: :see_other
  end

  def show
    authorize! current_tenant, to: :show?
    render SettingsView.new(
      tenant:            current_tenant,
      account:           current_account,
      rodauth:           rodauth(:browser),
      allowed_to_update: allowed_to?(:update?, current_tenant),
      flash_alert:       flash[:alert],
      flash_notice:      flash[:notice],
      form_errors:       []
    )
  end

  def update
    authorize! current_tenant, to: :update?
    if current_tenant.update(tenant_params)
      redirect_to settings_path, notice: "Settings updated.", status: :see_other
    else
      render SettingsView.new(
        tenant:            current_tenant,
        account:           current_account,
        rodauth:           rodauth(:browser),
        allowed_to_update: allowed_to?(:update?, current_tenant),
        flash_alert:       flash[:alert],
        flash_notice:      flash[:notice],
        form_errors:       current_tenant.errors.full_messages
      ), status: :unprocessable_content
    end
  end

  private

  def tenant_params
    params.require(:tenant).permit(:name)
  end
end
