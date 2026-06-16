# frozen_string_literal: true

# sauce-h6s.10 — Finch Scope 0 demo driver.
#
# `make demo` invokes `demo:bootstrap` to provision a fresh demo project,
# ingest the curated corpus from ship/demo/manifest.txt through the real
# Claude Haiku extraction path, mint an OAuth Bearer for Claude Desktop,
# and render the Claude Desktop config + state file under ship/demo/.
#
# `demo:remint_token` re-mints a fresh Bearer using the existing demo
# OauthApplication's stored secret (read from ship/demo/.last-bootstrap.json)
# and rewrites the rendered Claude Desktop config so the operator can pick
# up where they left off without re-running corpus ingestion.

namespace :demo do
  desc "Bootstrap end-to-end Finch demo (project, corpus, OAuth, rendered Claude Desktop config)"
  task bootstrap: :environment do
    Demo::Bootstrap.new.run!
  rescue Demo::Bootstrap::PreflightFailure, Demo::Bootstrap::TokenMintFailure,
         Demo::BrainPsql::MissingDsn, Demo::BrainPsql::PsqlFailure => e
    abort "demo:bootstrap failed — #{e.class.name.demodulize}: #{e.message}"
  end

  desc "Delete old 'Finch Demo …' projects from Brain (idempotency hygiene; protects current bootstrap by default)"
  task cleanup: :environment do
    state_path = Rails.root.parent.join("demo/.last-bootstrap.json")
    current_project_id = state_path.file? ? JSON.parse(state_path.read)["project_id"] : nil

    tenant = Tenant.find_by!(slug: "finch")
    client = BrainClient.new(tenant_id: tenant.id)

    response = client.list_projects
    projects = response.is_a?(Hash) ? response.fetch("projects", []) : Array(response)
    demo_name_re = Demo::Bootstrap::PROJECT_NAME_REGEX
    demo_projects = projects.select { |p| p["name"].to_s.match?(demo_name_re) }
    keep_current = ENV["KEEP_CURRENT"] != "0"

    deleted = 0
    skipped = 0
    demo_projects.each do |p|
      if keep_current && p["id"] == current_project_id
        puts "  keep #{p['id']} (current bootstrap; pass KEEP_CURRENT=0 to drop it too)"
        skipped += 1
        next
      end
      client.delete_project(p["id"])
      puts "  delete #{p['id']}  #{p['name']}"
      deleted += 1
    end
    puts "demo:cleanup — deleted #{deleted}, kept #{skipped}, total demo projects considered: #{demo_projects.size}"
  end

  desc "Resolve [[wikilinks]] across the current demo project's notes (one-shot post-ingest pass; STRICT_MATCH=1 to disable aggressive strategies)"
  task resolve_wikilinks: :environment do
    state_path = Rails.root.parent.join("demo/.last-bootstrap.json")
    abort "no prior bootstrap state at #{state_path} — run `make demo` first" unless state_path.file?

    state = JSON.parse(state_path.read)
    project_id = state.fetch("project_id")
    tenant_id  = state.fetch("tenant_id")
    aggressive = ENV["STRICT_MATCH"] != "1"

    result = Demo::WikilinkResolver.new(
      brain_client: BrainClient.new(tenant_id: tenant_id),
      project_id: project_id,
      aggressive: aggressive
    ).run!
    puts "wikilinks (#{aggressive ? 'aggressive' : 'strict'}): " \
         "#{result.created} edges created " \
         "(#{result.skipped_existing} already existed, " \
         "#{result.skipped_unmatched} unmatched, " \
         "#{result.total_targets} total [[…]] targets)"
    if result.by_strategy.any?
      puts "  by strategy:"
      result.by_strategy.sort_by { |_, v| -v }.each do |strategy, count|
        puts "    #{strategy.to_s.ljust(12)} #{count}"
      end
    end
  end

  desc "Remint a Bearer token using the existing demo OauthApplication (no corpus reload)"
  task remint_token: :environment do
    state_path = Rails.root.parent.join("demo/.last-bootstrap.json")
    abort "no prior bootstrap state at #{state_path} — run `make demo` first" unless state_path.file?

    state = JSON.parse(state_path.read)
    require "net/http"
    uri = URI("http://127.0.0.1:3000/oauth/token")
    req = Net::HTTP::Post.new(uri)
    req.set_form_data(
      "grant_type"    => "client_credentials",
      "client_id"     => state.fetch("client_id"),
      "client_secret" => state.fetch("client_secret"),
      "scope"         => "admin explore"
    )
    response = Net::HTTP.start(uri.hostname, uri.port, open_timeout: 5, read_timeout: 10) do |http|
      http.request(req)
    end
    if response.code.to_i == 401
      abort "client_secret rotated by a later bootstrap — the OauthApplication's secret no longer matches " \
            ".last-bootstrap.json. Re-run `make demo` for a fresh state file.\n" \
            "(upstream 401: #{response.body})"
    end
    abort "POST /oauth/token returned #{response.code}: #{response.body}" unless response.is_a?(Net::HTTPSuccess)

    payload = JSON.parse(response.body)
    new_token = payload.fetch("access_token")
    new_expires_in = payload.fetch("expires_in")

    state["access_token"] = new_token
    state["expires_in"]   = new_expires_in
    state["bootstrapped_at"] = Time.now.utc.iso8601
    File.open(state_path.to_s, "w", 0o600) { |f| f.write(JSON.pretty_generate(state) + "\n") }
    File.chmod(0o600, state_path.to_s)

    template_path = Rails.root.parent.join("demo/claude_desktop_config.json.template")
    npx_path = `which npx 2>/dev/null`.strip
    npx_path = "npx" if npx_path.empty?
    rendered = Demo::Bootstrap.render_claude_desktop_config(
      template_path.read,
      bird_url:     state.fetch("bird_url"),
      project_id:   state.fetch("project_id"),
      tenant_id:    state.fetch("tenant_id"),
      access_token: new_token,
      npx_path:     npx_path
    )
    rendered_path = Rails.root.parent.join("demo/.claude_desktop_config.rendered.json")
    File.open(rendered_path.to_s, "w", 0o600) { |f| f.write(rendered) }
    File.chmod(0o600, rendered_path.to_s)

    puts "Token reminted. expires_in=#{new_expires_in}s"
    puts "Rendered config: #{rendered_path.relative_path_from(Rails.root.parent.parent)}"
  end
end
