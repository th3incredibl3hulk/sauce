# frozen_string_literal: true

# Tabs::OverlaysPanelComponent
#
# Renders the contents of the Overlays tab on the project detail page.
# Caller (ProjectShowView) is responsible for fetching ontologies from Brain
# and passing the result down. The panel itself is a pure view: it does NOT
# call BrainClient directly.
#
# Render modes:
#   1. unavailable: true                              -> inline alert
#   2. ontologies: []                                 -> "No overlays available." empty state
#   3. ontologies non-empty                           -> overlay cards with status/actions
#
# This spec pins the contract between ProjectShowView and the panel.
require "rails_helper"

RSpec.describe "Tabs::OverlaysPanelComponent", type: :unit do
  let(:project) { { "id" => "proj-1", "name" => "Test Project" } }

  def render_panel(
    active: true,
    project: self.project,
    ontologies: [],
    unavailable: false,
    applied_overlays: Set.new,
    active_overlays: Set.new
  )
    component = Tabs::OverlaysPanelComponent.new(
      active:            active,
      project:           project,
      ontologies:        ontologies,
      unavailable:       unavailable,
      applied_overlays:  applied_overlays,
      active_overlays:   active_overlays
    )
    controller = ApplicationController.new
    controller.request = ActionDispatch::TestRequest.create
    component.render_in(controller.view_context)
  end

  # ---------------------------------------------------------------------------
  # Constant definition
  # ---------------------------------------------------------------------------
  describe "the constant" do
    it "is defined" do
      expect(defined?(Tabs::OverlaysPanelComponent)).to eq("constant")
    end

    it "is a Class" do
      expect(Tabs::OverlaysPanelComponent).to be_a(Class)
    end
  end

  # ---------------------------------------------------------------------------
  # Panel root element
  # ---------------------------------------------------------------------------
  describe "panel root element" do
    subject(:doc) { Capybara::Node::Simple.new(render_panel) }

    it "renders a <section> with role=tabpanel" do
      expect(doc).to have_css('section[role="tabpanel"]', visible: :all)
    end

    it "tags itself as the overlays panel via data-tab-panel" do
      expect(doc).to have_css('[role="tabpanel"][data-tab-panel="overlays"]', visible: :all)
    end
  end

  # ---------------------------------------------------------------------------
  # Active flag — controls hidden class
  # ---------------------------------------------------------------------------
  describe "active flag" do
    it "renders without the 'hidden' class when active: true" do
      doc = Capybara::Node::Simple.new(render_panel(active: true))
      panel = doc.find('[role="tabpanel"][data-tab-panel="overlays"]', visible: :all)
      expect(panel[:class]).not_to match(/\bhidden\b/)
    end

    it "renders with the 'hidden' class when active: false" do
      doc = Capybara::Node::Simple.new(render_panel(active: false))
      panel = doc.find('[role="tabpanel"][data-tab-panel="overlays"]', visible: :all)
      expect(panel[:class]).to match(/\bhidden\b/)
    end
  end

  # ---------------------------------------------------------------------------
  # Unavailable state — Brain failed or ontologies endpoint unreachable
  # ---------------------------------------------------------------------------
  describe "unavailable state -- when unavailable: true" do
    subject(:doc) { Capybara::Node::Simple.new(render_panel(unavailable: true)) }

    it "renders the inline alert text 'Ontologies unavailable'" do
      expect(doc).to have_text("Ontologies unavailable")
    end

    it "renders the alert with role=alert (a11y)" do
      expect(doc).to have_css('[role="alert"]', visible: :all)
    end

    it "does NOT render the empty-state headline" do
      expect(doc).not_to have_text("No overlays available.")
    end

    it "does NOT render any overlay cards" do
      # No card elements should exist; cards use the CARD/CARD_APPLIED classes
      # but we assert on the absence of any overlay name rendering.
      expect(doc).not_to have_css("form", visible: :all)
    end
  end

  # ---------------------------------------------------------------------------
  # Empty state -- ontologies is []
  # ---------------------------------------------------------------------------
  describe "empty state -- when ontologies is []" do
    subject(:doc) { Capybara::Node::Simple.new(render_panel(ontologies: [])) }

    it "renders the headline 'No ontologies available.'" do
      expect(doc).to have_text("No ontologies available.")
    end

    it "renders the subline about maps" do
      expect(doc).to have_text("Ontologies define entity types and relationships.")
    end

    it "does not render the unavailable alert" do
      expect(doc).not_to have_css('[role="alert"]', visible: :all)
    end

    it "does not render any overlay cards or action forms" do
      expect(doc).not_to have_css("form", visible: :all)
    end
  end

  # ---------------------------------------------------------------------------
  # Overlay card rendering — populated ontologies
  # ---------------------------------------------------------------------------
  describe "overlay card rendering" do
    subject(:doc) { Capybara::Node::Simple.new(render_panel(ontologies: ontologies)) }

    let(:ontologies) do
      [
        {
          "name" => "solar-energy",
          "version" => "1.0",
          "entity_types" => [ { "name" => "Panel" }, { "name" => "Inverter" } ],
          "edge_types" => [ { "name" => "powers", "from_types" => [ "Panel" ], "to_types" => [ "Inverter" ] } ]
        },
        {
          "name" => "wind-farm",
          "version" => "2.3",
          "entity_types" => [ { "name" => "Turbine" }, { "name" => "Grid" }, { "name" => "Blade" } ],
          "edge_types" => [
            { "name" => "feeds", "from_types" => [ "Turbine" ], "to_types" => [ "Grid" ] },
            { "name" => "has_part", "from_types" => [ "Turbine" ], "to_types" => [ "Blade" ] }
          ]
        }
      ]
    end


    it "renders the name of each ontology" do
      expect(doc).to have_text("solar-energy")
      expect(doc).to have_text("wind-farm")
    end

    it "does not render the empty-state headline" do
      expect(doc).not_to have_text("No overlays available.")
    end

    it "does not render the unavailable alert" do
      expect(doc).not_to have_css('[role="alert"]', visible: :all)
    end

    it "renders numeric counts for entity types and edge types" do
      html = render_panel(ontologies: ontologies)
      expect(html).to include("2").and include("1").and include("3")
    end

    it "renders 'entities' label text in the card metadata" do
      expect(doc).to have_text("entities")
    end

    it "renders 'relations' label text in the card metadata" do
      expect(doc).to have_text("relations")
    end

    it "renders links to project_path with overlay parameter for each ontology" do
      anchors = doc.all("a", visible: :all).map { |a| a[:href].to_s }
      solar_link = anchors.find { |h| h.include?("overlay=solar-energy") }
      wind_link = anchors.find { |h| h.include?("overlay=wind-farm") }
      expect(solar_link).not_to be_nil, "expected a link with overlay=solar-energy in href"
      expect(wind_link).not_to be_nil, "expected a link with overlay=wind-farm in href"
    end

    it "renders links targeting the overlay-schema turbo frame" do
      anchors = doc.all("a", visible: :all)
      overlay_anchors = anchors.select { |a| a[:href].to_s.include?("overlay=") }
      expect(overlay_anchors).not_to be_empty
      overlay_anchors.each do |a|
        expect(a["data-turbo-frame"]).to eq("overlay-schema"),
          "expected anchor to target turbo frame 'overlay-schema', got #{a['data-turbo-frame'].inspect}"
      end
    end
  end

  # ---------------------------------------------------------------------------
  # Version badge
  # ---------------------------------------------------------------------------
  describe "version display" do
    it "renders v{version} badge when ontology has a version" do
      ontology_with_version = {
        "name" => "versioned-overlay",
        "version" => "1.0",
        "entity_types" => [ { "name" => "Thing" } ],
        "edge_types" => []
      }
      doc = Capybara::Node::Simple.new(render_panel(ontologies: [ ontology_with_version ]))
      expect(doc).to have_text("v1.0")
    end

    it "does NOT render a version badge when ontology has no version key" do
      ontology_no_version = {
        "name" => "no-version-overlay",
        "entity_types" => [ { "name" => "Thing" } ],
        "edge_types" => []
      }
      html = render_panel(ontologies: [ ontology_no_version ])
      # Should not contain any "v" badge text that looks like a version
      expect(html).not_to match(/v<\/span>/)
      # More specifically: the CARD_VER span should not appear with empty content
      doc = Capybara::Node::Simple.new(html)
      expect(doc).not_to have_text(/\bv\b/)
    end

    it "does NOT render a version badge when version is empty string" do
      ontology_empty_version = {
        "name" => "empty-version-overlay",
        "version" => "",
        "entity_types" => [ { "name" => "Thing" } ],
        "edge_types" => []
      }
      html = render_panel(ontologies: [ ontology_empty_version ])
      doc = Capybara::Node::Simple.new(html)
      # No "v" followed by nothing meaningful
      expect(doc).not_to have_text(/\bv\s*$/)
    end
  end

  # ---------------------------------------------------------------------------
  # Status states — active, applied, not applied
  # ---------------------------------------------------------------------------
  describe "status: active overlay (in applied_overlays AND active_overlays)" do
    subject(:doc) do
      Capybara::Node::Simple.new(
        render_panel(
          ontologies: [ ontology ],
          applied_overlays: Set.new([ "active-overlay" ]),
          active_overlays: Set.new([ "active-overlay" ])
        )
      )
    end

    let(:ontology) do
      {
        "name" => "active-overlay",
        "version" => "1.0",
        "entity_types" => [ { "name" => "Entity" } ],
        "edge_types" => []
      }
    end


    it "renders the 'Active' status label" do
      expect(doc).to have_text("Active")
    end

    it "does NOT render 'Applied' or 'Not applied' label" do
      # The word "Active" contains "Active" but not "Applied" or "Not applied"
      labels = doc.all("span", visible: :all).map(&:text).map(&:strip)
      expect(labels).not_to include("Applied")
      expect(labels).not_to include("Not applied")
    end

    it "renders a green status dot (bg-green-500 class)" do
      expect(doc).to have_css(".bg-green-500", visible: :all)
    end

    it "renders a 'Deactivate' button" do
      expect(doc).to have_css("button", text: "Deactivate", visible: :all)
    end

    it "does NOT render an 'Activate' button" do
      expect(doc).not_to have_css("button", text: "Activate", visible: :all)
    end

    it "does NOT render an 'Apply' button" do
      expect(doc).not_to have_css("button", text: "Apply", visible: :all)
    end

    it "submits the Deactivate form to the toggle_overlay path via POST" do
      form = doc.find("form", visible: :all)
      expect(form["action"]).to include("toggle_overlay")
      expect(form["action"]).to include("overlay=active-overlay")
      expect(form["method"].to_s.downcase).to eq("post")
    end

    it "renders the card with the applied card styling (border-green-500)" do
      # The active card uses CARD_APPLIED which includes border-green-500/25
      html = render_panel(
        ontologies: [ ontology ],
        applied_overlays: Set.new([ "active-overlay" ]),
        active_overlays: Set.new([ "active-overlay" ])
      )
      expect(html).to include("border-green-500")
    end
  end

  describe "status: applied but not active overlay (in applied_overlays, NOT in active_overlays)" do
    subject(:doc) do
      Capybara::Node::Simple.new(
        render_panel(
          ontologies: [ ontology ],
          applied_overlays: Set.new([ "applied-overlay" ]),
          active_overlays: Set.new
        )
      )
    end

    let(:ontology) do
      {
        "name" => "applied-overlay",
        "version" => "1.0",
        "entity_types" => [ { "name" => "Entity" } ],
        "edge_types" => []
      }
    end


    it "renders the 'Applied' status label" do
      expect(doc).to have_text("Applied")
    end

    it "does NOT render 'Active' as a status label (mutation guard: 'Applied' != 'Active')" do
      # We need to check that no span has exactly "Active" text
      labels = doc.all("span", visible: :all).map(&:text).map(&:strip)
      expect(labels).not_to include("Active")
    end

    it "does NOT render 'Not applied' label" do
      labels = doc.all("span", visible: :all).map(&:text).map(&:strip)
      expect(labels).not_to include("Not applied")
    end

    it "renders a gray status dot (bg-foreground/15 class, NOT green)" do
      expect(doc).not_to have_css(".bg-green-500", visible: :all)
      html = render_panel(
        ontologies: [ ontology ],
        applied_overlays: Set.new([ "applied-overlay" ]),
        active_overlays: Set.new
      )
      expect(html).to include("bg-foreground/15")
    end

    it "renders an 'Activate' button" do
      expect(doc).to have_css("button", text: "Activate", visible: :all)
    end

    it "does NOT render a 'Deactivate' button" do
      expect(doc).not_to have_css("button", text: "Deactivate", visible: :all)
    end

    it "does NOT render an 'Apply' button" do
      expect(doc).not_to have_css("button", text: "Apply", visible: :all)
    end

    it "submits the Activate form to the toggle_overlay path via POST" do
      form = doc.find("form", visible: :all)
      expect(form["action"]).to include("toggle_overlay")
      expect(form["action"]).to include("overlay=applied-overlay")
      expect(form["method"].to_s.downcase).to eq("post")
    end
  end

  describe "status: not applied overlay (NOT in applied_overlays, has entity_types)" do
    subject(:doc) do
      Capybara::Node::Simple.new(
        render_panel(
          ontologies: [ ontology ],
          applied_overlays: Set.new,
          active_overlays: Set.new
        )
      )
    end

    let(:ontology) do
      {
        "name" => "fresh-overlay",
        "version" => "1.0",
        "entity_types" => [ { "name" => "Entity" } ],
        "edge_types" => []
      }
    end


    it "renders the 'Not applied' status label" do
      expect(doc).to have_text("Not applied")
    end

    it "does NOT render 'Active' label" do
      labels = doc.all("span", visible: :all).map(&:text).map(&:strip)
      expect(labels).not_to include("Active")
    end

    it "does NOT render 'Applied' label (without 'Not' prefix)" do
      # "Not applied" contains "Applied" as a substring, so we check exact span text
      labels = doc.all("span", visible: :all).map(&:text).map(&:strip)
      expect(labels).not_to include("Applied")
    end

    it "renders a gray status dot (NOT green)" do
      expect(doc).not_to have_css(".bg-green-500", visible: :all)
    end

    it "renders an 'Apply' button" do
      expect(doc).to have_css("button", text: "Apply", visible: :all)
    end

    it "does NOT render an 'Activate' button" do
      expect(doc).not_to have_css("button", text: "Activate", visible: :all)
    end

    it "does NOT render a 'Deactivate' button" do
      expect(doc).not_to have_css("button", text: "Deactivate", visible: :all)
    end

    it "submits the Apply form to the apply_overlay path via POST" do
      form = doc.find("form", visible: :all)
      expect(form["action"]).to include("apply_overlay")
      expect(form["action"]).to include("overlay=fresh-overlay")
      expect(form["method"].to_s.downcase).to eq("post")
    end
  end

  # ---------------------------------------------------------------------------
  # No Apply button when no entity_types
  # ---------------------------------------------------------------------------
  describe "not applied overlay with empty entity_types" do
    subject(:doc) do
      Capybara::Node::Simple.new(
        render_panel(
          ontologies: [ ontology_no_entities ],
          applied_overlays: Set.new,
          active_overlays: Set.new
        )
      )
    end

    let(:ontology_no_entities) do
      {
        "name" => "empty-overlay",
        "version" => "1.0",
        "entity_types" => [],
        "edge_types" => []
      }
    end


    it "renders the 'Not applied' status label" do
      expect(doc).to have_text("Not applied")
    end

    it "does NOT render an 'Apply' button (no entity_types to apply)" do
      expect(doc).not_to have_css("button", text: "Apply", visible: :all)
    end

    it "does NOT render any form (no action available)" do
      expect(doc).not_to have_css("form", visible: :all)
    end

    it "renders entity count as '0'" do
      html = render_panel(
        ontologies: [ ontology_no_entities ],
        applied_overlays: Set.new,
        active_overlays: Set.new
      )
      # The count "0" should appear in the entities stat
      expect(html).to include(">0<")
    end
  end

  # ---------------------------------------------------------------------------
  # Multiple overlays with mixed statuses
  # ---------------------------------------------------------------------------
  describe "mixed status rendering with multiple overlays" do
    subject(:doc) do
      Capybara::Node::Simple.new(
        render_panel(
          ontologies: ontologies,
          applied_overlays: Set.new([ "overlay-active", "overlay-applied" ]),
          active_overlays: Set.new([ "overlay-active" ])
        )
      )
    end

    let(:ontologies) do
      [
        {
          "name" => "overlay-active",
          "entity_types" => [ { "name" => "A" } ],
          "edge_types" => []
        },
        {
          "name" => "overlay-applied",
          "entity_types" => [ { "name" => "B" } ],
          "edge_types" => []
        },
        {
          "name" => "overlay-fresh",
          "entity_types" => [ { "name" => "C" } ],
          "edge_types" => []
        }
      ]
    end


    it "renders all three overlay names" do
      expect(doc).to have_text("overlay-active")
      expect(doc).to have_text("overlay-applied")
      expect(doc).to have_text("overlay-fresh")
    end

    it "renders exactly one 'Deactivate' button (for the active overlay)" do
      buttons = doc.all("button", visible: :all).select { |b| b.text.strip == "Deactivate" }
      expect(buttons.size).to eq(1)
    end

    it "renders exactly one 'Activate' button (for the applied-but-not-active overlay)" do
      buttons = doc.all("button", visible: :all).select { |b| b.text.strip == "Activate" }
      expect(buttons.size).to eq(1)
    end

    it "renders exactly one 'Apply' button (for the fresh overlay)" do
      buttons = doc.all("button", visible: :all).select { |b| b.text.strip == "Apply" }
      expect(buttons.size).to eq(1)
    end

    it "renders exactly three forms (one per overlay with an action)" do
      forms = doc.all("form", visible: :all)
      expect(forms.size).to eq(3)
    end
  end

  # ---------------------------------------------------------------------------
  # Mutation guards — mutual exclusivity of render paths
  # ---------------------------------------------------------------------------
  describe "render path mutual exclusivity" do
    it "unavailable: true takes precedence over populated ontologies" do
      doc = Capybara::Node::Simple.new(
        render_panel(
          ontologies: [ { "name" => "x", "entity_types" => [ { "name" => "A" } ], "edge_types" => [] } ],
          unavailable: true
        )
      )
      expect(doc).to have_text("Ontologies unavailable")
      expect(doc).not_to have_text("x")
    end

    it "unavailable: true takes precedence over empty ontologies" do
      doc = Capybara::Node::Simple.new(
        render_panel(ontologies: [], unavailable: true)
      )
      expect(doc).to have_text("Ontologies unavailable")
      expect(doc).not_to have_text("No ontologies available.")
    end
  end

  # ---------------------------------------------------------------------------
  # Edge cases — nil ontologies
  # ---------------------------------------------------------------------------
  describe "nil ontologies" do
    it "treats nil ontologies the same as empty array (shows empty state)" do
      doc = Capybara::Node::Simple.new(render_panel(ontologies: nil))
      expect(doc).to have_text("No ontologies available.")
    end
  end

  # ---------------------------------------------------------------------------
  # CSRF protection — forms carry authenticity token
  # ---------------------------------------------------------------------------
  describe "CSRF protection on action forms" do
    let(:ontology) do
      {
        "name" => "csrf-overlay",
        "entity_types" => [ { "name" => "Thing" } ],
        "edge_types" => []
      }
    end

    it "includes an authenticity_token hidden input in the Apply form" do
      doc = Capybara::Node::Simple.new(
        render_panel(
          ontologies: [ ontology ],
          applied_overlays: Set.new,
          active_overlays: Set.new
        )
      )
      form = doc.find("form", visible: :all)
      expect(form).to have_css('input[type="hidden"][name="authenticity_token"]', visible: :all)
    end

    it "includes an authenticity_token hidden input in the toggle form" do
      doc = Capybara::Node::Simple.new(
        render_panel(
          ontologies: [ ontology ],
          applied_overlays: Set.new([ "csrf-overlay" ]),
          active_overlays: Set.new([ "csrf-overlay" ])
        )
      )
      form = doc.find("form", visible: :all)
      expect(form).to have_css('input[type="hidden"][name="authenticity_token"]', visible: :all)
    end
  end

  # ---------------------------------------------------------------------------
  # Turbo disabled on action forms (data-turbo="false")
  # ---------------------------------------------------------------------------
  describe "turbo disabled on forms" do
    let(:ontology) do
      {
        "name" => "turbo-overlay",
        "entity_types" => [ { "name" => "Thing" } ],
        "edge_types" => []
      }
    end

    it "sets data-turbo='false' on the Apply form" do
      doc = Capybara::Node::Simple.new(
        render_panel(
          ontologies: [ ontology ],
          applied_overlays: Set.new,
          active_overlays: Set.new
        )
      )
      form = doc.find("form", visible: :all)
      expect(form["data-turbo"]).to eq("false")
    end

    it "sets data-turbo='false' on the toggle form" do
      doc = Capybara::Node::Simple.new(
        render_panel(
          ontologies: [ ontology ],
          applied_overlays: Set.new([ "turbo-overlay" ]),
          active_overlays: Set.new
        )
      )
      form = doc.find("form", visible: :all)
      expect(form["data-turbo"]).to eq("false")
    end
  end
end
