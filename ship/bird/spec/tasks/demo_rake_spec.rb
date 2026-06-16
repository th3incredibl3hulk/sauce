# frozen_string_literal: true

require "rails_helper"
require "rake"

# Rake task specs for demo:cleanup and demo:remint_token.
#
# Stubs:
#   - BrainClient (spy — enables have_received assertions)
#   - WebMock for POST /oauth/token (remint_token only)
#   - Rails.root.parent pathname so tasks write to tmp/ instead of ship/demo/
# Real:
#   - Tenant ActiveRecord lookup
#   - Temporary file I/O (state file, rendered config, template)
RSpec.describe "demo rake tasks" do
  # Seeded tenant in db:prepare collides with create(:tenant, slug: "finch") in CI;
  # use find_or_create_by! so specs work whether the seed has run or not.
  let(:tenant)       { Tenant.find_or_create_by!(slug: "finch") { |t| t.name = "Finch" } }
  let(:brain_spy)    { instance_spy(BrainClient) }
  let(:fixture_dir)  { Pathname.new(Rails.root.join("tmp/demo_rake_spec_#{SecureRandom.hex(4)}").to_s) }
  let(:state_path)   { fixture_dir.join(".last-bootstrap.json") }

  # Stand-in for Rails.root.parent.  Tasks call:
  #   Rails.root.parent.join("demo/<file>")           → fixture_dir/<file>
  #   Rails.root.parent.parent                        → fixture_dir.parent  (for relative_path_from)
  let(:fake_parent) do
    fp = fixture_dir
    Object.new.tap do |obj|
      obj.define_singleton_method(:join) do |*segments|
        relative = segments.join("/").sub(/\Ademo\//, "")
        fp.join(relative)
      end
      obj.define_singleton_method(:parent) { fp.parent }
    end
  end

  before do
    FileUtils.mkdir_p(fixture_dir)
    tenant

    Rails.application.load_tasks if Rake::Task.tasks.empty?

    allow(BrainClient).to receive(:new).and_return(brain_spy)
    allow(Rails.root).to receive(:parent).and_return(fake_parent)
  end

  after do
    FileUtils.rm_rf(fixture_dir)
    %w[demo:cleanup demo:remint_token].each do |task_name|
      Rake::Task[task_name].reenable if Rake::Task.task_defined?(task_name)
    end
  end

  # Save/restore ENV keys around a block without an external gem.
  def with_env(overrides)
    saved = ENV.to_h.slice(*overrides.keys.map(&:to_s))
    overrides.each { |k, v| v.nil? ? ENV.delete(k.to_s) : ENV[k.to_s] = v.to_s }
    yield
  ensure
    overrides.each_key do |k|
      saved.key?(k.to_s) ? ENV[k.to_s] = saved[k.to_s] : ENV.delete(k.to_s)
    end
  end

  # ---------------------------------------------------------------------------
  # demo:cleanup
  # ---------------------------------------------------------------------------
  describe "demo:cleanup" do
    # Projects whose names match the strict bootstrap timestamp regex (millisecond precision).
    let(:old_project) { { "id" => "proj-old-1", "name" => "Finch Demo 2026-01-15T10:00:00.123Z" } }

    # Projects that must NOT match (near-misses / production names).
    let(:near_misses) do
      [
        { "id" => "proj-prod-1", "name" => "Finch Demo Production" },
        { "id" => "proj-v2-1",   "name" => "Finch Demonstration v2" },
        { "id" => "proj-qa-1",   "name" => "Finch Demo Long-Lived QA Project" }
      ]
    end

    before do
      allow(brain_spy).to receive(:list_projects)
        .and_return({ "projects" => [ old_project ] + near_misses })
    end

    def run_cleanup(env_overrides = {})
      with_env(env_overrides) { Rake::Task["demo:cleanup"].execute }
    end

    context "when no state file exists" do
      it "deletes only strictly-named demo projects, not near-misses" do
        run_cleanup
        expect(brain_spy).to have_received(:delete_project).with("proj-old-1").once
        %w[proj-prod-1 proj-v2-1 proj-qa-1].each do |id|
          expect(brain_spy).not_to have_received(:delete_project).with(id)
        end
      end
    end

    context "when a state file exists pointing to the old demo project" do
      before { state_path.write(JSON.pretty_generate({ "project_id" => "proj-old-1" })) }

      it "keeps the current project by default (KEEP_CURRENT unset)" do
        run_cleanup("KEEP_CURRENT" => nil)
        expect(brain_spy).not_to have_received(:delete_project).with("proj-old-1")
      end

      it "keeps the current project when KEEP_CURRENT=1" do
        run_cleanup("KEEP_CURRENT" => "1")
        expect(brain_spy).not_to have_received(:delete_project).with("proj-old-1")
      end

      it "deletes the current project when KEEP_CURRENT=0" do
        run_cleanup("KEEP_CURRENT" => "0")
        expect(brain_spy).to have_received(:delete_project).with("proj-old-1").once
      end
    end

    context "when no projects match the strict timestamp regex" do
      before do
        allow(brain_spy).to receive(:list_projects).and_return({ "projects" => near_misses })
      end

      it "is a no-op (deletes nothing)" do
        run_cleanup
        expect(brain_spy).not_to have_received(:delete_project)
      end
    end

    it "does not match 'Finch Demo Production' against the strict regex" do
      allow(brain_spy).to receive(:list_projects)
        .and_return({ "projects" => [ { "id" => "p1", "name" => "Finch Demo Production" } ] })
      run_cleanup
      expect(brain_spy).not_to have_received(:delete_project)
    end
  end

  # ---------------------------------------------------------------------------
  # Regression guard — format_project_name ↔ PROJECT_NAME_REGEX
  # ---------------------------------------------------------------------------
  describe "Demo::Bootstrap project name cross-cluster regression guard" do
    it "bootstrap-emitted project name matches the cleanup regex" do
      name = Demo::Bootstrap.format_project_name(Time.utc(2026, 4, 29, 12, 34, 56, 789_000))
      expect(name).to match(Demo::Bootstrap::PROJECT_NAME_REGEX)
      expect(name).to eq("Finch Demo 2026-04-29T12:34:56.789Z")
    end

    it "second-precision project name does NOT match the cleanup regex" do
      second_precision_name = "Finch Demo 2026-01-15T10:00:00Z"
      expect(Demo::Bootstrap::PROJECT_NAME_REGEX).not_to match(second_precision_name)
    end
  end

  # ---------------------------------------------------------------------------
  # demo:remint_token
  # ---------------------------------------------------------------------------
  describe "demo:remint_token" do
    let(:old_token) { "old-bearer-token" }
    let(:new_token) { "new-bearer-token" }

    let(:base_state) do
      {
        "project_id"    => "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee",
        "tenant_id"     => tenant.id,
        "client_id"     => "demo-client-id",
        "client_secret" => "demo-client-secret",
        "access_token"  => old_token,
        "expires_in"    => 3600,
        "bird_url"      => "http://localhost:3000"
      }
    end

    let(:template_content) do
      '{"mcpServers":{"finch":{"args":["{{BIRD_URL}}","{{PROJECT_ID}}","{{TENANT_ID}}",' \
        '"Authorization: Bearer {{ACCESS_TOKEN}}","{{NPX_PATH}}"]}}}'
    end

    before do
      fixture_dir.join("claude_desktop_config.json.template").write(template_content)
    end

    def write_state(overrides = {})
      state_path.write(JSON.pretty_generate(base_state.merge(overrides)) + "\n")
    end

    def run_remint
      Rake::Task["demo:remint_token"].execute
    end

    context "when state file is missing" do
      it "exits non-zero" do
        expect { run_remint }.to raise_error(SystemExit) do |e|
          expect(e.status).not_to eq(0)
        end
      end
    end

    context "when /oauth/token returns 401" do
      before do
        write_state
        stub_request(:post, "http://127.0.0.1:3000/oauth/token")
          .to_return(status: 401, body: '{"error":"invalid_client"}')
      end

      it "exits non-zero" do
        expect { run_remint }.to raise_error(SystemExit) do |e|
          expect(e.status).not_to eq(0)
        end
      end

      it "does not overwrite the state file" do
        original_mtime = File.mtime(state_path.to_s)
        expect { run_remint }.to raise_error(SystemExit)
        expect(File.mtime(state_path.to_s)).to be_within(0.01).of(original_mtime)
      end
    end

    context "when /oauth/token returns 503" do
      before do
        write_state
        stub_request(:post, "http://127.0.0.1:3000/oauth/token")
          .to_return(status: 503, body: "Service Unavailable")
      end

      it "exits non-zero" do
        expect { run_remint }.to raise_error(SystemExit) do |e|
          expect(e.status).not_to eq(0)
        end
      end
    end

    context "when token mint succeeds" do
      before do
        write_state
        stub_request(:post, "http://127.0.0.1:3000/oauth/token")
          .to_return(
            status:  200,
            headers: { "Content-Type" => "application/json" },
            body:    { access_token: new_token, token_type: "bearer", expires_in: 7200 }.to_json
          )
      end

      it "rewrites .last-bootstrap.json with the new access_token" do
        run_remint
        state = JSON.parse(state_path.read)
        expect(state["access_token"]).to eq(new_token)
        expect(state["expires_in"]).to eq(7200)
      end

      it "writes .last-bootstrap.json with mode 0600" do
        run_remint
        mode = File.stat(state_path.to_s).mode & 0o777
        expect(mode).to eq(0o600), "expected state file to be 0600, got #{mode.to_s(8)}"
      end

      it "substitutes the new token into the rendered config" do
        run_remint
        rendered_path = fixture_dir.join(".claude_desktop_config.rendered.json")
        expect(rendered_path).to exist
        content = rendered_path.read
        expect(content).to include(new_token)
        expect(content).not_to include(old_token)
        expect(content).not_to include("{{ACCESS_TOKEN}}")
      end

      it "writes the rendered config with mode 0600" do
        run_remint
        rendered_path = fixture_dir.join(".claude_desktop_config.rendered.json")
        mode = File.stat(rendered_path.to_s).mode & 0o777
        expect(mode).to eq(0o600), "expected rendered config to be 0600, got #{mode.to_s(8)}"
      end

      it "preserves the original client_secret in the state file" do
        run_remint
        state = JSON.parse(state_path.read)
        expect(state["client_secret"]).to eq("demo-client-secret")
      end
    end
  end
end
