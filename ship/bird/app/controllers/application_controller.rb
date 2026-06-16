# frozen_string_literal: true

class ApplicationController < ActionController::Base
  # Only allow modern browsers supporting webp images, web push, badges, import maps, CSS nesting, and CSS :has.
  allow_browser versions: :modern

  # Authorization via action_policy.
  # authorize :account supplies the actor from current_account.
  #
  # NOTE: verify_policy_scoped is deliberately NOT enabled. RLS + Brain's
  # tenant-header filtering gates data at the storage layer; redundant Ruby
  # policy scopes would be theater. See finch-architecture.md.
  include ActionPolicy::Controller

  # Policy classification registry — every ApplicationPolicy descendant must
  # appear in exactly one of these two constants.
  #
  # RESOURCE_POLICIES: policies that deny cross-tenant access via
  # ensure_tenant_match. Any denial from these policies is a cross-tenant
  # denial → render 404 (no tenant enumeration).
  #
  # ROLE_GATED_POLICIES: policies that enforce role-based access within a
  # tenant. Denials from these policies are role denials → render 403.
  #
  # Unknown policy classes default to 403 (role denial) — the safer behavior.
  # This is the opposite of the previous opt-in role_gated allowlist, which
  # defaulted unknown policies to 404 (cross-tenant denial).
  RESOURCE_POLICIES = [
    NotePolicy,
    ProjectPolicy,
    SourceDocumentPolicy,
    McpServerPolicy,
    McpLogPolicy
  ].freeze

  ROLE_GATED_POLICIES = [
    AccountPolicy,
    TenantPolicy,
    InvitePolicy
  ].freeze

  authorize :account, through: :current_account

  # verify_authorized catches forgotten authorize! calls in all environments,
  # including production. In production we rescue the resulting error below
  # and log loudly rather than 500-ing users — RLS still gates data, so a
  # missing authorize! is a code defect, not a security hole. But we still
  # want the audit signal.
  #
  # The controller_path == "anonymous" guard prevents the check from firing
  # in ActionController::Base anonymous test controllers (which don't call
  # authorize! because they test non-authorization behavior). It is scoped to
  # test env only so it does not mask production coverage gaps.
  # Those controllers should add skip_verify_authorized when the admin
  # console bead (sauce-f8xj) ships — tracked as a refactor TODO.
  verify_authorized unless: -> { Rails.env.test? && controller_path == "anonymous" }

  rescue_from ActionPolicy::UnauthorizedAction do |e|
    Rails.logger.error("[authz] MISSING authorize! in #{self.class}##{action_name}: #{e.message}")
    if Rails.env.production?
      # Don't 500 users for a developer bug — RLS still gates the data layer.
      # Log loudly so we catch it in observability. Use render_forbidden so
      # JSON clients get a consistent error envelope (not plain-text "Forbidden").
      render_forbidden
    else
      raise e  # Surface loudly in dev/test
    end
  end

  # Changes to the importmap will invalidate the etag for HTML responses
  stale_when_importmap_changes

  helper_method :current_tenant, :current_tenant_id, :current_account

  # Machine endpoints (Bearer), public probes, and rodauth itself opt out
  # via `skip_before_action :require_browser_account`.
  before_action :require_browser_account
  before_action :set_current_tenant

  SESSION_EXPIRED_MSG = "Your session expired — please try again."

  MISSING_SECRET_MSG = "Bird is misconfigured (missing Brain secret). Contact an operator."

  TENANT_MISMATCH_MSG = "Service temporarily unavailable. Please try again."

  TENANT_NOT_SEEDED_MSG = "Service is not configured correctly. Please contact an operator."

  NO_TENANT_MSG = "Service temporarily unavailable. Please try again."

  # Convention: actions that render forms (e.g., PATCH #update) re-render with
  # inline errors at 422; redirect-back actions (e.g., DELETE #destroy) flash + redirect.
  rescue_from ActionController::InvalidAuthenticityToken do |_e|
    redirect_back fallback_location: projects_path, flash: { alert: SESSION_EXPIRED_MSG }
  end

  # Brain misconfiguration is a server error (5xx), not a redirect. Render
  # plain text directly. We deliberately do NOT redirect to /projects:
  # ProjectsController#index itself depends on Brain,
  # so redirecting there would re-raise MissingSecret and produce a redirect
  # loop in the browser.
  rescue_from BrainClient::MissingSecret do |_e|
    render plain: MISSING_SECRET_MSG, status: :service_unavailable
  end

  rescue_from BrainClient::TenantMismatch do |e|
    BrainClient::Telemetry.log_tenant_mismatch(
      error: e,
      account: current_account&.id,
      tenant: current_account&.tenant_id
    )
    render plain: TENANT_MISMATCH_MSG, status: :service_unavailable
  end

  rescue_from RodauthBrowser::FinchTenantMissing do |_e|
    Rails.logger.error("[rodauth] FinchTenantMissing: finch tenant row absent — account creation blocked")
    render plain: TENANT_NOT_SEEDED_MSG, status: :service_unavailable
  end

  rescue_from ActsAsTenant::Errors::NoTenantSet do |_e|
    cause = current_account.nil? \
      ? "controller likely missing `skip_before_action :set_current_tenant`" \
      : "current_account present but tenant association nil — likely DB error"
    Rails.logger.warn("[NoTenantSet] #{self.class.name} #{request.method} #{request.path} — #{cause}")
    render plain: NO_TENANT_MSG, status: :service_unavailable
  end

  # RLS policy violation — app.tenant_id was unset or mismatched when a
  # write was attempted against a protected table. This should be unreachable
  # in normal operation (set_current_tenant runs before any action), so treat
  # it as an error-level signal: log the full path and method for diagnosis.
  rescue_from ActiveRecord::StatementInvalid do |e|
    # Production: real PG violations wrap PG::InsufficientPrivilege.
    # Test env: stubs raise StatementInvalid with an RLS message but no cause.
    # The message-match branch is never reached in production, preventing
    # attacker-controlled error text from triggering a false 403.
    rls_violation = e.cause.is_a?(PG::InsufficientPrivilege) ||
                    (Rails.env.test? && e.message.match?(/row-level security/i))
    raise unless rls_violation

    Rails.logger.error(
      "[RLS] Policy violation: #{request.method} #{request.path} " \
      "tenant=#{current_tenant_id.inspect}"
    )
    render json: { error: "tenant_isolation_violation" }, status: :forbidden
  end

  # Rack enforces multipart_part_limit (default 128) before our controller
  # code runs. Rescue here so the error surfaces as a friendly flash + redirect
  # rather than a 500. Both limit error variants (parts and total-parts) are
  # caught — they have different class names but the same user-facing message.
  rescue_from Rack::Multipart::MultipartPartLimitError,
              Rack::Multipart::MultipartTotalPartLimitError do |_e|
    redirect_back fallback_location: projects_path,
                  flash: { alert: "Too many files in one upload — please split into smaller batches." }
  end

  # Cross-tenant pre_check denial → 404 (no tenant enumeration leak).
  # Role denial → 403.  Discriminate via record/account tenant_id compare,
  # NOT via e.result.reasons (action_policy 0.7.6 doesn't record pre_check
  # names in reasons — verified against gem source lib/action_policy/policy/
  # pre_check.rb, core.rb, reasons.rb).
  rescue_from ActionPolicy::Unauthorized do |e|
    if cross_tenant_failure?(e)
      render_resource_not_found
    else
      render_forbidden
    end
  end

  private

  def require_browser_account
    rodauth(:browser).require_account
  end

  def set_current_tenant
    ActsAsTenant.current_tenant = current_tenant
    return unless current_tenant_id

    tid = current_tenant_id.to_s
    # Defense-in-depth UUID format check before binding into the SQL session.
    # tenant_id is already a uuid column, but set_config takes text and we
    # never want a non-UUID landing in app.tenant_id.
    raise ArgumentError, "invalid tenant_id format" unless /\A\h{8}-\h{4}-\h{4}-\h{4}-\h{12}\z/.match?(tid)

    # set_config(name, value, is_local=false) — session-scoped GUC. Works
    # outside an explicit transaction; set_local would be discarded since
    # AR doesn't open a transaction around request handling.
    #
    # The UUID-format check above is what makes string interpolation here
    # safe; we never let unvalidated input reach the SQL.
    conn = ActiveRecord::Base.connection
    conn.execute("SELECT set_config('app.tenant_id', #{conn.quote(tid)}, false)")
  end

  # Rescue narrowed to AR errors: `find_by` returns nil on a missing row,
  # so only a DB-level outage warrants rescue. `rescue StandardError` would
  # also swallow NameError/NoMethodError from a rodauth API change, hiding
  # real regressions behind silent nil. Rodauth::Error is not part of
  # rodauth 2.43.0's public API, so it can't be rescued here.
  def current_account
    return @current_account if defined?(@current_account)
    @current_account = rodauth(:browser).logged_in_account
  rescue ActiveRecord::ActiveRecordError => e
    Rails.logger.warn("[current_account] DB error loading account for session: #{e.class}")
    @current_account = nil
  end

  def current_tenant
    @current_tenant ||= current_account&.tenant
  end

  def current_tenant_id
    current_tenant&.id
  end

  # Phase-0 posture: destroy + list actions rely on Brain's X-Finch-Tenant
  # scoping as the cross-tenant guard, not an instance-level pre-check.
  # Brain returns 404 / empty list for cross-tenant IDs. Defense-in-depth
  # (instance-level ensure_tenant_match) applies to show/update/upload
  # actions where we fetch the record before authorize!.
  # Tighten by pre-fetching before destroy if Brain trust ever softens.
  def cross_tenant_failure?(e)
    # e.policy is the policy CLASS (action_policy 0.7.6); unclassified policies default to 403.
    policy_class = e.policy.is_a?(Class) ? e.policy : e.policy.class
    RESOURCE_POLICIES.include?(policy_class)
  end

  # Unified not-found response used for both cross-tenant policy denials and
  # BrainClient::NotFound rescues. Keeping both paths identical (same flash key,
  # flash text, status, and Location) prevents tenant-enumeration oracles.
  def render_resource_not_found
    respond_to do |format|
      format.html         { redirect_to projects_path, alert: "Not found.", status: :see_other }
      format.turbo_stream { render turbo_stream: turbo_stream.action(:redirect, projects_path) }
      format.json         { render json: { error: "not_found" }, status: :not_found }
      format.any          { head :not_found }
    end
  end

  def render_forbidden
    Rails.logger.warn("[authz] account=#{current_account&.id} denied: #{request.method} #{request.path}")
    respond_to do |format|
      format.html         { redirect_to projects_path, alert: "You don't have permission to do that.", status: :see_other }
      format.turbo_stream { render turbo_stream: turbo_stream.action(:redirect, projects_path) }
      format.json         { render json: { error: "forbidden" }, status: :forbidden }
      format.any          { head :forbidden }
    end
  end
end
