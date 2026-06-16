# frozen_string_literal: true

# InviteAcceptancesController — handles invite acceptance for new users.
#
# Routes (unauthenticated, top-level):
#   GET  /invites/:tenant_slug/:token/accept  → #show
#   POST /invites/:tenant_slug/:token/accept  → #create
#
# This controller does NOT require authentication — the invite token IS the
# credential. It resolves the tenant internally and bypasses the global
# require_browser_account, set_current_tenant, and verify_authorized hooks.
class InviteAcceptancesController < ApplicationController
  # Service failure reasons that render the ErrorView with tenant + invite
  # context (so the view can surface email/tenant_name copy). Any reason
  # outside this set is treated as an opaque :invalid render.
  KNOWN_FAILURE_REASONS = %i[expired already_accepted email_collision retry].freeze

  layout "authentication"

  skip_before_action :require_browser_account
  skip_before_action :set_current_tenant
  skip_verify_authorized

  # Rails' default handle_unverified_request resets the session and redirects.
  # Respond with 422 instead so the CSRF guard is visible in the response status
  # (the spec asserts the response is neither :ok nor :found).
  #
  # C6: If the invite is still valid, re-render AcceptView with a session-stale
  # notice so the user knows to resubmit rather than seeing a generic "invalid
  # link" error. If tenant/invite cannot be resolved, fall back to :invalid.
  rescue_from ActionController::InvalidAuthenticityToken do
    ensure_connection_leased
    tenant = resolve_tenant
    next render_invalid_with_status(:unprocessable_content) if tenant.nil?

    invite = resolve_invite(tenant)
    next render_invalid_with_status(:unprocessable_content) if invite.nil?

    if invite.accepted_at.present?
      render_invite_error(:already_accepted, tenant: tenant, invite: invite, status: :unprocessable_content)
    elsif !invite.expires_at&.future?
      render_invite_error(:expired, tenant: tenant, invite: invite, status: :unprocessable_content)
    else
      # Valid pending invite — re-render the form with a session-expired notice.
      render InviteAcceptances::AcceptView.new(
        invite: invite,
        tenant: tenant,
        form_action: accept_form_path,
        errors: { session: "Your session has expired. Please submit again." }
      ), status: :unprocessable_content
    end
  end

  rescue_from ActionController::ParameterMissing do
    render InviteAcceptances::ErrorView.new(reason: :invalid), status: :unprocessable_content
  end

  before_action :apply_response_headers
  after_action :enforce_cache_headers

  def show
    ensure_connection_leased
    tenant = resolve_tenant
    return render_invalid if tenant.nil?

    invite = resolve_invite(tenant)
    return render_invalid if invite.nil?

    if invite.accepted_at.present?
      render_invite_error(:already_accepted, tenant: tenant, invite: invite)
    elsif !invite.expires_at&.future?
      render_invite_error(:expired, tenant: tenant, invite: invite)
    else
      render InviteAcceptances::AcceptView.new(invite: invite, tenant: tenant, form_action: accept_form_path)
    end
  end

  def create
    ensure_connection_leased
    tenant = resolve_tenant
    return render_invalid_with_status(:unprocessable_content) if tenant.nil?

    invite = resolve_invite(tenant)
    return render_invalid_with_status(:unprocessable_content) if invite.nil?

    # C9: check invite state BEFORE password validation so that the response
    # shape does not leak invite state to an unauthenticated caller. An attacker
    # who varies password_confirmation would otherwise distinguish invite state
    # from the rendered view (form vs. error view).
    if invite.accepted_at.present?
      render_invite_error(:already_accepted, tenant: tenant, invite: invite, status: :unprocessable_content)
      return
    end

    unless invite.expires_at&.future?
      render_invite_error(:expired, tenant: tenant, invite: invite, status: :unprocessable_content)
      return
    end

    password = account_params[:password].to_s
    password_confirmation = account_params[:password_confirmation].to_s

    if password != password_confirmation
      errors = { password_confirmation: "doesn't match password" }
      render InviteAcceptances::AcceptView.new(
        invite: invite,
        tenant: tenant,
        form_action: accept_form_path,
        errors: errors
      ), status: :unprocessable_content
      return
    end

    result = InviteAcceptanceService.accept(
      tenant: tenant,
      token_digest: token_digest,
      password: password
    )
    case result
    in InviteAcceptanceService::Success[account:]
      # Session rotation is performed by rodauth-rails internally:
      # login_session → update_session → clear_session → rails_controller_instance.reset_session.
      # An explicit reset_session here would be redundant.
      r = rodauth(:browser)
      r.account_from_id(account.id)
      r.login_session("password")
      session[:auth_method] = "invite_token"
      redirect_to root_path
    in InviteAcceptanceService::Failure[reason: :password_invalid]
      errors = { password: "must be at least #{Account::PASSWORD_MIN_LENGTH} characters" }
      render InviteAcceptances::AcceptView.new(
        invite: invite,
        tenant: tenant,
        form_action: accept_form_path,
        errors: errors
      ), status: :unprocessable_content
    in InviteAcceptanceService::Failure[reason: reason] if KNOWN_FAILURE_REASONS.include?(reason)
      render_invite_error(reason, tenant: tenant, invite: invite, status: :unprocessable_content)
    else
      render_invalid_with_status(:unprocessable_content)
    end
  end

  private

  def apply_response_headers
    response.headers["Referrer-Policy"] = "no-referrer"
  end

  # Rails middleware may merge or prepend directives into Cache-Control
  # (e.g. ActionDispatch::Flash adds "private" before no-store).
  # Enforce our exact value in after_action so it's the final word.
  #
  # Rails 8 normalization note: the framework drops "max-age=0" from the
  # outgoing Cache-Control header when "no-store" is present (the two are
  # equivalent for caches — see RFC 9111 §5.2.2.5). We still set both for
  # explicitness; the spec only asserts "no-store" because that is what
  # actually reaches the wire.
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

  # SHA-256 digest of the raw token from the URL. Computed once per request
  # and memoized so the controller's pre-flight lookup and the service's
  # FOR UPDATE lookup share the same digest without recomputing it.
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

  def accept_form_path
    "/invites/#{params[:tenant_slug]}/#{params[:token]}/accept"
  end

  def render_invalid
    render InviteAcceptances::ErrorView.new(reason: :invalid)
  end

  def render_invalid_with_status(status)
    render InviteAcceptances::ErrorView.new(reason: :invalid), status: status
  end

  def render_invite_error(reason, tenant:, invite:, status: :ok)
    render InviteAcceptances::ErrorView.new(
      reason: reason,
      tenant: tenant,
      invite: invite,
      accept_path: (reason == :retry ? accept_form_path : nil)
    ), status: status
  end

  def account_params
    params.require(:account).permit(:password, :password_confirmation)
  end
end
