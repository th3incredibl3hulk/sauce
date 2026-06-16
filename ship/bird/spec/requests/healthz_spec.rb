require "rails_helper"

RSpec.describe "GET /healthz", type: :request do
  let(:brain_url) { "http://127.0.0.1:8080/healthz" }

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

  context "when Brain returns 200 with JSON" do
    before do
      WebMock.stub_request(:get, brain_url)
        .to_return(
          status: 200,
          body: '{"status":"ok","version":"0.1.0"}',
          headers: { "Content-Type" => "application/json" }
        )
    end

    it "returns 200" do
      get "/healthz"
      expect(response).to have_http_status(:ok)
    end

    it "returns Content-Type application/json" do
      get "/healthz"
      expect(response.media_type).to eq("application/json")
    end

    it "propagates Brain's body fields (at minimum status: ok)" do
      get "/healthz"
      body = JSON.parse(response.body)
      expect(body["status"]).to eq("ok")
    end
  end

  context "when Brain returns a non-2xx status (e.g. 503)" do
    before do
      WebMock.stub_request(:get, brain_url)
        .to_return(status: 503, body: '{"status":"degraded"}')
    end

    it "returns 502 Bad Gateway" do
      get "/healthz"
      expect(response).to have_http_status(:bad_gateway)
    end

    it "returns JSON with status=error and the upstream_status" do
      get "/healthz"
      body = JSON.parse(response.body)
      expect(body["status"]).to eq("error")
      expect(body["upstream_status"]).to eq(503)
      expect(body["reason"]).to eq("brain returned non-success")
    end
  end

  context "when the network call to Brain fails" do
    before do
      WebMock.stub_request(:get, brain_url)
        .to_raise(Errno::ECONNREFUSED.new("connection refused"))
    end

    it "returns 502 Bad Gateway" do
      get "/healthz"
      expect(response).to have_http_status(:bad_gateway)
    end

    it "returns JSON status=error with the exception message in reason" do
      get "/healthz"
      body = JSON.parse(response.body)
      expect(body["status"]).to eq("error")
      expect(body["reason"]).to match(/connection refused/i)
    end

    it "does not leak a stack trace in the response body" do
      get "/healthz"
      expect(response.body).not_to match(/\.rb:\d+:in /)
    end

    it "omits upstream_status from the body (does not emit it as null)" do
      get "/healthz"
      body = JSON.parse(response.body)
      expect(body).not_to have_key("upstream_status")
    end
  end

  context "when BIRD_BRAIN_SHARED_SECRET is unset" do
    around do |example|
      saved = ENV.delete("BIRD_BRAIN_SHARED_SECRET")
      example.run
    ensure
      ENV["BIRD_BRAIN_SHARED_SECRET"] = saved if saved
    end

    it "returns 502 Bad Gateway" do
      get "/healthz"
      expect(response).to have_http_status(:bad_gateway)
    end

    it "surfaces the MissingSecret message (with direnv hint) in reason" do
      get "/healthz"
      body = JSON.parse(response.body)
      expect(body["status"]).to eq("error")
      expect(body["reason"]).to match(/BIRD_BRAIN_SHARED_SECRET/)
      expect(body["reason"]).to match(/direnv/)
    end

    it "does not leak a stack trace in the response body" do
      get "/healthz"
      expect(response.body).not_to match(/\.rb:\d+:in /)
    end
  end

  context "without authentication on Bird itself (public liveness probe)" do
    before do
      WebMock.stub_request(:get, brain_url)
        .to_return(status: 200, body: '{"status":"ok"}')
    end

    it "does not require authentication on /healthz (public liveness probe)" do
      get "/healthz"
      expect(response).to have_http_status(:ok)
    end
  end
end
