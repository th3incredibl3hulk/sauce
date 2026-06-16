# frozen_string_literal: true

# Tabs::McpLogsFrameComponent — MCP logs panel.
#
# Unit-level coverage for behaviours the system spec doesn't exercise:
#   - Empty list → "No calls yet." empty state
#   - Error log → BADGE_ERROR ("Error") badge instead of BADGE_OK
#   - duration_ms nil → "—" placeholder (not "ms")
#   - created_at nil / unparseable → no exception, graceful fallback
#   - unavailable: true → inline alert instead of table
require "rails_helper"

RSpec.describe "Tabs::McpLogsFrameComponent", type: :unit do
  def render_frame(project_id: "proj-1", logs: [], unavailable: false)
    component = Tabs::McpLogsFrameComponent.new(
      project_id:  project_id,
      logs:        logs,
      unavailable: unavailable
    )
    controller = ApplicationController.new
    controller.request = ActionDispatch::TestRequest.create
    component.render_in(controller.view_context)
  end

  describe "unavailable branch" do
    subject(:doc) { Capybara::Node::Simple.new(render_frame(unavailable: true)) }

    it "renders an alert role with the unavailable copy" do
      expect(doc).to have_css('[role="alert"]', text: /MCP logs unavailable/i)
    end

    it "does NOT render the empty-state copy" do
      expect(doc).to have_no_text(/No calls yet/i)
    end

    it "does NOT render a logs table" do
      expect(doc).to have_no_css("table")
    end
  end

  describe "empty-list branch" do
    subject(:doc) { Capybara::Node::Simple.new(render_frame(logs: [])) }

    it "renders 'No calls yet.' headline" do
      expect(doc).to have_text("No calls yet.")
    end

    it "does NOT render a logs table" do
      expect(doc).to have_no_css("table")
    end
  end

  describe "log row rendering" do
    let(:base_log) do
      {
        "id"          => "log-1",
        "server_id"   => "explore",
        "tool_name"   => "search",
        "has_error"   => false,
        "duration_ms" => 42,
        "created_at"  => "2026-01-02T03:04:05Z"
      }
    end

    it "renders BADGE_OK ('OK') when has_error is false" do
      doc = Capybara::Node::Simple.new(render_frame(logs: [ base_log ]))
      within_tbody = doc.find("tbody")
      expect(within_tbody).to have_text("OK")
      expect(within_tbody).to have_no_text("Error")
    end

    it "renders BADGE_ERROR ('Error') when has_error is true" do
      log = base_log.merge("has_error" => true)
      doc = Capybara::Node::Simple.new(render_frame(logs: [ log ]))
      within_tbody = doc.find("tbody")
      expect(within_tbody).to have_text("Error")
      expect(within_tbody).to have_no_text("OK")
    end

    it "renders '<n>ms' when duration_ms is set" do
      doc = Capybara::Node::Simple.new(render_frame(logs: [ base_log ]))
      expect(doc.find("tbody")).to have_text("42ms")
    end

    it "renders '—' when duration_ms is nil" do
      log = base_log.merge("duration_ms" => nil)
      doc = Capybara::Node::Simple.new(render_frame(logs: [ log ]))
      expect(doc.find("tbody")).to have_text("—")
    end

    it "renders the formatted time '2 Jan 2026 03:04' for an ISO-8601 created_at" do
      doc = Capybara::Node::Simple.new(render_frame(logs: [ base_log ]))
      expect(doc.find("tbody")).to have_text(/2 Jan 2026 03:04/)
    end

    it "renders '—' (em-dash) when created_at is nil — does not raise" do
      log = base_log.merge("created_at" => nil)
      expect { render_frame(logs: [ log ]) }.not_to raise_error
      doc = Capybara::Node::Simple.new(render_frame(logs: [ log ]))
      expect(doc.find("tbody")).to have_text("—")
    end

    it "renders '—' (em-dash) when created_at is empty string" do
      log = base_log.merge("created_at" => "")
      doc = Capybara::Node::Simple.new(render_frame(logs: [ log ]))
      expect(doc.find("tbody")).to have_text("—")
    end

    it "falls back to the raw string when created_at is unparseable" do
      log = base_log.merge("created_at" => "garbage")
      doc = Capybara::Node::Simple.new(render_frame(logs: [ log ]))
      expect(doc.find("tbody")).to have_text("garbage")
    end

    # format_time today-branch: when created_at falls on today's UTC date, the
    # cell renders HH:MM only (no date component). When created_at is on a
    # different UTC date, the cell renders the full "%-d %b %Y %H:%M" format.
    # The component computes `today = Time.now.utc.to_date` internally.
    describe "format_time today-vs-other-date branch" do
      include ActiveSupport::Testing::TimeHelpers

      let(:frozen_now) { Time.utc(2026, 6, 15, 14, 30, 0) }

      around do |example|
        travel_to(frozen_now) { example.run }
      end

      it "renders HH:MM only (no date) when created_at is on today's UTC date" do
        # Same date as frozen_now (2026-06-15), different time of day.
        log = base_log.merge("created_at" => "2026-06-15T08:42:00Z")
        doc = Capybara::Node::Simple.new(render_frame(logs: [ log ]))
        # td containing the timestamp — pluck the cell text and pin its shape.
        cell_text = doc.find("tbody tr td:last-child").text.strip
        expect(cell_text).to match(/\A\d{2}:\d{2}\z/)
        expect(cell_text).to eq("08:42")
      end

      it "renders the full '%-d %b %Y %H:%M' format when created_at is on a past date" do
        # Different date from frozen_now — must NOT collapse to HH:MM.
        log = base_log.merge("created_at" => "2025-01-02T03:04:00Z")
        doc = Capybara::Node::Simple.new(render_frame(logs: [ log ]))
        cell_text = doc.find("tbody tr td:last-child").text.strip
        expect(cell_text).to eq("2 Jan 2025 03:04")
      end
    end
  end

  # ---------------------------------------------------------------------------
  # Clickable rows — right-pane navigation.
  #
  # Each log row becomes a link targeting turbo-frame#mcp-log-detail so the
  # right pane is populated when the row is clicked. The link points at the
  # new GET /projects/:project_id/mcp_logs/:id route.
  # ---------------------------------------------------------------------------
  describe "clickable rows (right-pane navigation)" do
    subject(:doc) do
      Capybara::Node::Simple.new(
        render_frame(project_id: project_id, logs: [ log_one, log_two ])
      )
    end

    let(:project_id) { "5e2ef45a-0000-0000-0000-0000000000a1" }
    let(:log_one) do
      {
        "id"          => "log-id-aaaa-1111",
        "server_id"   => "explore",
        "tool_name"   => "search_assets",
        "has_error"   => false,
        "duration_ms" => 42,
        "created_at"  => "2026-01-01T10:00:00Z"
      }
    end
    let(:log_two) do
      {
        "id"          => "log-id-bbbb-2222",
        "server_id"   => "admin",
        "tool_name"   => "list_assets",
        "has_error"   => true,
        "duration_ms" => 50,
        "created_at"  => "2026-01-01T11:00:00Z"
      }
    end


    it "renders one row per log (sanity)" do
      expect(doc.all("tbody tr", visible: :all).size).to eq(2)
    end

    it "renders a link with data-turbo-frame=\"mcp-log-detail\" for each log row" do
      links = doc.all('a[data-turbo-frame="mcp-log-detail"]', visible: :all)
      expect(links.size).to eq(2)
    end

    it "links each row to /projects/:project_id/mcp_logs/:id" do
      hrefs = doc.all('a[data-turbo-frame="mcp-log-detail"]', visible: :all).map { |a| a[:href] }
      expect(hrefs).to include("/projects/#{project_id}/mcp_logs/log-id-aaaa-1111")
      expect(hrefs).to include("/projects/#{project_id}/mcp_logs/log-id-bbbb-2222")
    end

    it "renders the tool_name text inside the row's link" do
      link = doc.find('a[data-turbo-frame="mcp-log-detail"][href$="log-id-aaaa-1111"]', visible: :all)
      expect(link.text).to include("search_assets")
    end

    it "the second link's text contains the second log's tool_name" do
      link = doc.find('a[data-turbo-frame="mcp-log-detail"][href$="log-id-bbbb-2222"]', visible: :all)
      expect(link.text).to include("list_assets")
    end
  end
end
