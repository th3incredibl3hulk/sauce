# frozen_string_literal: true

class HealthzController < ApplicationController
  # No resources to authorize — liveness probes are infrastructure.
  skip_verify_authorized

  # Load balancers and uptime monitors must not be redirected to /login.
  skip_before_action :require_browser_account

  # Liveness probes are machine endpoints, not tenant-scoped user actions. Skip
  # the session-based tenant setter so that with ActsAsTenant.require_tenant = true,
  # unauthenticated probes don't trigger a NoTenantSet error.
  skip_before_action :set_current_tenant

  # Public liveness probe. Proxies Brain's /healthz response and surfaces
  # upstream/network failures as 502 Bad Gateway with a structured JSON body.
  #
  # BrainClient is constructed per-request (not memoized at class load), so
  # that environment changes between deploys/tests — particularly the
  # BIRD_BRAIN_SHARED_SECRET check in BrainClient#initialize — are observed on
  # every invocation. Do not hoist the `BrainClient.new` call out of `#show`
  # without also rethinking the MissingSecret request spec.
  def show
    body = BrainClient.new.healthz
    render json: body
  rescue BrainClient::UpstreamError => e
    if e.upstream_status
      render json: { status: "error", upstream_status: e.upstream_status, reason: "brain returned non-success" }, status: :bad_gateway
    else
      render json: { status: "error", reason: e.message }, status: :bad_gateway
    end
  rescue BrainClient::MissingSecret => e
    render json: { status: "error", reason: e.message }, status: :bad_gateway
  end
end
