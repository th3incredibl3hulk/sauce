# frozen_string_literal: true

# Pins the contract for spec/support/brain_stub.rb — the declarative WebMock
# helper module that system and request specs include to stub Brain.
require "rails_helper"

RSpec.describe "BrainStub module", type: :unit do
  let(:brain_addr) { ENV.fetch("FINCH_BRAIN_ADDR", "127.0.0.1:8080") }
  # Helper method invocations: exercise via an anonymous class that includes the module.
  let(:helper_obj) do
    obj = Object.new
    obj.extend(BrainStub)
    obj
  end
  let(:base_url)   { "http://#{brain_addr}" }

  around do |example|
    saved_secret = ENV["BIRD_BRAIN_SHARED_SECRET"]
    saved_addr   = ENV["FINCH_BRAIN_ADDR"]
    ENV["BIRD_BRAIN_SHARED_SECRET"] = "test-stub-secret"
    ENV["FINCH_BRAIN_ADDR"]         = "127.0.0.1:8080"
    example.run
  ensure
    ENV["BIRD_BRAIN_SHARED_SECRET"] = saved_secret
    ENV["FINCH_BRAIN_ADDR"]         = saved_addr
  end


  it "BrainStub constant is defined" do
    expect(defined?(BrainStub)).to eq("constant"),
      "BrainStub is not defined — add spec/support/brain_stub.rb and enable the autoload glob in rails_helper.rb"
  end

  it "BrainStub is a Module" do
    expect(BrainStub).to be_a(Module)
  end

  describe "BrainStub::DEFAULT_TENANT_ID" do
    it "is defined as a non-empty string constant" do
      expect(BrainStub::DEFAULT_TENANT_ID).to be_a(String)
      expect(BrainStub::DEFAULT_TENANT_ID).not_to be_empty
    end

    it "is a valid UUID (8-4-4-4-12 hex format)" do
      uuid_pattern = /\A[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\z/i
      expect(BrainStub::DEFAULT_TENANT_ID).to match(uuid_pattern)
    end

    it "equals the seeded finch tenant UUID 5e2ef45a-d581-49d4-8c0c-9b8abd5ef784" do
      # Pins the exact value so seeds.rb, ApplicationController#current_tenant,
      # and system spec stubs all stay in sync. If the constant drifts from the
      # seeded row, the tenant resolver will return a different UUID and all
      # Brain stub header assertions will fail in confusing ways.
      expect(BrainStub::DEFAULT_TENANT_ID).to eq("5e2ef45a-d581-49d4-8c0c-9b8abd5ef784")
    end
  end


  describe "#stub_brain_healthz" do
    it "is defined as an instance method on BrainStub" do
      expect(BrainStub.instance_methods).to include(:stub_brain_healthz)
    end

    it "returns a WebMock::RequestStub" do
      stub = helper_obj.stub_brain_healthz
      expect(stub).to be_a(WebMock::RequestStub)
    end

    it "stubs GET /healthz on the brain addr" do
      helper_obj.stub_brain_healthz(returning: { "status" => "ok" })
      uri = URI("#{base_url}/healthz")
      req = Net::HTTP::Get.new(uri)
      req["Authorization"] = "Bearer test-stub-secret"
      Net::HTTP.start(uri.host, uri.port) { |http| http.request(req) }
      expect(WebMock).to have_requested(:get, "#{base_url}/healthz").once
    end

    it "uses the default returning: { 'status' => 'ok' } when not specified" do
      helper_obj.stub_brain_healthz
      uri = URI("#{base_url}/healthz")
      req = Net::HTTP::Get.new(uri)
      req["Authorization"] = "Bearer test-stub-secret"
      body = Net::HTTP.start(uri.host, uri.port) { |http| http.request(req) }.body
      expect(JSON.parse(body)).to eq("status" => "ok")
    end

    it "accepts a custom returning hash" do
      helper_obj.stub_brain_healthz(returning: { "status" => "degraded", "version" => "1.2.3" })
      uri = URI("#{base_url}/healthz")
      req = Net::HTTP::Get.new(uri)
      req["Authorization"] = "Bearer test-stub-secret"
      body = Net::HTTP.start(uri.host, uri.port) { |http| http.request(req) }.body
      parsed = JSON.parse(body)
      expect(parsed["status"]).to eq("degraded")
      expect(parsed["version"]).to eq("1.2.3")
    end

    it "responds with HTTP 200" do
      helper_obj.stub_brain_healthz(returning: { "status" => "ok" })
      uri = URI("#{base_url}/healthz")
      req = Net::HTTP::Get.new(uri)
      req["Authorization"] = "Bearer test-stub-secret"
      response = Net::HTTP.start(uri.host, uri.port) { |http| http.request(req) }
      expect(response.code).to eq("200")
    end

    it "stubs with Authorization: Bearer header matching BIRD_BRAIN_SHARED_SECRET" do
      helper_obj.stub_brain_healthz(returning: { "status" => "ok" })

      uri = URI("#{base_url}/healthz")
      req = Net::HTTP::Get.new(uri)
      req["Authorization"] = "Bearer test-stub-secret"
      Net::HTTP.start(uri.host, uri.port) { |http| http.request(req) }

      expect(WebMock).to have_requested(:get, "#{base_url}/healthz")
        .with(headers: { "Authorization" => "Bearer test-stub-secret" }).once
    end

    it "does NOT match a request missing the Authorization header" do
      # Mutation guard: a BrainClient regression that drops the auth header
      # must fail the stub match rather than silently returning a canned response.
      helper_obj.stub_brain_healthz(returning: { "status" => "ok" })
      expect {
        Net::HTTP.get(URI("#{base_url}/healthz"))
      }.to raise_error(WebMock::NetConnectNotAllowedError)
    end
  end

  describe "#stub_brain_list_projects" do
    it "is defined as an instance method on BrainStub" do
      expect(BrainStub.instance_methods).to include(:stub_brain_list_projects)
    end

    it "returns a WebMock::RequestStub" do
      stub = helper_obj.stub_brain_list_projects
      expect(stub).to be_a(WebMock::RequestStub)
    end

    it "stubs GET /v1/projects on the brain addr" do
      helper_obj.stub_brain_list_projects(returning: [])
      uri = URI("#{base_url}/v1/projects")
      req = Net::HTTP::Get.new(uri)
      req["Authorization"] = "Bearer test-stub-secret"
      req["X-Finch-Tenant"] = BrainStub::DEFAULT_TENANT_ID
      Net::HTTP.start(uri.host, uri.port) { |http| http.request(req) }
      expect(WebMock).to have_requested(:get, "#{base_url}/v1/projects").once
    end

    it "defaults returning to wrapped empty array {\"projects\" => []}" do
      helper_obj.stub_brain_list_projects
      uri = URI("#{base_url}/v1/projects")
      req = Net::HTTP::Get.new(uri)
      req["Authorization"] = "Bearer test-stub-secret"
      req["X-Finch-Tenant"] = BrainStub::DEFAULT_TENANT_ID
      body = Net::HTTP.start(uri.host, uri.port) { |http| http.request(req) }.body
      expect(JSON.parse(body)).to eq({ "projects" => [] })
    end

    it "accepts a non-empty returning array wrapped in {\"projects\" => ...} and enriches with timestamps" do
      projects = [ { "id" => "abc-123", "name" => "Alpha" } ]
      helper_obj.stub_brain_list_projects(returning: projects)
      uri = URI("#{base_url}/v1/projects")
      req = Net::HTTP::Get.new(uri)
      req["Authorization"] = "Bearer test-stub-secret"
      req["X-Finch-Tenant"] = BrainStub::DEFAULT_TENANT_ID
      body = Net::HTTP.start(uri.host, uri.port) { |http| http.request(req) }.body
      parsed = JSON.parse(body)
      expect(parsed["projects"].size).to eq(1)
      expect(parsed["projects"].first).to include("id" => "abc-123", "name" => "Alpha")
      expect(parsed["projects"].first).to include("created_at", "updated_at")
    end

    it "responds with HTTP 200" do
      helper_obj.stub_brain_list_projects(returning: [])
      uri = URI("#{base_url}/v1/projects")
      req = Net::HTTP::Get.new(uri)
      req["Authorization"] = "Bearer test-stub-secret"
      req["X-Finch-Tenant"] = BrainStub::DEFAULT_TENANT_ID
      response = Net::HTTP.start(uri.host, uri.port) { |http| http.request(req) }
      expect(response.code).to eq("200")
    end

    it "stubs with Authorization: Bearer and X-Finch-Tenant headers" do
      helper_obj.stub_brain_list_projects(returning: [])

      uri = URI("#{base_url}/v1/projects")
      req = Net::HTTP::Get.new(uri)
      req["Authorization"] = "Bearer test-stub-secret"
      req["X-Finch-Tenant"] = BrainStub::DEFAULT_TENANT_ID
      Net::HTTP.start(uri.host, uri.port) { |http| http.request(req) }

      expect(WebMock).to have_requested(:get, "#{base_url}/v1/projects")
        .with(headers: { "Authorization" => "Bearer test-stub-secret",
                         "X-Finch-Tenant" => BrainStub::DEFAULT_TENANT_ID }).once
    end

    it "does NOT match a request missing the Authorization header" do
      # Mutation guard: a BrainClient regression that drops auth must fail the stub.
      helper_obj.stub_brain_list_projects(returning: [])
      expect {
        uri = URI("#{base_url}/v1/projects")
        req = Net::HTTP::Get.new(uri)
        req["X-Finch-Tenant"] = BrainStub::DEFAULT_TENANT_ID
        Net::HTTP.start(uri.host, uri.port) { |http| http.request(req) }
      }.to raise_error(WebMock::NetConnectNotAllowedError)
    end

    it "does NOT match a request missing the X-Finch-Tenant header" do
      # Mutation guard: a BrainClient regression that drops the tenant header must fail.
      helper_obj.stub_brain_list_projects(returning: [])
      expect {
        uri = URI("#{base_url}/v1/projects")
        req = Net::HTTP::Get.new(uri)
        req["Authorization"] = "Bearer test-stub-secret"
        Net::HTTP.start(uri.host, uri.port) { |http| http.request(req) }
      }.to raise_error(WebMock::NetConnectNotAllowedError)
    end
  end

  describe "#stub_brain_create_project" do
    let(:project_payload) { { "id" => "proj-1", "name" => "MyProject" } }

    it "is defined as an instance method on BrainStub" do
      expect(BrainStub.instance_methods).to include(:stub_brain_create_project)
    end

    it "returns a WebMock::RequestStub" do
      stub = helper_obj.stub_brain_create_project(name: "MyProject", returning: project_payload)
      expect(stub).to be_a(WebMock::RequestStub)
    end

    it "stubs POST /v1/projects on the brain addr" do
      helper_obj.stub_brain_create_project(name: "MyProject", returning: project_payload)
      uri = URI("#{base_url}/v1/projects")
      req = Net::HTTP::Post.new(uri)
      req["Content-Type"] = "application/json"
      req["Authorization"] = "Bearer test-stub-secret"
      req["X-Finch-Tenant"] = BrainStub::DEFAULT_TENANT_ID
      req.body = { "name" => "MyProject" }.to_json
      Net::HTTP.start(uri.host, uri.port) { |http| http.request(req) }
      expect(WebMock).to have_requested(:post, "#{base_url}/v1/projects").once
    end

    it "accepts an optional description: keyword without raising" do
      expect {
        helper_obj.stub_brain_create_project(
          name: "MyProject",
          description: "A test project",
          returning: project_payload
        )
      }.not_to raise_error
    end

    it "returns the payload given in returning:" do
      helper_obj.stub_brain_create_project(name: "MyProject", returning: project_payload)
      uri = URI("#{base_url}/v1/projects")
      req = Net::HTTP::Post.new(uri)
      req["Content-Type"] = "application/json"
      req["Authorization"] = "Bearer test-stub-secret"
      req["X-Finch-Tenant"] = BrainStub::DEFAULT_TENANT_ID
      req.body = { "name" => "MyProject" }.to_json
      response = Net::HTTP.start(uri.host, uri.port) { |http| http.request(req) }
      parsed = JSON.parse(response.body)
      expect(parsed).to include(project_payload)
      expect(parsed).to include("created_at", "updated_at")
    end

    it "responds with HTTP 201 Created" do
      # Mutation guard: locks the documented "Created" status so a regression
      # to 200 (or 204) is caught immediately. Bird controllers should treat
      # only 201 as success for project creation.
      helper_obj.stub_brain_create_project(name: "MyProject", returning: project_payload)
      uri = URI("#{base_url}/v1/projects")
      req = Net::HTTP::Post.new(uri)
      req["Content-Type"] = "application/json"
      req["Authorization"] = "Bearer test-stub-secret"
      req["X-Finch-Tenant"] = BrainStub::DEFAULT_TENANT_ID
      req.body = { "name" => "MyProject" }.to_json
      response = Net::HTTP.start(uri.host, uri.port) { |http| http.request(req) }
      expect(response.code).to eq("201")
    end

    it "stubs with Authorization: Bearer and X-Finch-Tenant headers" do
      helper_obj.stub_brain_create_project(name: "MyProject", returning: project_payload)
      uri = URI("#{base_url}/v1/projects")
      req = Net::HTTP::Post.new(uri)
      req["Content-Type"] = "application/json"
      req["Authorization"] = "Bearer test-stub-secret"
      req["X-Finch-Tenant"] = BrainStub::DEFAULT_TENANT_ID
      req.body = { "name" => "MyProject" }.to_json
      Net::HTTP.start(uri.host, uri.port) { |http| http.request(req) }

      expect(WebMock).to have_requested(:post, "#{base_url}/v1/projects")
        .with(headers: { "Authorization" => "Bearer test-stub-secret",
                         "X-Finch-Tenant" => BrainStub::DEFAULT_TENANT_ID }).once
    end

    it "does NOT match a request missing the Authorization header" do
      helper_obj.stub_brain_create_project(name: "MyProject", returning: project_payload)
      expect {
        uri = URI("#{base_url}/v1/projects")
        req = Net::HTTP::Post.new(uri)
        req["Content-Type"] = "application/json"
        req["X-Finch-Tenant"] = BrainStub::DEFAULT_TENANT_ID
        req.body = { "name" => "MyProject" }.to_json
        Net::HTTP.start(uri.host, uri.port) { |http| http.request(req) }
      }.to raise_error(WebMock::NetConnectNotAllowedError)
    end

    it "does NOT match a request missing the X-Finch-Tenant header" do
      helper_obj.stub_brain_create_project(name: "MyProject", returning: project_payload)
      expect {
        uri = URI("#{base_url}/v1/projects")
        req = Net::HTTP::Post.new(uri)
        req["Content-Type"] = "application/json"
        req["Authorization"] = "Bearer test-stub-secret"
        req.body = { "name" => "MyProject" }.to_json
        Net::HTTP.start(uri.host, uri.port) { |http| http.request(req) }
      }.to raise_error(WebMock::NetConnectNotAllowedError)
    end

    it "does NOT match a request body missing the 'name' field" do
      # Mutation guard: a BrainClient regression that drops `name` from the
      # wire body must fail the stub match, not silently return a canned response.
      helper_obj.stub_brain_create_project(name: "MyProject", returning: project_payload)
      expect {
        uri = URI("#{base_url}/v1/projects")
        req = Net::HTTP::Post.new(uri)
        req["Content-Type"] = "application/json"
        req["Authorization"] = "Bearer test-stub-secret"
        req["X-Finch-Tenant"] = BrainStub::DEFAULT_TENANT_ID
        req.body = { "description" => "oops, forgot name" }.to_json
        Net::HTTP.start(uri.host, uri.port) { |http| http.request(req) }
      }.to raise_error(WebMock::NetConnectNotAllowedError)
    end

    it "when description: is supplied, requires 'description' in the request body" do
      # Mutation guard: verifies that supplying description: threads it into the
      # body matcher — a body missing description must NOT match the stub.
      helper_obj.stub_brain_create_project(name: "X", description: "Y", returning: {})

      # Body WITH description matches.
      uri = URI("#{base_url}/v1/projects")
      req = Net::HTTP::Post.new(uri)
      req["Content-Type"] = "application/json"
      req["Authorization"] = "Bearer test-stub-secret"
      req["X-Finch-Tenant"] = BrainStub::DEFAULT_TENANT_ID
      req.body = { "name" => "X", "description" => "Y" }.to_json
      response = Net::HTTP.start(uri.host, uri.port) { |http| http.request(req) }
      expect(response.code).to eq("201")

      # Body WITHOUT description does NOT match the stub.
      expect {
        req2 = Net::HTTP::Post.new(uri)
        req2["Content-Type"] = "application/json"
        req2["Authorization"] = "Bearer test-stub-secret"
        req2["X-Finch-Tenant"] = BrainStub::DEFAULT_TENANT_ID
        req2.body = { "name" => "X" }.to_json
        Net::HTTP.start(uri.host, uri.port) { |http| http.request(req2) }
      }.to raise_error(WebMock::NetConnectNotAllowedError)
    end
  end

  describe "#stub_brain_get_project" do
    let(:project_id)      { "proj-abc-123" }
    let(:project_payload) { { "id" => project_id, "name" => "Alpha" } }

    it "is defined as an instance method on BrainStub" do
      expect(BrainStub.instance_methods).to include(:stub_brain_get_project)
    end

    it "returns a WebMock::RequestStub" do
      stub = helper_obj.stub_brain_get_project(id: project_id, returning: project_payload)
      expect(stub).to be_a(WebMock::RequestStub)
    end

    it "stubs GET /v1/projects/:id on the brain addr" do
      helper_obj.stub_brain_get_project(id: project_id, returning: project_payload)
      uri = URI("#{base_url}/v1/projects/#{project_id}")
      req = Net::HTTP::Get.new(uri)
      req["Authorization"] = "Bearer test-stub-secret"
      req["X-Finch-Tenant"] = BrainStub::DEFAULT_TENANT_ID
      Net::HTTP.start(uri.host, uri.port) { |http| http.request(req) }
      expect(WebMock).to have_requested(:get, "#{base_url}/v1/projects/#{project_id}").once
    end

    it "two stubs for different ids do not collide" do
      other_id = "proj-xyz-999"
      helper_obj.stub_brain_get_project(id: project_id, returning: project_payload)
      helper_obj.stub_brain_get_project(id: other_id, returning: { "id" => other_id, "name" => "Beta" })

      uri_alpha = URI("#{base_url}/v1/projects/#{project_id}")
      req_alpha = Net::HTTP::Get.new(uri_alpha)
      req_alpha["Authorization"] = "Bearer test-stub-secret"
      req_alpha["X-Finch-Tenant"] = BrainStub::DEFAULT_TENANT_ID
      body_alpha = Net::HTTP.start(uri_alpha.host, uri_alpha.port) { |http| http.request(req_alpha) }.body

      uri_beta = URI("#{base_url}/v1/projects/#{other_id}")
      req_beta = Net::HTTP::Get.new(uri_beta)
      req_beta["Authorization"] = "Bearer test-stub-secret"
      req_beta["X-Finch-Tenant"] = BrainStub::DEFAULT_TENANT_ID
      body_beta = Net::HTTP.start(uri_beta.host, uri_beta.port) { |http| http.request(req_beta) }.body

      expect(JSON.parse(body_alpha)["name"]).to eq("Alpha")
      expect(JSON.parse(body_beta)["name"]).to eq("Beta")
    end

    it "returns the payload given in returning:" do
      helper_obj.stub_brain_get_project(id: project_id, returning: project_payload)
      uri = URI("#{base_url}/v1/projects/#{project_id}")
      req = Net::HTTP::Get.new(uri)
      req["Authorization"] = "Bearer test-stub-secret"
      req["X-Finch-Tenant"] = BrainStub::DEFAULT_TENANT_ID
      body = Net::HTTP.start(uri.host, uri.port) { |http| http.request(req) }.body
      parsed = JSON.parse(body)
      expect(parsed).to include(project_payload)
      expect(parsed).to include("created_at", "updated_at")
    end

    it "responds with HTTP 200" do
      helper_obj.stub_brain_get_project(id: project_id, returning: project_payload)
      uri = URI("#{base_url}/v1/projects/#{project_id}")
      req = Net::HTTP::Get.new(uri)
      req["Authorization"] = "Bearer test-stub-secret"
      req["X-Finch-Tenant"] = BrainStub::DEFAULT_TENANT_ID
      response = Net::HTTP.start(uri.host, uri.port) { |http| http.request(req) }
      expect(response.code).to eq("200")
    end

    it "stubs with Authorization: Bearer and X-Finch-Tenant headers" do
      helper_obj.stub_brain_get_project(id: project_id, returning: project_payload)
      uri = URI("#{base_url}/v1/projects/#{project_id}")
      req = Net::HTTP::Get.new(uri)
      req["Authorization"] = "Bearer test-stub-secret"
      req["X-Finch-Tenant"] = BrainStub::DEFAULT_TENANT_ID
      Net::HTTP.start(uri.host, uri.port) { |http| http.request(req) }

      expect(WebMock).to have_requested(:get, "#{base_url}/v1/projects/#{project_id}")
        .with(headers: { "Authorization" => "Bearer test-stub-secret",
                         "X-Finch-Tenant" => BrainStub::DEFAULT_TENANT_ID }).once
    end

    it "does NOT match a request missing the Authorization header" do
      helper_obj.stub_brain_get_project(id: project_id, returning: project_payload)
      expect {
        uri = URI("#{base_url}/v1/projects/#{project_id}")
        req = Net::HTTP::Get.new(uri)
        req["X-Finch-Tenant"] = BrainStub::DEFAULT_TENANT_ID
        Net::HTTP.start(uri.host, uri.port) { |http| http.request(req) }
      }.to raise_error(WebMock::NetConnectNotAllowedError)
    end

    it "does NOT match a request missing the X-Finch-Tenant header" do
      helper_obj.stub_brain_get_project(id: project_id, returning: project_payload)
      expect {
        uri = URI("#{base_url}/v1/projects/#{project_id}")
        req = Net::HTTP::Get.new(uri)
        req["Authorization"] = "Bearer test-stub-secret"
        Net::HTTP.start(uri.host, uri.port) { |http| http.request(req) }
      }.to raise_error(WebMock::NetConnectNotAllowedError)
    end
  end

  describe "#stub_brain_unavailable" do
    it "is defined as an instance method on BrainStub" do
      expect(BrainStub.instance_methods).to include(:stub_brain_unavailable)
    end

    it "returns a WebMock::RequestStub" do
      stub = helper_obj.stub_brain_unavailable
      expect(stub).to be_a(WebMock::RequestStub)
    end

    it "raises Errno::ECONNREFUSED when the stubbed path is called" do
      helper_obj.stub_brain_unavailable(method: :get, path: "/healthz")
      expect {
        Net::HTTP.get(URI("#{base_url}/healthz"))
      }.to raise_error(Errno::ECONNREFUSED)
    end

    it "accepts a custom path" do
      helper_obj.stub_brain_unavailable(method: :get, path: "/v1/projects")
      expect {
        Net::HTTP.get(URI("#{base_url}/v1/projects"))
      }.to raise_error(Errno::ECONNREFUSED)
    end

    it "accepts method: :post" do
      helper_obj.stub_brain_unavailable(method: :post, path: "/v1/projects")
      expect {
        uri = URI("#{base_url}/v1/projects")
        req = Net::HTTP::Post.new(uri)
        Net::HTTP.start(uri.host, uri.port) { |http| http.request(req) }
      }.to raise_error(Errno::ECONNREFUSED)
    end

    it "does not raise ArgumentError when path: nil" do
      expect { helper_obj.stub_brain_unavailable(method: :get, path: nil) }.not_to raise_error
    end

    it "with path: nil, the anchored regex URL matcher intercepts ANY brain path" do
      # Mutation guard: verifies the anchored regex fallback (when path is nil) actually
      # matches arbitrary brain URLs. A regression to a literal-string match
      # would silently MISS this case and let real HTTP escape.
      helper_obj.stub_brain_unavailable(method: :get, path: nil)
      expect {
        Net::HTTP.get(URI("#{base_url}/v1/some/arbitrary/path"))
      }.to raise_error(Errno::ECONNREFUSED)
    end

    it "with path: nil, the anchored regex does NOT match a different host" do
      # Verifies the anchor prevents over-broad matching: requests to a different
      # host (e.g. example.com) must NOT be intercepted by the brain stub.
      helper_obj.stub_brain_unavailable(method: :get, path: nil)
      expect {
        Net::HTTP.get(URI("http://example.com/"))
      }.to raise_error(WebMock::NetConnectNotAllowedError)
    end
  end

  # ---------------------------------------------------------------------------
  # stub_brain_delete_project* contract specs
  # ---------------------------------------------------------------------------

  describe "#stub_brain_delete_project" do
    let(:project_id) { "proj-del-001" }

    it "is defined as an instance method on BrainStub" do
      expect(BrainStub.instance_methods).to include(:stub_brain_delete_project)
    end

    it "returns a WebMock::RequestStub" do
      stub = helper_obj.stub_brain_delete_project(id: project_id)
      expect(stub).to be_a(WebMock::RequestStub)
    end

    it "stubs DELETE /v1/projects/:id on the brain addr" do
      helper_obj.stub_brain_delete_project(id: project_id)
      uri = URI("#{base_url}/v1/projects/#{project_id}")
      req = Net::HTTP::Delete.new(uri)
      req["Authorization"] = "Bearer test-stub-secret"
      req["X-Finch-Tenant"] = BrainStub::DEFAULT_TENANT_ID
      Net::HTTP.start(uri.host, uri.port) { |http| http.request(req) }
      expect(WebMock).to have_requested(:delete, "#{base_url}/v1/projects/#{project_id}").once
    end

    it "responds with HTTP 204 No Content" do
      helper_obj.stub_brain_delete_project(id: project_id)
      uri = URI("#{base_url}/v1/projects/#{project_id}")
      req = Net::HTTP::Delete.new(uri)
      req["Authorization"] = "Bearer test-stub-secret"
      req["X-Finch-Tenant"] = BrainStub::DEFAULT_TENANT_ID
      response = Net::HTTP.start(uri.host, uri.port) { |http| http.request(req) }
      expect(response.code).to eq("204")
    end

    it "stubs with Authorization: Bearer and X-Finch-Tenant headers" do
      helper_obj.stub_brain_delete_project(id: project_id)
      uri = URI("#{base_url}/v1/projects/#{project_id}")
      req = Net::HTTP::Delete.new(uri)
      req["Authorization"] = "Bearer test-stub-secret"
      req["X-Finch-Tenant"] = BrainStub::DEFAULT_TENANT_ID
      Net::HTTP.start(uri.host, uri.port) { |http| http.request(req) }
      expect(WebMock).to have_requested(:delete, "#{base_url}/v1/projects/#{project_id}")
        .with(headers: { "Authorization" => "Bearer test-stub-secret",
                         "X-Finch-Tenant" => BrainStub::DEFAULT_TENANT_ID }).once
    end

    it "does NOT match a request missing the Authorization header" do
      # Mutation guard: a BrainClient regression that drops auth must fail the stub.
      helper_obj.stub_brain_delete_project(id: project_id)
      expect {
        uri = URI("#{base_url}/v1/projects/#{project_id}")
        req = Net::HTTP::Delete.new(uri)
        req["X-Finch-Tenant"] = BrainStub::DEFAULT_TENANT_ID
        Net::HTTP.start(uri.host, uri.port) { |http| http.request(req) }
      }.to raise_error(WebMock::NetConnectNotAllowedError)
    end

    it "does NOT match a request missing the X-Finch-Tenant header" do
      # Mutation guard: a BrainClient regression that drops the tenant header must fail.
      helper_obj.stub_brain_delete_project(id: project_id)
      expect {
        uri = URI("#{base_url}/v1/projects/#{project_id}")
        req = Net::HTTP::Delete.new(uri)
        req["Authorization"] = "Bearer test-stub-secret"
        Net::HTTP.start(uri.host, uri.port) { |http| http.request(req) }
      }.to raise_error(WebMock::NetConnectNotAllowedError)
    end
  end

  describe "#stub_brain_delete_project_not_found" do
    let(:project_id) { "proj-del-missing" }

    it "is defined as an instance method on BrainStub" do
      expect(BrainStub.instance_methods).to include(:stub_brain_delete_project_not_found)
    end

    it "returns a WebMock::RequestStub" do
      stub = helper_obj.stub_brain_delete_project_not_found(id: project_id)
      expect(stub).to be_a(WebMock::RequestStub)
    end

    it "stubs DELETE /v1/projects/:id on the brain addr" do
      helper_obj.stub_brain_delete_project_not_found(id: project_id)
      uri = URI("#{base_url}/v1/projects/#{project_id}")
      req = Net::HTTP::Delete.new(uri)
      req["Authorization"] = "Bearer test-stub-secret"
      req["X-Finch-Tenant"] = BrainStub::DEFAULT_TENANT_ID
      Net::HTTP.start(uri.host, uri.port) { |http| http.request(req) }
      expect(WebMock).to have_requested(:delete, "#{base_url}/v1/projects/#{project_id}").once
    end

    it "responds with HTTP 404" do
      helper_obj.stub_brain_delete_project_not_found(id: project_id)
      uri = URI("#{base_url}/v1/projects/#{project_id}")
      req = Net::HTTP::Delete.new(uri)
      req["Authorization"] = "Bearer test-stub-secret"
      req["X-Finch-Tenant"] = BrainStub::DEFAULT_TENANT_ID
      response = Net::HTTP.start(uri.host, uri.port) { |http| http.request(req) }
      expect(response.code).to eq("404")
    end

    it "response body has the canonical not_found error envelope" do
      helper_obj.stub_brain_delete_project_not_found(id: project_id)
      uri = URI("#{base_url}/v1/projects/#{project_id}")
      req = Net::HTTP::Delete.new(uri)
      req["Authorization"] = "Bearer test-stub-secret"
      req["X-Finch-Tenant"] = BrainStub::DEFAULT_TENANT_ID
      body = Net::HTTP.start(uri.host, uri.port) { |http| http.request(req) }.body
      parsed = JSON.parse(body)
      expect(parsed).to include("error")
      expect(parsed["code"]).to eq("not_found")
    end

    it "stubs with Authorization: Bearer and X-Finch-Tenant headers" do
      helper_obj.stub_brain_delete_project_not_found(id: project_id)
      uri = URI("#{base_url}/v1/projects/#{project_id}")
      req = Net::HTTP::Delete.new(uri)
      req["Authorization"] = "Bearer test-stub-secret"
      req["X-Finch-Tenant"] = BrainStub::DEFAULT_TENANT_ID
      Net::HTTP.start(uri.host, uri.port) { |http| http.request(req) }
      expect(WebMock).to have_requested(:delete, "#{base_url}/v1/projects/#{project_id}")
        .with(headers: { "Authorization" => "Bearer test-stub-secret",
                         "X-Finch-Tenant" => BrainStub::DEFAULT_TENANT_ID }).once
    end

    it "does NOT match a request missing the Authorization header" do
      helper_obj.stub_brain_delete_project_not_found(id: project_id)
      expect {
        uri = URI("#{base_url}/v1/projects/#{project_id}")
        req = Net::HTTP::Delete.new(uri)
        req["X-Finch-Tenant"] = BrainStub::DEFAULT_TENANT_ID
        Net::HTTP.start(uri.host, uri.port) { |http| http.request(req) }
      }.to raise_error(WebMock::NetConnectNotAllowedError)
    end

    it "does NOT match a request missing the X-Finch-Tenant header" do
      helper_obj.stub_brain_delete_project_not_found(id: project_id)
      expect {
        uri = URI("#{base_url}/v1/projects/#{project_id}")
        req = Net::HTTP::Delete.new(uri)
        req["Authorization"] = "Bearer test-stub-secret"
        Net::HTTP.start(uri.host, uri.port) { |http| http.request(req) }
      }.to raise_error(WebMock::NetConnectNotAllowedError)
    end
  end

  describe "#stub_brain_delete_project_unavailable" do
    let(:project_id) { "proj-del-unreachable" }

    it "is defined as an instance method on BrainStub" do
      expect(BrainStub.instance_methods).to include(:stub_brain_delete_project_unavailable)
    end

    it "returns a WebMock::RequestStub" do
      stub = helper_obj.stub_brain_delete_project_unavailable(id: project_id)
      expect(stub).to be_a(WebMock::RequestStub)
    end

    it "raises Errno::ECONNREFUSED when the DELETE is attempted" do
      helper_obj.stub_brain_delete_project_unavailable(id: project_id)
      expect {
        uri = URI("#{base_url}/v1/projects/#{project_id}")
        req = Net::HTTP::Delete.new(uri)
        req["Authorization"] = "Bearer test-stub-secret"
        req["X-Finch-Tenant"] = BrainStub::DEFAULT_TENANT_ID
        Net::HTTP.start(uri.host, uri.port) { |http| http.request(req) }
      }.to raise_error(Errno::ECONNREFUSED)
    end
  end

  # ---------------------------------------------------------------------------
  # enrich_project_fixture unit tests
  # ---------------------------------------------------------------------------

  describe "#enrich_project_fixture" do
    it "is defined as an instance method on BrainStub" do
      expect(BrainStub.instance_methods).to include(:enrich_project_fixture)
    end

    it "returns a Hash with created_at and updated_at keys when given a Hash" do
      result = helper_obj.enrich_project_fixture({ "id" => "x", "name" => "Y" })
      expect(result).to include("created_at")
      expect(result).to include("updated_at")
    end

    it "preserves all caller-supplied fields" do
      result = helper_obj.enrich_project_fixture({ "id" => "abc", "name" => "Z" })
      expect(result).to include("id" => "abc", "name" => "Z")
    end

    it "caller-supplied created_at wins over the default" do
      result = helper_obj.enrich_project_fixture({ "created_at" => "2020-01-01T00:00:00Z" })
      expect(result["created_at"]).to eq("2020-01-01T00:00:00Z")
    end

    it "caller-supplied updated_at wins over the default" do
      result = helper_obj.enrich_project_fixture({ "updated_at" => "2020-06-15T12:00:00Z" })
      expect(result["updated_at"]).to eq("2020-06-15T12:00:00Z")
    end

    it "passes nil through unchanged" do
      expect(helper_obj.enrich_project_fixture(nil)).to be_nil
    end

    it "passes an Array through unchanged" do
      arr = [ { "id" => "a" } ]
      expect(helper_obj.enrich_project_fixture(arr)).to equal(arr)
    end

    it "passes a String through unchanged" do
      expect(helper_obj.enrich_project_fixture("raw-string")).to eq("raw-string")
    end
  end

  # ---------------------------------------------------------------------------
  # Note stub helpers
  # ---------------------------------------------------------------------------

  describe "#stub_brain_list_notes" do
    let(:project_id) { "proj-notes-1" }

    it "is defined as an instance method on BrainStub" do
      expect(BrainStub.instance_methods).to include(:stub_brain_list_notes)
    end

    it "returns a WebMock::RequestStub" do
      stub = helper_obj.stub_brain_list_notes(project_id: project_id, returning: [])
      expect(stub).to be_a(WebMock::RequestStub)
    end

    it "stubs GET /v1/projects/:project_id/notes" do
      helper_obj.stub_brain_list_notes(project_id: project_id, returning: [])
      uri = URI("#{base_url}/v1/projects/#{project_id}/notes")
      req = Net::HTTP::Get.new(uri)
      req["Authorization"] = "Bearer test-stub-secret"
      req["X-Finch-Tenant"] = BrainStub::DEFAULT_TENANT_ID
      Net::HTTP.start(uri.host, uri.port) { |http| http.request(req) }
      expect(WebMock).to have_requested(:get, "#{base_url}/v1/projects/#{project_id}/notes").once
    end

    it "wraps the returning array in a {\"notes\" => [...]} envelope" do
      helper_obj.stub_brain_list_notes(project_id: project_id, returning: [])
      uri = URI("#{base_url}/v1/projects/#{project_id}/notes")
      req = Net::HTTP::Get.new(uri)
      req["Authorization"] = "Bearer test-stub-secret"
      req["X-Finch-Tenant"] = BrainStub::DEFAULT_TENANT_ID
      body = Net::HTTP.start(uri.host, uri.port) { |http| http.request(req) }.body
      expect(JSON.parse(body)).to eq({ "notes" => [] })
    end

    it "enriches non-empty note fixtures with default frontmatter and timestamps" do
      helper_obj.stub_brain_list_notes(
        project_id: project_id,
        returning: [ { "id" => "n1", "title" => "X" } ]
      )
      uri = URI("#{base_url}/v1/projects/#{project_id}/notes")
      req = Net::HTTP::Get.new(uri)
      req["Authorization"] = "Bearer test-stub-secret"
      req["X-Finch-Tenant"] = BrainStub::DEFAULT_TENANT_ID
      body = Net::HTTP.start(uri.host, uri.port) { |http| http.request(req) }.body
      parsed = JSON.parse(body)
      first = parsed["notes"].first
      expect(first).to include("id" => "n1", "title" => "X")
      expect(first).to include("frontmatter", "aliases", "created_at", "updated_at")
    end

    it "responds with HTTP 200" do
      helper_obj.stub_brain_list_notes(project_id: project_id, returning: [])
      uri = URI("#{base_url}/v1/projects/#{project_id}/notes")
      req = Net::HTTP::Get.new(uri)
      req["Authorization"] = "Bearer test-stub-secret"
      req["X-Finch-Tenant"] = BrainStub::DEFAULT_TENANT_ID
      response = Net::HTTP.start(uri.host, uri.port) { |http| http.request(req) }
      expect(response.code).to eq("200")
    end

    it "does NOT match a request missing the Authorization header" do
      helper_obj.stub_brain_list_notes(project_id: project_id, returning: [])
      expect {
        uri = URI("#{base_url}/v1/projects/#{project_id}/notes")
        req = Net::HTTP::Get.new(uri)
        req["X-Finch-Tenant"] = BrainStub::DEFAULT_TENANT_ID
        Net::HTTP.start(uri.host, uri.port) { |http| http.request(req) }
      }.to raise_error(WebMock::NetConnectNotAllowedError)
    end

    it "does NOT match a request missing the X-Finch-Tenant header" do
      helper_obj.stub_brain_list_notes(project_id: project_id, returning: [])
      expect {
        uri = URI("#{base_url}/v1/projects/#{project_id}/notes")
        req = Net::HTTP::Get.new(uri)
        req["Authorization"] = "Bearer test-stub-secret"
        Net::HTTP.start(uri.host, uri.port) { |http| http.request(req) }
      }.to raise_error(WebMock::NetConnectNotAllowedError)
    end
  end

  describe "#stub_brain_list_notes_unavailable" do
    let(:project_id) { "proj-notes-down" }

    it "is defined as an instance method on BrainStub" do
      expect(BrainStub.instance_methods).to include(:stub_brain_list_notes_unavailable)
    end

    it "raises Errno::ECONNREFUSED on GET /v1/projects/:project_id/notes" do
      helper_obj.stub_brain_list_notes_unavailable(project_id: project_id)
      expect {
        uri = URI("#{base_url}/v1/projects/#{project_id}/notes")
        req = Net::HTTP::Get.new(uri)
        req["Authorization"] = "Bearer test-stub-secret"
        req["X-Finch-Tenant"] = BrainStub::DEFAULT_TENANT_ID
        Net::HTTP.start(uri.host, uri.port) { |http| http.request(req) }
      }.to raise_error(Errno::ECONNREFUSED)
    end
  end

  describe "#stub_brain_get_note" do
    let(:note_id) { "note-aaa" }
    let(:payload) { { "id" => note_id, "title" => "Alpha" } }

    it "is defined as an instance method on BrainStub" do
      expect(BrainStub.instance_methods).to include(:stub_brain_get_note)
    end

    it "stubs GET /v1/notes/:id" do
      helper_obj.stub_brain_get_note(id: note_id, returning: payload)
      uri = URI("#{base_url}/v1/notes/#{note_id}")
      req = Net::HTTP::Get.new(uri)
      req["Authorization"] = "Bearer test-stub-secret"
      req["X-Finch-Tenant"] = BrainStub::DEFAULT_TENANT_ID
      Net::HTTP.start(uri.host, uri.port) { |http| http.request(req) }
      expect(WebMock).to have_requested(:get, "#{base_url}/v1/notes/#{note_id}").once
    end

    it "returns the payload as a bare object (NOT enveloped)" do
      helper_obj.stub_brain_get_note(id: note_id, returning: payload)
      uri = URI("#{base_url}/v1/notes/#{note_id}")
      req = Net::HTTP::Get.new(uri)
      req["Authorization"] = "Bearer test-stub-secret"
      req["X-Finch-Tenant"] = BrainStub::DEFAULT_TENANT_ID
      body = Net::HTTP.start(uri.host, uri.port) { |http| http.request(req) }.body
      parsed = JSON.parse(body)
      expect(parsed).to include("id" => note_id, "title" => "Alpha")
      expect(parsed).not_to have_key("notes")
    end

    it "responds with HTTP 200" do
      helper_obj.stub_brain_get_note(id: note_id, returning: payload)
      uri = URI("#{base_url}/v1/notes/#{note_id}")
      req = Net::HTTP::Get.new(uri)
      req["Authorization"] = "Bearer test-stub-secret"
      req["X-Finch-Tenant"] = BrainStub::DEFAULT_TENANT_ID
      response = Net::HTTP.start(uri.host, uri.port) { |http| http.request(req) }
      expect(response.code).to eq("200")
    end

    it "does NOT match a request missing the X-Finch-Tenant header" do
      helper_obj.stub_brain_get_note(id: note_id, returning: payload)
      expect {
        uri = URI("#{base_url}/v1/notes/#{note_id}")
        req = Net::HTTP::Get.new(uri)
        req["Authorization"] = "Bearer test-stub-secret"
        Net::HTTP.start(uri.host, uri.port) { |http| http.request(req) }
      }.to raise_error(WebMock::NetConnectNotAllowedError)
    end
  end

  describe "#stub_brain_get_note_not_found" do
    let(:note_id) { "note-missing" }

    it "is defined as an instance method on BrainStub" do
      expect(BrainStub.instance_methods).to include(:stub_brain_get_note_not_found)
    end

    it "responds with HTTP 404 and the canonical not_found envelope" do
      helper_obj.stub_brain_get_note_not_found(id: note_id)
      uri = URI("#{base_url}/v1/notes/#{note_id}")
      req = Net::HTTP::Get.new(uri)
      req["Authorization"] = "Bearer test-stub-secret"
      req["X-Finch-Tenant"] = BrainStub::DEFAULT_TENANT_ID
      response = Net::HTTP.start(uri.host, uri.port) { |http| http.request(req) }
      expect(response.code).to eq("404")
      parsed = JSON.parse(response.body)
      expect(parsed["code"]).to eq("not_found")
      expect(parsed).to include("error")
    end
  end

  describe "#stub_brain_delete_note" do
    let(:note_id) { "note-del" }

    it "is defined as an instance method on BrainStub" do
      expect(BrainStub.instance_methods).to include(:stub_brain_delete_note)
    end

    it "stubs DELETE /v1/notes/:id and responds with HTTP 204" do
      helper_obj.stub_brain_delete_note(id: note_id)
      uri = URI("#{base_url}/v1/notes/#{note_id}")
      req = Net::HTTP::Delete.new(uri)
      req["Authorization"] = "Bearer test-stub-secret"
      req["X-Finch-Tenant"] = BrainStub::DEFAULT_TENANT_ID
      response = Net::HTTP.start(uri.host, uri.port) { |http| http.request(req) }
      expect(response.code).to eq("204")
      expect(WebMock).to have_requested(:delete, "#{base_url}/v1/notes/#{note_id}").once
    end

    it "does NOT match a request missing the Authorization header" do
      helper_obj.stub_brain_delete_note(id: note_id)
      expect {
        uri = URI("#{base_url}/v1/notes/#{note_id}")
        req = Net::HTTP::Delete.new(uri)
        req["X-Finch-Tenant"] = BrainStub::DEFAULT_TENANT_ID
        Net::HTTP.start(uri.host, uri.port) { |http| http.request(req) }
      }.to raise_error(WebMock::NetConnectNotAllowedError)
    end

    it "does NOT match a request missing the X-Finch-Tenant header" do
      helper_obj.stub_brain_delete_note(id: note_id)
      expect {
        uri = URI("#{base_url}/v1/notes/#{note_id}")
        req = Net::HTTP::Delete.new(uri)
        req["Authorization"] = "Bearer test-stub-secret"
        Net::HTTP.start(uri.host, uri.port) { |http| http.request(req) }
      }.to raise_error(WebMock::NetConnectNotAllowedError)
    end
  end

  describe "#stub_brain_delete_note_not_found" do
    let(:note_id) { "note-del-missing" }

    it "is defined as an instance method on BrainStub" do
      expect(BrainStub.instance_methods).to include(:stub_brain_delete_note_not_found)
    end

    it "responds with HTTP 404 and not_found envelope" do
      helper_obj.stub_brain_delete_note_not_found(id: note_id)
      uri = URI("#{base_url}/v1/notes/#{note_id}")
      req = Net::HTTP::Delete.new(uri)
      req["Authorization"] = "Bearer test-stub-secret"
      req["X-Finch-Tenant"] = BrainStub::DEFAULT_TENANT_ID
      response = Net::HTTP.start(uri.host, uri.port) { |http| http.request(req) }
      expect(response.code).to eq("404")
      parsed = JSON.parse(response.body)
      expect(parsed["code"]).to eq("not_found")
    end
  end

  describe "#stub_brain_delete_note_unavailable" do
    let(:note_id) { "note-down" }

    it "is defined as an instance method on BrainStub" do
      expect(BrainStub.instance_methods).to include(:stub_brain_delete_note_unavailable)
    end

    it "raises Errno::ECONNREFUSED on DELETE /v1/notes/:id" do
      helper_obj.stub_brain_delete_note_unavailable(id: note_id)
      expect {
        uri = URI("#{base_url}/v1/notes/#{note_id}")
        req = Net::HTTP::Delete.new(uri)
        req["Authorization"] = "Bearer test-stub-secret"
        req["X-Finch-Tenant"] = BrainStub::DEFAULT_TENANT_ID
        Net::HTTP.start(uri.host, uri.port) { |http| http.request(req) }
      }.to raise_error(Errno::ECONNREFUSED)
    end
  end

  # ---------------------------------------------------------------------------
  # stub_brain_create_note helper for note creation flows
  # ---------------------------------------------------------------------------

  describe "#stub_brain_create_note" do
    let(:project_id)   { "proj-create-note-1" }
    # `note_id` was inlined into note_payload to keep memoized helper count
    # under rubocop's RSpec/MultipleMemoizedHelpers limit; dereference via
    # note_payload["id"] in assertions.
    let(:note_payload) { { "id" => "note-created-aaa", "project_id" => project_id, "title" => "Hello" } }

    it "is defined as an instance method on BrainStub" do
      expect(BrainStub.instance_methods).to include(:stub_brain_create_note)
    end

    it "returns a WebMock::RequestStub" do
      stub = helper_obj.stub_brain_create_note(project_id: project_id, returning: note_payload)
      expect(stub).to be_a(WebMock::RequestStub)
    end

    it "stubs POST /v1/projects/:project_id/notes on the brain addr" do
      helper_obj.stub_brain_create_note(project_id: project_id, returning: note_payload)
      uri = URI("#{base_url}/v1/projects/#{project_id}/notes")
      req = Net::HTTP::Post.new(uri)
      req["Content-Type"]   = "application/json"
      req["Authorization"]  = "Bearer test-stub-secret"
      req["X-Finch-Tenant"] = BrainStub::DEFAULT_TENANT_ID
      req.body = { "title" => "Hello" }.to_json
      Net::HTTP.start(uri.host, uri.port) { |http| http.request(req) }
      expect(WebMock).to have_requested(:post, "#{base_url}/v1/projects/#{project_id}/notes").once
    end

    it "responds with HTTP 201 Created" do
      helper_obj.stub_brain_create_note(project_id: project_id, returning: note_payload)
      uri = URI("#{base_url}/v1/projects/#{project_id}/notes")
      req = Net::HTTP::Post.new(uri)
      req["Content-Type"]   = "application/json"
      req["Authorization"]  = "Bearer test-stub-secret"
      req["X-Finch-Tenant"] = BrainStub::DEFAULT_TENANT_ID
      req.body = { "title" => "Hello" }.to_json
      response = Net::HTTP.start(uri.host, uri.port) { |http| http.request(req) }
      expect(response.code).to eq("201")
    end

    it "returns the enriched payload as the response body" do
      helper_obj.stub_brain_create_note(project_id: project_id, returning: note_payload)
      uri = URI("#{base_url}/v1/projects/#{project_id}/notes")
      req = Net::HTTP::Post.new(uri)
      req["Content-Type"]   = "application/json"
      req["Authorization"]  = "Bearer test-stub-secret"
      req["X-Finch-Tenant"] = BrainStub::DEFAULT_TENANT_ID
      req.body = { "title" => "Hello" }.to_json
      body = Net::HTTP.start(uri.host, uri.port) { |http| http.request(req) }.body
      parsed = JSON.parse(body)
      expect(parsed).to include("id" => note_payload["id"], "title" => "Hello")
      # enrichment threads the note defaults (frontmatter, aliases, timestamps,
      # author_type, author_id) into the body.
      expect(parsed).to include("frontmatter", "aliases", "created_at", "updated_at",
                                 "author_type", "author_id")
    end

    it "sets a Location: /v1/notes/:id header (matches Brain's createNote contract)" do
      # Brain's createNote handler emits Location via absoluteLocation.
      # The helper mimics this so callers exercising the response can assert on
      # Location parsing without mocking it themselves.
      helper_obj.stub_brain_create_note(project_id: project_id, returning: note_payload)
      uri = URI("#{base_url}/v1/projects/#{project_id}/notes")
      req = Net::HTTP::Post.new(uri)
      req["Content-Type"]   = "application/json"
      req["Authorization"]  = "Bearer test-stub-secret"
      req["X-Finch-Tenant"] = BrainStub::DEFAULT_TENANT_ID
      req.body = { "title" => "Hello" }.to_json
      response = Net::HTTP.start(uri.host, uri.port) { |http| http.request(req) }
      expect(response["Location"]).to eq("#{base_url}/v1/notes/#{note_payload['id']}")
    end

    it "stubs with Authorization: Bearer and X-Finch-Tenant headers" do
      helper_obj.stub_brain_create_note(project_id: project_id, returning: note_payload)
      uri = URI("#{base_url}/v1/projects/#{project_id}/notes")
      req = Net::HTTP::Post.new(uri)
      req["Content-Type"]   = "application/json"
      req["Authorization"]  = "Bearer test-stub-secret"
      req["X-Finch-Tenant"] = BrainStub::DEFAULT_TENANT_ID
      req.body = { "title" => "Hello" }.to_json
      Net::HTTP.start(uri.host, uri.port) { |http| http.request(req) }
      expect(WebMock).to have_requested(:post, "#{base_url}/v1/projects/#{project_id}/notes")
        .with(headers: { "Authorization" => "Bearer test-stub-secret",
                         "X-Finch-Tenant" => BrainStub::DEFAULT_TENANT_ID }).once
    end

    it "does NOT match a request missing the Authorization header" do
      helper_obj.stub_brain_create_note(project_id: project_id, returning: note_payload)
      expect {
        uri = URI("#{base_url}/v1/projects/#{project_id}/notes")
        req = Net::HTTP::Post.new(uri)
        req["Content-Type"]   = "application/json"
        req["X-Finch-Tenant"] = BrainStub::DEFAULT_TENANT_ID
        req.body = { "title" => "Hello" }.to_json
        Net::HTTP.start(uri.host, uri.port) { |http| http.request(req) }
      }.to raise_error(WebMock::NetConnectNotAllowedError)
    end

    it "does NOT match a request missing the X-Finch-Tenant header" do
      helper_obj.stub_brain_create_note(project_id: project_id, returning: note_payload)
      expect {
        uri = URI("#{base_url}/v1/projects/#{project_id}/notes")
        req = Net::HTTP::Post.new(uri)
        req["Content-Type"]   = "application/json"
        req["Authorization"]  = "Bearer test-stub-secret"
        req.body = { "title" => "Hello" }.to_json
        Net::HTTP.start(uri.host, uri.port) { |http| http.request(req) }
      }.to raise_error(WebMock::NetConnectNotAllowedError)
    end

    it "does NOT match when expected_body: is given but request body has wrong keys" do
      helper_obj.stub_brain_create_note(
        project_id: project_id,
        returning: note_payload,
        expected_body: { "author_type" => "ce:HumanAuthor" }
      )
      expect {
        uri = URI("#{base_url}/v1/projects/#{project_id}/notes")
        req = Net::HTTP::Post.new(uri)
        req["Content-Type"]   = "application/json"
        req["Authorization"]  = "Bearer test-stub-secret"
        req["X-Finch-Tenant"] = BrainStub::DEFAULT_TENANT_ID
        # Wrong key: camelCase instead of snake_case — should NOT match.
        req.body = { "authorType" => "ce:HumanAuthor" }.to_json
        Net::HTTP.start(uri.host, uri.port) { |http| http.request(req) }
      }.to raise_error(WebMock::NetConnectNotAllowedError)
    end
  end

  describe "#enrich_note_fixture" do
    it "is defined as an instance method on BrainStub" do
      expect(BrainStub.instance_methods).to include(:enrich_note_fixture)
    end

    it "fills frontmatter default of {} when absent" do
      result = helper_obj.enrich_note_fixture({ "id" => "x", "title" => "Y" })
      expect(result["frontmatter"]).to eq({})
    end

    it "fills aliases default of [] when absent" do
      result = helper_obj.enrich_note_fixture({ "id" => "x" })
      expect(result["aliases"]).to eq([])
    end

    it "fills created_at and updated_at when absent" do
      result = helper_obj.enrich_note_fixture({ "id" => "x" })
      expect(result).to include("created_at", "updated_at")
    end

    it "preserves caller-supplied frontmatter over the default" do
      result = helper_obj.enrich_note_fixture({ "frontmatter" => { "path" => "docs/" } })
      expect(result["frontmatter"]).to eq({ "path" => "docs/" })
    end

    it "preserves caller-supplied aliases over the default" do
      result = helper_obj.enrich_note_fixture({ "aliases" => [ "foo" ] })
      expect(result["aliases"]).to eq([ "foo" ])
    end

    it "passes nil through unchanged" do
      expect(helper_obj.enrich_note_fixture(nil)).to be_nil
    end

    # ---------------------------------------------------------------------
    # author_type / author_id defaults
    #
    # Brain's notes table column defaults are author_type='ce:HumanAuthor'
    # and author_id=NULL. enrich_note_fixture mirrors these so that fixtures
    # which omit the new fields match Brain's actual response shape.
    # ---------------------------------------------------------------------

    it "fills author_type default of 'ce:HumanAuthor' when absent" do
      result = helper_obj.enrich_note_fixture({ "id" => "x" })
      expect(result["author_type"]).to eq("ce:HumanAuthor")
    end

    it "includes the 'author_id' key (with nil value) when absent" do
      result = helper_obj.enrich_note_fixture({ "id" => "x" })
      expect(result).to have_key("author_id")
      expect(result["author_id"]).to be_nil
    end

    it "preserves caller-supplied author_type over the default" do
      result = helper_obj.enrich_note_fixture({ "author_type" => "ce:AgentAuthor" })
      expect(result["author_type"]).to eq("ce:AgentAuthor")
    end

    it "preserves caller-supplied author_id over the default" do
      result = helper_obj.enrich_note_fixture({ "author_id" => "finch-extractor:claude-haiku-4-5:1.0.0" })
      expect(result["author_id"]).to eq("finch-extractor:claude-haiku-4-5:1.0.0")
    end
  end

  describe "WebMock allow_localhost save/restore" do
    # Verifies that the around-block in spec/support/capybara.rb properly saves
    # and restores the prior WebMock allow_localhost setting, rather than
    # hardcoding a restore to false.
    #
    # We test this by exercising the save/restore logic directly (without
    # actually running a system spec, which requires a real browser).
    it "WebMock::Config.instance exposes allow_localhost as a readable attribute" do
      expect(WebMock::Config.instance).to respond_to(:allow_localhost)
    end

    it "save/restore pattern preserves a non-default prior setting" do
      # Simulate what the around-block does: save, set to true, restore.
      WebMock.disable_net_connect!(allow_localhost: false)
      prior = WebMock::Config.instance.allow_localhost
      WebMock.disable_net_connect!(allow_localhost: true)
      expect(WebMock::Config.instance.allow_localhost).to be true
      WebMock.disable_net_connect!(allow_localhost: prior)
      expect(WebMock::Config.instance.allow_localhost).to eq(prior)
    end
  end
end
