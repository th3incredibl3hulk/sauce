# frozen_string_literal: true

# SignupsController — handles seed-admin signup link redemption.
#
# Routes (unauthenticated, top-level):
#   GET  /signup/:tenant_slug/:token  → #show
#   POST /signup/:tenant_slug/:token  → #create
#
# The signup link is issued by Tenants::CreateEmpty (rake task). It carries a
# seed_admin invite whose email the operator chose — email is shown as static
# (non-editable) display. The InviteAcceptanceService ternary ensures the
# resulting Account always has role: :admin for seed-admin invites.
class SignupsController < ApplicationController
  # Service failure reasons that warrant rendering the ErrorView with tenant +
  # invite context. Any reason outside this set is treated as opaque :invalid.
  KNOWN_FAILURE_REASONS = %i[expired already_accepted email_collision retry].freeze

  layout "authentication"

  skip_before_action :require_browser_account
  skip_before_action :set_current_tenant
  skip_verify_authorized

  # Mirror InviteAcceptancesController CSRF handling: respond 422 and re-render
  # the form (with session-stale copy) when the token is stale but the invite
  # is still pending. Fall back to :invalid if the tenant/invite can't be
  # resolved.
  rescue_from ActionController::InvalidAuthenticityToken do
    ensure_connection_leased
    tenant = resolve_tenant
    next render_invalid_with_status(:unprocessable_content) if tenant.nil?

    invite = resolve_invite(tenant)
    next render_invalid_with_status(:unprocessable_content) if invite.nil?

    if invite.accepted_at.present?
      render_signup_error(:already_accepted, tenant: tenant, invite: invite, status: :unprocessable_content)
    elsif !invite.expires_at&.future?
      render_signup_error(:expired, tenant: tenant, invite: invite, status: :unprocessable_content)
    else
      render Signups::AcceptView.new(
        invite: invite,
        tenant: tenant,
        form_action: signup_form_path,
        errors: { session: "Your session has expired. Please submit again." }
      ), status: :unprocessable_content
    end
  end

  rescue_from ActionController::ParameterMissing do
    render InviteAcceptances::ErrorView.new(reason: :invalid, mode: :signup), status: :unprocessable_content
  end

  before_action :apply_response_headers
  after_action  :enforce_cache_headers

  def show
    ensure_connection_leased
    tenant = resolve_tenant
    return render_invalid if tenant.nil?

    invite = resolve_invite(tenant)
    return render_invalid if invite.nil?

    if invite.accepted_at.present?
      render_signup_error(:already_accepted, tenant: tenant, invite: invite)
    elsif !invite.expires_at&.future?
      render_signup_error(:expired, tenant: tenant, invite: invite)
    else
      render Signups::AcceptView.new(invite: invite, tenant: tenant, form_action: signup_form_path)
    end
  end

  def create
    ensure_connection_leased
    tenant = resolve_tenant
    return render_invalid_with_status(:unprocessable_content) if tenant.nil?

    invite = resolve_invite(tenant)
    return render_invalid_with_status(:unprocessable_content) if invite.nil?

    # C9: check invite state before password validation to avoid leaking invite
    # state to unauthenticated callers (mirrors InviteAcceptancesController C9).
    if invite.accepted_at.present?
      render_signup_error(:already_accepted, tenant: tenant, invite: invite, status: :unprocessable_content)
      return
    end

    unless invite.expires_at&.future?
      render_signup_error(:expired, tenant: tenant, invite: invite, status: :unprocessable_content)
      return
    end

    password              = account_params[:password].to_s
    password_confirmation = account_params[:password_confirmation].to_s

    if password != password_confirmation
      errors = { password_confirmation: "doesn't match password" }
      render Signups::AcceptView.new(
        invite: invite,
        tenant: tenant,
        form_action: signup_form_path,
        errors: errors
      ), status: :unprocessable_content
      return
    end

    result = InviteAcceptanceService.accept(
      tenant:       tenant,
      token_digest: token_digest,
      password:     password
    )

    case result
    in InviteAcceptanceService::Success[account:]
      r = rodauth(:browser)
      r.account_from_id(account.id)
      r.login_session("password")
      session[:auth_method] = "signup_link"
      redirect_to root_path
    in InviteAcceptanceService::Failure[reason: :password_invalid]
      errors = { password: "must be at least #{Account::PASSWORD_MIN_LENGTH} characters" }
      render Signups::AcceptView.new(
        invite: invite,
        tenant: tenant,
        form_action: signup_form_path,
        errors: errors
      ), status: :unprocessable_content
    in InviteAcceptanceService::Failure[reason: reason] if KNOWN_FAILURE_REASONS.include?(reason)
      render_signup_error(reason, tenant: tenant, invite: invite, status: :unprocessable_content)
    else
      render_invalid_with_status(:unprocessable_content)
    end
  end

  private

  def apply_response_headers
    response.headers["Referrer-Policy"] = "no-referrer"
  end

  def enforce_cache_headers
    response.headers["Cache-Control"] = "no-store, max-age=0"
  end

  def resolve_tenant
    Tenant.find_by(slug: params[:tenant_slug])
  end

  def resolve_invite(tenant)
    ActsAsTenant.with_tenant(tenant) do
      invite = Invite.find_by(token_digest: token_digest)
      return nil if invite.nil?
      return nil unless invite.tenant_id == tenant.id
      invite
    end
  end

  def token_digest
    @token_digest ||= Digest::SHA256.hexdigest(params[:token].to_s)
  end

  # Ensure an ActiveRecord connection is leased for this thread before any
  # ActsAsTenant.with_tenant call in this action.
  #
  # Why: Bird.sync_tenant_guc (config/initializers/rls_connection_reset.rb)
  # guards on `ActiveRecord::Base.connection_pool.active_connection?` and
  # silently no-ops when no connection is leased. Under rack-test the lease
  # from a prior request can be released before the next request's controller
  # body runs, so the GUC update inside with_tenant is skipped and the
  # subsequent Invite query is rejected by RLS. Touching #connection here
  # forces a lease so sync_tenant_guc takes effect.
  #
  # TODO: the principled fix is to wrap sync_tenant_guc in
  # `connection_pool.with_connection { ... }` so it does not depend on a
  # caller-leased connection. That change touches the RLS initializer and is
  # deliberately out of scope for this PR (prior eng review rejected scope
  # creep into the initializer). Track separately.
  def ensure_connection_leased
    ApplicationRecord.connection
  end

  def signup_form_path
    accept_signup_path(tenant_slug: params[:tenant_slug], token: params[:token])
  end

  def render_invalid
    render InviteAcceptances::ErrorView.new(reason: :invalid, mode: :signup)
  end

  def render_invalid_with_status(status)
    render InviteAcceptances::ErrorView.new(reason: :invalid, mode: :signup), status: status
  end

  def render_signup_error(reason, tenant:, invite:, status: :ok)
    render InviteAcceptances::ErrorView.new(
      reason:      reason,
      tenant:      tenant,
      invite:      invite,
      accept_path: (reason == :retry ? signup_form_path : nil),
      mode:        :signup
    ), status: status
  end

  def account_params
    params.require(:account).permit(:password, :password_confirmation)
  end
end
