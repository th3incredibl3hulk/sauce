Rails.application.routes.draw do
  get  "/invites/:tenant_slug/:token/accept", to: "invite_acceptances#show",  as: :accept_invite
  post "/invites/:tenant_slug/:token/accept", to: "invite_acceptances#create"

  get  "/signup/:tenant_slug/:token", to: "signups#show",   as: :accept_signup
  post "/signup/:tenant_slug/:token", to: "signups#create"

  # Define your application routes per the DSL in https://guides.rubyonrails.org/routing.html

  # Reveal health status on /up that returns 200 if the app boots with no exceptions, otherwise 500.
  # Can be used by load balancers and uptime monitors to verify that the app is live.
  get "up" => "rails/health#show", as: :rails_health_check

  # Public liveness probe: proxies Brain /healthz, returns 502 on upstream failure.
  get "healthz" => "healthz#show", as: :healthz

  # Protected proof-of-life endpoint guarded by rodauth.require_oauth_authorization("mcp").
  get "/v1/whoami" => "whoami#show"

  # Render dynamic PWA files from app/views/pwa/* (remember to link manifest in application.html.erb)
  # get "manifest" => "rails/pwa#manifest", as: :pwa_manifest
  # get "service-worker" => "rails/pwa#service_worker", as: :pwa_service_worker

  # UUID constraint for :project_id segments on MCP proxy routes. Brain
  # validates project IDs as UUIDs; constraining at the router means malformed
  # IDs return 404 (routing miss) before they reach any controller or upstream.
  # The upload route omits this constraint — malformed IDs are handled at the
  # controller level by rescuing BrainClient::ValidationError.
  UUID_CONSTRAINT = /[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}/

  resource :settings, only: %i[show update], controller: :settings

  resources :projects, only: %i[index create show destroy] do
    post "notes/upload", to: "source_documents#create", as: :notes_upload
    get  "upload_status", to: "source_documents#status", as: :upload_status
    post "apply_overlay",  to: "projects#apply_overlay",  as: :apply_overlay
    post "toggle_overlay", to: "projects#toggle_overlay", as: :toggle_overlay

    scope module: :projects do
      # Note: Rails uses snake_case URLs (/mcp_servers) — Brain's internal API uses kebab-case (/mcp-servers)
      resources :mcp_servers, only: [ :show, :update ]
      resources :mcp_logs,    only: [ :index, :show ]
    end
  end
  # Only expose PATCH for project updates — PUT is intentionally excluded.
  patch "/projects/:id", to: "projects#update", as: nil, constraints: { id: UUID_CONSTRAINT }
  resources :notes, only: %i[show update destroy] do
    member do
      patch :update_domain
    end
  end

  # MCP gateway: proxies to Brain's /mcp/{admin,explore}/{project_id}.
  # Implemented by McpProxyController via Rack::Proxy. Stateless streamable HTTP — POST only.
  # Brain validates pid as UUID; constrain at the route so malformed pids
  # return 404 (Rails routing miss) before they reach the proxy or upstream.
  MCP_PROJECT_ID_CONSTRAINT = UUID_CONSTRAINT

  post "/mcp/admin/:project_id"   => "mcp_proxy#admin",
                                    as: :mcp_admin_proxy,
                                    constraints: { project_id: MCP_PROJECT_ID_CONSTRAINT }
  post "/mcp/explore/:project_id" => "mcp_proxy#explore",
                                    as: :mcp_explore_proxy,
                                    constraints: { project_id: MCP_PROJECT_ID_CONSTRAINT }

  # Register rodauth-browser paths in the Rails router so they appear in
  # `rails routes`. The rodauth middleware intercepts before these reach
  # Rails, so the action body is never executed.
  get  "/login",           to: "rodauth#noop"
  post "/login",           to: "rodauth#noop"
  post "/logout",          to: "rodauth#noop"
  get  "/create-account",  to: "rodauth#noop"
  post "/create-account",  to: "rodauth#noop"
  get  "/change-password", to: "rodauth#noop"
  post "/change-password", to: "rodauth#noop"
  get  "/close-account",   to: "rodauth#noop"
  post "/close-account",   to: "rodauth#noop"

  # NOTE: POST /remember is handled by the rodauth Roda middleware (remember
  # feature) and is intentionally absent here. Registering it as a noop route
  # would require enabling the remember feature in rodauth configuration first;
  # until then it lives only in middleware space and does not appear in
  # `rails routes` output or the route inventory spec.

  # 302 (not 301) — Cuprite caches permanent redirects, which breaks system
  # specs when the destination changes between examples.
  scope "/settings" do
    resources :invites, only: [ :new, :create, :index ]
    resource  :team,         only: [ :show ],              controller: "settings/team", as: :settings_team
    resources :members,      only: [ :update, :destroy ],  controller: "settings/members"
    resources :team_invites, only: [ :create, :destroy ],  controller: "settings/team_invites"
  end

  root to: redirect("/projects", status: 302)
end
