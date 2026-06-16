require "sequel/core"

# RodauthMain — Bird's rodauth + rodauth-oauth configuration.
#
# Setup: rodauth-oauth gem loaded, accounts +
# oauth_applications + oauth_grants + oauth_pushed_requests +
# oauth_saml_settings tables migrated.
#
# OAuth features are enabled here: scopes configured, prefix set to "/oauth",
# require_oauth_authorization wired. See spec/requests/oauth_* and the spike
# report at docs/spike-reports/20260425-h6s13-mcp-stack.md for the four
# prerequisites this configuration satisfies.
class RodauthMain < Rodauth::Rails::Auth
  configure do
    # Sequel reuses Active Record's database connection.
    db Sequel.postgres(extensions: :activerecord_connection, keep_reference: false)

    # Specify the controller used for view rendering, CSRF, and callbacks.
    rails_controller { RodauthController }

    # Account table conventions.
    account_status_column :status
    account_password_hash_column :password_hash

    # OAuth: client_credentials grant for CLI + MCP machine clients.
    # RFC 7009 token revocation endpoint (POST /oauth/revoke).
    enable :oauth_client_credentials_grant, :oauth_token_revocation

    # Mount the OAuth endpoints under /oauth (so token endpoint is /oauth/token).
    prefix "/oauth"

    # Bird's three canonical scopes (architecture §8).
    oauth_application_scopes %w[mcp admin explore]

    # 1-hour access tokens.
    oauth_access_token_expires_in 3600

    # Client secrets are bcrypt-hashed at rest (column: client_secret_hash).
    # rodauth-oauth uses BCrypt::Password#== for comparison — constant-time and
    # side-channel-resistant. Critic h6s.3 flagged plaintext String#== as a
    # timing oracle on /oauth/token; fixed by routing comparison through bcrypt.
    oauth_applications_client_secret_hash_column :client_secret_hash

    # OAuth 2.1 token endpoint always speaks JSON — emit JSON error bodies even
    # when the client doesn't send Accept: application/json (RFC 6749 §5.2).
    only_json? true
  end

  # Echo the granted scope in the token response (RFC 6749 §5.1) — the default
  # rodauth-oauth payload omits "scope".
  def json_access_token_payload(oauth_grant)
    payload = super
    scopes_value = oauth_grant[oauth_grants_scopes_column]
    payload["scope"] = scopes_value if scopes_value
    payload
  end

  # Per RFC 6749 §5.2, missing required params (incl. client_id) at the token
  # endpoint must surface as 400 invalid_request, not 401 invalid_client.
  def require_oauth_application
    no_basic_auth = request.env["HTTP_AUTHORIZATION"].to_s !~ /\A *Basic /i
    if no_basic_auth && param_or_nil("client_id").nil?
      redirect_response_error("invalid_request")
    end
    super
  end

  # Per RFC 6749 §5.2, an unrecognized grant_type must surface as
  # unsupported_grant_type, not invalid_request.
  def validate_token_params
    super
    grant_type = param_or_nil("grant_type")
    return unless grant_type
    return if oauth_grant_types_supported.include?(grant_type)

    redirect_response_error("invalid_grant_type")
  end
end
