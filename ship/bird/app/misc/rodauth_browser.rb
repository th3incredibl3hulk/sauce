require "sequel/core"

# RodauthBrowser — Bird's human (HTML form) auth configuration.
#
# Split from RodauthMain so the OAuth config keeps `only_json? true` while
# browser users get HTML forms, redirects, and CSRF-protected forms.
# Routes: /login, /logout, /create-account (BIRD_OPEN_SIGNUP=1), /change-password, /close-account.
class RodauthBrowser < Rodauth::Rails::Auth
  # Session is granted immediately on signup but the account stays unverified
  # until the user clicks the verification link. After 14 days the session is
  # rejected — long enough to survive a missed weekend, short enough that
  # abandoned signups eventually lapse.
  VERIFY_ACCOUNT_GRACE_PERIOD_SECONDS = 14 * 86_400

  # Typed error so error tracking, monitoring, and any future rescue logic can
  # target the missing-finch-tenant condition specifically instead of swallowing
  # every RuntimeError.
  #
  # Inherits from StandardError (the idiomatic root for application-level,
  # rescue-able errors) rather than RuntimeError. RuntimeError is reserved
  # for the bare `raise "msg"` form; using a named subclass of StandardError
  # is the conventional Ruby pattern and keeps `rescue => e` (which targets
  # StandardError) catching this error.
  class FinchTenantMissing < StandardError; end

  configure do
    # Sequel reuses Active Record's database connection.
    db Sequel.postgres(extensions: :activerecord_connection, keep_reference: false)

    # Same controller and accounts table as RodauthMain.
    rails_controller { RodauthController }

    account_status_column :status
    account_password_hash_column :password_hash

    # Always wire `:create_account` so the route exists; the feature is
    # gated at request time via `before_create_account_route` (see below)
    # so flipping ENV["BIRD_OPEN_SIGNUP"] takes effect within the same boot.
    enable :login, :logout, :create_account, :change_password,
           :close_account, :remember, :verify_account_grace_period

    # Enforce a 12-character minimum on all Rodauth password flows (/create-account,
    # /change-password, /reset-password). Mirrors the AR model validator so both
    # write paths enforce the same floor consistently.
    password_minimum_length 12

    # Failed-form submissions render the form re-painted with errors at 422
    # rather than rodauth's default 401, which is the convention for
    # browser-driven HTML forms.
    login_error_status 422
    no_matching_login_error_status 422
    invalid_password_error_status  422
    unmatched_field_error_status   422
    invalid_field_error_status     422

    # Stash the originally-requested path on the session before bouncing
    # anon users to /login, so successful login redirects back to the page
    # they were trying to reach. Falls through to login_redirect when
    # nothing was stashed.
    login_return_to_requested_location? true

    require_login_error_flash nil
    login_redirect            "/projects"
    logout_redirect           "/login"
    create_account_redirect   "/projects"
    change_password_redirect  "/projects"
    close_account_redirect    "/login"
    require_login_redirect    "/login"

    verify_account_grace_period VERIFY_ACCOUNT_GRACE_PERIOD_SECONDS

    remember_cookie_options httponly: true, secure: !Rails.env.development? && !Rails.env.test?, same_site: :lax
    extend_remember_deadline? true

    # If the login form ticked the "remember me" checkbox (remember=remember),
    # set the remember cookie immediately rather than waiting for the user
    # to visit /remember. rodauth's :remember feature exposes the route but
    # not an automatic post-login hook for the param.
    after_login do
      remember_login if param_or_nil(remember_param) == remember_remember_param_value
    end

    # close_account clears the session automatically but does NOT remove the
    # remember key — a stale cookie could otherwise auto-log-in to a closed account.
    after_close_account do
      remove_remember_key
    end

    # Already-logged-in users hitting /login or /create-account should bounce
    # straight to /projects instead of seeing the form. rodauth's default
    # `already_logged_in` is a no-op (renders the form regardless).
    already_logged_in { redirect "/projects" }

    # Public signup is OFF by default. Flipping BIRD_OPEN_SIGNUP=1 turns
    # /create-account on without requiring an app reboot — both the GET
    # form and POST submission halt with a 404 envelope when the flag
    # isn't set.
    before_create_account_route do
      halt_with_not_found unless ENV["BIRD_OPEN_SIGNUP"] == "1"
    end

    # ADR-005: accounts.tenant_id is NOT NULL with an FK to tenants. The
    # rodauth :create_account feature INSERTs into accounts directly via
    # Sequel, so we must stamp the tenant_id on the row before save_account
    # runs. Single-tenant Bird scopes new signups to the seeded finch tenant.
    #
    # TODO(open-signup readiness): This hook stamps every signup onto the seeded
    # finch tenant. That is correct only while BIRD_OPEN_SIGNUP=0. Before flipping that flag,
    # implement per-account tenant provisioning per ADR-005 follow-up #7.
    before_create_account do
      tenant = resolve_finch_tenant
      raise FinchTenantMissing,
            "finch tenant not seeded — cannot create account" if tenant.nil?
      # Stamp tenant_id directly in the Sequel hash so the INSERT satisfies the
      # NOT NULL constraint. This is the only path that writes tenant_id — the
      # Sequel INSERT carries the correct value durably in a single step.
      account[:tenant_id] = tenant.id
    end

    after_create_account do
      super()
    end

    # /verify-account and /verify-account-resend are mounted by rodauth's
    # :verify_account feature, which is pulled in transitively by
    # :verify_account_grace_period. We need the grace-period behavior
    # (unverified accounts stay logged in for 14 days) but explicitly do
    # NOT want the verify-account surface reachable:
    #   - No SMTP is configured, so resend cannot deliver mail.
    #   - GET /verify-account?key=... would auto-login on a guessed/leaked
    #     verification key — undermining the grace-period model.
    # Halt both with 404 at request time so the routes are inert. (#10, #46)
    before_verify_account_route        { halt_with_not_found }
    before_verify_account_resend_route { halt_with_not_found }

    # rodauth's password-confirmation requirement applies globally; we want
    # it on signup (where the user types the password twice) but not on the
    # change-password screen (single new-password field, current password
    # is separately entered as the auth confirmation).
    require_password_confirmation? { current_route == :create_account }
  end

  # Ensure rodauth feature hooks (e.g. verify_account_grace_period's
  # after_close_account, or any future feature's after_login) are called by
  # forwarding to super. The configure-block hooks (_after_login / _after_close_account)
  # cannot call super — they are registered via define_method where implicit super
  # is unsupported — so we override the generated methods here instead. (#8, #9)
  def after_login
    super
  end

  def after_close_account
    super
  end

  # NOTE: require_login_redirect is intentionally not overridden.
  # rodauth's login_return_to_requested_location? stores the original path in
  # the session and restores it after a successful POST /login. The session-
  # stored path is the actual driver of the post-login redirect; appending a
  # redirect_url query param to the /login URL would be display-only and is
  # not consumed by rodauth's POST handler. (#13, #14, #50)

  # NOTE: This fires a second SELECT (ActiveRecord) after require_account's
  # Sequel SELECT. Eliminating the double query would require refactoring the
  # session layer to share state between the Sequel and AR stacks, which is
  # out of scope for now. The overhead is one indexed PK lookup per request. (#42)
  def logged_in_account
    return nil unless logged_in?
    account_id = session_value
    # Account is acts_as_tenant-scoped, but auth lookup runs BEFORE the request
    # has resolved a current_tenant — without bypassing the tenant scope here,
    # the lookup raises NoTenantSet and breaks every authenticated request.
    # Cross-tenant exposure isn't a concern at this seam: account_id comes
    # from the trusted session cookie, not user input.
    ActsAsTenant.without_tenant { Account.find_by(id: account_id) }
  end

  # Catch stale-CSRF on auth form POSTs (browser back + resubmit, expired
  # tab, slow user) and redirect the user back to the GET form with a
  # friendly flash. Without this override, ActionController::InvalidAuth-
  # enticityToken escapes the rodauth middleware and surfaces as a raw
  # Rails 500 page — `rescue_from` on ApplicationController doesn't catch
  # it because the error fires inside the Roda stack, before any Rails
  # action runs.
  #
  # Real CSRF attacks remain blocked: the redirect lands on the form GET
  # which mints a fresh authenticity_token tied to the user's actual
  # session, so a forged submission with a stale token can't bypass the
  # check — it just bounces, same as the legitimate stale-tab case.
  # POST-only routes (/logout, /close-account) have no GET counterpart in
  # rodauth, so redirecting back to `request.path` would land on a 404 (or
  # a stale rendered page, depending on the upstream router). Bounce those
  # to /login instead — there's no useful form to re-render, and asking
  # the user to sign in again is the least-surprising recovery. (#47)
  #
  # When adding a new POST-only rodauth route (one with no matching GET
  # handler in rodauth), add its path here too — otherwise stale-CSRF
  # there will redirect to itself and 404. POST-with-GET routes
  # (/login, /create-account, /change-password) deliberately stay out
  # of this list and re-render their form on stale-CSRF.
  POST_ONLY_STALE_CSRF_REDIRECT_PATHS = %w[/logout /close-account].freeze

  def check_csrf
    super
  rescue ActionController::InvalidAuthenticityToken
    set_redirect_error_flash ApplicationController::SESSION_EXPIRED_MSG
    request_path = request.path
    redirect(POST_ONLY_STALE_CSRF_REDIRECT_PATHS.include?(request_path) ? "/login" : request_path)
  end

  private

  def resolve_finch_tenant
    ActsAsTenant.current_tenant || Tenant.find_by(slug: Tenant::FINCH_SLUG)
  end

  # Halt the current rodauth route with a plain-text 404. Used by the
  # `before_*_route` hooks above to make routes inert without disabling
  # the underlying feature (we still want :verify_account_grace_period's
  # transitive behavior, just not its routes).
  def halt_with_not_found
    response.status = 404
    response.headers["Content-Type"] = "text/plain"
    response.write("Not Found")
    request.halt
  end
end
