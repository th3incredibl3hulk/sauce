class RodauthController < ApplicationController
  # Auth forms need a minimal layout that doesn't call current_tenant —
  # that would 503 before rodauth could render. OAuth endpoints emit JSON
  # and ignore the layout entirely.
  layout "authentication"

  # Rodauth actions are middleware-intercepted; no action_policy context available.
  skip_verify_authorized

  # The global require_account before_action set up in ApplicationController
  # would itself bounce rodauth pages back to /login (creating a redirect
  # loop). Skip it here — rodauth manages its own auth state.
  skip_before_action :require_browser_account

  # set_current_tenant resolves current_tenant from the session account.
  # rodauth routes are unauthenticated by design (login, signup, logout), so
  # current_account is nil and set_current_tenant would overwrite whatever
  # ActsAsTenant.current_tenant is already set to (e.g., from middleware) with
  # nil. Skipping it lets the before_create_account / after_create_account hooks
  # read current_tenant if one is set upstream (e.g., a future subdomain resolver
  # or a test's with_tenant block), and fall back to the finch slug otherwise.
  skip_before_action :set_current_tenant

  # Placeholder action wired up by the explicit routes in config/routes.rb
  # for /login, /logout, etc. The rodauth Rack middleware intercepts these
  # paths before they reach Rails routing, so this body is never executed
  # — but Rails needs *some* controller endpoint to register the route.
  #
  # If this action IS executed, the rodauth middleware is misconfigured:
  # requests meant for rodauth are leaking past the Rack layer into Rails
  # routing. Raise so the misconfiguration is immediately visible rather
  # than silently returning 404.
  def noop
    raise "Unreachable: rodauth middleware should intercept #{request.path} " \
          "before it reaches Rails routing — check the middleware stack order."
  end
end
