class WhoamiController < ApplicationController
  # OAuth scope is the gate for machine endpoints — no action_policy needed.
  skip_verify_authorized

  # Machine endpoint guarded by Bearer (OAuth), not browser session.
  # require_oauth_authorization("mcp") in #show enforces authentication.
  skip_before_action :require_browser_account

  # Machine-to-machine OAuth endpoint; tenant context comes from the OAuth
  # application, not from a browser session. Skip the session-based tenant setter
  # so that with ActsAsTenant.require_tenant = true, the endpoint doesn't trigger
  # a NoTenantSet error on authorization.
  skip_before_action :set_current_tenant

  # Temporary protected endpoint proving the OAuth validation half of the loop.
  # h6s.5 will replace this with /mcp/* — the require_oauth_authorization
  # shape is identical there.
  def show
    rodauth_response do
      rodauth.require_oauth_authorization("mcp")
      app   = rodauth.current_oauth_application
      grant = rodauth.authorization_token
      render json: {
        client_id: app[:client_id],
        scope:     grant[:scopes]
      }
    end
  end
end
