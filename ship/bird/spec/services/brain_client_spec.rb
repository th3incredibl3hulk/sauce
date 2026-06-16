require "rails_helper"

# ---------------------------------------------------------------------------
# Principal-header contract (found in ship/brain/internal/api/auth.go)
#
# Brain's RequireSharedSecret middleware reads X-Finch-Principal and stores it
# in context, but it is NOT required — an absent header is accepted and stored
# as "". The required identity header is X-Finch-Tenant (tenant.go), which
# must be a parseable non-nil UUID. BrainClient must forward both:
#   - Authorization: Bearer <secret>  (enforced, fails 401 without it)
#   - X-Finch-Tenant: <uuid>          (enforced, fails 400 without it)
#   - X-Finch-Principal: <value>      (forwarded but not required by Brain)
#
# Error envelope from Brain (response.go RespondError):
#   {"error": "<message>", "code": "<code_string>"}  — flat, NOT nested
#   not_found       → BrainClient::NotFound        (subclass of UpstreamError)
#   invalid_request → BrainClient::ValidationError  (subclass of UpstreamError)
#   unauthorized    → BrainClient::Unauthorized     (subclass of UpstreamError)
#   conflict        → BrainClient::Conflict         (subclass of UpstreamError)
#
#   DEAD CODE: code "validation" was a fictional fixture — Brain never emits it.
#   It must fall through to generic UpstreamError, NOT raise ValidationError.
# ---------------------------------------------------------------------------

RSpec.shared_context "with brain client env" do
  around do |example|
    saved_secret = ENV["BIRD_BRAIN_SHARED_SECRET"]
    saved_addr   = ENV["FINCH_BRAIN_ADDR"]
    ENV["BIRD_BRAIN_SHARED_SECRET"] = "test-secret"
    ENV["FINCH_BRAIN_ADDR"]         = "127.0.0.1:8080"
    example.run
  ensure
    ENV["BIRD_BRAIN_SHARED_SECRET"] = saved_secret
    ENV["FINCH_BRAIN_ADDR"]         = saved_addr
  end
end

RSpec.describe BrainClient do
  let(:json_headers) do
    { "Content-Type" => "application/json", "X-Finch-Resolved-Tenant" => tenant_id }
  end
  let(:auth_header) { { "Authorization" => "Bearer test-secret" } }
  let(:note_id)     { "b2c3d4e5-f6a7-8901-bcde-f12345678901" }
  let(:project_id)  { "a1b2c3d4-e5f6-7890-abcd-ef1234567890" }
  let(:tenant_id)   { "550e8400-e29b-41d4-a716-446655440000" }
  # ---------------------------------------------------------------------------
  # Shared helpers for the 12 new public methods
  # ---------------------------------------------------------------------------
  #
  # All protected routes require:
  #   Authorization: Bearer test-secret
  #   X-Finch-Tenant: <uuid>
  # X-Finch-Principal is forwarded but not required by Brain.
  #
  # Error envelope (Brain response.go):
  #   {"error": "<message>", "code": "<code>"}
  # ---------------------------------------------------------------------------

  let(:base_url)    { "http://127.0.0.1:8080" }

  describe "MissingSecret" do
    it "is a subclass of StandardError" do
      expect(BrainClient::MissingSecret.ancestors).to include(StandardError)
    end
  end

  describe "UpstreamError" do
    it "is defined as a subclass of StandardError" do
      expect(defined?(BrainClient::UpstreamError)).to eq("constant")
      expect(BrainClient::UpstreamError.ancestors).to include(StandardError)
    end

    it "exposes the upstream HTTP status when present" do
      err = BrainClient::UpstreamError.new("brain returned non-success", upstream_status: 503)
      expect(err.upstream_status).to eq(503)
      expect(err.message).to eq("brain returned non-success")
    end

    it "permits a nil upstream_status for network-layer failures" do
      err = BrainClient::UpstreamError.new("connection refused")
      expect(err.upstream_status).to be_nil
    end
  end

  describe "#initialize" do
    context "when BIRD_BRAIN_SHARED_SECRET is unset" do
      around do |example|
        saved = ENV.delete("BIRD_BRAIN_SHARED_SECRET")
        example.run
      ensure
        ENV["BIRD_BRAIN_SHARED_SECRET"] = saved if saved
      end

      it "raises BrainClient::MissingSecret" do
        expect { described_class.new }.to raise_error(described_class::MissingSecret)
      end
    end

    context "when BIRD_BRAIN_SHARED_SECRET is empty" do
      around do |example|
        saved = ENV["BIRD_BRAIN_SHARED_SECRET"]
        ENV["BIRD_BRAIN_SHARED_SECRET"] = ""
        example.run
      ensure
        ENV["BIRD_BRAIN_SHARED_SECRET"] = saved
      end

      it "raises BrainClient::MissingSecret" do
        expect { described_class.new }.to raise_error(described_class::MissingSecret)
      end
    end
  end

  # ---------------------------------------------------------------------------
  # New error subclasses introduced in this bead
  # ---------------------------------------------------------------------------

  describe "NotFound" do
    it "is defined as a subclass of BrainClient::UpstreamError" do
      expect(defined?(BrainClient::NotFound)).to eq("constant")
      expect(BrainClient::NotFound.ancestors).to include(BrainClient::UpstreamError)
    end
  end

  describe "ValidationError" do
    it "is defined as a subclass of BrainClient::UpstreamError" do
      expect(defined?(BrainClient::ValidationError)).to eq("constant")
      expect(BrainClient::ValidationError.ancestors).to include(BrainClient::UpstreamError)
    end
  end

  # ---------------------------------------------------------------------------
  # RED2: New typed error subclasses (issues #3, #4, #1-alias)
  # ---------------------------------------------------------------------------

  describe "InvalidRequest alias" do
    it "is defined as an alias for BrainClient::ValidationError" do
      expect(defined?(BrainClient::InvalidRequest)).to eq("constant")
      expect(BrainClient::InvalidRequest).to equal(BrainClient::ValidationError)
    end
  end

  describe "Unauthorized" do
    it "is defined as a subclass of BrainClient::UpstreamError" do
      expect(defined?(BrainClient::Unauthorized)).to eq("constant")
      expect(BrainClient::Unauthorized.ancestors).to include(BrainClient::UpstreamError)
    end
  end

  describe "Conflict" do
    it "is defined as a subclass of BrainClient::UpstreamError" do
      expect(defined?(BrainClient::Conflict)).to eq("constant")
      expect(BrainClient::Conflict.ancestors).to include(BrainClient::UpstreamError)
    end
  end

  describe "TenantRequired" do
    it "is defined as a subclass of ArgumentError" do
      expect(defined?(BrainClient::TenantRequired)).to eq("constant")
      expect(BrainClient::TenantRequired.ancestors).to include(ArgumentError)
    end
  end

  describe "SEARCH_MAX_LIMIT" do
    it "is defined as 200 (Brain's maxSearchLimit)" do
      expect(BrainClient::SEARCH_MAX_LIMIT).to eq(200)
    end
  end

  describe "#healthz" do
    around do |example|
      saved_secret = ENV["BIRD_BRAIN_SHARED_SECRET"]
      saved_addr   = ENV["FINCH_BRAIN_ADDR"]
      ENV["BIRD_BRAIN_SHARED_SECRET"] = "test-secret"
      ENV["FINCH_BRAIN_ADDR"]         = "127.0.0.1:8080"
      example.run
    ensure
      ENV["BIRD_BRAIN_SHARED_SECRET"] = saved_secret
      ENV["FINCH_BRAIN_ADDR"]         = saved_addr
    end

    let(:brain_url) { "http://127.0.0.1:8080/healthz" }

    context "when the client has no tenant_id" do
      it "omits the X-Finch-Tenant header" do
        WebMock.stub_request(:get, brain_url).to_return(status: 200, body: '{"status":"ok"}')

        described_class.new.healthz

        expect(WebMock).to have_requested(:get, brain_url)
          .with { |req| !req.headers.key?("X-Finch-Tenant") }.once
      end
    end

    context "when Brain returns 200 with JSON" do
      it "returns the parsed JSON body" do
        WebMock.stub_request(:get, brain_url)
          .to_return(status: 200, body: '{"status":"ok","version":"0.1.0"}', headers: { "Content-Type" => "application/json" })

        expect(described_class.new.healthz).to eq("status" => "ok", "version" => "0.1.0")
      end

      it "sends Authorization: Bearer <secret>" do
        WebMock.stub_request(:get, brain_url)
          .with(headers: { "Authorization" => "Bearer test-secret" })
          .to_return(status: 200, body: '{"status":"ok"}')

        described_class.new.healthz

        expect(WebMock).to have_requested(:get, brain_url)
          .with(headers: { "Authorization" => "Bearer test-secret" }).once
      end
    end

    context "when Brain returns a non-2xx status" do
      it "raises BrainClient::UpstreamError carrying the upstream status (5xx)" do
        WebMock.stub_request(:get, brain_url).to_return(status: 503, body: '{"status":"degraded"}')

        expect { described_class.new.healthz }.to raise_error(BrainClient::UpstreamError) do |err|
          expect(err.upstream_status).to eq(503)
        end
      end

      it "raises BrainClient::UpstreamError on 4xx as well" do
        WebMock.stub_request(:get, brain_url).to_return(status: 401, body: "")

        expect { described_class.new.healthz }.to raise_error(BrainClient::UpstreamError) do |err|
          expect(err.upstream_status).to eq(401)
        end
      end

      it "treats 299 as success and 300 as upstream error (boundary)" do
        WebMock.stub_request(:get, brain_url).to_return(status: 300, body: '{"status":"redirect"}')

        expect { described_class.new.healthz }.to raise_error(BrainClient::UpstreamError) do |err|
          expect(err.upstream_status).to eq(300)
        end
      end

      it "still attaches Authorization: Bearer <secret> on the failing request" do
        WebMock.stub_request(:get, brain_url).to_return(status: 503, body: "")

        expect { described_class.new.healthz }.to raise_error(BrainClient::UpstreamError)

        expect(WebMock).to have_requested(:get, brain_url)
          .with(headers: { "Authorization" => "Bearer test-secret" }).once
      end
    end

    context "when the network call raises" do
      it "wraps Errno::ECONNREFUSED in BrainClient::UpstreamError with nil upstream_status" do
        WebMock.stub_request(:get, brain_url).to_raise(Errno::ECONNREFUSED.new("connection refused"))

        expect { described_class.new.healthz }.to raise_error(BrainClient::UpstreamError) do |err|
          expect(err.upstream_status).to be_nil
          expect(err.message).to match(/connection refused/i)
        end
      end

      it "wraps Net::ReadTimeout in BrainClient::UpstreamError" do
        WebMock.stub_request(:get, brain_url).to_raise(Net::ReadTimeout)

        expect { described_class.new.healthz }.to raise_error(BrainClient::UpstreamError) do |err|
          expect(err.upstream_status).to be_nil
        end
      end

      it "wraps Net::OpenTimeout in BrainClient::UpstreamError" do
        WebMock.stub_request(:get, brain_url).to_raise(Net::OpenTimeout)

        expect { described_class.new.healthz }.to raise_error(BrainClient::UpstreamError) do |err|
          expect(err.upstream_status).to be_nil
        end
      end

      it "still attaches Authorization: Bearer <secret> on the failing request" do
        WebMock.stub_request(:get, brain_url)
          .to_raise(Errno::ECONNREFUSED.new("connection refused"))

        expect { described_class.new.healthz }.to raise_error(BrainClient::UpstreamError)

        expect(WebMock).to have_requested(:get, brain_url)
          .with(headers: { "Authorization" => "Bearer test-secret" }).once
      end
    end
  end



  # Helper to build a client with a tenant injected
  def client_with_tenant(t_id = tenant_id)
    described_class.new(tenant_id: t_id)
  end

  # ---------------------------------------------------------------------------
  # RED2: tenant_id required guard (issue #5)
  # Design: keep tenant_id: optional at constructor (preserves #healthz callers).
  # Each protected method raises BrainClient::TenantRequired when @tenant_id is
  # nil or empty — no network call is attempted.
  # ---------------------------------------------------------------------------
  describe "tenant_id guard" do
    include_context "with brain client env"

    context "when constructed without tenant_id:" do
      let(:client_no_tenant) { described_class.new }

      it "raises BrainClient::TenantRequired on list_projects with no network call" do
        WebMock.reset!
        expect { client_no_tenant.list_projects }.to raise_error(BrainClient::TenantRequired) do |err|
          expect(err.message).to match(/tenant/i)
        end
        expect(WebMock).not_to have_requested(:get, /.*/)
      end

      it "raises BrainClient::TenantRequired on get_project with no network call" do
        WebMock.reset!
        expect { client_no_tenant.get_project("any-id") }.to raise_error(BrainClient::TenantRequired)
        expect(WebMock).not_to have_requested(:get, /.*/)
      end

      it "raises BrainClient::TenantRequired on create_project with no network call" do
        WebMock.reset!
        expect { client_no_tenant.create_project(name: "x") }.to raise_error(BrainClient::TenantRequired)
        expect(WebMock).not_to have_requested(:post, /.*/)
      end

      it "raises BrainClient::TenantRequired on delete_project with no network call" do
        WebMock.reset!
        expect { client_no_tenant.delete_project("any-id") }.to raise_error(BrainClient::TenantRequired)
        expect(WebMock).not_to have_requested(:delete, /.*/)
      end

      it "raises BrainClient::TenantRequired on list_notes with no network call" do
        WebMock.reset!
        expect { client_no_tenant.list_notes("any-id") }.to raise_error(BrainClient::TenantRequired)
        expect(WebMock).not_to have_requested(:get, /.*/)
      end

      it "raises BrainClient::TenantRequired on create_note with no network call" do
        WebMock.reset!
        expect { client_no_tenant.create_note("any-id", title: "x") }.to raise_error(BrainClient::TenantRequired)
        expect(WebMock).not_to have_requested(:post, /.*/)
      end

      it "raises BrainClient::TenantRequired on get_note with no network call" do
        WebMock.reset!
        expect { client_no_tenant.get_note("any-id") }.to raise_error(BrainClient::TenantRequired)
        expect(WebMock).not_to have_requested(:get, /.*/)
      end

      it "raises BrainClient::TenantRequired on replace_note with no network call" do
        WebMock.reset!
        expect { client_no_tenant.replace_note("any-id", title: "x", body: "") }.to raise_error(BrainClient::TenantRequired)
        expect(WebMock).not_to have_requested(:put, /.*/)
      end

      it "raises BrainClient::TenantRequired on delete_note with no network call" do
        WebMock.reset!
        expect { client_no_tenant.delete_note("any-id") }.to raise_error(BrainClient::TenantRequired)
        expect(WebMock).not_to have_requested(:delete, /.*/)
      end

      it "raises BrainClient::TenantRequired on create_link with no network call" do
        WebMock.reset!
        expect { client_no_tenant.create_link("any-id", to_note: "other-id") }.to raise_error(BrainClient::TenantRequired)
        expect(WebMock).not_to have_requested(:post, /.*/)
      end

      it "raises BrainClient::TenantRequired on list_references with no network call" do
        WebMock.reset!
        expect { client_no_tenant.list_references("any-id") }.to raise_error(BrainClient::TenantRequired)
        expect(WebMock).not_to have_requested(:get, /.*/)
      end

      it "raises BrainClient::TenantRequired on search with no network call" do
        WebMock.reset!
        expect { client_no_tenant.search("any-id", q: "hello") }.to raise_error(BrainClient::TenantRequired)
        expect(WebMock).not_to have_requested(:get, /.*/)
      end

      # F49: parallel guard for #update_project — was missing from this group.
      it "raises BrainClient::TenantRequired on update_project with no network call" do
        WebMock.reset!
        expect { client_no_tenant.update_project("any-id", name: "x") }.to raise_error(BrainClient::TenantRequired)
        expect(WebMock).not_to have_requested(:patch, /.*/)
      end

      it "does NOT raise on healthz (healthz is not a protected method)" do
        WebMock.stub_request(:get, "http://127.0.0.1:8080/healthz")
          .to_return(status: 200, body: '{"status":"ok"}')
        expect { client_no_tenant.healthz }.not_to raise_error
      end
    end

    context "when constructed with tenant_id: '' (empty string)" do
      let(:client_empty_tenant) { described_class.new(tenant_id: "") }

      it "raises BrainClient::TenantRequired on list_projects" do
        WebMock.reset!
        expect { client_empty_tenant.list_projects }.to raise_error(BrainClient::TenantRequired)
        expect(WebMock).not_to have_requested(:get, /.*/)
      end
    end
  end

  # ---------------------------------------------------------------------------
  # #list_projects — GET /v1/projects
  # ---------------------------------------------------------------------------
  describe "#list_projects" do
    include_context "with brain client env"

    let(:url) { "#{base_url}/v1/projects" }
    let(:project_json) do
      {
        "id"          => project_id,
        "name"        => "My Project",
        "description" => "A description",
        "created_at"  => "2026-01-01T00:00:00Z",
        "updated_at"  => "2026-01-01T00:00:00Z"
      }
    end

    context "when Brain returns 200" do
      before do
        WebMock.stub_request(:get, url)
          .to_return(
            status: 200,
            body: { "projects" => [ project_json ] }.to_json,
            headers: json_headers
          )
      end

      it "issues a GET request to /v1/projects" do
        client_with_tenant.list_projects
        expect(WebMock).to have_requested(:get, url).once
      end

      it "returns a hash with a 'projects' key containing an array" do
        result = client_with_tenant.list_projects
        expect(result).to eq("projects" => [ project_json ])
      end

      it "sends Authorization: Bearer <secret>" do
        client_with_tenant.list_projects
        expect(WebMock).to have_requested(:get, url)
          .with(headers: auth_header).once
      end

      it "sends X-Finch-Tenant header" do
        client_with_tenant.list_projects
        expect(WebMock).to have_requested(:get, url)
          .with(headers: { "X-Finch-Tenant" => tenant_id }).once
      end
    end

    context "when Brain returns 404 with code 'not_found'" do
      before do
        WebMock.stub_request(:get, url)
          .to_return(
            status: 404,
            body: { "error" => "not found", "code" => "not_found" }.to_json,
            headers: json_headers
          )
      end

      it "raises BrainClient::NotFound (exact class, not generic UpstreamError)" do
        expect { client_with_tenant.list_projects }.to raise_error(BrainClient::NotFound) do |err|
          expect(err).to be_an_instance_of(BrainClient::NotFound)
        end
      end

      it "carries upstream_status 404" do
        expect { client_with_tenant.list_projects }.to raise_error(BrainClient::NotFound) do |err|
          expect(err.upstream_status).to eq(404)
        end
      end
    end

    # RED2 issue #1: Brain emits code "invalid_request", NOT "validation".
    context "when Brain returns 400 with code 'invalid_request'" do
      before do
        WebMock.stub_request(:get, url)
          .to_return(
            status: 400,
            body: { "error" => "invalid request", "code" => "invalid_request" }.to_json,
            headers: json_headers
          )
      end

      it "raises BrainClient::ValidationError (exact class, not generic UpstreamError)" do
        expect { client_with_tenant.list_projects }.to raise_error(BrainClient::ValidationError) do |err|
          expect(err).to be_an_instance_of(BrainClient::ValidationError)
        end
      end

      it "carries upstream_status 400" do
        expect { client_with_tenant.list_projects }.to raise_error(BrainClient::ValidationError) do |err|
          expect(err.upstream_status).to eq(400)
        end
      end
    end

    # RED2 issue #2: code "validation" is a dead branch — must fall through to UpstreamError.
    context "when Brain returns 400 with code 'validation' (fictional/dead code)" do
      before do
        WebMock.stub_request(:get, url)
          .to_return(
            status: 400,
            body: { "error" => "invalid request", "code" => "validation" }.to_json,
            headers: json_headers
          )
      end

      it "raises generic BrainClient::UpstreamError, NOT ValidationError" do
        expect { client_with_tenant.list_projects }.to raise_error(BrainClient::UpstreamError) do |err|
          # Exact-class — pin the fallthrough so a mutation that swaps the
          # default error class (e.g. fetch(error_code, NotFound)) is caught.
          expect(err).to be_an_instance_of(BrainClient::UpstreamError)
        end
      end
    end

    # parse_error_envelope accepts a nested shape:
    #   {"error": {"message": "...", "code": "..."}}
    # The nested message must surface in the raised exception, and the nested
    # code must drive dispatch to the correct typed exception class.
    context "when Brain returns an error envelope with a nested {error: {message, code}} shape" do
      before do
        WebMock.stub_request(:get, url)
          .to_return(
            status: 400,
            body: { "error" => { "message" => "name field is required", "code" => "invalid_request" } }.to_json,
            headers: json_headers
          )
      end

      it "surfaces the nested message in the raised exception and dispatches by nested code" do
        expect { client_with_tenant.list_projects }.to raise_error(BrainClient::ValidationError) do |err|
          expect(err).to be_an_instance_of(BrainClient::ValidationError)
          expect(err.message).to eq("name field is required")
          expect(err.upstream_status).to eq(400)
        end
      end
    end

    context "when Brain returns 500" do
      before do
        WebMock.stub_request(:get, url)
          .to_return(status: 500, body: { "error" => "internal", "code" => "internal" }.to_json, headers: { "X-Finch-Resolved-Tenant" => tenant_id })
      end

      it "raises BrainClient::UpstreamError with upstream_status 500" do
        expect { client_with_tenant.list_projects }.to raise_error(BrainClient::UpstreamError) do |err|
          expect(err.upstream_status).to eq(500)
        end
      end
    end

    # RED2 issue #3: 401 "unauthorized" maps to BrainClient::Unauthorized.
    context "when Brain returns 401 with code 'unauthorized'" do
      before do
        WebMock.stub_request(:get, url)
          .to_return(
            status: 401,
            body: { "error" => "invalid token", "code" => "unauthorized" }.to_json,
            headers: json_headers
          )
      end

      it "raises BrainClient::Unauthorized (exact class, not generic UpstreamError)" do
        expect { client_with_tenant.list_projects }.to raise_error(BrainClient::Unauthorized) do |err|
          expect(err).to be_an_instance_of(BrainClient::Unauthorized)
          expect(err.upstream_status).to eq(401)
        end
      end
    end

    # RED2 issue #11: empty collection.
    context "when Brain returns 200 with an empty projects array" do
      before do
        WebMock.stub_request(:get, url)
          .to_return(
            status: 200,
            body: { "projects" => [] }.to_json,
            headers: json_headers
          )
      end

      it "returns a hash with an empty 'projects' array (not nil, not missing)" do
        result = client_with_tenant.list_projects
        expect(result).to eq("projects" => [])
        expect(result["projects"]).to be_an(Array)
        expect(result["projects"].size).to eq(0)
      end
    end

    # RED2 issue #11: non-JSON 2xx body.
    context "when Brain returns 200 with an HTML body (content-type mismatch)" do
      before do
        WebMock.stub_request(:get, url)
          .to_return(
            status: 200,
            body: "<html><body>gateway error</body></html>",
            headers: { "Content-Type" => "text/html", "X-Finch-Resolved-Tenant" => tenant_id }
          )
      end

      it "raises BrainClient::UpstreamError instead of crashing with JSON::ParserError" do
        expect { client_with_tenant.list_projects }.to raise_error(BrainClient::UpstreamError)
      end
    end

    # RED2 issue #11: null JSON body on 200.
    context "when Brain returns 200 with JSON null body" do
      before do
        WebMock.stub_request(:get, url)
          .to_return(
            status: 200,
            body: "null",
            headers: json_headers
          )
      end

      it "raises BrainClient::UpstreamError rather than returning nil" do
        expect { client_with_tenant.list_projects }.to raise_error(BrainClient::UpstreamError)
      end
    end

    context "when the network call raises Errno::ECONNREFUSED" do
      before { WebMock.stub_request(:get, url).to_raise(Errno::ECONNREFUSED) }

      it "raises BrainClient::UpstreamError with nil upstream_status" do
        expect { client_with_tenant.list_projects }.to raise_error(BrainClient::UpstreamError) do |err|
          expect(err.upstream_status).to be_nil
        end
      end
    end

    # RED2 issue #6: NETWORK_FAILURES breadth — one method covers each new exception class.
    context "when the network raises SocketError (DNS failure)" do
      before { WebMock.stub_request(:get, url).to_raise(SocketError.new("getaddrinfo: Name or service not known")) }

      it "wraps SocketError in BrainClient::UpstreamError with nil upstream_status" do
        expect { client_with_tenant.list_projects }.to raise_error(BrainClient::UpstreamError) do |err|
          expect(err.upstream_status).to be_nil
          expect(err.message).to match(/Name or service not known/i)
        end
      end
    end

    context "when the network raises Errno::EHOSTUNREACH" do
      before { WebMock.stub_request(:get, url).to_raise(Errno::EHOSTUNREACH.new("No route to host")) }

      it "wraps Errno::EHOSTUNREACH in BrainClient::UpstreamError with nil upstream_status" do
        expect { client_with_tenant.list_projects }.to raise_error(BrainClient::UpstreamError) do |err|
          expect(err.upstream_status).to be_nil
        end
      end
    end

    context "when the network raises Errno::ENETUNREACH" do
      before { WebMock.stub_request(:get, url).to_raise(Errno::ENETUNREACH.new("Network unreachable")) }

      it "wraps Errno::ENETUNREACH in BrainClient::UpstreamError with nil upstream_status" do
        expect { client_with_tenant.list_projects }.to raise_error(BrainClient::UpstreamError) do |err|
          expect(err.upstream_status).to be_nil
        end
      end
    end

    context "when the network raises Errno::ECONNRESET" do
      before { WebMock.stub_request(:get, url).to_raise(Errno::ECONNRESET.new("Connection reset by peer")) }

      it "wraps Errno::ECONNRESET in BrainClient::UpstreamError with nil upstream_status" do
        expect { client_with_tenant.list_projects }.to raise_error(BrainClient::UpstreamError) do |err|
          expect(err.upstream_status).to be_nil
        end
      end
    end

    context "when the network raises EOFError" do
      before { WebMock.stub_request(:get, url).to_raise(EOFError.new("end of file reached")) }

      it "wraps EOFError in BrainClient::UpstreamError with nil upstream_status" do
        expect { client_with_tenant.list_projects }.to raise_error(BrainClient::UpstreamError) do |err|
          expect(err.upstream_status).to be_nil
        end
      end
    end

    context "when the network raises IOError" do
      before { WebMock.stub_request(:get, url).to_raise(IOError.new("stream closed")) }

      it "wraps IOError in BrainClient::UpstreamError with nil upstream_status" do
        expect { client_with_tenant.list_projects }.to raise_error(BrainClient::UpstreamError) do |err|
          expect(err.upstream_status).to be_nil
        end
      end
    end

    context "when the network raises Net::HTTPBadResponse" do
      before { WebMock.stub_request(:get, url).to_raise(Net::HTTPBadResponse.new("wrong status line")) }

      it "wraps Net::HTTPBadResponse in BrainClient::UpstreamError with nil upstream_status" do
        expect { client_with_tenant.list_projects }.to raise_error(BrainClient::UpstreamError) do |err|
          expect(err.upstream_status).to be_nil
        end
      end
    end

    # RED2 issue #11: Content-Type sent on POST (tested here on GET to confirm absence).
    # The POST/PUT Content-Type contract is tested under #create_project and #replace_note.
  end

  # ---------------------------------------------------------------------------
  # #create_project — POST /v1/projects
  # ---------------------------------------------------------------------------
  describe "#create_project" do
    include_context "with brain client env"

    let(:url) { "#{base_url}/v1/projects" }
    let(:created_project) do
      {
        "id"          => project_id,
        "name"        => "New Project",
        "description" => "Desc",
        "created_at"  => "2026-01-01T00:00:00Z",
        "updated_at"  => "2026-01-01T00:00:00Z"
      }
    end

    context "when Brain returns 201" do
      before do
        WebMock.stub_request(:post, url)
          .to_return(
            status: 201,
            body: created_project.to_json,
            headers: json_headers
          )
      end

      it "issues a POST request to /v1/projects" do
        client_with_tenant.create_project(name: "New Project", description: "Desc")
        expect(WebMock).to have_requested(:post, url).once
      end

      it "sends name and description in the JSON body" do
        client_with_tenant.create_project(name: "New Project", description: "Desc")
        expect(WebMock).to have_requested(:post, url)
          .with(body: hash_including("name" => "New Project", "description" => "Desc")).once
      end

      it "returns the parsed project hash" do
        result = client_with_tenant.create_project(name: "New Project", description: "Desc")
        expect(result).to eq(created_project)
      end

      it "sends Authorization: Bearer <secret>" do
        client_with_tenant.create_project(name: "New Project")
        expect(WebMock).to have_requested(:post, url)
          .with(headers: auth_header).once
      end

      it "sends X-Finch-Tenant header" do
        client_with_tenant.create_project(name: "New Project")
        expect(WebMock).to have_requested(:post, url)
          .with(headers: { "X-Finch-Tenant" => tenant_id }).once
      end

      it "omits description key from body when not provided" do
        client_with_tenant.create_project(name: "New Project")
        expect(WebMock).to have_requested(:post, url)
          .with { |req| !JSON.parse(req.body).key?("description") }.once
      end

      # RED2 issue #11: Content-Type: application/json on POST.
      it "sends Content-Type: application/json on the POST request" do
        client_with_tenant.create_project(name: "New Project", description: "Desc")
        expect(WebMock).to have_requested(:post, url)
          .with(headers: { "Content-Type" => "application/json" }).once
      end
    end

    # RED2 issue #1: Brain emits code "invalid_request", NOT "validation".
    context "when Brain returns 400 with code 'invalid_request'" do
      before do
        WebMock.stub_request(:post, url)
          .to_return(
            status: 400,
            body: { "error" => "name is required", "code" => "invalid_request" }.to_json,
            headers: json_headers
          )
      end

      it "raises BrainClient::ValidationError (exact class, not generic UpstreamError)" do
        expect { client_with_tenant.create_project(name: "") }.to raise_error(BrainClient::ValidationError) do |err|
          expect(err).to be_an_instance_of(BrainClient::ValidationError)
        end
      end
    end

    # RED2 issue #4: 409 "conflict" maps to BrainClient::Conflict.
    # Not directly possible from create_project, but we verify the code dispatch here.
    context "when Brain returns 401 with code 'unauthorized'" do
      before do
        WebMock.stub_request(:post, url)
          .to_return(
            status: 401,
            body: { "error" => "missing authorization", "code" => "unauthorized" }.to_json,
            headers: json_headers
          )
      end

      it "raises BrainClient::Unauthorized (exact class, not generic UpstreamError)" do
        expect { client_with_tenant.create_project(name: "X") }.to raise_error(BrainClient::Unauthorized) do |err|
          expect(err).to be_an_instance_of(BrainClient::Unauthorized)
          expect(err.upstream_status).to eq(401)
        end
      end
    end

    context "when Brain returns 500" do
      before do
        WebMock.stub_request(:post, url)
          .to_return(status: 500, body: "", headers: { "X-Finch-Resolved-Tenant" => tenant_id })
      end

      it "raises BrainClient::UpstreamError with upstream_status 500" do
        expect { client_with_tenant.create_project(name: "X") }.to raise_error(BrainClient::UpstreamError) do |err|
          expect(err.upstream_status).to eq(500)
        end
      end
    end

    context "when the network call raises Errno::ECONNREFUSED" do
      before { WebMock.stub_request(:post, url).to_raise(Errno::ECONNREFUSED) }

      it "raises BrainClient::UpstreamError with nil upstream_status" do
        expect { client_with_tenant.create_project(name: "X") }.to raise_error(BrainClient::UpstreamError) do |err|
          expect(err.upstream_status).to be_nil
        end
      end
    end
  end

  # ---------------------------------------------------------------------------
  # #get_project — GET /v1/projects/{id}
  # ---------------------------------------------------------------------------
  describe "#get_project" do
    include_context "with brain client env"

    let(:url) { "#{base_url}/v1/projects/#{project_id}" }
    let(:project_body) do
      {
        "id"          => project_id,
        "name"        => "My Project",
        "description" => "",
        "created_at"  => "2026-01-01T00:00:00Z",
        "updated_at"  => "2026-01-01T00:00:00Z"
      }
    end

    context "when Brain returns 200" do
      before do
        WebMock.stub_request(:get, url)
          .to_return(status: 200, body: project_body.to_json, headers: json_headers)
      end

      it "issues a GET to /v1/projects/{id}" do
        client_with_tenant.get_project(project_id)
        expect(WebMock).to have_requested(:get, url).once
      end

      it "returns the parsed project hash" do
        expect(client_with_tenant.get_project(project_id)).to eq(project_body)
      end

      it "sends Authorization: Bearer <secret>" do
        client_with_tenant.get_project(project_id)
        expect(WebMock).to have_requested(:get, url).with(headers: auth_header).once
      end

      it "sends X-Finch-Tenant header" do
        client_with_tenant.get_project(project_id)
        expect(WebMock).to have_requested(:get, url)
          .with(headers: { "X-Finch-Tenant" => tenant_id }).once
      end
    end

    context "when Brain returns 404 with code 'not_found'" do
      before do
        WebMock.stub_request(:get, url)
          .to_return(
            status: 404,
            body: { "error" => "project not found", "code" => "not_found" }.to_json,
            headers: json_headers
          )
      end

      it "raises BrainClient::NotFound with upstream_status 404 (exact class)" do
        expect { client_with_tenant.get_project(project_id) }.to raise_error(BrainClient::NotFound) do |err|
          expect(err).to be_an_instance_of(BrainClient::NotFound)
          expect(err.upstream_status).to eq(404)
        end
      end
    end

    context "when Brain returns 500" do
      before { WebMock.stub_request(:get, url).to_return(status: 500, body: "", headers: { "X-Finch-Resolved-Tenant" => tenant_id }) }

      it "raises BrainClient::UpstreamError with upstream_status 500" do
        expect { client_with_tenant.get_project(project_id) }.to raise_error(BrainClient::UpstreamError) do |err|
          expect(err.upstream_status).to eq(500)
        end
      end
    end

    context "when the network raises" do
      before { WebMock.stub_request(:get, url).to_raise(Net::ReadTimeout) }

      it "raises BrainClient::UpstreamError with nil upstream_status" do
        expect { client_with_tenant.get_project(project_id) }.to raise_error(BrainClient::UpstreamError) do |err|
          expect(err.upstream_status).to be_nil
        end
      end
    end
  end

  # ---------------------------------------------------------------------------
  # #delete_project — DELETE /v1/projects/{id}
  # ---------------------------------------------------------------------------
  describe "#delete_project" do
    include_context "with brain client env"

    let(:url) { "#{base_url}/v1/projects/#{project_id}" }

    context "when Brain returns 204" do
      before { WebMock.stub_request(:delete, url).to_return(status: 204, body: "", headers: { "X-Finch-Resolved-Tenant" => tenant_id }) }

      it "issues a DELETE to /v1/projects/{id}" do
        client_with_tenant.delete_project(project_id)
        expect(WebMock).to have_requested(:delete, url).once
      end

      it "returns nil" do
        expect(client_with_tenant.delete_project(project_id)).to be_nil
      end

      it "sends Authorization: Bearer <secret>" do
        client_with_tenant.delete_project(project_id)
        expect(WebMock).to have_requested(:delete, url).with(headers: auth_header).once
      end

      it "sends X-Finch-Tenant header" do
        client_with_tenant.delete_project(project_id)
        expect(WebMock).to have_requested(:delete, url)
          .with(headers: { "X-Finch-Tenant" => tenant_id }).once
      end
    end

    context "when Brain returns 404 with code 'not_found'" do
      before do
        WebMock.stub_request(:delete, url)
          .to_return(
            status: 404,
            body: { "error" => "project not found", "code" => "not_found" }.to_json,
            headers: json_headers
          )
      end

      it "raises BrainClient::NotFound (exact class, not generic UpstreamError)" do
        expect { client_with_tenant.delete_project(project_id) }.to raise_error(BrainClient::NotFound) do |err|
          expect(err).to be_an_instance_of(BrainClient::NotFound)
          expect(err.upstream_status).to eq(404)
        end
      end
    end

    # D1 — dispatch-by-code contract: 400 + "invalid_request" → ValidationError
    context "when Brain returns 400 with code 'invalid_request'" do
      before do
        WebMock.stub_request(:delete, url)
          .to_return(
            status: 400,
            body: { "error" => "invalid", "code" => "invalid_request" }.to_json,
            headers: json_headers
          )
      end

      it "raises BrainClient::ValidationError (exact class, not generic UpstreamError)" do
        # Locks the contract that dispatch keys on the JSON `code` field, NOT the
        # HTTP status. A regression that maps all 4xx to UpstreamError would fail here.
        expect { client_with_tenant.delete_project(project_id) }.to raise_error(BrainClient::ValidationError) do |err|
          expect(err).to be_an_instance_of(BrainClient::ValidationError)
          expect(err.upstream_status).to eq(400)
        end
      end
    end

    context "when Brain returns 500" do
      before { WebMock.stub_request(:delete, url).to_return(status: 500, body: "", headers: { "X-Finch-Resolved-Tenant" => tenant_id }) }

      it "raises BrainClient::UpstreamError with upstream_status 500" do
        expect { client_with_tenant.delete_project(project_id) }.to raise_error(BrainClient::UpstreamError) do |err|
          expect(err.upstream_status).to eq(500)
        end
      end
    end

    context "when the network raises Errno::ECONNREFUSED" do
      before { WebMock.stub_request(:delete, url).to_raise(Errno::ECONNREFUSED) }

      it "raises BrainClient::UpstreamError with nil upstream_status" do
        expect { client_with_tenant.delete_project(project_id) }.to raise_error(BrainClient::UpstreamError) do |err|
          expect(err.upstream_status).to be_nil
        end
      end
    end

    context "when the network raises SocketError" do
      before { WebMock.stub_request(:delete, url).to_raise(SocketError.new("getaddrinfo: Name or service not known")) }

      it "raises BrainClient::UpstreamError with nil upstream_status" do
        expect { client_with_tenant.delete_project(project_id) }.to raise_error(BrainClient::UpstreamError) do |err|
          expect(err.upstream_status).to be_nil
        end
      end
    end

    context "when the network raises Errno::ECONNRESET" do
      before { WebMock.stub_request(:delete, url).to_raise(Errno::ECONNRESET.new("Connection reset by peer")) }

      it "raises BrainClient::UpstreamError with nil upstream_status" do
        expect { client_with_tenant.delete_project(project_id) }.to raise_error(BrainClient::UpstreamError) do |err|
          expect(err.upstream_status).to be_nil
        end
      end
    end
  end

  # ---------------------------------------------------------------------------
  # #update_project — PATCH /v1/projects/{id}
  # ---------------------------------------------------------------------------
  describe "#update_project" do
    include_context "with brain client env"

    let(:url) { "#{base_url}/v1/projects/#{project_id}" }
    let(:updated_project) do
      {
        "id"          => project_id,
        "name"        => "New Name",
        "description" => "Updated",
        "created_at"  => "2026-01-01T00:00:00Z",
        "updated_at"  => "2026-01-02T00:00:00Z"
      }
    end

    context "when Brain returns 200 with name only" do
      before do
        WebMock.stub_request(:patch, url)
          .to_return(status: 200, body: updated_project.to_json, headers: json_headers)
      end

      it "issues a PATCH request to /v1/projects/{id}" do
        client_with_tenant.update_project(project_id, name: "New Name")
        expect(WebMock).to have_requested(:patch, url).once
      end

      it "sends only the name key in the JSON body when description is not given" do
        client_with_tenant.update_project(project_id, name: "New Name")
        expect(WebMock).to have_requested(:patch, url)
          .with(body: hash_including("name" => "New Name")).once
      end

      it "omits the description key from the body when not provided" do
        client_with_tenant.update_project(project_id, name: "New Name")
        expect(WebMock).to have_requested(:patch, url)
          .with { |req| !JSON.parse(req.body).key?("description") }.once
      end

      it "returns the parsed project hash" do
        result = client_with_tenant.update_project(project_id, name: "New Name")
        expect(result).to eq(updated_project)
      end

      it "sends Authorization: Bearer <secret>" do
        client_with_tenant.update_project(project_id, name: "New Name")
        expect(WebMock).to have_requested(:patch, url)
          .with(headers: auth_header).once
      end

      it "sends X-Finch-Tenant header" do
        client_with_tenant.update_project(project_id, name: "New Name")
        expect(WebMock).to have_requested(:patch, url)
          .with(headers: { "X-Finch-Tenant" => tenant_id }).once
      end

      it "sends Content-Type: application/json on the PATCH request" do
        client_with_tenant.update_project(project_id, name: "New Name")
        expect(WebMock).to have_requested(:patch, url)
          .with(headers: { "Content-Type" => "application/json" }).once
      end
    end

    context "when Brain returns 200 with description only" do
      before do
        WebMock.stub_request(:patch, url)
          .to_return(status: 200, body: updated_project.to_json, headers: json_headers)
      end

      it "sends only the description key in the JSON body when name is not given" do
        client_with_tenant.update_project(project_id, description: "Updated")
        expect(WebMock).to have_requested(:patch, url)
          .with(body: hash_including("description" => "Updated")).once
      end

      it "omits the name key from the body when not provided" do
        client_with_tenant.update_project(project_id, description: "Updated")
        expect(WebMock).to have_requested(:patch, url)
          .with { |req| !JSON.parse(req.body).key?("name") }.once
      end

      it "returns the parsed project hash" do
        result = client_with_tenant.update_project(project_id, description: "Updated")
        expect(result).to eq(updated_project)
      end
    end

    context "when Brain returns 200 with both name and description" do
      before do
        WebMock.stub_request(:patch, url)
          .to_return(status: 200, body: updated_project.to_json, headers: json_headers)
      end

      it "sends both name and description in the JSON body" do
        client_with_tenant.update_project(project_id, name: "New Name", description: "Updated")
        expect(WebMock).to have_requested(:patch, url)
          .with(body: hash_including("name" => "New Name", "description" => "Updated")).once
      end

      it "returns the parsed project hash" do
        result = client_with_tenant.update_project(project_id, name: "New Name", description: "Updated")
        expect(result).to eq(updated_project)
      end
    end

    context "when description is an empty string (clearing the description)" do
      before do
        WebMock.stub_request(:patch, url)
          .to_return(status: 200, body: updated_project.to_json, headers: json_headers)
      end

      it "includes description as empty string in the body (not omitted)" do
        client_with_tenant.update_project(project_id, description: "")
        expect(WebMock).to have_requested(:patch, url)
          .with { |req| JSON.parse(req.body).key?("description") && JSON.parse(req.body)["description"] == "" }.once
      end
    end

    context "when name is an empty string" do
      # Guards `unless name.nil?` against an accidental change to `unless name`,
      # which would falsely treat "" as missing and let Brain decide whether
      # blank names are valid (currently 400) instead of silently dropping the key.
      before do
        WebMock.stub_request(:patch, url)
          .to_return(status: 200, body: updated_project.to_json, headers: json_headers)
      end

      it "includes name as empty string in the body (not omitted)" do
        client_with_tenant.update_project(project_id, name: "")
        expect(WebMock).to have_requested(:patch, url)
          .with { |req| JSON.parse(req.body).key?("name") && JSON.parse(req.body)["name"] == "" }.once
      end
    end

    context "when Brain returns 404 with code 'not_found'" do
      before do
        WebMock.stub_request(:patch, url)
          .to_return(
            status: 404,
            body: { "error" => "project not found", "code" => "not_found" }.to_json,
            headers: json_headers
          )
      end

      it "raises BrainClient::NotFound (exact class, not generic UpstreamError)" do
        expect { client_with_tenant.update_project(project_id, name: "X") }.to raise_error(BrainClient::NotFound) do |err|
          expect(err).to be_an_instance_of(BrainClient::NotFound)
          expect(err.upstream_status).to eq(404)
        end
      end
    end

    context "when Brain returns 400 with code 'invalid_request'" do
      before do
        WebMock.stub_request(:patch, url)
          .to_return(
            status: 400,
            body: { "error" => "name can't be blank", "code" => "invalid_request" }.to_json,
            headers: json_headers
          )
      end

      it "raises BrainClient::ValidationError (exact class, not generic UpstreamError)" do
        expect { client_with_tenant.update_project(project_id, name: "") }.to raise_error(BrainClient::ValidationError) do |err|
          expect(err).to be_an_instance_of(BrainClient::ValidationError)
          expect(err.upstream_status).to eq(400)
          expect(err.message).to eq("name can't be blank")
        end
      end
    end

    context "when the network raises Errno::ECONNREFUSED" do
      before { WebMock.stub_request(:patch, url).to_raise(Errno::ECONNREFUSED) }

      it "raises BrainClient::UpstreamError with nil upstream_status" do
        expect { client_with_tenant.update_project(project_id, name: "X") }.to raise_error(BrainClient::UpstreamError) do |err|
          expect(err).to be_an_instance_of(BrainClient::UpstreamError)
          expect(err.upstream_status).to be_nil
        end
      end
    end

    # F13: guard against empty PATCH body
    context "when both name: and description: are omitted (nil)" do
      it "raises ArgumentError before any network call" do
        WebMock.reset!
        expect { client_with_tenant.update_project(project_id) }.to raise_error(
          ArgumentError, /update_project requires at least one of name:, description:, or use_case:/
        )
        expect(WebMock).not_to have_requested(:patch, /.*/)
      end

      it "raises ArgumentError even without a tenant_id (guard fires before require_tenant!)" do
        client_no_tenant = described_class.new
        expect { client_no_tenant.update_project(project_id) }.to raise_error(ArgumentError)
      end
    end
  end

  # ---------------------------------------------------------------------------
  # #list_notes — GET /v1/projects/{pid}/notes
  # ---------------------------------------------------------------------------
  describe "#list_notes" do
    include_context "with brain client env"

    let(:base_notes_url) { "#{base_url}/v1/projects/#{project_id}/notes" }
    let(:note_json) do
      {
        "id"          => note_id,
        "project_id"  => project_id,
        "type"        => "ce:Note",
        "title"       => "Test Note",
        "body"        => "Some body",
        "frontmatter" => {},
        "aliases"     => [],
        "created_at"  => "2026-01-01T00:00:00Z",
        "updated_at"  => "2026-01-01T00:00:00Z"
      }
    end

    context "when Brain returns 200 (no optional params)" do
      before do
        WebMock.stub_request(:get, base_notes_url)
          .to_return(
            status: 200,
            body: { "notes" => [ note_json ] }.to_json,
            headers: json_headers
          )
      end

      it "issues GET to /v1/projects/{pid}/notes" do
        client_with_tenant.list_notes(project_id)
        expect(WebMock).to have_requested(:get, base_notes_url).once
      end

      it "returns a hash with a 'notes' key" do
        result = client_with_tenant.list_notes(project_id)
        expect(result).to eq("notes" => [ note_json ])
      end

      it "sends Authorization: Bearer <secret>" do
        client_with_tenant.list_notes(project_id)
        expect(WebMock).to have_requested(:get, base_notes_url).with(headers: auth_header).once
      end

      it "sends X-Finch-Tenant header" do
        client_with_tenant.list_notes(project_id)
        expect(WebMock).to have_requested(:get, base_notes_url)
          .with(headers: { "X-Finch-Tenant" => tenant_id }).once
      end
    end

    # RED2 issue #8: drop cursor: — Brain doesn't read it. New signature:
    #   list_notes(project_id, type: nil, alias: nil, limit: nil)
    # Matches Brain's actual filter params per ship/brain/internal/api/notes.go (NoteFilter).
    context "when type: is provided" do
      it "appends type as a query param" do
        WebMock.stub_request(:get, "#{base_notes_url}?type=ce%3ANote")
          .to_return(status: 200, body: { "notes" => [] }.to_json, headers: json_headers)

        client_with_tenant.list_notes(project_id, type: "ce:Note")

        expect(WebMock).to have_requested(:get, "#{base_notes_url}?type=ce%3ANote").once
      end
    end

    context "when alias: is provided" do
      it "appends alias as a query param" do
        WebMock.stub_request(:get, "#{base_notes_url}?alias=my-alias")
          .to_return(status: 200, body: { "notes" => [] }.to_json, headers: json_headers)

        client_with_tenant.list_notes(project_id, alias: "my-alias")

        expect(WebMock).to have_requested(:get, "#{base_notes_url}?alias=my-alias").once
      end
    end

    context "when type: and alias: are both provided" do
      it "appends both as query params without cursor" do
        WebMock.stub_request(:get, "#{base_notes_url}?alias=tag&type=ce%3ANote")
          .to_return(status: 200, body: { "notes" => [] }.to_json, headers: json_headers)

        client_with_tenant.list_notes(project_id, type: "ce:Note", alias: "tag")

        expect(WebMock).to have_requested(:get, "#{base_notes_url}?alias=tag&type=ce%3ANote").once
      end
    end

    context "when limit: is provided" do
      it "appends limit as a query param" do
        WebMock.stub_request(:get, "#{base_notes_url}?limit=5")
          .to_return(status: 200, body: { "notes" => [] }.to_json, headers: json_headers)

        client_with_tenant.list_notes(project_id, limit: 5)

        expect(WebMock).to have_requested(:get, "#{base_notes_url}?limit=5").once
      end
    end

    # RED2 issue #11: empty collection.
    context "when Brain returns 200 with an empty notes array" do
      before do
        WebMock.stub_request(:get, base_notes_url)
          .to_return(
            status: 200,
            body: { "notes" => [] }.to_json,
            headers: json_headers
          )
      end

      it "returns a hash with an empty 'notes' array (not nil, not missing)" do
        result = client_with_tenant.list_notes(project_id)
        expect(result).to eq("notes" => [])
        expect(result["notes"]).to be_an(Array)
        expect(result["notes"].size).to eq(0)
      end
    end

    context "when Brain returns 404 with code 'not_found'" do
      before do
        WebMock.stub_request(:get, base_notes_url)
          .to_return(
            status: 404,
            body: { "error" => "not found", "code" => "not_found" }.to_json,
            headers: json_headers
          )
      end

      it "raises BrainClient::NotFound with upstream_status 404 (exact class)" do
        expect { client_with_tenant.list_notes(project_id) }.to raise_error(BrainClient::NotFound) do |err|
          expect(err).to be_an_instance_of(BrainClient::NotFound)
          expect(err.upstream_status).to eq(404)
        end
      end
    end

    context "when Brain returns 500" do
      before { WebMock.stub_request(:get, base_notes_url).to_return(status: 500, body: "", headers: { "X-Finch-Resolved-Tenant" => tenant_id }) }

      it "raises BrainClient::UpstreamError with upstream_status 500" do
        expect { client_with_tenant.list_notes(project_id) }.to raise_error(BrainClient::UpstreamError) do |err|
          expect(err.upstream_status).to eq(500)
        end
      end
    end

    context "when the network raises Errno::ECONNREFUSED" do
      before { WebMock.stub_request(:get, base_notes_url).to_raise(Errno::ECONNREFUSED) }

      it "raises BrainClient::UpstreamError with nil upstream_status" do
        expect { client_with_tenant.list_notes(project_id) }.to raise_error(BrainClient::UpstreamError) do |err|
          expect(err.upstream_status).to be_nil
        end
      end
    end
  end

  # ---------------------------------------------------------------------------
  # #create_note — POST /v1/projects/{pid}/notes
  # ---------------------------------------------------------------------------
  describe "#create_note" do
    include_context "with brain client env"

    let(:url) { "#{base_url}/v1/projects/#{project_id}/notes" }
    let(:created_note) do
      {
        "id"          => note_id,
        "project_id"  => project_id,
        "type"        => "ce:Note",
        "title"       => "My Note",
        "body"        => "Body text",
        "frontmatter" => {},
        "aliases"     => [],
        "created_at"  => "2026-01-01T00:00:00Z",
        "updated_at"  => "2026-01-01T00:00:00Z"
      }
    end

    context "when Brain returns 201" do
      before do
        WebMock.stub_request(:post, url)
          .to_return(status: 201, body: created_note.to_json, headers: json_headers)
      end

      it "issues POST to /v1/projects/{pid}/notes" do
        client_with_tenant.create_note(project_id, title: "My Note", body: "Body text")
        expect(WebMock).to have_requested(:post, url).once
      end

      it "sends attrs as the JSON body" do
        client_with_tenant.create_note(project_id, title: "My Note", body: "Body text")
        expect(WebMock).to have_requested(:post, url)
          .with(body: hash_including("title" => "My Note", "body" => "Body text")).once
      end

      it "returns the parsed note hash" do
        result = client_with_tenant.create_note(project_id, title: "My Note", body: "Body text")
        expect(result).to eq(created_note)
      end

      it "sends Authorization: Bearer <secret>" do
        client_with_tenant.create_note(project_id, title: "My Note")
        expect(WebMock).to have_requested(:post, url).with(headers: auth_header).once
      end

      it "sends X-Finch-Tenant header" do
        client_with_tenant.create_note(project_id, title: "My Note")
        expect(WebMock).to have_requested(:post, url)
          .with(headers: { "X-Finch-Tenant" => tenant_id }).once
      end

      it "includes aliases in the JSON body when provided" do
        client_with_tenant.create_note(project_id, title: "My Note", aliases: [ "foo", "bar" ])
        expect(WebMock).to have_requested(:post, url)
          .with(body: hash_including("aliases" => [ "foo", "bar" ])).once
      end

      it "omits aliases key from the JSON body when not provided" do
        client_with_tenant.create_note(project_id, title: "My Note")
        expect(WebMock).to have_requested(:post, url)
          .with { |req| !JSON.parse(req.body).key?("aliases") }.once
      end
    end

    # RED2 issue #1: Brain emits code "invalid_request".
    context "when Brain returns 400 with code 'invalid_request'" do
      before do
        WebMock.stub_request(:post, url)
          .to_return(
            status: 400,
            body: { "error" => "title is required", "code" => "invalid_request" }.to_json,
            headers: json_headers
          )
      end

      it "raises BrainClient::ValidationError (exact class, not generic UpstreamError)" do
        expect { client_with_tenant.create_note(project_id, title: "") }.to raise_error(BrainClient::ValidationError) do |err|
          expect(err).to be_an_instance_of(BrainClient::ValidationError)
        end
      end
    end

    context "when Brain returns 404 with code 'not_found'" do
      before do
        WebMock.stub_request(:post, url)
          .to_return(
            status: 404,
            body: { "error" => "not found", "code" => "not_found" }.to_json,
            headers: json_headers
          )
      end

      it "raises BrainClient::NotFound (exact class, not generic UpstreamError)" do
        expect { client_with_tenant.create_note(project_id, title: "X") }.to raise_error(BrainClient::NotFound) do |err|
          expect(err).to be_an_instance_of(BrainClient::NotFound)
        end
      end
    end

    context "when Brain returns 500" do
      before { WebMock.stub_request(:post, url).to_return(status: 500, body: "", headers: { "X-Finch-Resolved-Tenant" => tenant_id }) }

      it "raises BrainClient::UpstreamError with upstream_status 500" do
        expect { client_with_tenant.create_note(project_id, title: "X") }.to raise_error(BrainClient::UpstreamError) do |err|
          expect(err.upstream_status).to eq(500)
        end
      end
    end

    context "when the network raises Errno::ECONNREFUSED" do
      before { WebMock.stub_request(:post, url).to_raise(Errno::ECONNREFUSED) }

      it "raises BrainClient::UpstreamError with nil upstream_status" do
        expect { client_with_tenant.create_note(project_id, title: "X") }.to raise_error(BrainClient::UpstreamError) do |err|
          expect(err.upstream_status).to be_nil
        end
      end
    end

    context "when the network raises SocketError" do
      before { WebMock.stub_request(:post, url).to_raise(SocketError.new("getaddrinfo: Name or service not known")) }

      it "raises BrainClient::UpstreamError with nil upstream_status" do
        expect { client_with_tenant.create_note(project_id, title: "X") }.to raise_error(BrainClient::UpstreamError) do |err|
          expect(err.upstream_status).to be_nil
        end
      end
    end

    context "when the network raises Errno::ECONNRESET" do
      before { WebMock.stub_request(:post, url).to_raise(Errno::ECONNRESET.new("Connection reset by peer")) }

      it "raises BrainClient::UpstreamError with nil upstream_status" do
        expect { client_with_tenant.create_note(project_id, title: "X") }.to raise_error(BrainClient::UpstreamError) do |err|
          expect(err.upstream_status).to be_nil
        end
      end
    end

    # -------------------------------------------------------------------------
    # author_type / author_id propagation
    #
    # Brain's createNoteRequest (internal/api/notes.go) uses snake_case JSON tags
    # `author_type` and `author_id`. When omitted, Brain applies the column
    # defaults (`ce:HumanAuthor` and NULL); the wire body must therefore OMIT
    # the keys when callers don't pass them, rather than send empty strings.
    # -------------------------------------------------------------------------
    context "with author_type: and author_id: forwarded to Brain" do
      before do
        WebMock.stub_request(:post, url)
          .to_return(status: 201, body: created_note.to_json, headers: json_headers)
      end

      it "includes author_type in the JSON body when passed" do
        client_with_tenant.create_note(
          project_id,
          title: "My Note",
          body: "Body text",
          author_type: "ce:AgentAuthor"
        )
        expect(WebMock).to have_requested(:post, url)
          .with(body: hash_including("author_type" => "ce:AgentAuthor")).once
      end

      it "includes author_id in the JSON body when passed" do
        client_with_tenant.create_note(
          project_id,
          title: "My Note",
          body: "Body text",
          author_id: "finch-extractor:claude-haiku-4-5:1.0.0"
        )
        expect(WebMock).to have_requested(:post, url)
          .with(body: hash_including("author_id" => "finch-extractor:claude-haiku-4-5:1.0.0")).once
      end

      it "includes both author_type and author_id when both are passed" do
        client_with_tenant.create_note(
          project_id,
          title: "My Note",
          body: "Body text",
          author_type: "ce:AgentAuthor",
          author_id: "finch-extractor:claude-haiku-4-5:1.0.0"
        )
        expect(WebMock).to have_requested(:post, url).with { |req|
          parsed = JSON.parse(req.body)
          parsed["author_type"] == "ce:AgentAuthor" &&
            parsed["author_id"] == "finch-extractor:claude-haiku-4-5:1.0.0"
        }.once
      end

      it "OMITS author_type from the JSON body when arg not passed" do
        client_with_tenant.create_note(project_id, title: "My Note", body: "Body text", frontmatter: { "k" => "v" })
        expect(WebMock).to have_requested(:post, url)
          .with { |req| !JSON.parse(req.body).key?("author_type") }.once
      end

      it "OMITS author_id from the JSON body when arg not passed" do
        client_with_tenant.create_note(project_id, title: "My Note", body: "Body text", frontmatter: { "k" => "v" })
        expect(WebMock).to have_requested(:post, url)
          .with { |req| !JSON.parse(req.body).key?("author_id") }.once
      end

      it "OMITS author_id when only author_type: is passed" do
        client_with_tenant.create_note(project_id, title: "My Note", author_type: "ce:AgentAuthor")
        expect(WebMock).to have_requested(:post, url).with { |req|
          parsed = JSON.parse(req.body)
          parsed.key?("author_type") && !parsed.key?("author_id")
        }.once
      end

      it "OMITS author_type when only author_id: is passed" do
        client_with_tenant.create_note(project_id, title: "My Note", author_id: "some-agent")
        expect(WebMock).to have_requested(:post, url).with { |req|
          parsed = JSON.parse(req.body)
          parsed.key?("author_id") && !parsed.key?("author_type")
        }.once
      end

      it "uses exactly the snake_case JSON keys 'author_type' and 'author_id' (NOT camelCase or symbols)" do
        # Mutation guard: a refactor that swaps to camelCase or to symbol keys
        # would silently break Brain (whose createNoteRequest uses snake_case
        # JSON tags). Pin the exact wire keys.
        client_with_tenant.create_note(
          project_id,
          title: "My Note",
          author_type: "ce:AgentAuthor",
          author_id: "agent-x"
        )
        expect(WebMock).to have_requested(:post, url).with { |req|
          parsed = JSON.parse(req.body)
          parsed.key?("author_type") && parsed.key?("author_id") &&
            !parsed.key?("authorType") && !parsed.key?("authorId")
        }.once
      end
    end

    # The **extra arg-rejection guard at the top of #create_note must continue
    # to reject unknown keys even after author_type:/author_id: are added. If a
    # refactor accidentally swallows them via **opts, this example fails.
    context "with an unknown keyword argument" do
      it "raises ArgumentError with 'unknown keys: <name>' message" do
        expect {
          client_with_tenant.create_note(project_id, title: "X", body: "Y", bogus: "value")
        }.to raise_error(ArgumentError, /unknown keys: bogus/)
      end
    end

    # Brain's response now includes author_type (always) and author_id (string
    # or null). Bird's #create_note returns the parsed JSON hash unchanged, so
    # callers must see those fields round-trip.
    context "when Brain's response includes author_type and author_id" do
      let(:authored_note) do
        created_note.merge(
          "author_type" => "ce:AgentAuthor",
          "author_id"   => "finch-extractor:claude-haiku-4-5:1.0.0"
        )
      end

      before do
        WebMock.stub_request(:post, url)
          .to_return(status: 201, body: authored_note.to_json, headers: json_headers)
      end

      it "preserves author_type in the returned hash" do
        result = client_with_tenant.create_note(project_id, title: "My Note", author_type: "ce:AgentAuthor")
        expect(result["author_type"]).to eq("ce:AgentAuthor")
      end

      it "preserves author_id in the returned hash" do
        result = client_with_tenant.create_note(project_id, title: "My Note", author_id: "finch-extractor:claude-haiku-4-5:1.0.0")
        expect(result["author_id"]).to eq("finch-extractor:claude-haiku-4-5:1.0.0")
      end
    end

    # When Brain's response sets author_id to JSON null (the default for
    # human-authored notes), the parsed Ruby hash must surface nil — not "" or
    # a missing key. This pins Bird's contract with downstream view code.
    context "when Brain's response has author_id: null (human-authored default)" do
      let(:human_note) do
        created_note.merge(
          "author_type" => "ce:HumanAuthor",
          "author_id"   => nil
        )
      end

      before do
        WebMock.stub_request(:post, url)
          .to_return(status: 201, body: human_note.to_json, headers: json_headers)
      end

      it "round-trips author_type as 'ce:HumanAuthor' and author_id as nil" do
        result = client_with_tenant.create_note(project_id, title: "My Note")
        expect(result["author_type"]).to eq("ce:HumanAuthor")
        expect(result).to have_key("author_id")
        expect(result["author_id"]).to be_nil
      end
    end
  end

  # ---------------------------------------------------------------------------
  # #get_note — GET /v1/notes/{id}
  # ---------------------------------------------------------------------------
  describe "#get_note" do
    include_context "with brain client env"

    let(:url) { "#{base_url}/v1/notes/#{note_id}" }
    let(:note_body) do
      {
        "id"          => note_id,
        "project_id"  => project_id,
        "type"        => "ce:Note",
        "title"       => "A Note",
        "body"        => "",
        "frontmatter" => {},
        "aliases"     => [],
        "created_at"  => "2026-01-01T00:00:00Z",
        "updated_at"  => "2026-01-01T00:00:00Z"
      }
    end

    context "when Brain returns 200" do
      before do
        WebMock.stub_request(:get, url)
          .to_return(status: 200, body: note_body.to_json, headers: json_headers)
      end

      it "issues GET to /v1/notes/{id}" do
        client_with_tenant.get_note(note_id)
        expect(WebMock).to have_requested(:get, url).once
      end

      it "returns the parsed note hash" do
        expect(client_with_tenant.get_note(note_id)).to eq(note_body)
      end

      it "sends Authorization: Bearer <secret>" do
        client_with_tenant.get_note(note_id)
        expect(WebMock).to have_requested(:get, url).with(headers: auth_header).once
      end

      it "sends X-Finch-Tenant header" do
        client_with_tenant.get_note(note_id)
        expect(WebMock).to have_requested(:get, url)
          .with(headers: { "X-Finch-Tenant" => tenant_id }).once
      end
    end

    context "when Brain returns 404 with code 'not_found'" do
      before do
        WebMock.stub_request(:get, url)
          .to_return(
            status: 404,
            body: { "error" => "note not found", "code" => "not_found" }.to_json,
            headers: json_headers
          )
      end

      it "raises BrainClient::NotFound with upstream_status 404 (exact class)" do
        expect { client_with_tenant.get_note(note_id) }.to raise_error(BrainClient::NotFound) do |err|
          expect(err).to be_an_instance_of(BrainClient::NotFound)
          expect(err.upstream_status).to eq(404)
        end
      end
    end

    context "when Brain returns 500" do
      before { WebMock.stub_request(:get, url).to_return(status: 500, body: "", headers: { "X-Finch-Resolved-Tenant" => tenant_id }) }

      it "raises BrainClient::UpstreamError with upstream_status 500" do
        expect { client_with_tenant.get_note(note_id) }.to raise_error(BrainClient::UpstreamError) do |err|
          expect(err.upstream_status).to eq(500)
        end
      end
    end

    context "when the network raises Net::OpenTimeout" do
      before { WebMock.stub_request(:get, url).to_raise(Net::OpenTimeout) }

      it "raises BrainClient::UpstreamError with nil upstream_status" do
        expect { client_with_tenant.get_note(note_id) }.to raise_error(BrainClient::UpstreamError) do |err|
          expect(err.upstream_status).to be_nil
        end
      end
    end

    context "when the network raises SocketError" do
      before { WebMock.stub_request(:get, url).to_raise(SocketError.new("getaddrinfo: Name or service not known")) }

      it "raises BrainClient::UpstreamError with nil upstream_status" do
        expect { client_with_tenant.get_note(note_id) }.to raise_error(BrainClient::UpstreamError) do |err|
          expect(err.upstream_status).to be_nil
        end
      end
    end

    context "when the network raises Errno::ECONNRESET" do
      before { WebMock.stub_request(:get, url).to_raise(Errno::ECONNRESET.new("Connection reset by peer")) }

      it "raises BrainClient::UpstreamError with nil upstream_status" do
        expect { client_with_tenant.get_note(note_id) }.to raise_error(BrainClient::UpstreamError) do |err|
          expect(err.upstream_status).to be_nil
        end
      end
    end
  end

  # ---------------------------------------------------------------------------
  # #replace_note — PUT /v1/notes/{id}
  # Full-replace semantics: title: and body: are required kwargs.
  # ---------------------------------------------------------------------------
  describe "#replace_note" do
    include_context "with brain client env"

    let(:url) { "#{base_url}/v1/notes/#{note_id}" }
    let(:updated_note) do
      {
        "id"          => note_id,
        "project_id"  => project_id,
        "type"        => "ce:Note",
        "title"       => "Updated Title",
        "body"        => "Updated body",
        "frontmatter" => {},
        "aliases"     => [],
        "created_at"  => "2026-01-01T00:00:00Z",
        "updated_at"  => "2026-01-02T00:00:00Z"
      }
    end

    context "when Brain returns 200" do
      before do
        WebMock.stub_request(:put, url)
          .to_return(status: 200, body: updated_note.to_json, headers: json_headers)
      end

      it "issues PUT to /v1/notes/{id}" do
        client_with_tenant.replace_note(note_id, title: "Updated Title", body: "Updated body")
        expect(WebMock).to have_requested(:put, url).once
      end

      it "sends attrs as the JSON body" do
        client_with_tenant.replace_note(note_id, title: "Updated Title", body: "Updated body")
        expect(WebMock).to have_requested(:put, url)
          .with(body: hash_including("title" => "Updated Title", "body" => "Updated body")).once
      end

      it "returns the parsed updated note hash" do
        result = client_with_tenant.replace_note(note_id, title: "Updated Title", body: "Updated body")
        expect(result).to eq(updated_note)
      end

      it "sends Authorization: Bearer <secret>" do
        client_with_tenant.replace_note(note_id, title: "T", body: "")
        expect(WebMock).to have_requested(:put, url).with(headers: auth_header).once
      end

      it "sends X-Finch-Tenant header" do
        client_with_tenant.replace_note(note_id, title: "T", body: "")
        expect(WebMock).to have_requested(:put, url)
          .with(headers: { "X-Finch-Tenant" => tenant_id }).once
      end

      # RED2 issue #11: Content-Type: application/json on PUT.
      it "sends Content-Type: application/json on the PUT request" do
        client_with_tenant.replace_note(note_id, title: "Updated Title", body: "Updated body")
        expect(WebMock).to have_requested(:put, url)
          .with(headers: { "Content-Type" => "application/json" }).once
      end

      it "includes aliases in the JSON body when provided" do
        client_with_tenant.replace_note(note_id, title: "T", body: "", aliases: [ "foo", "bar" ])
        expect(WebMock).to have_requested(:put, url)
          .with(body: hash_including("aliases" => [ "foo", "bar" ])).once
      end

      it "omits aliases key from the JSON body when not provided" do
        client_with_tenant.replace_note(note_id, title: "T", body: "")
        expect(WebMock).to have_requested(:put, url)
          .with { |req| !JSON.parse(req.body).key?("aliases") }.once
      end
    end

    # RED2 issue #1: Brain emits code "invalid_request".
    context "when Brain returns 400 with code 'invalid_request'" do
      before do
        WebMock.stub_request(:put, url)
          .to_return(
            status: 400,
            body: { "error" => "title is required", "code" => "invalid_request" }.to_json,
            headers: json_headers
          )
      end

      it "raises BrainClient::ValidationError (exact class, not generic UpstreamError)" do
        expect { client_with_tenant.replace_note(note_id, title: "", body: "") }.to raise_error(BrainClient::ValidationError) do |err|
          expect(err).to be_an_instance_of(BrainClient::ValidationError)
        end
      end
    end

    context "when Brain returns 404 with code 'not_found'" do
      before do
        WebMock.stub_request(:put, url)
          .to_return(
            status: 404,
            body: { "error" => "note not found", "code" => "not_found" }.to_json,
            headers: json_headers
          )
      end

      it "raises BrainClient::NotFound (exact class, not generic UpstreamError)" do
        expect { client_with_tenant.replace_note(note_id, title: "X", body: "") }.to raise_error(BrainClient::NotFound) do |err|
          expect(err).to be_an_instance_of(BrainClient::NotFound)
        end
      end
    end

    context "when Brain returns 401 with code 'unauthorized'" do
      before do
        WebMock.stub_request(:put, url)
          .to_return(
            status: 401,
            body: { "error" => "unauthorized", "code" => "unauthorized" }.to_json,
            headers: json_headers
          )
      end

      it "raises BrainClient::Unauthorized (exact class)" do
        expect { client_with_tenant.replace_note(note_id, title: "X", body: "") }.to raise_error(BrainClient::Unauthorized) do |err|
          expect(err).to be_an_instance_of(BrainClient::Unauthorized)
        end
      end
    end

    context "when Brain returns 409 with code 'conflict'" do
      before do
        WebMock.stub_request(:put, url)
          .to_return(
            status: 409,
            body: { "error" => "conflict", "code" => "conflict" }.to_json,
            headers: json_headers
          )
      end

      it "raises BrainClient::Conflict (exact class)" do
        expect { client_with_tenant.replace_note(note_id, title: "X", body: "") }.to raise_error(BrainClient::Conflict) do |err|
          expect(err).to be_an_instance_of(BrainClient::Conflict)
        end
      end
    end

    context "when Brain returns 500" do
      before { WebMock.stub_request(:put, url).to_return(status: 500, body: "", headers: { "X-Finch-Resolved-Tenant" => tenant_id }) }

      it "raises BrainClient::UpstreamError with upstream_status 500" do
        expect { client_with_tenant.replace_note(note_id, title: "X", body: "") }.to raise_error(BrainClient::UpstreamError) do |err|
          expect(err.upstream_status).to eq(500)
        end
      end
    end

    context "when the network raises Errno::ECONNREFUSED" do
      before { WebMock.stub_request(:put, url).to_raise(Errno::ECONNREFUSED) }

      it "raises BrainClient::UpstreamError with nil upstream_status" do
        expect { client_with_tenant.replace_note(note_id, title: "X", body: "") }.to raise_error(BrainClient::UpstreamError) do |err|
          expect(err.upstream_status).to be_nil
        end
      end
    end

    context "when called without required kwargs" do
      it "raises ArgumentError (Ruby keyword enforcement) without making a network call" do
        expect { client_with_tenant.replace_note(note_id) }
          .to raise_error(ArgumentError)
        WebMock.assert_not_requested(:put, url)
      end
    end

    # -------------------------------------------------------------------------
    # sauce-mihn: If-Match header + VersionConflict (412)
    # -------------------------------------------------------------------------

    context "when if_match: is passed" do
      before do
        WebMock.stub_request(:put, url)
          .with(headers: { "If-Match" => '"3"' })
          .to_return(status: 200, body: updated_note.to_json, headers: json_headers)
      end

      it "sends If-Match header with the given value" do
        client_with_tenant.replace_note(note_id, title: "T", body: "", if_match: '"3"')
        expect(WebMock).to have_requested(:put, url)
          .with(headers: { "If-Match" => '"3"' }).once
      end
    end

    context "when if_match: is not passed" do
      before do
        WebMock.stub_request(:put, url)
          .to_return(status: 200, body: updated_note.to_json, headers: json_headers)
      end

      it "does not send an If-Match header" do
        client_with_tenant.replace_note(note_id, title: "T", body: "")
        expect(WebMock).to have_requested(:put, url)
          .with { |req| !req.headers.key?("If-Match") }.once
      end
    end

    context "when Brain returns 412 with code 'version_conflict'" do
      before do
        WebMock.stub_request(:put, url)
          .with(headers: { "If-Match" => '"2"' })
          .to_return(
            status: 412,
            body: { "error" => "version conflict", "code" => "version_conflict" }.to_json,
            headers: json_headers
          )
      end

      it "raises BrainClient::VersionConflict (exact class, not BrainClient::Conflict)" do
        expect { client_with_tenant.replace_note(note_id, title: "X", body: "", if_match: '"2"') }
          .to raise_error(BrainClient::VersionConflict) do |err|
            expect(err).to be_an_instance_of(BrainClient::VersionConflict)
          end
      end

      it "raises VersionConflict which is not an instance of BrainClient::Conflict" do
        expect { client_with_tenant.replace_note(note_id, title: "X", body: "", if_match: '"2"') }
          .to raise_error(BrainClient::VersionConflict) do |err|
            expect(err).not_to be_a(BrainClient::Conflict)
          end
      end

      it "raises an error with upstream_status 412" do
        expect { client_with_tenant.replace_note(note_id, title: "X", body: "", if_match: '"2"') }
          .to raise_error(BrainClient::VersionConflict) do |err|
            expect(err.upstream_status).to eq(412)
          end
      end

      it "raises an error whose message matches the Brain error envelope" do
        expect { client_with_tenant.replace_note(note_id, title: "X", body: "", if_match: '"2"') }
          .to raise_error(BrainClient::VersionConflict) do |err|
            expect(err.message).to eq("version conflict")
          end
      end
    end

    context "when Brain returns 200 with a 'version' field in the body" do
      let(:versioned_note) { updated_note.merge("version" => 4) }

      before do
        WebMock.stub_request(:put, url)
          .to_return(status: 200, body: versioned_note.to_json, headers: json_headers)
      end

      it "returns a hash that includes 'version' from the JSON body" do
        result = client_with_tenant.replace_note(note_id, title: "Updated Title", body: "Updated body")
        expect(result["version"]).to eq(4)
      end
    end
  end

  # ---------------------------------------------------------------------------
  # VersionConflict exception class — sauce-mihn
  # ---------------------------------------------------------------------------
  describe "VersionConflict" do
    it "is defined as a constant under BrainClient" do
      expect(defined?(BrainClient::VersionConflict)).to eq("constant")
    end

    it "is a subclass of BrainClient::UpstreamError" do
      expect(BrainClient::VersionConflict.ancestors).to include(BrainClient::UpstreamError)
    end

    it "is a subclass of BrainClient::Error (i.e. StandardError via UpstreamError)" do
      expect(BrainClient::VersionConflict.ancestors).to include(StandardError)
    end

    it "is NOT a subclass of BrainClient::Conflict" do
      expect(BrainClient::VersionConflict.ancestors).not_to include(BrainClient::Conflict)
    end

    it "exposes upstream_status 412 when constructed with that value" do
      err = BrainClient::VersionConflict.new("version conflict", upstream_status: 412)
      expect(err.upstream_status).to eq(412)
    end

    it "exposes the message passed at construction" do
      err = BrainClient::VersionConflict.new("version conflict", upstream_status: 412)
      expect(err.message).to eq("version conflict")
    end
  end

  # ---------------------------------------------------------------------------
  # #delete_note — DELETE /v1/notes/{id}
  # ---------------------------------------------------------------------------
  describe "#delete_note" do
    include_context "with brain client env"

    let(:url) { "#{base_url}/v1/notes/#{note_id}" }

    context "when Brain returns 204" do
      before { WebMock.stub_request(:delete, url).to_return(status: 204, body: "", headers: { "X-Finch-Resolved-Tenant" => tenant_id }) }

      it "issues DELETE to /v1/notes/{id}" do
        client_with_tenant.delete_note(note_id)
        expect(WebMock).to have_requested(:delete, url).once
      end

      it "returns nil" do
        expect(client_with_tenant.delete_note(note_id)).to be_nil
      end

      it "sends Authorization: Bearer <secret>" do
        client_with_tenant.delete_note(note_id)
        expect(WebMock).to have_requested(:delete, url).with(headers: auth_header).once
      end

      it "sends X-Finch-Tenant header" do
        client_with_tenant.delete_note(note_id)
        expect(WebMock).to have_requested(:delete, url)
          .with(headers: { "X-Finch-Tenant" => tenant_id }).once
      end
    end

    context "when Brain returns 404 with code 'not_found'" do
      before do
        WebMock.stub_request(:delete, url)
          .to_return(
            status: 404,
            body: { "error" => "note not found", "code" => "not_found" }.to_json,
            headers: json_headers
          )
      end

      it "raises BrainClient::NotFound (exact class, not generic UpstreamError)" do
        expect { client_with_tenant.delete_note(note_id) }.to raise_error(BrainClient::NotFound) do |err|
          expect(err).to be_an_instance_of(BrainClient::NotFound)
          expect(err.upstream_status).to eq(404)
        end
      end
    end

    context "when Brain returns 500" do
      before { WebMock.stub_request(:delete, url).to_return(status: 500, body: "", headers: { "X-Finch-Resolved-Tenant" => tenant_id }) }

      it "raises BrainClient::UpstreamError with upstream_status 500" do
        expect { client_with_tenant.delete_note(note_id) }.to raise_error(BrainClient::UpstreamError) do |err|
          expect(err.upstream_status).to eq(500)
        end
      end
    end

    context "when the network raises Net::ReadTimeout" do
      before { WebMock.stub_request(:delete, url).to_raise(Net::ReadTimeout) }

      it "raises BrainClient::UpstreamError with nil upstream_status" do
        expect { client_with_tenant.delete_note(note_id) }.to raise_error(BrainClient::UpstreamError) do |err|
          expect(err.upstream_status).to be_nil
        end
      end
    end
  end

  # ---------------------------------------------------------------------------
  # #create_link — POST /v1/notes/{id}/links
  # ---------------------------------------------------------------------------
  describe "#create_link" do
    include_context "with brain client env"

    let(:to_note_id) { "c3d4e5f6-a7b8-9012-cdef-123456789012" }
    let(:url)        { "#{base_url}/v1/notes/#{note_id}/links" }
    let(:edge_json) do
      {
        "id"         => "d4e5f6a7-b8c9-0123-def0-234567890123",
        "project_id" => project_id,
        "from_note"  => note_id,
        "to_note"    => to_note_id,
        "rel_type"   => "ce:references",
        "created_at" => "2026-01-01T00:00:00Z"
      }
    end

    context "when Brain returns 201" do
      before do
        WebMock.stub_request(:post, url)
          .to_return(status: 201, body: edge_json.to_json, headers: json_headers)
      end

      it "issues POST to /v1/notes/{id}/links" do
        client_with_tenant.create_link(note_id, to_note: to_note_id)
        expect(WebMock).to have_requested(:post, url).once
      end

      it "sends to_note as the JSON body (only to_note, matching Brain's linkNoteRequest)" do
        client_with_tenant.create_link(note_id, to_note: to_note_id)
        expect(WebMock).to have_requested(:post, url)
          .with(body: hash_including("to_note" => to_note_id)).once
      end

      it "sends exactly the keys Brain expects — no extra fields in the body" do
        client_with_tenant.create_link(note_id, to_note: to_note_id)
        expect(WebMock).to have_requested(:post, url)
          .with { |req| JSON.parse(req.body).keys == [ "to_note" ] }.once
      end

      it "returns the parsed edge hash" do
        result = client_with_tenant.create_link(note_id, to_note: to_note_id)
        expect(result).to eq(edge_json)
      end

      it "sends Authorization: Bearer <secret>" do
        client_with_tenant.create_link(note_id, to_note: to_note_id)
        expect(WebMock).to have_requested(:post, url).with(headers: auth_header).once
      end

      it "sends X-Finch-Tenant header" do
        client_with_tenant.create_link(note_id, to_note: to_note_id)
        expect(WebMock).to have_requested(:post, url)
          .with(headers: { "X-Finch-Tenant" => tenant_id }).once
      end
    end

    # RED2 issue #1: Brain emits code "invalid_request" for self-link.
    context "when Brain returns 400 with code 'invalid_request' (self-link)" do
      before do
        WebMock.stub_request(:post, url)
          .to_return(
            status: 400,
            body: { "error" => "note cannot link to itself", "code" => "invalid_request" }.to_json,
            headers: json_headers
          )
      end

      it "raises BrainClient::ValidationError (exact class, not generic UpstreamError)" do
        expect { client_with_tenant.create_link(note_id, to_note: note_id) }.to raise_error(BrainClient::ValidationError) do |err|
          expect(err).to be_an_instance_of(BrainClient::ValidationError)
        end
      end
    end

    context "when Brain returns 404 with code 'not_found'" do
      before do
        WebMock.stub_request(:post, url)
          .to_return(
            status: 404,
            body: { "error" => "note not found", "code" => "not_found" }.to_json,
            headers: json_headers
          )
      end

      it "raises BrainClient::NotFound (exact class, not generic UpstreamError)" do
        expect { client_with_tenant.create_link(note_id, to_note: to_note_id) }.to raise_error(BrainClient::NotFound) do |err|
          expect(err).to be_an_instance_of(BrainClient::NotFound)
        end
      end
    end

    # RED2 issue #4: 409 "conflict" when edge already exists.
    context "when Brain returns 409 with code 'conflict' (edge already exists)" do
      before do
        WebMock.stub_request(:post, url)
          .to_return(
            status: 409,
            body: { "error" => "edge already exists", "code" => "conflict" }.to_json,
            headers: json_headers
          )
      end

      it "raises BrainClient::Conflict (exact class, not generic UpstreamError)" do
        expect { client_with_tenant.create_link(note_id, to_note: to_note_id) }.to raise_error(BrainClient::Conflict) do |err|
          expect(err).to be_an_instance_of(BrainClient::Conflict)
          expect(err.upstream_status).to eq(409)
        end
      end
    end

    context "when Brain returns 500" do
      before { WebMock.stub_request(:post, url).to_return(status: 500, body: "", headers: { "X-Finch-Resolved-Tenant" => tenant_id }) }

      it "raises BrainClient::UpstreamError with upstream_status 500" do
        expect { client_with_tenant.create_link(note_id, to_note: to_note_id) }.to raise_error(BrainClient::UpstreamError) do |err|
          expect(err.upstream_status).to eq(500)
        end
      end
    end

    context "when the network raises Errno::ECONNREFUSED" do
      before { WebMock.stub_request(:post, url).to_raise(Errno::ECONNREFUSED) }

      it "raises BrainClient::UpstreamError with nil upstream_status" do
        expect { client_with_tenant.create_link(note_id, to_note: to_note_id) }.to raise_error(BrainClient::UpstreamError) do |err|
          expect(err.upstream_status).to be_nil
        end
      end
    end

    # RED2 issue #10: strict kwargs — extra kwargs raise ArgumentError at the Ruby boundary.
    context "when called with an extra kwarg not in Brain's linkNoteRequest schema" do
      it "raises ArgumentError before any network call is attempted" do
        WebMock.reset!
        expect do
          client_with_tenant.create_link(note_id, to_note: to_note_id, rel_type: "ce:references")
        end.to raise_error(ArgumentError)
        expect(WebMock).not_to have_requested(:post, /.*/)
      end
    end

    # RED2 issue #10: also exercise the old attrs-hash call pattern is rejected.
    context "when called with an attrs hash instead of explicit kwargs (old call pattern)" do
      it "raises ArgumentError rather than forwarding an unknown field to Brain" do
        WebMock.reset!
        expect do
          client_with_tenant.create_link(note_id, { to_note: to_note_id })
        end.to raise_error(ArgumentError)
        expect(WebMock).not_to have_requested(:post, /.*/)
      end
    end
  end

  # ---------------------------------------------------------------------------
  # #list_references — GET /v1/notes/{id}/references
  # ---------------------------------------------------------------------------
  describe "#list_references" do
    include_context "with brain client env"

    let(:to_note_id) { "c3d4e5f6-a7b8-9012-cdef-123456789012" }
    let(:url)        { "#{base_url}/v1/notes/#{note_id}/references" }
    let(:edge_json) do
      {
        "id"         => "d4e5f6a7-b8c9-0123-def0-234567890123",
        "project_id" => project_id,
        "from_note"  => note_id,
        "to_note"    => to_note_id,
        "rel_type"   => "ce:references",
        "created_at" => "2026-01-01T00:00:00Z"
      }
    end

    context "when Brain returns 200" do
      before do
        WebMock.stub_request(:get, url)
          .to_return(
            status: 200,
            body: { "edges" => [ edge_json ], "total" => 1 }.to_json,
            headers: json_headers
          )
      end

      it "issues GET to /v1/notes/{id}/references" do
        client_with_tenant.list_references(note_id)
        expect(WebMock).to have_requested(:get, url).once
      end

      it "returns a hash with 'edges' array and 'total' count" do
        result = client_with_tenant.list_references(note_id)
        expect(result["edges"].size).to eq(1)
        expect(result["edges"].first).to eq(edge_json)
        expect(result["total"]).to eq(1)
      end

      it "sends Authorization: Bearer <secret>" do
        client_with_tenant.list_references(note_id)
        expect(WebMock).to have_requested(:get, url).with(headers: auth_header).once
      end

      it "sends X-Finch-Tenant header" do
        client_with_tenant.list_references(note_id)
        expect(WebMock).to have_requested(:get, url)
          .with(headers: { "X-Finch-Tenant" => tenant_id }).once
      end
    end

    context "when Brain returns 404 with code 'not_found'" do
      before do
        WebMock.stub_request(:get, url)
          .to_return(
            status: 404,
            body: { "error" => "not found", "code" => "not_found" }.to_json,
            headers: json_headers
          )
      end

      it "raises BrainClient::NotFound with upstream_status 404 (exact class)" do
        expect { client_with_tenant.list_references(note_id) }.to raise_error(BrainClient::NotFound) do |err|
          expect(err).to be_an_instance_of(BrainClient::NotFound)
          expect(err.upstream_status).to eq(404)
        end
      end
    end

    context "when Brain returns 500" do
      before { WebMock.stub_request(:get, url).to_return(status: 500, body: "", headers: { "X-Finch-Resolved-Tenant" => tenant_id }) }

      it "raises BrainClient::UpstreamError with upstream_status 500" do
        expect { client_with_tenant.list_references(note_id) }.to raise_error(BrainClient::UpstreamError) do |err|
          expect(err.upstream_status).to eq(500)
        end
      end
    end

    context "when the network raises Errno::ECONNREFUSED" do
      before { WebMock.stub_request(:get, url).to_raise(Errno::ECONNREFUSED) }

      it "raises BrainClient::UpstreamError with nil upstream_status" do
        expect { client_with_tenant.list_references(note_id) }.to raise_error(BrainClient::UpstreamError) do |err|
          expect(err.upstream_status).to be_nil
        end
      end
    end
  end

  # ---------------------------------------------------------------------------
  # #search — GET /v1/projects/{pid}/search
  # ---------------------------------------------------------------------------
  describe "#search" do
    include_context "with brain client env"

    let(:base_search_url) { "#{base_url}/v1/projects/#{project_id}/search" }
    let(:result_json) do
      {
        "note_id" => note_id,
        "title"   => "A Note",
        "score"   => 0.95,
        "snippet" => "Some <mark>matching</mark> text"
      }
    end
    let(:search_response) do
      { "results" => [ result_json ], "total" => nil, "next_cursor" => nil }
    end

    context "when Brain returns 200 with q: only" do
      before do
        WebMock.stub_request(:get, "#{base_search_url}?q=hello")
          .to_return(status: 200, body: search_response.to_json, headers: json_headers)
      end

      it "issues GET to /v1/projects/{pid}/search?q=<query>" do
        client_with_tenant.search(project_id, q: "hello")
        expect(WebMock).to have_requested(:get, "#{base_search_url}?q=hello").once
      end

      it "returns a hash with a 'results' array" do
        result = client_with_tenant.search(project_id, q: "hello")
        expect(result["results"].size).to eq(1)
        expect(result["results"].first).to eq(result_json)
      end

      it "sends Authorization: Bearer <secret>" do
        client_with_tenant.search(project_id, q: "hello")
        expect(WebMock).to have_requested(:get, "#{base_search_url}?q=hello")
          .with(headers: auth_header).once
      end

      it "sends X-Finch-Tenant header" do
        client_with_tenant.search(project_id, q: "hello")
        expect(WebMock).to have_requested(:get, "#{base_search_url}?q=hello")
          .with(headers: { "X-Finch-Tenant" => tenant_id }).once
      end
    end

    context "when limit: is provided" do
      it "appends limit as a query param" do
        WebMock.stub_request(:get, "#{base_search_url}?limit=10&q=hello")
          .to_return(status: 200, body: search_response.to_json, headers: json_headers)

        client_with_tenant.search(project_id, q: "hello", limit: 10)

        expect(WebMock).to have_requested(:get, "#{base_search_url}?limit=10&q=hello").once
      end
    end

    context "when Brain returns 404 with code 'not_found'" do
      before do
        WebMock.stub_request(:get, "#{base_search_url}?q=hello")
          .to_return(
            status: 404,
            body: { "error" => "not found", "code" => "not_found" }.to_json,
            headers: json_headers
          )
      end

      it "raises BrainClient::NotFound with upstream_status 404 (exact class)" do
        expect { client_with_tenant.search(project_id, q: "hello") }.to raise_error(BrainClient::NotFound) do |err|
          expect(err).to be_an_instance_of(BrainClient::NotFound)
          expect(err.upstream_status).to eq(404)
        end
      end
    end

    # RED2 issue #1: Brain emits code "invalid_request".
    context "when Brain returns 400 with code 'invalid_request'" do
      before do
        WebMock.stub_request(:get, "#{base_search_url}?q=")
          .to_return(
            status: 400,
            body: { "error" => "q is required", "code" => "invalid_request" }.to_json,
            headers: json_headers
          )
      end

      it "raises BrainClient::ValidationError (exact class, not generic UpstreamError)" do
        expect { client_with_tenant.search(project_id, q: "") }.to raise_error(BrainClient::ValidationError) do |err|
          expect(err).to be_an_instance_of(BrainClient::ValidationError)
        end
      end
    end

    context "when Brain returns 500" do
      before do
        WebMock.stub_request(:get, "#{base_search_url}?q=hello")
          .to_return(status: 500, body: "", headers: { "X-Finch-Resolved-Tenant" => tenant_id })
      end

      it "raises BrainClient::UpstreamError with upstream_status 500" do
        expect { client_with_tenant.search(project_id, q: "hello") }.to raise_error(BrainClient::UpstreamError) do |err|
          expect(err.upstream_status).to eq(500)
        end
      end
    end

    context "when the network raises Errno::ECONNREFUSED" do
      before do
        WebMock.stub_request(:get, "#{base_search_url}?q=hello").to_raise(Errno::ECONNREFUSED)
      end

      it "raises BrainClient::UpstreamError with nil upstream_status" do
        expect { client_with_tenant.search(project_id, q: "hello") }.to raise_error(BrainClient::UpstreamError) do |err|
          expect(err.upstream_status).to be_nil
        end
      end
    end

    # RED2 issue #9: search limit cap — Brain clamps at maxSearchLimit=200.
    # Design: raise ArgumentError when caller passes limit > SEARCH_MAX_LIMIT
    # so the error is caught early with a clear message rather than silently clamped.
    context "when limit: exceeds SEARCH_MAX_LIMIT (200)" do
      it "raises ArgumentError (at: 201, boundary just above cap)" do
        expect do
          client_with_tenant.search(project_id, q: "hello", limit: 201)
        end.to raise_error(ArgumentError) do |err|
          expect(err.message).to match(/200/i)
        end
      end

      it "raises ArgumentError with message mentioning SEARCH_MAX_LIMIT at: 1000 (well above cap)" do
        expect do
          client_with_tenant.search(project_id, q: "hello", limit: 1000)
        end.to raise_error(ArgumentError)
      end
    end

    context "when limit: equals SEARCH_MAX_LIMIT (200)" do
      it "does NOT raise ArgumentError (at-boundary is valid)" do
        WebMock.stub_request(:get, "#{base_search_url}?limit=200&q=hello")
          .to_return(status: 200, body: { "results" => [], "total" => nil, "next_cursor" => nil }.to_json, headers: json_headers)

        expect { client_with_tenant.search(project_id, q: "hello", limit: 200) }.not_to raise_error
      end
    end

    context "when limit: is 1 (just above zero — minimum valid)" do
      it "does NOT raise ArgumentError" do
        WebMock.stub_request(:get, "#{base_search_url}?limit=1&q=hello")
          .to_return(status: 200, body: { "results" => [], "total" => nil, "next_cursor" => nil }.to_json, headers: json_headers)

        expect { client_with_tenant.search(project_id, q: "hello", limit: 1) }.not_to raise_error
      end
    end

    # RED2 issue #11: empty results array.
    context "when Brain returns 200 with an empty results array" do
      before do
        WebMock.stub_request(:get, "#{base_search_url}?q=nothing")
          .to_return(
            status: 200,
            body: { "results" => [], "total" => nil, "next_cursor" => nil }.to_json,
            headers: json_headers
          )
      end

      it "returns a hash with an empty 'results' array (not nil, not missing)" do
        result = client_with_tenant.search(project_id, q: "nothing")
        expect(result["results"]).to be_an(Array)
        expect(result["results"].size).to eq(0)
      end
    end
  end

  # ---------------------------------------------------------------------------
  # RED2: Path-component encoding for IDs (issue #7)
  # A note/project id containing ?, /, #, whitespace, or non-ASCII must be
  # URI-encoded in the path — never injected raw into the URL.
  # ---------------------------------------------------------------------------
  describe "path-component encoding" do
    include_context "with brain client env"

    describe "#get_note with a note_id containing '?admin=1' (query injection)" do
      it "constructs /v1/notes/abc%3Fadmin%3D1, not /v1/notes/abc?admin=1" do
        safe_url   = "#{base_url}/v1/notes/abc%3Fadmin%3D1"
        unsafe_url = "#{base_url}/v1/notes/abc"  # WebMock would match if ? was not encoded

        WebMock.stub_request(:get, safe_url)
          .to_return(status: 200, body: { "id" => "abc?admin=1" }.to_json, headers: json_headers)

        client_with_tenant.get_note("abc?admin=1")

        expect(WebMock).to have_requested(:get, safe_url).once
        expect(WebMock).not_to have_requested(:get, unsafe_url)
      end
    end

    describe "#get_project with a project_id containing '/'" do
      it "constructs /v1/projects/abc%2Fdef, not /v1/projects/abc/def" do
        safe_url = "#{base_url}/v1/projects/abc%2Fdef"
        WebMock.stub_request(:get, safe_url)
          .to_return(status: 200, body: { "id" => "abc/def" }.to_json, headers: json_headers)

        client_with_tenant.get_project("abc/def")

        expect(WebMock).to have_requested(:get, safe_url).once
      end
    end

    describe "#delete_note with a note_id containing '#'" do
      it "constructs /v1/notes/abc%23tag, not /v1/notes/abc (fragment stripped)" do
        safe_url = "#{base_url}/v1/notes/abc%23tag"
        WebMock.stub_request(:delete, safe_url)
          .to_return(status: 204, body: "", headers: { "X-Finch-Resolved-Tenant" => tenant_id })

        client_with_tenant.delete_note("abc#tag")

        expect(WebMock).to have_requested(:delete, safe_url).once
      end
    end

    describe "#replace_note with a note_id containing '?'" do
      it "constructs /v1/notes/abc%3Fdef, not /v1/notes/abc?def (query injection)" do
        safe_url = "#{base_url}/v1/notes/abc%3Fdef"
        WebMock.stub_request(:put, safe_url)
          .to_return(status: 200, body: { "id" => "abc?def" }.to_json, headers: json_headers)

        client_with_tenant.replace_note("abc?def", title: "T", body: "")

        expect(WebMock).to have_requested(:put, safe_url).once
      end
    end

    describe "#list_references with a note_id containing '/'" do
      it "constructs /v1/notes/abc%2Fdef/references, not /v1/notes/abc/def/references" do
        safe_url = "#{base_url}/v1/notes/abc%2Fdef/references"
        WebMock.stub_request(:get, safe_url)
          .to_return(status: 200, body: { "edges" => [], "total" => 0 }.to_json, headers: json_headers)

        client_with_tenant.list_references("abc/def")

        expect(WebMock).to have_requested(:get, safe_url).once
      end
    end

    describe "#list_notes with a project_id containing '?'" do
      it "constructs /v1/projects/abc%3Fx%3D1/notes, not /v1/projects/abc?x=1/notes" do
        safe_url = "#{base_url}/v1/projects/abc%3Fx%3D1/notes"
        WebMock.stub_request(:get, safe_url)
          .to_return(status: 200, body: { "notes" => [] }.to_json, headers: json_headers)

        client_with_tenant.list_notes("abc?x=1")

        expect(WebMock).to have_requested(:get, safe_url).once
      end
    end

    describe "#create_note with a project_id containing '/'" do
      it "constructs /v1/projects/abc%2Fdef/notes, not /v1/projects/abc/def/notes" do
        safe_url = "#{base_url}/v1/projects/abc%2Fdef/notes"
        WebMock.stub_request(:post, safe_url)
          .to_return(status: 201, body: { "id" => "new-note" }.to_json, headers: json_headers)

        client_with_tenant.create_note("abc/def", title: "T")

        expect(WebMock).to have_requested(:post, safe_url).once
      end
    end

    describe "#search with a project_id containing '?'" do
      it "constructs /v1/projects/abc%3Fx%3D1/search?q=hello, not /v1/projects/abc?x=1/search..." do
        safe_url = "#{base_url}/v1/projects/abc%3Fx%3D1/search?q=hello"
        WebMock.stub_request(:get, safe_url)
          .to_return(status: 200, body: { "results" => [], "total" => nil, "next_cursor" => nil }.to_json, headers: json_headers)

        client_with_tenant.search("abc?x=1", q: "hello")

        expect(WebMock).to have_requested(:get, safe_url).once
      end
    end
  end

  # ---------------------------------------------------------------------------
  # Response-body size guard (MAX_RESPONSE_BYTES = 5 MB)
  # ---------------------------------------------------------------------------
  describe "response body size guard" do
    include_context "with brain client env"

    let(:url) { "#{base_url}/v1/projects" }

    context "when Brain returns a 200 body just over 5 MB" do
      it "raises BrainClient::UpstreamError instead of parsing the oversized body" do
        oversized_body = "x" * (5_000_001)
        WebMock.stub_request(:get, url)
          .to_return(status: 200, body: oversized_body, headers: { "X-Finch-Resolved-Tenant" => tenant_id })

        expect { client_with_tenant.list_projects }.to raise_error(BrainClient::UpstreamError) do |err|
          expect(err.message).to match(/too large/i)
          expect(err.upstream_status).to eq(200)
        end
      end
    end

    context "when Brain returns a 200 body exactly at 5 MB" do
      it "does not raise — the body is parsed normally" do
        boundary_body = { "projects" => [] }.to_json
        padded_body = boundary_body.ljust(5_000_000, " ")
        WebMock.stub_request(:get, url)
          .to_return(status: 200, body: padded_body, headers: json_headers)

        expect { client_with_tenant.list_projects }.not_to raise_error
      end
    end

    context "when Brain returns a 5xx body just over 5 MB" do
      it "raises BrainClient::UpstreamError with the original status without parsing the envelope" do
        oversized_body = "x" * (5_000_001)
        error_url = "#{base_url}/v1/notes/#{note_id}"
        WebMock.stub_request(:get, error_url)
          .to_return(status: 503, body: oversized_body, headers: { "X-Finch-Resolved-Tenant" => tenant_id })

        expect { client_with_tenant.get_note(note_id) }.to raise_error(BrainClient::UpstreamError) do |err|
          expect(err.message).to match(/too large/i)
          expect(err.upstream_status).to eq(503)
        end
      end
    end
  end

  # ---------------------------------------------------------------------------
  # ERROR_CODE_TO_CLASS dispatch — typed error classes
  # ---------------------------------------------------------------------------
  describe "error code dispatch" do
    include_context "with brain client env"

    let(:url) { "#{base_url}/v1/projects" }

    context "when Brain returns 413 with code 'payload_too_large'" do
      before do
        WebMock.stub_request(:get, url)
          .to_return(
            status: 413,
            body: { "error" => "request body too large", "code" => "payload_too_large" }.to_json,
            headers: json_headers
          )
      end

      it "raises BrainClient::PayloadTooLarge (exact class)" do
        expect { client_with_tenant.list_projects }.to raise_error(BrainClient::PayloadTooLarge) do |err|
          expect(err).to be_an_instance_of(BrainClient::PayloadTooLarge)
          expect(err.upstream_status).to eq(413)
        end
      end
    end

    context "when Brain returns 500 with code 'internal'" do
      before do
        WebMock.stub_request(:get, url)
          .to_return(
            status: 500,
            body: { "error" => "internal server error", "code" => "internal" }.to_json,
            headers: json_headers
          )
      end

      it "raises BrainClient::ServerError (exact class)" do
        expect { client_with_tenant.list_projects }.to raise_error(BrainClient::ServerError) do |err|
          expect(err).to be_an_instance_of(BrainClient::ServerError)
          expect(err.upstream_status).to eq(500)
        end
      end
    end
  end

  # ---------------------------------------------------------------------------
  # F35: FORBIDDEN_EXTRA_HEADERS — extra_headers may not override reserved headers
  # ---------------------------------------------------------------------------
  describe "FORBIDDEN_EXTRA_HEADERS guard in #request" do
    include_context "with brain client env"

    it "raises ArgumentError when extra_headers contains 'Authorization' (exact case)" do
      expect {
        client_with_tenant.send(:request, Net::HTTP::Get, "/healthz", extra_headers: { "Authorization" => "evil" })
      }.to raise_error(ArgumentError, /reserved headers/)
    end

    it "raises ArgumentError when extra_headers contains 'authorization' (lowercase)" do
      expect {
        client_with_tenant.send(:request, Net::HTTP::Get, "/healthz", extra_headers: { "authorization" => "evil" })
      }.to raise_error(ArgumentError, /reserved headers/)
    end

    it "raises ArgumentError when extra_headers contains 'AUTHORIZATION' (uppercase)" do
      expect {
        client_with_tenant.send(:request, Net::HTTP::Get, "/healthz", extra_headers: { "AUTHORIZATION" => "evil" })
      }.to raise_error(ArgumentError, /reserved headers/)
    end

    it "raises ArgumentError when extra_headers contains 'X-Finch-Tenant' (exact case)" do
      expect {
        client_with_tenant.send(:request, Net::HTTP::Get, "/healthz", extra_headers: { "X-Finch-Tenant" => "evil" })
      }.to raise_error(ArgumentError, /reserved headers/)
    end

    it "raises ArgumentError when extra_headers contains 'x-finch-tenant' (lowercase)" do
      expect {
        client_with_tenant.send(:request, Net::HTTP::Get, "/healthz", extra_headers: { "x-finch-tenant" => "evil" })
      }.to raise_error(ArgumentError, /reserved headers/)
    end

    it "raises ArgumentError when extra_headers contains 'Content-Type' (exact case)" do
      expect {
        client_with_tenant.send(:request, Net::HTTP::Get, "/healthz", extra_headers: { "Content-Type" => "evil" })
      }.to raise_error(ArgumentError, /reserved headers/)
    end

    it "raises ArgumentError when extra_headers contains 'content-type' (lowercase)" do
      expect {
        client_with_tenant.send(:request, Net::HTTP::Get, "/healthz", extra_headers: { "content-type" => "evil" })
      }.to raise_error(ArgumentError, /reserved headers/)
    end

    it "does NOT raise when extra_headers contains a non-reserved header (e.g. If-Match)" do
      WebMock.stub_request(:put, "#{base_url}/v1/notes/#{note_id}")
        .to_return(status: 200, body: { "id" => note_id, "title" => "T", "body" => "B" }.to_json,
                   headers: json_headers)

      expect {
        client_with_tenant.replace_note(note_id, title: "T", body: "B", if_match: "abc123")
      }.not_to raise_error
    end

    it "does NOT raise when extra_headers is empty" do
      WebMock.stub_request(:get, "#{base_url}/v1/projects")
        .to_return(status: 200, body: { "projects" => [] }.to_json,
                   headers: json_headers)

      expect { client_with_tenant.list_projects }.not_to raise_error
    end
  end

  # ---------------------------------------------------------------------------
  # MCP servers — sauce-11r
  #
  # The wire shape mirrors Brain's mcp_servers handler (see
  # ship/brain/internal/api/mcp_servers.go):
  #   GET   /v1/projects/:pid/mcp-servers          → {"servers":[…]}
  #   PATCH /v1/projects/:pid/mcp-servers/:sid     → MCPServerConfig
  #
  # The PATCH semantics are the trickiest piece: only fields explicitly
  # included in the JSON body are updated. BrainClient encodes that with a
  # FIELD_NOT_SET sentinel so callers can distinguish "leave alone" from
  # "set to nil" (e.g. clearing description). These specs lock that contract
  # in so a future caller wanting to clear description (description: nil) is
  # not silently turned into a no-op.
  # ---------------------------------------------------------------------------
  describe "#list_mcp_servers" do
    include_context "with brain client env"

    let(:base_mcp_url) { "#{base_url}/v1/projects/#{project_id}/mcp-servers" }

    it "raises TenantRequired when no tenant is set" do
      client = described_class.new
      expect { client.list_mcp_servers(project_id) }.to raise_error(BrainClient::TenantRequired)
    end

    context "when Brain returns 200 with a servers array" do
      let(:server_json) do
        {
          "server_id"   => "explore",
          "active"      => true,
          "description" => "Explore",
          "updated_at"  => "2026-01-01T00:00:00Z"
        }
      end

      before do
        WebMock.stub_request(:get, base_mcp_url)
          .to_return(
            status: 200,
            body: { "servers" => [ server_json ] }.to_json,
            headers: json_headers
          )
      end

      it "issues GET to /v1/projects/{pid}/mcp-servers" do
        client_with_tenant.list_mcp_servers(project_id)
        expect(WebMock).to have_requested(:get, base_mcp_url).once
      end

      it "returns the parsed envelope unchanged" do
        result = client_with_tenant.list_mcp_servers(project_id)
        expect(result).to eq("servers" => [ server_json ])
      end

      it "sends Authorization: Bearer <secret>" do
        client_with_tenant.list_mcp_servers(project_id)
        expect(WebMock).to have_requested(:get, base_mcp_url).with(headers: auth_header).once
      end

      it "sends X-Finch-Tenant header" do
        client_with_tenant.list_mcp_servers(project_id)
        expect(WebMock).to have_requested(:get, base_mcp_url)
          .with(headers: { "X-Finch-Tenant" => tenant_id }).once
      end
    end

    context "when project_id contains URL-special characters" do
      it "percent-encodes the segment" do
        WebMock.stub_request(:get, "#{base_url}/v1/projects/foo%2Fbar/mcp-servers")
          .to_return(status: 200, body: { "servers" => [] }.to_json, headers: json_headers)

        client_with_tenant.list_mcp_servers("foo/bar")

        expect(WebMock).to have_requested(:get, "#{base_url}/v1/projects/foo%2Fbar/mcp-servers").once
      end
    end

    context "when Brain returns 503 with upstream envelope" do
      before do
        WebMock.stub_request(:get, base_mcp_url)
          .to_return(
            status: 503,
            body: { "error" => "upstream", "code" => "upstream_error" }.to_json,
            headers: json_headers
          )
      end

      it "raises UpstreamError carrying the 503 status" do
        expect { client_with_tenant.list_mcp_servers(project_id) }.to raise_error(BrainClient::UpstreamError) do |err|
          expect(err.upstream_status).to eq(503)
        end
      end
    end
  end

  describe "#update_mcp_server" do
    include_context "with brain client env"

    let(:server_id)        { "explore" }
    let(:base_servers_url) { "#{base_url}/v1/projects/#{project_id}/mcp-servers" }
    let(:patch_url)        { "#{base_servers_url}/#{server_id}" }
    let(:server_json) do
      {
        "server_id"   => server_id,
        "active"      => true,
        "description" => "ok",
        "updated_at"  => "2026-01-01T00:00:00Z"
      }
    end

    it "raises TenantRequired when no tenant is set" do
      client = described_class.new
      expect { client.update_mcp_server(project_id: project_id, server_id: server_id) }
        .to raise_error(BrainClient::TenantRequired)
    end

    context "when only active: is passed" do
      it "sends a PATCH body containing only 'active' (no description key)" do
        WebMock.stub_request(:patch, patch_url)
          .with(body: { "active" => true })
          .to_return(status: 200, body: server_json.to_json, headers: json_headers)

        client_with_tenant.update_mcp_server(project_id: project_id, server_id: server_id, active: true)

        expect(WebMock).to have_requested(:patch, patch_url)
          .with(body: { "active" => true }).once
      end

      it "the request body is exactly {\"active\":false} — no description key" do
        WebMock.stub_request(:patch, patch_url)
          .to_return(status: 200, body: server_json.to_json, headers: json_headers)

        client_with_tenant.update_mcp_server(project_id: project_id, server_id: server_id, active: false)

        # Literal-string body match: dropping the FIELD_NOT_SET sentinel and
        # using `description.nil?` instead would still produce {"active":false}
        # here (description default is FIELD_NOT_SET, not nil) — so this only
        # catches mutations that always include the description key. The
        # description: nil / description: not-set distinction is locked in by
        # the next two contexts.
        expect(WebMock).to have_requested(:patch, patch_url)
          .with(body: '{"active":false}').once
      end
    end

    context "when only description: is passed" do
      it "sends a PATCH body equal to {description: 'hello'} (no active key)" do
        WebMock.stub_request(:patch, patch_url)
          .to_return(status: 200, body: server_json.to_json, headers: json_headers)

        client_with_tenant.update_mcp_server(project_id: project_id, server_id: server_id, description: "hello")

        expect(WebMock).to have_requested(:patch, patch_url)
          .with(body: { "description" => "hello" }).once
      end
    end

    context "when description: nil is passed explicitly" do
      it "sends 'description' => null (clearing the field — distinct from 'don't touch')" do
        WebMock.stub_request(:patch, patch_url)
          .to_return(status: 200, body: server_json.to_json, headers: json_headers)

        client_with_tenant.update_mcp_server(project_id: project_id, server_id: server_id, description: nil)

        # Use a regex matcher on the literal JSON to make the JSON-null
        # difference observable: {"description":null} (mutation drops the key
        # entirely → body becomes "{}").
        expect(WebMock).to have_requested(:patch, patch_url)
          .with(body: '{"description":null}').once
      end
    end

    context "when neither active: nor description: is passed" do
      it "sends an empty JSON body {} (true no-op PATCH)" do
        WebMock.stub_request(:patch, patch_url)
          .to_return(status: 200, body: server_json.to_json, headers: json_headers)

        client_with_tenant.update_mcp_server(project_id: project_id, server_id: server_id)

        expect(WebMock).to have_requested(:patch, patch_url)
          .with(body: "{}").once
      end
    end

    context "when both active: and description: are passed" do
      it "sends both keys in the PATCH body" do
        WebMock.stub_request(:patch, patch_url)
          .to_return(status: 200, body: server_json.to_json, headers: json_headers)

        client_with_tenant.update_mcp_server(
          project_id: project_id, server_id: server_id, active: true, description: "ok"
        )

        expect(WebMock).to have_requested(:patch, patch_url)
          .with(body: { "active" => true, "description" => "ok" }).once
      end

      it "sends Content-Type: application/json" do
        WebMock.stub_request(:patch, patch_url)
          .to_return(status: 200, body: server_json.to_json, headers: json_headers)

        client_with_tenant.update_mcp_server(
          project_id: project_id, server_id: server_id, active: true, description: "ok"
        )

        expect(WebMock).to have_requested(:patch, patch_url)
          .with(headers: { "Content-Type" => "application/json" }).once
      end

      it "sends Authorization + X-Finch-Tenant headers" do
        WebMock.stub_request(:patch, patch_url)
          .to_return(status: 200, body: server_json.to_json, headers: json_headers)

        client_with_tenant.update_mcp_server(
          project_id: project_id, server_id: server_id, active: true, description: "ok"
        )

        expect(WebMock).to have_requested(:patch, patch_url)
          .with(headers: auth_header.merge("X-Finch-Tenant" => tenant_id)).once
      end
    end

    context "when Brain returns 422 with 'invalid_request'" do
      before do
        WebMock.stub_request(:patch, patch_url)
          .to_return(
            status: 422,
            body: { "error" => "bad", "code" => "invalid_request" }.to_json,
            headers: json_headers
          )
      end

      it "raises ValidationError" do
        expect {
          client_with_tenant.update_mcp_server(project_id: project_id, server_id: server_id, active: true)
        }.to raise_error(BrainClient::ValidationError)
      end
    end

    context "when Brain returns 404 with 'not_found'" do
      before do
        WebMock.stub_request(:patch, patch_url)
          .to_return(
            status: 404,
            body: { "error" => "missing", "code" => "not_found" }.to_json,
            headers: json_headers
          )
      end

      it "raises NotFound" do
        expect {
          client_with_tenant.update_mcp_server(project_id: project_id, server_id: server_id, active: true)
        }.to raise_error(BrainClient::NotFound)
      end
    end

    context "when server_id contains URL-special characters" do
      it "percent-encodes the segment" do
        encoded_url = "#{base_servers_url}/foo%2Fbar"
        WebMock.stub_request(:patch, encoded_url)
          .to_return(status: 200, body: server_json.to_json, headers: json_headers)

        client_with_tenant.update_mcp_server(project_id: project_id, server_id: "foo/bar", active: true)

        expect(WebMock).to have_requested(:patch, encoded_url).once
      end
    end
  end

  describe "#list_mcp_logs" do
    include_context "with brain client env"

    let(:base_logs_url) { "#{base_url}/v1/projects/#{project_id}/mcp-logs" }
    let(:log_json) do
      {
        "id"          => "log-1",
        "server_id"   => "explore",
        "tool_name"   => "search",
        "has_error"   => false,
        "duration_ms" => 42,
        "created_at"  => "2026-01-01T10:00:00Z"
      }
    end

    it "raises TenantRequired when no tenant is set" do
      client = described_class.new
      expect { client.list_mcp_logs(project_id) }.to raise_error(BrainClient::TenantRequired)
    end

    context "when called with no optional params" do
      before do
        WebMock.stub_request(:get, base_logs_url)
          .to_return(
            status: 200,
            body: { "logs" => [ log_json ], "next_cursor" => nil }.to_json,
            headers: json_headers
          )
      end

      it "issues GET to /v1/projects/{pid}/mcp-logs with no query string" do
        client_with_tenant.list_mcp_logs(project_id)
        expect(WebMock).to have_requested(:get, base_logs_url).once
      end

      it "returns the envelope hash with logs and next_cursor keys" do
        result = client_with_tenant.list_mcp_logs(project_id)
        expect(result).to eq("logs" => [ log_json ], "next_cursor" => nil)
      end
    end

    context "when limit: is provided" do
      it "appends limit as a query param" do
        WebMock.stub_request(:get, "#{base_logs_url}?limit=25")
          .to_return(status: 200, body: { "logs" => [], "next_cursor" => nil }.to_json, headers: json_headers)

        client_with_tenant.list_mcp_logs(project_id, limit: 25)

        expect(WebMock).to have_requested(:get, "#{base_logs_url}?limit=25").once
      end
    end

    context "when before: is provided" do
      it "appends before as a query param" do
        cursor = "f1234567-89ab-cdef-0123-456789abcdef"
        WebMock.stub_request(:get, "#{base_logs_url}?before=#{cursor}")
          .to_return(status: 200, body: { "logs" => [], "next_cursor" => nil }.to_json, headers: json_headers)

        client_with_tenant.list_mcp_logs(project_id, before: cursor)

        expect(WebMock).to have_requested(:get, "#{base_logs_url}?before=#{cursor}").once
      end
    end

    context "when both limit: and before: are provided" do
      it "appends both as query params" do
        cursor = "f1234567-89ab-cdef-0123-456789abcdef"
        WebMock.stub_request(:get, "#{base_logs_url}?before=#{cursor}&limit=10")
          .to_return(status: 200, body: { "logs" => [], "next_cursor" => nil }.to_json, headers: json_headers)

        client_with_tenant.list_mcp_logs(project_id, limit: 10, before: cursor)

        expect(WebMock).to have_requested(:get, "#{base_logs_url}?before=#{cursor}&limit=10").once
      end
    end

    context "when Brain returns 503" do
      before do
        WebMock.stub_request(:get, base_logs_url)
          .to_return(
            status: 503,
            body: { "error" => "upstream", "code" => "upstream_error" }.to_json,
            headers: json_headers
          )
      end

      it "raises UpstreamError carrying the 503 status" do
        expect { client_with_tenant.list_mcp_logs(project_id) }.to raise_error(BrainClient::UpstreamError) do |err|
          expect(err.upstream_status).to eq(503)
        end
      end
    end
  end

  # ---------------------------------------------------------------------------
  # Tenant echo verification (X-Finch-Resolved-Tenant)
  #
  # After every HTTP response, BrainClient#handle_response inspects the
  # X-Finch-Resolved-Tenant response header and asserts it matches @tenant_id
  # (case-insensitive UUID comparison). When @tenant_id is nil (healthz path),
  # the echo check is skipped entirely. A missing OR mismatched header raises
  # BrainClient::TenantMismatch — a defense-in-depth check against tenant-
  # routing bugs in Brain.
  # ---------------------------------------------------------------------------
  describe "tenant echo verification" do
    include_context "with brain client env"

    let(:url)          { "#{base_url}/v1/projects" }
    let(:other_tenant) { "11111111-2222-3333-4444-555555555555" }
    let(:body_json)    { { "projects" => [] }.to_json }

    describe "BrainClient::TenantMismatch" do
      it "is defined as a constant" do
        expect(defined?(BrainClient::TenantMismatch)).to eq("constant")
      end

      it "is a subclass of StandardError" do
        expect(BrainClient::TenantMismatch.ancestors).to include(StandardError)
      end
    end

    context "when X-Finch-Resolved-Tenant is absent from the response" do
      # Override json_headers (which now includes the echo) so this context
      # actually omits X-Finch-Resolved-Tenant.
      let(:json_headers) { { "Content-Type" => "application/json" } }

      before do
        WebMock.stub_request(:get, url)
          .to_return(status: 200, body: body_json, headers: json_headers)
      end

      it "raises BrainClient::TenantMismatch carrying the upstream status" do
        expect { client_with_tenant.list_projects }.to raise_error(BrainClient::TenantMismatch) do |err|
          expect(err.upstream_status).to eq(200)
        end
      end
    end

    context "when X-Finch-Resolved-Tenant is present but mismatches @tenant_id" do
      before do
        WebMock.stub_request(:get, url)
          .to_return(
            status: 200,
            body: body_json,
            headers: json_headers.merge("X-Finch-Resolved-Tenant" => other_tenant)
          )
      end

      it "raises BrainClient::TenantMismatch" do
        expect { client_with_tenant.list_projects }.to raise_error(BrainClient::TenantMismatch)
      end

      it "includes both the expected and resolved tenant ids in the error message" do
        expect { client_with_tenant.list_projects }.to raise_error(BrainClient::TenantMismatch) do |err|
          expect(err.message).to include(tenant_id)
          expect(err.message).to include(other_tenant)
        end
      end
    end

    context "when X-Finch-Resolved-Tenant exactly matches @tenant_id" do
      before do
        WebMock.stub_request(:get, url)
          .to_return(
            status: 200,
            body: body_json,
            headers: json_headers.merge("X-Finch-Resolved-Tenant" => tenant_id)
          )
      end

      it "does not raise and returns the parsed response body" do
        expect(client_with_tenant.list_projects).to eq("projects" => [])
      end
    end

    context "when X-Finch-Resolved-Tenant matches @tenant_id in a different case" do
      let(:upper_tenant) { tenant_id.upcase }

      before do
        WebMock.stub_request(:get, url)
          .to_return(
            status: 200,
            body: body_json,
            headers: json_headers.merge("X-Finch-Resolved-Tenant" => upper_tenant)
          )
      end

      it "does not raise (case-insensitive UUID comparison) and returns parsed body" do
        expect(client_with_tenant.list_projects).to eq("projects" => [])
      end
    end

    # Pins the placement of the echo check: it must run *before* the success/
    # error dispatch so a non-2xx response with a wrong tenant echo also
    # raises TenantMismatch (not ServerError / ValidationError / etc).
    # If a future refactor moves the check below the `code < 300` branch this
    # test fails — that's the point.
    context "when a non-2xx response is missing the echo header" do
      let(:error_body) { { "error" => "boom", "code" => "internal" }.to_json }

      before do
        WebMock.stub_request(:get, url)
          .to_return(status: 500, body: error_body, headers: { "Content-Type" => "application/json" })
      end

      it "raises TenantMismatch in preference to mapping the upstream error" do
        expect { client_with_tenant.list_projects }.to raise_error(BrainClient::TenantMismatch) do |err|
          expect(err.upstream_status).to eq(500)
        end
      end
    end

    context "when @tenant_id is nil (healthz path)" do
      let(:healthz_url) { "#{base_url}/healthz" }

      before do
        WebMock.stub_request(:get, healthz_url)
          .to_return(status: 200, body: '{"status":"ok"}', headers: json_headers)
      end

      # The echo check must be skipped entirely when @tenant_id is nil so the
      # unauthenticated healthz endpoint (which does not echo a tenant) keeps
      # working.
      it "does not raise and returns the parsed healthz body" do
        expect(described_class.new.healthz).to eq("status" => "ok")
      end
    end
  end

  # ---------------------------------------------------------------------------
  # Distill (overlay extraction)
  # ---------------------------------------------------------------------------

  describe "#distill_note" do
    include_context "with brain client env"

    let(:distill_url) { "http://127.0.0.1:8080/v1/projects/#{project_id}/notes/#{note_id}/distill" }

    context "when Brain returns 200 with overlay result" do
      before do
        WebMock.stub_request(:post, distill_url)
          .to_return(
            status: 200,
            body: { "source_note_id" => note_id, "notes_created" => 3, "note_ids" => [] }.to_json,
            headers: json_headers
          )
      end

      it "POSTs to the distill endpoint" do
        client_with_tenant.distill_note(project_id, note_id)
        expect(WebMock).to have_requested(:post, distill_url).once
      end

      it "sends the shared secret Authorization header" do
        client_with_tenant.distill_note(project_id, note_id)
        expect(WebMock).to have_requested(:post, distill_url)
          .with(headers: { "Authorization" => "Bearer test-secret" })
      end

      it "sends the X-Finch-Tenant header" do
        client_with_tenant.distill_note(project_id, note_id)
        expect(WebMock).to have_requested(:post, distill_url)
          .with(headers: { "X-Finch-Tenant" => tenant_id })
      end

      it "returns the parsed result" do
        result = client_with_tenant.distill_note(project_id, note_id)
        expect(result["notes_created"]).to eq(3)
      end
    end

    it "requires a tenant" do
      expect {
        described_class.new.distill_note(project_id, note_id)
      }.to raise_error(BrainClient::TenantRequired)
    end

    context "when Brain returns 404" do
      before do
        WebMock.stub_request(:post, distill_url)
          .to_return(
            status: 404,
            body: { "error" => "note not found", "code" => "not_found" }.to_json,
            headers: json_headers
          )
      end

      it "raises NotFound" do
        expect { client_with_tenant.distill_note(project_id, note_id) }
          .to raise_error(BrainClient::NotFound)
      end
    end

    context "when Brain returns 500" do
      before do
        WebMock.stub_request(:post, distill_url)
          .to_return(
            status: 500,
            body: { "error" => "distill extraction failed", "code" => "internal" }.to_json,
            headers: json_headers
          )
      end

      it "raises ServerError" do
        expect { client_with_tenant.distill_note(project_id, note_id) }
          .to raise_error(BrainClient::ServerError)
      end
    end
  end
end
