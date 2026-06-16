# frozen_string_literal: true

# Tabs::OverlaySchemaComponent — overlay schema visualization.
#
# Renders the container for an interactive ontology schema graph. The server
# side emits:
#   1. Root div with data-controller="overlay-schema" and Stimulus values
#      (nodes JSON, edges JSON) for the JS controller to consume.
#   2. Header — ontology name + optional version badge.
#   3. Graph canvas — empty div targeted by Stimulus for client-side rendering.
#   4. Detail panel — hidden initially, Stimulus reveals on node click.
#
# Entity type chips and edge rows are rendered CLIENT-SIDE by the Stimulus
# controller; this spec pins the server-side contract only.
require "rails_helper"

RSpec.describe "Tabs::OverlaySchemaComponent", type: :unit do
  def render_component(ontology:)
    component = Tabs::OverlaySchemaComponent.new(ontology: ontology)
    controller = ApplicationController.new
    controller.request = ActionDispatch::TestRequest.create
    component.render_in(controller.view_context)
  end

  let(:full_ontology) do
    {
      "name" => "solar-energy",
      "version" => "1.0",
      "entity_types" => [
        { "name" => "Panel" },
        { "name" => "Inverter" }
      ],
      "edge_types" => [
        { "name" => "powers", "from_types" => [ "Panel" ], "to_types" => [ "Inverter" ] }
      ]
    }
  end

  # ---------------------------------------------------------------------------
  # Constant existence
  # ---------------------------------------------------------------------------
  describe "the constant" do
    it "is defined" do
      expect(defined?(Tabs::OverlaySchemaComponent)).to eq("constant")
    end

    it "is a Class" do
      expect(Tabs::OverlaySchemaComponent).to be_a(Class)
    end
  end

  # ---------------------------------------------------------------------------
  # Root element — Stimulus controller wiring and serialized data values
  # ---------------------------------------------------------------------------
  describe "root element" do
    subject(:doc) { Capybara::Node::Simple.new(render_component(ontology: full_ontology)) }

    it "renders a div with data-controller='overlay-schema'" do
      expect(doc).to have_css('div[data-controller="overlay-schema"]', visible: :all)
    end

    it "serializes entity_types as JSON in data-overlay-schema-nodes-value" do
      root = doc.find('div[data-controller="overlay-schema"]', visible: :all)
      raw = root["data-overlay-schema-nodes-value"]
      expect(raw).not_to be_nil
      parsed = JSON.parse(raw)
      expect(parsed).to be_an(Array)
      expect(parsed.size).to eq(2)
      expect(parsed.map { |e| e["name"] }).to contain_exactly("Panel", "Inverter")
    end

    it "serializes edge_types as JSON in data-overlay-schema-edges-value" do
      root = doc.find('div[data-controller="overlay-schema"]', visible: :all)
      raw = root["data-overlay-schema-edges-value"]
      expect(raw).not_to be_nil
      parsed = JSON.parse(raw)
      expect(parsed).to be_an(Array)
      expect(parsed.size).to eq(1)
      expect(parsed.first["name"]).to eq("powers")
      expect(parsed.first["from_types"]).to eq([ "Panel" ])
      expect(parsed.first["to_types"]).to eq([ "Inverter" ])
    end

    it "serializes an empty array for nodes when entity_types is absent" do
      html = render_component(ontology: { "name" => "no-types" })
      doc_no_types = Capybara::Node::Simple.new(html)
      root = doc_no_types.find('div[data-controller="overlay-schema"]', visible: :all)
      parsed = JSON.parse(root["data-overlay-schema-nodes-value"])
      expect(parsed).to eq([])
    end

    it "serializes an empty array for edges when edge_types is absent" do
      html = render_component(ontology: { "name" => "no-edges" })
      doc_no_edges = Capybara::Node::Simple.new(html)
      root = doc_no_edges.find('div[data-controller="overlay-schema"]', visible: :all)
      parsed = JSON.parse(root["data-overlay-schema-edges-value"])
      expect(parsed).to eq([])
    end

    it "applies the py-6 class to the root div" do
      root = doc.find('div[data-controller="overlay-schema"]', visible: :all)
      expect(root[:class]).to include("py-6")
    end
  end

  # ---------------------------------------------------------------------------
  # Header — ontology name and optional version badge
  # ---------------------------------------------------------------------------
  describe "header" do
    it "renders the ontology name in an h2 element" do
      doc = Capybara::Node::Simple.new(render_component(ontology: full_ontology))
      expect(doc).to have_css("h2", text: "solar-energy", visible: :all)
    end

    it "renders the version badge as 'v1.0' when version is present" do
      doc = Capybara::Node::Simple.new(render_component(ontology: full_ontology))
      expect(doc).to have_text("v1.0")
    end

    it "renders the version badge in a span element separate from the h2" do
      doc = Capybara::Node::Simple.new(render_component(ontology: full_ontology))
      span = doc.find("span", text: "v1.0", visible: :all)
      expect(span.tag_name).to eq("span")
    end

    it "does not include the version text inside the h2 element" do
      doc = Capybara::Node::Simple.new(render_component(ontology: full_ontology))
      h2 = doc.find("h2", visible: :all)
      expect(h2.text).not_to include("v1.0")
    end

    it "omits the version badge when version key is absent" do
      ontology = { "name" => "no-version", "entity_types" => [], "edge_types" => [] }
      doc = Capybara::Node::Simple.new(render_component(ontology: ontology))
      expect(doc).to have_css("h2", text: "no-version", visible: :all)
      expect(doc).not_to have_css("span", text: /\Av/, visible: :all)
    end

    it "omits the version badge when version is an empty string" do
      ontology = { "name" => "empty-ver", "version" => "", "entity_types" => [], "edge_types" => [] }
      doc = Capybara::Node::Simple.new(render_component(ontology: ontology))
      # Should not contain any span with version-like content
      all_spans = doc.all("span", visible: :all).map(&:text)
      expect(all_spans).not_to include(a_string_matching(/\Av/))
    end

    it "renders the name with the HEADER_NAME class for styling" do
      doc = Capybara::Node::Simple.new(render_component(ontology: full_ontology))
      h2 = doc.find("h2", visible: :all)
      expect(h2[:class]).to include("text-2xl")
      expect(h2[:class]).to include("font-bold")
    end
  end

  # ---------------------------------------------------------------------------
  # Graph canvas — empty container for Stimulus-driven client-side rendering
  # ---------------------------------------------------------------------------
  describe "graph canvas" do
    subject(:doc) { Capybara::Node::Simple.new(render_component(ontology: full_ontology)) }

    it "renders a canvas target div with data-overlay-schema-target='canvas'" do
      expect(doc).to have_css('[data-overlay-schema-target="canvas"]', visible: :all)
    end

    it "sets a fixed height on the canvas (480px)" do
      canvas = doc.find('[data-overlay-schema-target="canvas"]', visible: :all)
      expect(canvas[:style]).to include("height: 480px")
    end

    it "the canvas div is empty (entity types and edges are rendered client-side by Stimulus)" do
      canvas = doc.find('[data-overlay-schema-target="canvas"]', visible: :all)
      expect(canvas.text.strip).to eq("")
    end

    it "applies a border and rounded styling to the canvas" do
      canvas = doc.find('[data-overlay-schema-target="canvas"]', visible: :all)
      expect(canvas[:class]).to include("rounded")
      expect(canvas[:class]).to include("overflow-hidden")
    end
  end

  # ---------------------------------------------------------------------------
  # Detail panel — hidden initially, targeted by Stimulus
  # ---------------------------------------------------------------------------
  describe "detail panel" do
    subject(:doc) { Capybara::Node::Simple.new(render_component(ontology: full_ontology)) }

    it "renders a detail panel with data-overlay-schema-target='detail'" do
      expect(doc).to have_css('[data-overlay-schema-target="detail"]', visible: :all)
    end

    it "the detail panel has the 'hidden' class (initially hidden)" do
      panel = doc.find('[data-overlay-schema-target="detail"]', visible: :all)
      expect(panel[:class]).to match(/\bhidden\b/)
    end

    it "renders a detailName target inside the detail panel (h3)" do
      panel = doc.find('[data-overlay-schema-target="detail"]', visible: :all)
      name_el = panel.find('[data-overlay-schema-target="detailName"]', visible: :all)
      expect(name_el.tag_name).to eq("h3")
    end

    it "the detailName target starts empty" do
      name_el = doc.find('[data-overlay-schema-target="detailName"]', visible: :all)
      expect(name_el.text.strip).to eq("")
    end

    it "renders a detailDef target inside the detail panel (p)" do
      panel = doc.find('[data-overlay-schema-target="detail"]', visible: :all)
      def_el = panel.find('[data-overlay-schema-target="detailDef"]', visible: :all)
      expect(def_el.tag_name).to eq("p")
    end

    it "the detailDef target starts empty" do
      def_el = doc.find('[data-overlay-schema-target="detailDef"]', visible: :all)
      expect(def_el.text.strip).to eq("")
    end

    it "renders a detailEdges target inside the detail panel" do
      expect(doc).to have_css('[data-overlay-schema-target="detailEdges"]', visible: :all)
    end

    it "renders a deselect button with click->overlay-schema#deselect action" do
      panel = doc.find('[data-overlay-schema-target="detail"]', visible: :all)
      button = panel.find('button', visible: :all)
      expect(button["data-action"]).to include("click->overlay-schema#deselect")
    end

    it "the deselect button is a <button type='button'> (does not submit forms)" do
      panel = doc.find('[data-overlay-schema-target="detail"]', visible: :all)
      button = panel.find('button', visible: :all)
      expect(button["type"]).to eq("button")
    end

    it "renders the 'Connected via' label inside the detail panel" do
      panel = doc.find('[data-overlay-schema-target="detail"]', visible: :all)
      expect(panel).to have_text("Connected via")
    end

    it "renders the detail panel with a top border separator" do
      panel = doc.find('[data-overlay-schema-target="detail"]', visible: :all)
      expect(panel[:class]).to include("border-t")
    end
  end

  # ---------------------------------------------------------------------------
  # Empty ontology — ontology: {} or ontology: nil renders without error
  # ---------------------------------------------------------------------------
  describe "empty ontology" do
    it "renders without error when ontology is an empty hash" do
      expect { render_component(ontology: {}) }.not_to raise_error
    end

    it "renders without error when ontology is nil" do
      expect { render_component(ontology: nil) }.not_to raise_error
    end

    it "renders the root div with data-controller when ontology is empty hash" do
      doc = Capybara::Node::Simple.new(render_component(ontology: {}))
      expect(doc).to have_css('div[data-controller="overlay-schema"]', visible: :all)
    end

    it "renders the root div with data-controller when ontology is nil" do
      doc = Capybara::Node::Simple.new(render_component(ontology: nil))
      expect(doc).to have_css('div[data-controller="overlay-schema"]', visible: :all)
    end

    it "serializes empty nodes array when ontology is empty hash" do
      doc = Capybara::Node::Simple.new(render_component(ontology: {}))
      root = doc.find('div[data-controller="overlay-schema"]', visible: :all)
      parsed = JSON.parse(root["data-overlay-schema-nodes-value"])
      expect(parsed).to eq([])
    end

    it "serializes empty edges array when ontology is empty hash" do
      doc = Capybara::Node::Simple.new(render_component(ontology: {}))
      root = doc.find('div[data-controller="overlay-schema"]', visible: :all)
      parsed = JSON.parse(root["data-overlay-schema-edges-value"])
      expect(parsed).to eq([])
    end

    it "serializes empty nodes array when ontology is nil" do
      doc = Capybara::Node::Simple.new(render_component(ontology: nil))
      root = doc.find('div[data-controller="overlay-schema"]', visible: :all)
      parsed = JSON.parse(root["data-overlay-schema-nodes-value"])
      expect(parsed).to eq([])
    end

    it "serializes empty edges array when ontology is nil" do
      doc = Capybara::Node::Simple.new(render_component(ontology: nil))
      root = doc.find('div[data-controller="overlay-schema"]', visible: :all)
      parsed = JSON.parse(root["data-overlay-schema-edges-value"])
      expect(parsed).to eq([])
    end

    it "still renders the canvas target when ontology is empty hash" do
      doc = Capybara::Node::Simple.new(render_component(ontology: {}))
      expect(doc).to have_css('[data-overlay-schema-target="canvas"]', visible: :all)
    end

    it "still renders the detail panel (hidden) when ontology is empty hash" do
      doc = Capybara::Node::Simple.new(render_component(ontology: {}))
      panel = doc.find('[data-overlay-schema-target="detail"]', visible: :all)
      expect(panel[:class]).to match(/\bhidden\b/)
    end

    it "renders the header with an empty/blank name when ontology has no name key" do
      doc = Capybara::Node::Simple.new(render_component(ontology: {}))
      h2 = doc.find("h2", visible: :all)
      expect(h2.text.strip).to eq("")
    end

    it "does not render a version badge when ontology is empty hash" do
      doc = Capybara::Node::Simple.new(render_component(ontology: {}))
      all_spans = doc.all("span", visible: :all).map(&:text)
      expect(all_spans).not_to include(a_string_matching(/\Av/))
    end
  end

  # ---------------------------------------------------------------------------
  # Stimulus value serialization — mutation guards
  #
  # The nodes and edges JSON values are the sole server-to-client data bridge.
  # These specs pin exact serialization so a refactor that drops a field or
  # changes the shape breaks loudly.
  # ---------------------------------------------------------------------------
  describe "Stimulus value serialization — mutation guards" do
    it "preserves the full entity type hash shape in nodes value (not just name strings)" do
      ontology = {
        "name" => "rich",
        "entity_types" => [ { "name" => "Widget", "description" => "A widget" } ],
        "edge_types" => []
      }
      doc = Capybara::Node::Simple.new(render_component(ontology: ontology))
      root = doc.find('div[data-controller="overlay-schema"]', visible: :all)
      parsed = JSON.parse(root["data-overlay-schema-nodes-value"])
      expect(parsed.first).to eq({ "name" => "Widget", "description" => "A widget" })
    end

    it "preserves the full edge type hash shape in edges value" do
      ontology = {
        "name" => "rich",
        "entity_types" => [],
        "edge_types" => [ { "name" => "owns", "from_types" => [ "A" ], "to_types" => [ "B" ], "extra" => "data" } ]
      }
      doc = Capybara::Node::Simple.new(render_component(ontology: ontology))
      root = doc.find('div[data-controller="overlay-schema"]', visible: :all)
      parsed = JSON.parse(root["data-overlay-schema-edges-value"])
      expect(parsed.first).to eq({ "name" => "owns", "from_types" => [ "A" ], "to_types" => [ "B" ], "extra" => "data" })
    end

    it "serializes multiple entity types in order" do
      ontology = {
        "name" => "ordered",
        "entity_types" => [ { "name" => "Alpha" }, { "name" => "Beta" }, { "name" => "Gamma" } ],
        "edge_types" => []
      }
      doc = Capybara::Node::Simple.new(render_component(ontology: ontology))
      root = doc.find('div[data-controller="overlay-schema"]', visible: :all)
      parsed = JSON.parse(root["data-overlay-schema-nodes-value"])
      expect(parsed.map { |e| e["name"] }).to eq([ "Alpha", "Beta", "Gamma" ])
    end

    it "serializes multiple edge types in order" do
      ontology = {
        "name" => "ordered",
        "entity_types" => [],
        "edge_types" => [
          { "name" => "first", "from_types" => [], "to_types" => [] },
          { "name" => "second", "from_types" => [], "to_types" => [] }
        ]
      }
      doc = Capybara::Node::Simple.new(render_component(ontology: ontology))
      root = doc.find('div[data-controller="overlay-schema"]', visible: :all)
      parsed = JSON.parse(root["data-overlay-schema-edges-value"])
      expect(parsed.map { |e| e["name"] }).to eq([ "first", "second" ])
    end
  end

  # ---------------------------------------------------------------------------
  # DOM structure order — header, then canvas, then detail panel
  # ---------------------------------------------------------------------------
  describe "DOM structure order" do
    it "renders header before canvas in HTML order" do
      html = render_component(ontology: full_ontology)
      h2_pos = html.index("<h2")
      canvas_pos = html.index('data-overlay-schema-target="canvas"')
      expect(h2_pos).not_to be_nil
      expect(canvas_pos).not_to be_nil
      expect(h2_pos).to be < canvas_pos
    end

    it "renders canvas before detail panel in HTML order" do
      html = render_component(ontology: full_ontology)
      canvas_pos = html.index('data-overlay-schema-target="canvas"')
      detail_pos = html.index('data-overlay-schema-target="detail"')
      expect(canvas_pos).not_to be_nil
      expect(detail_pos).not_to be_nil
      expect(canvas_pos).to be < detail_pos
    end
  end
end
