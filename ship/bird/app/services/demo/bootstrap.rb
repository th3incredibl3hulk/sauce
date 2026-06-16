# frozen_string_literal: true

require "bcrypt"
require "digest"
require "fileutils"
require "json"
require "net/http"
require "securerandom"
require "stringio"
require "uri"

module Demo
  # Demo::Bootstrap — entry orchestrator.
  #
  # Creates a fresh Finch demo project, ingests the curated docs/ corpus
  # through the real Claude Haiku extraction path, mints an OAuth Bearer
  # token, and renders a Claude Desktop config the operator can drop into
  # ~/Library/Application Support/Claude/claude_desktop_config.json.
  #
  # Invoked by `rake demo:bootstrap` (which is in turn invoked by `make demo`).
  # Idempotency: clean slate every run — each invocation creates a new project.
  # The `finch-demo-claude-desktop` OauthApplication is reused across runs but
  # has its client_secret rotated so the bootstrap always has plaintext to print.
  class Bootstrap
    class PreflightFailure < StandardError; end
    class TokenMintFailure < StandardError; end
    class ExtractionFailureRateExceeded < StandardError; end

    # Project name format shared between producer (create_project!) and
    # consumer (demo:cleanup regex). Single source of truth — no drift.
    PROJECT_NAME_TIME_FORMAT = "%Y-%m-%dT%H:%M:%S.%3NZ"
    PROJECT_NAME_REGEX = /\AFinch Demo \d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{3}Z\z/

    def self.format_project_name(time = Time.now.utc)
      "Finch Demo #{time.strftime(PROJECT_NAME_TIME_FORMAT)}"
    end

    # FINCH_TENANT_ID and FINCH_BRAIN_ADDR are intentionally NOT required:
    # the bootstrap resolves the tenant by slug, and BrainClient defaults the
    # Brain address to 127.0.0.1:8080 when FINCH_BRAIN_ADDR is unset.
    REQUIRED_ENV = %w[
      ANTHROPIC_API_KEY
      BIRD_BRAIN_SHARED_SECRET
      BRAIN_DATABASE_URL
    ].freeze

    # Maximum manifest file size (5 MiB) — reject files larger than this.
    MAX_MANIFEST_FILE_BYTES = 5 * 1024 * 1024

    # Maximum fraction of per-document extractions that may fail before the
    # entire bootstrap is aborted. Set to 0.5 (50%): a corpus where more than
    # half the docs fail extraction is unlikely to produce a useful demo, and
    # letting it proceed silently would produce a confusing end state.
    MAX_DOC_FAILURE_RATE = 0.5

    BIRD_LOOPBACK = "http://127.0.0.1:3000"
    OAUTH_TOKEN_PATH = "/oauth/token"
    DEMO_CLIENT_ID = "finch-demo-claude-desktop"
    DEMO_SCOPES = "admin explore"
    DEFAULT_MIME_TYPE = "text/markdown"

    attr_reader :tenant, :project_id, :doc_count, :note_count, :access_token, :client_secret,
                :expires_in, :doc_failures

    def initialize(
      manifest_path: nil,
      output_dir: nil,
      logger: ->(line) { puts line },
      **_ignored
    )
      ship_root = Rails.root.parent
      @repo_root = ship_root.parent
      @manifest_path = Pathname.new(manifest_path || ship_root.join("demo/manifest.txt"))
      @output_dir = Pathname.new(output_dir || ship_root.join("demo"))
      @logger = logger
      @doc_count = 0
      @note_count = 0
      @doc_failures = 0
    end

    def run!
      pre_flight!
      resolve_tenant!
      create_project!
      check_render_template!
      activate_mcp_servers!
      load_corpus!
      resolve_wikilinks!
      seed_oauth_application!
      mint_token!
      render_outputs!
      print_summary
      self
    end

    private

    def bird_url_for_client
      ENV.fetch("DEMO_BIRD_URL", "http://localhost:3000")
    end

    def log(line)
      @logger.call(line)
    end

    def pre_flight!
      missing = REQUIRED_ENV.reject { |k| ENV[k].to_s != "" }
      raise PreflightFailure, "missing env: #{missing.join(', ')}" if missing.any?

      raise PreflightFailure, "manifest not found at #{@manifest_path}" unless @manifest_path.file?

      log("[1/8] pre-flight: env ok, manifest at #{@manifest_path.relative_path_from(@repo_root)}")
      preflight_scan_manifest!
      probe_brain_health!
    end

    def probe_brain_health!
      BrainClient.new(tenant_id: nil).healthz
    rescue BrainClient::UpstreamError => e
      raise PreflightFailure, "brain /healthz failed: #{e.message}"
    end

    # Pre-flight pass: scan ALL manifest entries for clearly-malicious inputs
    # (absolute paths, oversized files) before any project is created or
    # Anthropic API spend occurs. Transient failures (file moved during run)
    # are handled by the per-doc rescue in load_corpus! instead.
    def preflight_scan_manifest!
      paths = parse_manifest
      return if paths.empty? # empty-manifest error is raised later in load_corpus!

      paths.each do |relative_path|
        if relative_path.start_with?("/")
          raise PreflightFailure,
            "manifest entry '#{relative_path}' is an absolute path — only relative paths are allowed"
        end

        absolute = @repo_root.join(relative_path)
        next unless absolute.file? # missing file: let per-doc rescue handle it

        file_size = File.size?(absolute) || 0
        if file_size > MAX_MANIFEST_FILE_BYTES
          raise PreflightFailure,
            "manifest entry '#{relative_path}' size #{file_size} bytes exceeds MAX_MANIFEST_FILE_BYTES (#{MAX_MANIFEST_FILE_BYTES})"
        end
      end
    end

    def resolve_tenant!
      @tenant = Tenant.find_by!(slug: "finch")
      log("[2/8] tenant: finch (id=#{@tenant.id})")
    rescue ActiveRecord::RecordNotFound => e
      raise PreflightFailure, "tenant 'finch' not found: #{e.message}"
    end

    def create_project!
      stamp = Time.now.utc.strftime(PROJECT_NAME_TIME_FORMAT)
      name = ENV.fetch("DEMO_PROJECT_NAME", self.class.format_project_name)
      result = brain_client.create_project(
        name: name,
        description: "demo bootstrap (#{stamp})"
      )
      @project_id = result.fetch("id")
      log("[3/8] project: #{name} (id=#{@project_id})")
    end

    def activate_mcp_servers!
      Demo::BrainPsql.activate_mcp_servers(project_id: @project_id)
      log("[4/8] mcp_servers: explore + admin activated for project")
    rescue StandardError => e # rubocop:disable Lint/SuppressedException -- broad rescue is intentional: any failure during activation must roll back the project regardless of error type
      begin
        brain_client.delete_project(@project_id)
      rescue StandardError => delete_err
        log("       [warn] delete_project failed after activation error: #{delete_err.message}")
      end
      raise
    end

    def check_render_template!
      template_path = @output_dir.join("claude_desktop_config.json.template")
      raise PreflightFailure, "template not found at #{template_path}" unless template_path.file?
    end

    def load_corpus!
      paths = parse_manifest
      raise PreflightFailure, "manifest has no document entries (empty after stripping comments/blanks)" if paths.empty?

      upload_batch_id = SecureRandom.uuid
      total = paths.size
      log("[5/8] corpus: #{total} files (batch=#{upload_batch_id})")

      seen_hashes = {}
      paths.each_with_index do |relative_path, index|
        begin
          absolute = validate_manifest_entry(relative_path)

          body = absolute.read
          hash = Digest::SHA256.hexdigest(body)
          if seen_hashes.key?(hash)
            log("       [#{index + 1}/#{total}] #{relative_path}: skipped (byte-identical to #{seen_hashes[hash]})")
            next
          end
          seen_hashes[hash] = relative_path

          load_one(relative_path: relative_path, absolute: absolute, body: body, content_hash: hash,
                   upload_batch_id: upload_batch_id, index: index + 1, total: total)
        rescue PreflightFailure, StandardError => e
          @doc_failures += 1
          log("       [#{index + 1}/#{total}] #{relative_path}: FAILED (#{e.class}: #{e.message})")
        end
      end

      successful = @doc_count
      attempted = successful + @doc_failures
      if attempted > 0 && @doc_failures.to_f / attempted > MAX_DOC_FAILURE_RATE
        raise ExtractionFailureRateExceeded,
          "#{@doc_failures}/#{attempted} document extractions failed (>#{(MAX_DOC_FAILURE_RATE * 100).to_i}%)"
      end
    end

    # Validates a single manifest entry: rejects absolute paths, missing files,
    # and files exceeding MAX_MANIFEST_FILE_BYTES. Returns the Pathname for the
    # absolute path on success. Raises PreflightFailure on any violation.
    # Size is checked before reading to avoid OOM on oversized files.
    def validate_manifest_entry(relative_path)
      if relative_path.start_with?("/")
        raise PreflightFailure, "manifest entry '#{relative_path}' is an absolute path — only relative paths are allowed"
      end

      absolute = @repo_root.join(relative_path)
      unless absolute.file?
        raise PreflightFailure, "manifest references missing file: #{relative_path}"
      end

      file_size = File.size?(absolute) || 0
      if file_size > MAX_MANIFEST_FILE_BYTES
        raise PreflightFailure,
          "manifest entry '#{relative_path}' size #{file_size} bytes exceeds MAX_MANIFEST_FILE_BYTES (#{MAX_MANIFEST_FILE_BYTES})"
      end

      absolute
    end

    def parse_manifest
      @manifest_path.read.each_line.filter_map do |line|
        stripped = line.strip
        next if stripped.empty?
        next if stripped.start_with?("#")
        stripped
      end
    end

    def load_one(relative_path:, absolute:, body:, content_hash:, upload_batch_id:, index:, total:)
      sd = SourceDocument.create!(
        project_id: @project_id,
        tenant_id: @tenant.id,
        upload_batch_id: upload_batch_id,
        filename: absolute.basename.to_s,
        relative_path: relative_path,
        mime_type: DEFAULT_MIME_TYPE,
        byte_size: body.bytesize,
        content_hash: content_hash,
        status: "pending"
      )
      sd.file.attach(io: StringIO.new(body), filename: sd.filename, content_type: DEFAULT_MIME_TYPE)

      started = Time.now
      SourceDocumentExtractionJob.perform_now(sd.id, tenant_id: sd.tenant_id)
      elapsed = (Time.now - started).round(2)

      sd.reload
      extraction = SourceExtraction.live.where(source_document_id: sd.id).order(created_at: :desc).first
      created = extraction&.note_count.to_i
      @note_count += created
      @doc_count  += 1

      log("       [#{index}/#{total}] #{relative_path}: #{created} notes (#{sd.status}) in #{elapsed}s")
    end

    def resolve_wikilinks!
      result = Demo::WikilinkResolver.new(
        brain_client: brain_client, project_id: @project_id, logger: @logger
      ).run!
      log("[5.5/8] wikilinks: #{result.created} edges created " \
          "(#{result.skipped_existing} existing, #{result.skipped_unmatched} unmatched, " \
          "#{result.total_targets} total [[…]] targets across corpus)")
    end

    def seed_oauth_application!
      @client_secret = SecureRandom.hex(32)
      attrs = {
        name: "Finch Demo (Claude Desktop)",
        scopes: DEMO_SCOPES,
        client_secret_hash: BCrypt::Password.create(@client_secret),
        redirect_uri: "http://localhost/finch-demo-unused",
        post_logout_redirect_uris: "http://localhost/finch-demo-unused"
      }
      app = OauthApplication.find_or_initialize_by(client_id: DEMO_CLIENT_ID)
      app.assign_attributes(attrs)
      app.save!
      log("[6/8] oauth_application: #{DEMO_CLIENT_ID} (secret rotated)")
    end

    def mint_token!
      uri = URI("#{BIRD_LOOPBACK}#{OAUTH_TOKEN_PATH}")
      req = Net::HTTP::Post.new(uri)
      req.set_form_data(
        "grant_type"    => "client_credentials",
        "client_id"     => DEMO_CLIENT_ID,
        "client_secret" => @client_secret,
        "scope"         => DEMO_SCOPES
      )
      response = Net::HTTP.start(uri.hostname, uri.port, open_timeout: 5, read_timeout: 10) do |http|
        http.request(req)
      end
      raise TokenMintFailure, "POST #{OAUTH_TOKEN_PATH} returned #{response.code}: #{response.body}" \
        unless response.is_a?(Net::HTTPSuccess)

      payload = JSON.parse(response.body)
      @access_token = payload.fetch("access_token")
      @expires_in   = payload.fetch("expires_in")
      log("[7/8] oauth_token: minted (expires_in=#{@expires_in}s)")
    end

    # Shared template renderer used by render_outputs! and demo:remint_token.
    # JSON-encodes npx_path so it's safe inside a JSON string position in the
    # template. to_json gives '"value"' — we strip the surrounding quotes.
    # Block form of gsub ensures backslashes in replacements are literal.
    def self.render_claude_desktop_config(template_content, bird_url:, project_id:, tenant_id:, access_token:, npx_path:)
      npx_path_json_escaped = npx_path.to_json[1..-2]
      template_content
        .gsub("{{BIRD_URL}}") { bird_url }
        .gsub("{{PROJECT_ID}}") { project_id }
        .gsub("{{TENANT_ID}}") { tenant_id }
        .gsub("{{ACCESS_TOKEN}}") { access_token }
        .gsub("{{NPX_PATH}}") { npx_path_json_escaped }
    end

    def render_outputs!
      FileUtils.mkdir_p(@output_dir)
      template_path = @output_dir.join("claude_desktop_config.json.template")
      raise PreflightFailure, "template not found at #{template_path}" unless template_path.file?

      npx_path = resolve_npx_path
      template_content = template_path.read
      rendered = self.class.render_claude_desktop_config(
        template_content,
        bird_url:     bird_url_for_client,
        project_id:   @project_id,
        tenant_id:    @tenant.id,
        access_token: @access_token,
        npx_path:     npx_path
      )

      rendered_path = @output_dir.join(".claude_desktop_config.rendered.json")
      File.open(rendered_path, "w", 0o600) { |f| f.write(rendered) }

      bootstrap_state = {
        "schema_version" => 1,
        "bootstrapped_at" => Time.now.utc.iso8601,
        "project_id" => @project_id,
        "tenant_id" => @tenant.id,
        "client_id" => DEMO_CLIENT_ID,
        "client_secret" => @client_secret,
        "access_token" => @access_token,
        "expires_in" => @expires_in,
        "bird_url" => bird_url_for_client,
        "explore_url" => "#{bird_url_for_client}/mcp/explore/#{@project_id}",
        "admin_url" => "#{bird_url_for_client}/mcp/admin/#{@project_id}",
        "doc_count" => @doc_count,
        "note_count" => @note_count
      }
      state_path = @output_dir.join(".last-bootstrap.json")
      File.open(state_path, "w", 0o600) { |f| f.write(JSON.pretty_generate(bootstrap_state) + "\n") }
      log("[8/8] outputs: #{rendered_path.relative_path_from(@repo_root)}, " \
          "#{state_path.relative_path_from(@repo_root)}")
    end

    def print_summary
      log("")
      log("=" * 72)
      log("Demo ready.")
      log("  project_id : #{@project_id}")
      log("  tenant     : #{@tenant.slug} (#{@tenant.id})")
      log("  corpus     : #{@doc_count} docs, #{@note_count} notes")
      log("  bird_url   : #{bird_url_for_client}")
      log("  explore    : #{bird_url_for_client}/mcp/explore/#{@project_id}")
      log("  admin      : #{bird_url_for_client}/mcp/admin/#{@project_id}")
      log("")
      log("Next: copy the rendered Claude Desktop config:")
      log("  cp ship/demo/.claude_desktop_config.rendered.json " \
          "\"$HOME/Library/Application Support/Claude/claude_desktop_config.json\"")
      log("Then quit Claude Desktop fully (cmd-Q) and relaunch.")
      log("Operator playbook: ship/demo/README.md")
      log("=" * 72)
    end

    def brain_client
      @brain_client ||= BrainClient.new(tenant_id: @tenant.id)
    end

    # Claude Desktop launches stdio MCP servers without inheriting the
    # bootstrap shell's PATH (so a mise-installed `npx` won't resolve to a
    # bare "npx" invocation). Bake the absolute path into the rendered
    # config. Fall back to "npx" only if which fails — operator can edit.
    def resolve_npx_path
      path = `which npx 2>/dev/null`.strip
      if path.empty?
        log("WikilinkResolver/Bootstrap: which npx returned empty; rendered config will use bare 'npx' " \
            "which Claude Desktop may fail to resolve under non-shell PATH.")
        "npx"
      else
        path
      end
    end
  end
end
