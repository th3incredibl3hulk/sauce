# frozen_string_literal: true

# Tabs::McpLogDetailFrameComponent — MCP log detail right-pane.
#
# Pattern mirrors Tabs::SearchResultsFrameComponent: a thin frame wrapper
# (this component) that owns the <turbo-frame id="mcp-log-detail"> shell
# and delegates content to Tabs::McpLogDetailComponent.
#
# Cases covered:
#   - turbo_frame#mcp-log-detail wraps the content
#   - tool_name renders prominently
#   - input JSON renders inside a <pre>
#   - output JSON renders inside a <pre> when present
#   - output <pre> is OMITTED when output is nil
#   - error string renders when has_error is true
#   - unavailable: true renders the alert state (no detail body, no <pre>)
#   - log: nil with unavailable: true does not raise
require "rails_helper"

RSpec.describe "Tabs::McpLogDetailFrameComponent", type: :unit do
  def render_frame(project_id: "proj-1", log: nil, unavailable: false)
    component = Tabs::McpLogDetailFrameComponent.new(
      project_id:  project_id,
      log:         log,
      unavailable: unavailable
    )
    controller = ApplicationController.new
    controller.request = ActionDispatch::TestRequest.create
    component.render_in(controller.view_context)
  end

  let(:base_log) do
    {
      "id"          => "11111111-2222-3333-4444-555555555555",
      "project_id"  => "proj-1",
      "server_id"   => "explore",
      "tool_name"   => "search_assets",
      "principal"   => nil,
      "duration_ms" => 142,
      "input"       => { "query" => "test" },
      "output"      => { "results" => [] },
      "output_size" => 1024,
      "has_error"   => false,
      "error"       => nil,
      "created_at"  => "2026-01-01T12:00:00Z"
    }
  end

  describe "frame wrapper" do
    subject(:doc) { Capybara::Node::Simple.new(render_frame(log: base_log)) }

    it "wraps the body in a <turbo-frame id=\"mcp-log-detail\">" do
      expect(doc).to have_css('turbo-frame#mcp-log-detail', visible: :all)
    end

    it "renders exactly ONE turbo-frame#mcp-log-detail (no nesting)" do
      expect(doc.all('turbo-frame#mcp-log-detail', visible: :all).size).to eq(1)
    end
  end

  describe "happy path — log with input + output" do
    subject(:doc) { Capybara::Node::Simple.new(render_frame(log: base_log)) }

    it "renders the tool_name 'search_assets' as visible text" do
      expect(doc).to have_text("search_assets")
    end

    it "renders the server_id 'explore' as visible text" do
      expect(doc).to have_text("explore")
    end

    it "renders the input JSON inside a <pre> element" do
      pres = doc.all("pre", visible: :all)
      pre_texts = pres.map(&:text).join("\n")
      expect(pre_texts).to include("query")
      expect(pre_texts).to include("test")
    end

    it "renders the output JSON inside a <pre> element when output is present" do
      pres = doc.all("pre", visible: :all)
      pre_texts = pres.map(&:text).join("\n")
      expect(pre_texts).to include("results")
    end

    it "renders exactly TWO <pre> blocks (one for input, one for output)" do
      expect(doc.all("pre", visible: :all).size).to eq(2)
    end

    it "renders the duration_ms (142ms) as visible text" do
      expect(doc.text).to match(/142\s*ms|142/)
    end

    it "does NOT render an error message when has_error is false" do
      expect(doc).not_to have_css('[role="alert"]', visible: :all)
    end
  end

  describe "log with output: nil — output <pre> is omitted" do
    subject(:doc) { Capybara::Node::Simple.new(render_frame(log: base_log.merge("output" => nil))) }

    it "still renders the input <pre>" do
      pres = doc.all("pre", visible: :all)
      pre_texts = pres.map(&:text).join("\n")
      expect(pre_texts).to include("query")
    end

    it "renders exactly ONE <pre> block (input only)" do
      expect(doc.all("pre", visible: :all).size).to eq(1)
    end
  end

  describe "log with has_error: true" do
    subject(:doc) do
      errored = base_log.merge(
        "has_error" => true,
        "error"     => "tool execution failed: timeout",
        "output"    => nil
      )
      Capybara::Node::Simple.new(render_frame(log: errored))
    end

    it "renders the error string as visible text" do
      expect(doc).to have_text("tool execution failed: timeout")
    end
  end

  # Defensive guard: has_error: true but error is empty string. The component
  # must NOT render an empty alert box. Locks the
  # `has_error && !error.to_s.empty?` guard against an "drop the empty? check"
  # mutation that would render a blank alert.
  describe "log with has_error: true but error is empty string" do
    subject(:doc) do
      blank_error = base_log.merge(
        "has_error" => true,
        "error"     => "",
        "output"    => nil
      )
      Capybara::Node::Simple.new(render_frame(log: blank_error))
    end

    it "does NOT render an alert (empty error string is treated as no error)" do
      expect(doc).not_to have_css('[role="alert"]', visible: :all)
    end
  end

  # Defensive guard: has_error: false but error is a stale string. The
  # component must NOT render an alert because the authoritative flag is
  # has_error. Locks the `&&` against a swap-to-`||` mutation that would
  # surface stale error text whenever the field was non-empty.
  describe "log with has_error: false but error is non-empty (stale field)" do
    subject(:doc) do
      stale = base_log.merge(
        "has_error" => false,
        "error"     => "stale message from a previous failure",
        "output"    => nil
      )
      Capybara::Node::Simple.new(render_frame(log: stale))
    end

    it "does NOT render an alert when has_error is false (regardless of error contents)" do
      expect(doc).not_to have_css('[role="alert"]', visible: :all)
    end

    it "does NOT render the stale error string anywhere" do
      expect(doc).not_to have_text("stale message from a previous failure")
    end
  end

  describe "unavailable: true" do
    subject(:doc) { Capybara::Node::Simple.new(render_frame(log: nil, unavailable: true)) }

    it "still renders the turbo-frame#mcp-log-detail wrapper" do
      expect(doc).to have_css('turbo-frame#mcp-log-detail', visible: :all)
    end

    it "renders an unavailable alert (role=alert)" do
      expect(doc).to have_css('[role="alert"]', visible: :all)
    end

    it "does NOT render any <pre> blocks (no log body to format)" do
      expect(doc.all("pre", visible: :all)).to be_empty
    end

    it "does NOT raise when log is nil" do
      expect { render_frame(log: nil, unavailable: true) }.not_to raise_error
    end
  end

  describe "XSS safety — JSON content in <pre> is HTML-escaped" do
    subject(:html) { render_frame(log: xss_log) }

    let(:xss_log) do
      {
        "id"          => "00000000-0000-0000-0000-000000000001",
        "project_id"  => "proj-1",
        "server_id"   => "explore",
        "tool_name"   => "search_assets",
        "principal"   => nil,
        "duration_ms" => 10,
        "input"       => { "q" => "<script>alert(1)</script>" },
        "output"      => { "html" => "<img src=x onerror=alert(1)>" },
        "output_size" => 42,
        "has_error"   => false,
        "error"       => nil,
        "created_at"  => "2026-01-01T00:00:00Z"
      }
    end

    it "does not render a literal <script> tag in the output" do
      expect(html).not_to include("<script>")
    end

    it "does not render a literal <img> tag in the output" do
      expect(html).not_to include("<img")
    end

    it "HTML-escapes the angle brackets (renders &lt; and &gt;)" do
      expect(html).to include("&lt;script&gt;")
    end

    # Finding 66: the original XSS spec only asserted <script> is escaped, but
    # the same JSON payload contains an <img onerror=...> attack. Pin that the
    # raw attack string with literal angle brackets does NOT survive in the
    # output — the surrounding `<` and `>` MUST be HTML-escaped so the browser
    # cannot parse it as a real <img> element. (The onerror= substring itself
    # is harmless once the tag is neutralized.)
    it "does not render the raw <img ... onerror=alert(1)> attack string verbatim" do
      expect(html).not_to include("<img src=x onerror=alert(1)>")
    end

    it "renders the <img onerror=...> payload only in HTML-escaped form (angle brackets neutralized)" do
      # The escaped form proves the renderer ran the value through HTML
      # escaping; without it, the <img> would be a parseable tag in the DOM.
      expect(html).to include("&lt;img src=x onerror=alert(1)&gt;")
    end
  end
end
