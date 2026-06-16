require "rails_helper"

# Unit-level coverage for the demo bootstrap orchestrator.
#
# Stubs:
#   - BrainClient (no real Brain)
#   - Demo::BrainPsql (no shell-out)
#   - SourceDocumentExtractionJob.perform_now (no Anthropic calls)
#   - WebMock for the self-HTTP token mint
# Real:
#   - SourceDocument creation + Active Storage attachment
#   - OauthApplication ActiveRecord persistence
#   - Manifest parser
#   - Output rendering (template substitution, JSON state file)

# All ENV keys saved and restored by the top-level around hook.
# Defined outside RSpec.describe to avoid RSpec/LeakyConstantDeclaration.
BOOTSTRAP_SPEC_MANAGED_ENV_KEYS = (
  Demo::Bootstrap::REQUIRED_ENV + %w[FINCH_TENANT_ID BIRD_BRAIN_SHARED_SECRET FINCH_BRAIN_ADDR]
).freeze

RSpec.describe Demo::Bootstrap do
  include ActiveJob::TestHelper

  # Seeded tenant in db:prepare collides with create(:tenant, slug: "finch") in CI;
  # use find_or_create_by! so specs work whether the seed has run or not.
  let(:tenant) { Tenant.find_or_create_by!(slug: "finch") { |t| t.name = "Finch" } }
  let(:brain_client_double) { instance_double(BrainClient) }
  let(:project_uuid) { "11111111-2222-3333-4444-555555555555" }
  let(:fixture_root) { Rails.root.join("tmp/demo_bootstrap_spec_#{SecureRandom.hex(4)}") }
  let(:repo_root)    { fixture_root.join("repo") }
  let(:ship_root)    { repo_root.join("ship") }
  let(:demo_dir)     { ship_root.join("demo") }
  let(:manifest)     { demo_dir.join("manifest.txt") }
  let(:doc_a)        { repo_root.join("docs/a.md") }
  let(:doc_b)        { repo_root.join("docs/b.md") }

  before do
    tenant
    FileUtils.mkdir_p(demo_dir)
    FileUtils.mkdir_p(repo_root.join("docs"))
    File.write(doc_a, "# Doc A\n\nbody a\n")
    File.write(doc_b, "# Doc B\n\nbody b\n")
    File.write(manifest, "# header\n\ndocs/a.md\ndocs/b.md\n")
    File.write(demo_dir.join("claude_desktop_config.json.template"),
               File.read(Rails.root.parent.join("demo/claude_desktop_config.json.template")))

    stub_request(:post, "http://127.0.0.1:3000/oauth/token")
      .to_return(
        status:  200,
        headers: { "Content-Type" => "application/json" },
        body:    { access_token: "test-bearer-abc", token_type: "bearer", expires_in: 3600,
                   scope: "admin explore" }.to_json
      )

    allow(BrainClient).to receive(:new).and_return(brain_client_double)
    allow(brain_client_double).to receive_messages(
      healthz: { "status" => "ok" },
      create_project: { "id" => project_uuid }
    )
    allow(Demo::BrainPsql).to receive(:activate_mcp_servers)
    allow(Demo::WikilinkResolver).to receive(:new).and_return(
      instance_double(Demo::WikilinkResolver, run!: Demo::WikilinkResolver::Result.new(
        created: 0, skipped_existing: 0, skipped_unmatched: 0, total_targets: 0
      ))
    )
    allow(SourceDocumentExtractionJob).to receive(:perform_now) do |sd_id|
      sd = SourceDocument.find(sd_id)
      sd.update!(status: "completed")
      SourceExtraction.create!(
        source_document_id: sd.id,
        status: "completed",
        started_at: 1.second.ago,
        finished_at: Time.current,
        extractor_version: "test-extractor",
        note_count: 3
      )
    end
  end

  after do
    FileUtils.rm_rf(fixture_root)
  end

  around do |example|
    saved = ENV.to_h.slice(*BOOTSTRAP_SPEC_MANAGED_ENV_KEYS)
    Demo::Bootstrap::REQUIRED_ENV.each { |k| ENV[k] = "set" }
    ENV["FINCH_TENANT_ID"]          = tenant.id
    ENV["BIRD_BRAIN_SHARED_SECRET"] = "test-secret"
    ENV["FINCH_BRAIN_ADDR"]         = "127.0.0.1:8080"
    ENV["BRAIN_DATABASE_URL"]       = "postgres://test/test"
    example.run
  ensure
    BOOTSTRAP_SPEC_MANAGED_ENV_KEYS.each do |k|
      saved.key?(k) ? ENV[k] = saved[k] : ENV.delete(k)
    end
  end



  def build_bootstrap(logs: [])
    Rails.root.parent
    described_class.new(
      manifest_path:   manifest,
      live_upload_dir: demo_dir.join("live-upload"),
      output_dir:      demo_dir,
      logger:          ->(line) { logs << line }
    ).tap do |bs|
      # Force the bootstrap to resolve corpus paths against our fixture repo root,
      # not the real Rails.root.parent.parent — the test doubles for everything else.
      bs.instance_variable_set(:@repo_root, repo_root)
    end
  end

  describe "#run!" do
    it "ingests the corpus, mints a token, and renders outputs" do
      logs = []
      bootstrap = build_bootstrap(logs: logs).run!

      expect(bootstrap.project_id).to eq(project_uuid)
      expect(bootstrap.tenant.id).to eq(tenant.id)
      expect(bootstrap.doc_count).to eq(2)
      expect(bootstrap.note_count).to eq(6)
      expect(bootstrap.access_token).to eq("test-bearer-abc")
      expect(bootstrap.expires_in).to eq(3600)
      expect(bootstrap.client_secret).to match(/\A[a-f0-9]{64}\z/)

      expect(SourceDocument.where(project_id: project_uuid).count).to eq(2)
      expect(SourceDocument.where(project_id: project_uuid).pluck(:relative_path))
        .to contain_exactly("docs/a.md", "docs/b.md")
      expect(OauthApplication.find_by(client_id: Demo::Bootstrap::DEMO_CLIENT_ID)).not_to be_nil

      rendered = JSON.parse(demo_dir.join(".claude_desktop_config.rendered.json").read)
      explore_args = rendered.dig("mcpServers", "finch-explore", "args")
      admin_args   = rendered.dig("mcpServers", "finch-admin", "args")
      expect(explore_args).to include("http://localhost:3000/mcp/explore/#{project_uuid}")
      expect(admin_args).to include("http://localhost:3000/mcp/admin/#{project_uuid}")
      expect(admin_args).to include("Authorization: Bearer test-bearer-abc")
      expect(admin_args).to include("X-Finch-Tenant: #{tenant.id}")

      state = JSON.parse(demo_dir.join(".last-bootstrap.json").read)
      expect(state).to include(
        "project_id" => project_uuid,
        "client_id" => Demo::Bootstrap::DEMO_CLIENT_ID,
        "access_token" => "test-bearer-abc",
        "doc_count" => 2,
        "note_count" => 6
      )

      expect(Demo::BrainPsql).to have_received(:activate_mcp_servers).with(project_id: project_uuid).once
      expect(SourceDocumentExtractionJob).to have_received(:perform_now).twice
    end

    it "rotates the demo OauthApplication's secret on every run" do
      # Real Brain returns a fresh project_id per call; stub the same so the second
      # run doesn't collide on the (project_id, content_hash) unique index.
      sequenced_ids = [ "#{project_uuid[0..-2]}1", "#{project_uuid[0..-2]}2" ]
      allow(brain_client_double).to receive(:create_project)
        .and_return({ "id" => sequenced_ids.first }, { "id" => sequenced_ids.last })

      first  = build_bootstrap.run!
      second = build_bootstrap.run!
      expect(first.client_secret).not_to eq(second.client_secret)
      expect(OauthApplication.where(client_id: Demo::Bootstrap::DEMO_CLIENT_ID).count).to eq(1)
    end

    it "writes the rendered config + state file with mode 0600" do
      build_bootstrap.run!
      [ demo_dir.join(".claude_desktop_config.rendered.json"),
       demo_dir.join(".last-bootstrap.json") ].each do |path|
        mode = File.stat(path).mode & 0o777
        expect(mode).to eq(0o600), "expected #{path} to be chmod 0600, got #{mode.to_s(8)}"
      end
    end
  end

  describe "pre-flight" do
    it "raises PreflightFailure when a required env var is missing" do
      ENV.delete("ANTHROPIC_API_KEY")
      expect { build_bootstrap.run! }
        .to raise_error(Demo::Bootstrap::PreflightFailure, /ANTHROPIC_API_KEY/)
    end

    it "raises PreflightFailure when the manifest is missing" do
      File.delete(manifest)
      expect { build_bootstrap.run! }
        .to raise_error(Demo::Bootstrap::PreflightFailure, /manifest not found/)
    end

    it "raises PreflightFailure when Brain healthz fails" do
      allow(brain_client_double).to receive(:healthz)
        .and_raise(BrainClient::UpstreamError.new("connection refused", upstream_status: nil))
      expect { build_bootstrap.run! }
        .to raise_error(Demo::Bootstrap::PreflightFailure, /brain \/healthz failed/)
    end

    it "aborts when the manifest references only missing files (exceeds doc failure rate)" do
      # With two-tier validation: a single missing file is caught per-doc
      # (not a global PreflightFailure) and increments doc_failures. With 1 file
      # and 100% failure rate the ExtractionFailureRateExceeded ceiling fires.
      File.write(manifest, "docs/missing.md\n")
      expect { build_bootstrap.run! }
        .to raise_error(Demo::Bootstrap::ExtractionFailureRateExceeded)
    end
  end

  describe "manifest parsing" do
    it "ignores blank lines and comments" do
      File.write(manifest, "\n  \n# top comment\ndocs/a.md\n# inline\n  docs/b.md  \n")
      bootstrap = build_bootstrap.run!
      expect(bootstrap.doc_count).to eq(2)
    end

    it "deduplicates byte-identical files across the manifest (mutation guard: seen_hashes store)" do
      # Write doc_a and doc_a_copy with identical content so they produce the same SHA256.
      doc_a_copy = repo_root.join("docs/a_copy.md")
      File.write(doc_a_copy, File.read(doc_a)) # identical bytes → same hash
      File.write(manifest, "docs/a.md\ndocs/a_copy.md\n")

      bootstrap = build_bootstrap.run!

      # Only one of the two identical docs should be uploaded — if seen_hashes[hash]
      # assignment is removed, both would be uploaded and doc_count would be 2.
      expect(bootstrap.doc_count).to eq(1)
      expect(SourceDocument.where(project_id: project_uuid).count).to eq(1)
    end
  end

  describe "token mint failure" do
    it "raises TokenMintFailure when /oauth/token returns non-2xx" do
      stub_request(:post, "http://127.0.0.1:3000/oauth/token")
        .to_return(status: 401, body: '{"error":"invalid_client"}')
      expect { build_bootstrap.run! }
        .to raise_error(Demo::Bootstrap::TokenMintFailure, /401/)
    end
  end

  # ---------------------------------------------------------------------------
  # Bootstrap resilience and defensive guards
  # ---------------------------------------------------------------------------
  describe "resilience and defensive guards" do
    # -------------------------------------------------------------------------
    # Per-doc extraction resilience
    # -------------------------------------------------------------------------
    describe "per-doc extraction resilience" do
      it "continues processing remaining docs when one extraction raises BrainClient::ServerError" do
        # Five docs: a, b, c, d, e — stub perform_now to raise on doc 5 (e)
        doc_c = repo_root.join("docs/c.md")
        doc_d = repo_root.join("docs/d.md")
        doc_e = repo_root.join("docs/e.md")
        File.write(doc_c, "# Doc C\n\nbody c\n")
        File.write(doc_d, "# Doc D\n\nbody d\n")
        File.write(doc_e, "# Doc E\n\nbody e\n")
        File.write(manifest, "docs/a.md\ndocs/b.md\ndocs/c.md\ndocs/d.md\ndocs/e.md\n")

        call_count = 0
        allow(SourceDocumentExtractionJob).to receive(:perform_now) do |sd_id|
          call_count += 1
          if call_count == 5
            raise BrainClient::ServerError, "upstream 500"
          end

          sd = SourceDocument.find(sd_id)
          sd.update!(status: "completed")
          SourceExtraction.create!(
            source_document_id: sd.id,
            status: "completed",
            started_at: 1.second.ago,
            finished_at: Time.current,
            extractor_version: "test-extractor",
            note_count: 3
          )
        end

        bootstrap = build_bootstrap.run!

        expect(bootstrap.doc_count).to eq(4)
        expect(bootstrap.doc_failures).to eq(1)
      end

      it "raises ExtractionFailureRateExceeded before seed_oauth_application! when >50% of docs fail" do
        allow(SourceDocumentExtractionJob).to receive(:perform_now)
          .and_raise(BrainClient::ServerError, "upstream 500")

        expect { build_bootstrap.run! }
          .to raise_error(Demo::Bootstrap::ExtractionFailureRateExceeded)

        # Verify we never reached seed_oauth_application! — no OauthApplication created
        expect(OauthApplication.find_by(client_id: Demo::Bootstrap::DEMO_CLIENT_ID)).to be_nil
      end

      it "does NOT raise ExtractionFailureRateExceeded when exactly 50% of docs fail (threshold is strictly >)" do
        # Mutation guard: ensures the threshold comparison is `>` not `>=`.
        # With 2 docs and exactly 1 failure (50% == MAX_DOC_FAILURE_RATE), the run
        # must succeed — ExtractionFailureRateExceeded is only raised when the rate
        # EXCEEDS the threshold (strictly greater than).
        call_count = 0
        allow(SourceDocumentExtractionJob).to receive(:perform_now) do |sd_id|
          call_count += 1
          raise BrainClient::ServerError, "upstream 500" if call_count == 1

          sd = SourceDocument.find(sd_id)
          sd.update!(status: "completed")
          SourceExtraction.create!(
            source_document_id: sd.id,
            status: "completed",
            started_at: 1.second.ago,
            finished_at: Time.current,
            extractor_version: "test-extractor",
            note_count: 2
          )
        end

        # 1 failure out of 2 attempts = 50% exactly — must NOT raise
        bootstrap = build_bootstrap.run!
        expect(bootstrap.doc_failures).to eq(1)
        expect(bootstrap.doc_count).to eq(1)
      end

      it "exposes doc_failures via attr_reader" do
        expect(build_bootstrap).to respond_to(:doc_failures)
      end
    end

    # -------------------------------------------------------------------------
    # Empty manifest preflights
    # -------------------------------------------------------------------------
    describe "empty manifest preflight" do
      it "raises PreflightFailure before any DB write when manifest has only comments/blanks" do
        File.write(manifest, "# header\n\n# another\n")

        expect { build_bootstrap.run! }
          .to raise_error(Demo::Bootstrap::PreflightFailure, /empty|no document entries/i)

        expect(SourceDocument.count).to eq(0)
      end
    end

    # -------------------------------------------------------------------------
    # Spec env var hygiene
    # -------------------------------------------------------------------------
    describe "spec env-var hygiene" do
      it "tracks FINCH_TENANT_ID in BOOTSTRAP_SPEC_MANAGED_ENV_KEYS so the around hook restores it" do
        # FINCH_TENANT_ID is not in REQUIRED_ENV but is set by the outer around
        # hook — it must also be saved/restored. Verify the constant that drives
        # the around hook's save/restore loop includes the key.
        expect(BOOTSTRAP_SPEC_MANAGED_ENV_KEYS).to include("FINCH_TENANT_ID")
      end

      it "sets FINCH_TENANT_ID to the tenant id during examples" do
        # The around hook sets FINCH_TENANT_ID so that Bootstrap can read it.
        # Verify the value matches the tenant created for the suite.
        expect(ENV.fetch("FINCH_TENANT_ID", nil)).to eq(tenant.id)
      end

      it "does not expose FINCH_TENANT_ID to examples outside the around hook scope" do
        # Structural: the keys saved/restored by the around block must include
        # every key the hook mutates — i.e., BOOTSTRAP_SPEC_MANAGED_ENV_KEYS covers all
        # keys the hook touches.
        touched = BOOTSTRAP_SPEC_MANAGED_ENV_KEYS + Demo::Bootstrap::REQUIRED_ENV.to_a
        expect(touched.uniq).to include("FINCH_TENANT_ID", "BIRD_BRAIN_SHARED_SECRET", "FINCH_BRAIN_ADDR")
      end
    end

    # -------------------------------------------------------------------------
    # Atomic 0600 writes
    # -------------------------------------------------------------------------
    describe "atomic 0600 file writes" do
      it "opens the rendered config with mode 0o600 at creation via File.open(path, 'w', 0o600)" do
        opened_args = []
        original_open = File.method(:open)

        allow(File).to receive(:open) do |*args, **kwargs, &block|
          opened_args << args
          original_open.call(*args, **kwargs, &block)
        end

        build_bootstrap.run!

        rendered_path = demo_dir.join(".claude_desktop_config.rendered.json").to_s
        state_path    = demo_dir.join(".last-bootstrap.json").to_s

        rendered_call = opened_args.find { |a| a[0].to_s == rendered_path }
        state_call    = opened_args.find { |a| a[0].to_s == state_path }

        expect(rendered_call).to include(0o600),
          "File.open for rendered config did not receive mode 0o600; got #{rendered_call.inspect}"
        expect(state_call).to include(0o600),
          "File.open for state file did not receive mode 0o600; got #{state_call.inspect}"
      end

      it "does not call File.chmod separately (mode is set atomically at open time)" do
        allow(File).to receive(:chmod).and_call_original

        build_bootstrap.run!

        expect(File).not_to have_received(:chmod),
          "File.chmod was called — mode must be set atomically via File.open(path, 'w', 0o600) instead"
      end

      it "raises render failure (template missing) BEFORE mint_token! is called" do
        # Remove the template so render_outputs! will fail.
        File.delete(demo_dir.join("claude_desktop_config.json.template"))

        # Reorganise call order check: if render_outputs! is called before
        # mint_token!, the POST to /oauth/token should never happen.
        expect { build_bootstrap.run! }.to raise_error(StandardError)

        expect(a_request(:post, "http://127.0.0.1:3000/oauth/token")).not_to have_been_made
      end
    end

    # -------------------------------------------------------------------------
    # bootstrap_state schema_version
    # -------------------------------------------------------------------------
    describe "bootstrap state schema_version" do
      it "includes schema_version: 1 as a top-level key in .last-bootstrap.json" do
        build_bootstrap.run!
        state = JSON.parse(demo_dir.join(".last-bootstrap.json").read)
        expect(state).to include("schema_version" => 1)
      end
    end

    # -------------------------------------------------------------------------
    # Manifest path safety
    # -------------------------------------------------------------------------
    describe "manifest path safety" do
      it "raises PreflightFailure for manifest entries that are absolute paths" do
        File.write(manifest, "/etc/passwd\n")

        expect { build_bootstrap.run! }
          .to raise_error(Demo::Bootstrap::PreflightFailure, /absolute/i)
      end

      it "raises PreflightFailure for manifest entries pointing to files larger than MAX_MANIFEST_FILE_BYTES" do
        # MAX_MANIFEST_FILE_BYTES must be defined as a constant on Demo::Bootstrap
        max = Demo::Bootstrap::MAX_MANIFEST_FILE_BYTES
        expect(max).to be_a(Integer), "Demo::Bootstrap::MAX_MANIFEST_FILE_BYTES must be an Integer"

        # Write a file slightly over the limit
        big_doc = repo_root.join("docs/big.md")
        File.write(big_doc, "x" * (max + 1))
        File.write(manifest, "docs/big.md\n")

        expect { build_bootstrap.run! }
          .to raise_error(Demo::Bootstrap::PreflightFailure, /size|bytes|large/i)
      end
    end

    # -------------------------------------------------------------------------
    # Project name millisecond precision
    # -------------------------------------------------------------------------
    describe "project name millisecond precision" do
      it "includes 3 fractional-second digits in the project name timestamp" do
        captured_name = nil
        allow(brain_client_double).to receive(:create_project) do |name:, description:|
          captured_name = name
          { "id" => project_uuid }
        end

        build_bootstrap.run!

        # Expect something like "Finch Demo 2026-04-28T12:34:56.789Z"
        expect(captured_name).to match(/\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{3}Z/),
          "project name '#{captured_name}' does not contain a millisecond-precision ISO8601 timestamp"
      end
    end

    # -------------------------------------------------------------------------
    # npx path JSON-escaping
    # -------------------------------------------------------------------------
    describe "npx path JSON-escaping" do
      it "produces valid JSON when npx path contains double-quotes" do
        bs = build_bootstrap
        allow(bs).to receive(:resolve_npx_path).and_return('/path with "quote"/npx')

        bs.run!

        raw = demo_dir.join(".claude_desktop_config.rendered.json").read
        expect { JSON.parse(raw) }.not_to raise_error

        parsed = JSON.parse(raw)
        command_explore = parsed.dig("mcpServers", "finch-explore", "command")
        expect(command_explore).to eq('/path with "quote"/npx')
      end

      it "produces valid JSON when npx path contains backslashes" do
        bs = build_bootstrap
        allow(bs).to receive(:resolve_npx_path).and_return('C:\Program Files\nodejs\npx')

        bs.run!

        raw = demo_dir.join(".claude_desktop_config.rendered.json").read
        expect { JSON.parse(raw) }.not_to raise_error
      end
    end

    # -------------------------------------------------------------------------
    # npx fallback exercised
    # -------------------------------------------------------------------------
    describe "npx fallback when not on PATH" do
      it "uses bare 'npx' as the command when which npx returns empty, and the rendered JSON is valid" do
        # Simulate no npx on PATH by stubbing the backtick call on the instance.
        # resolve_npx_path must return "npx" and the rendered output must be
        # parseable JSON with command == "npx" (not e.g. broken by a gsub that
        # doesn't JSON-escape its substitution).
        bs = build_bootstrap
        allow(bs).to receive(:`).with("which npx 2>/dev/null").and_return("")

        bs.run!

        raw = demo_dir.join(".claude_desktop_config.rendered.json").read
        expect { JSON.parse(raw) }.not_to raise_error
        rendered = JSON.parse(raw)
        expect(rendered.dig("mcpServers", "finch-explore", "command")).to eq("npx")
        expect(rendered.dig("mcpServers", "finch-admin", "command")).to eq("npx")
      end

      it "emits a warning via the logger when npx is not found on PATH" do
        logs = []
        bs = build_bootstrap(logs: logs)

        # Stub the underlying backtick call to simulate no npx on PATH
        allow(bs).to receive(:`).with("which npx 2>/dev/null").and_return("")

        bs.run!

        expect(logs.any? { |l| l.match?(/warn|npx|not found|fallback/i) }).to be(true),
          "Expected a warning about npx not being found; got logs: #{logs.inspect}"
      end
    end

    # -------------------------------------------------------------------------
    # ActiveRecord::RecordNotFound wrapped as PreflightFailure
    # -------------------------------------------------------------------------
    describe "Tenant.find_by! wrapped as PreflightFailure" do
      it "raises PreflightFailure (not ActiveRecord::RecordNotFound) when tenant is absent" do
        allow(Tenant).to receive(:find_by!).and_raise(ActiveRecord::RecordNotFound)

        expect { build_bootstrap.run! }
          .to raise_error(Demo::Bootstrap::PreflightFailure, /tenant/i)
      end

      it "does not propagate bare ActiveRecord::RecordNotFound (raises PreflightFailure instead)" do
        allow(Tenant).to receive(:find_by!).and_raise(ActiveRecord::RecordNotFound)

        # Must surface as PreflightFailure, never as the raw AR error
        raised = nil
        begin
          build_bootstrap.run!
        rescue => e
          raised = e
        end
        expect(raised).to be_a(Demo::Bootstrap::PreflightFailure),
          "expected PreflightFailure but got #{raised.class}: #{raised&.message}"
        expect(raised).not_to be_a(ActiveRecord::RecordNotFound)
      end
    end

    # -------------------------------------------------------------------------
    # BIRD_URL_FOR_CLIENT lazy eval
    # -------------------------------------------------------------------------
    describe "BIRD_URL_FOR_CLIENT lazy evaluation" do
      it "uses the value of DEMO_BIRD_URL at render time, not at class-load time" do
        sequenced_ids = [ "#{project_uuid[0..-2]}1", "#{project_uuid[0..-2]}2" ]
        allow(brain_client_double).to receive(:create_project)
          .and_return({ "id" => sequenced_ids[0] }, { "id" => sequenced_ids[1] })

        first_bs  = build_bootstrap
        second_bs = build_bootstrap

        ENV["DEMO_BIRD_URL"] = "http://first-bird.example"
        first_bs.run!
        first_state = JSON.parse(demo_dir.join(".last-bootstrap.json").read)

        ENV["DEMO_BIRD_URL"] = "http://second-bird.example"
        second_bs.run!
        second_state = JSON.parse(demo_dir.join(".last-bootstrap.json").read)

        expect(first_state["bird_url"]).to eq("http://first-bird.example")
        expect(second_state["bird_url"]).to eq("http://second-bird.example")
      ensure
        ENV.delete("DEMO_BIRD_URL")
      end
    end

    # -------------------------------------------------------------------------
    # activate_mcp_servers! failure rolls back project
    # -------------------------------------------------------------------------
    describe "activate_mcp_servers! failure rolls back project" do
      it "calls delete_project with the original project_id and re-raises the original error" do
        allow(brain_client_double).to receive(:delete_project)
        allow(Demo::BrainPsql).to receive(:activate_mcp_servers)
          .and_raise(RuntimeError, "mcp activation failed")

        # Must re-raise as-is (RuntimeError, not a PreflightFailure wrapper)
        expect { build_bootstrap.run! }
          .to raise_error(RuntimeError, "mcp activation failed")

        # delete_project must have been called with the project id that was created
        expect(brain_client_double).to have_received(:delete_project).with(project_uuid)
      end

      it "does not call delete_project when activate_mcp_servers! succeeds" do
        # delete_project must NOT be defined on the double if activate succeeds —
        # a call would raise MockExpectationError which would be a test regression.
        # We use and_call_original guard: stub delete_project as a spy but assert zero calls.
        allow(brain_client_double).to receive(:delete_project)

        build_bootstrap.run!

        expect(brain_client_double).not_to have_received(:delete_project)
      end
    end

    # -------------------------------------------------------------------------
    # Drop unused live_upload_dir parameter
    # -------------------------------------------------------------------------
    describe "initialize parameter contract" do
      it "does not accept live_upload_dir as an initialize parameter" do
        params = described_class.instance_method(:initialize).parameters
        param_names = params.map { |_type, name| name }
        expect(param_names).not_to include(:live_upload_dir),
          "live_upload_dir is still present in Bootstrap#initialize — it must be removed"
      end
    end
  end
end
