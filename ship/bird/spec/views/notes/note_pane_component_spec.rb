# frozen_string_literal: true

# Notes::NotePaneComponent — right-pane viewer.
#
# Renders the right-hand pane inside the Notes tab. Two modes:
#   1. note: nil    -> empty placeholder ("Select a note." / "Pick from the tree on the left.")
#   2. note: Hash   -> editor stub showing the note eyebrow, title, and content area
#
# The component MUST always emit a <turbo-frame id="note-pane"> wrapper so that
# clicking a note row in NoteTreeComponent performs an in-page swap rather than
# a full navigation.
require "rails_helper"

RSpec.describe "Notes::NotePaneComponent", type: :unit do
  def render_pane(note: nil)
    component = Notes::NotePaneComponent.new(note: note)
    controller = ApplicationController.new
    controller.request = ActionDispatch::TestRequest.create
    Capybara::Node::Simple.new(component.render_in(controller.view_context))
  end

  describe "the constant" do
    it "is defined" do
      expect(defined?(Notes::NotePaneComponent)).to eq("constant")
    end

    it "is a Class" do
      expect(Notes::NotePaneComponent).to be_a(Class)
    end
  end

  # ---------------------------------------------------------------------------
  # Empty placeholder
  # ---------------------------------------------------------------------------
  describe "empty placeholder — note: nil" do
    subject(:doc) { render_pane(note: nil) }

    it "renders the 'Select a note.' headline" do
      expect(doc).to have_text("Select a note.")
    end

    it "renders the 'Pick from the tree on the left.' subline" do
      expect(doc).to have_text("Pick from the tree on the left.")
    end

    it "does not render the NOTE eyebrow" do
      expect(doc).not_to have_text("NOTE")
    end

    it "does not render the Content editor stub" do
      expect(doc).not_to have_text("Content editor")
    end
  end

  # ---------------------------------------------------------------------------
  # Populated note — basic visibility contract
  #
  # The original spec asserted a "Content editor" placeholder stub was
  # rendered. The stub was replaced with a real editor (form +
  # frontmatter + body region) — the stub assertion is intentionally gone.
  # The remaining assertions in this group still hold: the title is visible,
  # and the empty-state copy is suppressed.
  # ---------------------------------------------------------------------------
  describe "populated note — visibility contract" do
    subject(:doc) { render_pane(note: { "id" => "n1", "title" => "Some Title", "body" => "" }) }

    it "renders the note title text somewhere in the pane" do
      expect(doc).to have_text("Some Title")
    end

    it "does not render the empty-state placeholder headline" do
      expect(doc).not_to have_text("Select a note.")
    end

    it "does not render the empty-state subline" do
      expect(doc).not_to have_text("Pick from the tree on the left.")
    end
  end

  # ---------------------------------------------------------------------------
  # Nil/missing title — note hash without a title key
  #
  # The original spec used `doc.find("h2")` — the h2 stub was swapped
  # for a title <input>. The "no literal nil leak" guarantee survives;
  # the h2-presence assertion is replaced with an input-value assertion.
  # ---------------------------------------------------------------------------
  describe "nil/missing title — note: { 'id' => 'n1' } (no title key)" do
    subject(:doc) { render_pane(note: { "id" => "n1" }) }

    it "renders without raising" do
      expect { doc }.not_to raise_error
    end

    it "does not render the literal string 'nil' in markup" do
      expect(doc).not_to have_text("nil")
    end

    it "renders the title input with empty value (not the literal string 'nil')" do
      input = doc.find('input[name="note[title]"]', visible: :all)
      expect(input[:value].to_s).to eq("")
    end
  end

  # ---------------------------------------------------------------------------
  # Empty-string title — same as nil/missing but the key exists with ""
  # ---------------------------------------------------------------------------
  describe "empty-string title — note: { 'id' => 'n1', 'title' => '' }" do
    subject(:doc) { render_pane(note: { "id" => "n1", "title" => "" }) }

    it "renders without raising" do
      expect { doc }.not_to raise_error
    end

    it "does not render the literal string 'nil' in markup" do
      expect(doc).not_to have_text("nil")
    end

    it "renders the title input with empty value" do
      input = doc.find('input[name="note[title]"]', visible: :all)
      expect(input[:value].to_s).to eq("")
    end
  end

  # ---------------------------------------------------------------------------
  # Frame wrapper contract
  # ---------------------------------------------------------------------------
  describe "turbo-frame#note-pane wrapper" do
    it "wraps content inside <turbo-frame id='note-pane'> when note is nil" do
      doc = render_pane(note: nil)
      expect(doc).to have_css("turbo-frame#note-pane", visible: :all)
    end

    it "wraps content inside <turbo-frame id='note-pane'> when note is present" do
      doc = render_pane(note: { "id" => "n2", "title" => "Frame Test" })
      expect(doc).to have_css("turbo-frame#note-pane", visible: :all)
    end

    it "renders the empty placeholder inside the turbo-frame" do
      doc = render_pane(note: nil)
      frame = doc.find("turbo-frame#note-pane", visible: :all)
      expect(frame).to have_text("Select a note.")
    end
  end

  # ---------------------------------------------------------------------------
  # Full editor: form + collapsible frontmatter + click-to-edit body.
  #
  # When a populated note is passed in, the pane no longer renders the
  # placeholder "Content editor" stub. Instead it must render:
  #   - a <form> POSTing PATCH to /notes/:id (turbo-frame target = note-pane)
  #   - a collapsible frontmatter HEADER with structured inputs:
  #       title (text), type (text), aliases (text), tags (text)
  #   - a markdown body region with:
  #       data-controller="note-body"
  #       data-markdown-source = raw markdown body
  #     containing both:
  #       (a) a server-rendered HTML preview (the default visible state)
  #       (b) a <textarea name="note[body]"> populated with the raw markdown
  #           (always present — so non-JS submits still work end-to-end)
  # ---------------------------------------------------------------------------
  describe "editor — click-to-edit + frontmatter form" do
    subject(:doc) { render_pane(note: note) }

    let(:note) do
      {
        "id"          => "n-edit-1",
        "project_id"  => "5e2ef45a-0000-0000-0000-aaaaaaaaaaaa",
        "title"       => "Edit Me",
        "type"        => "spec",
        "body"        => "# Heading\n\nSome **bold** body.",
        "frontmatter" => { "tags" => [ "alpha", "beta" ] },
        "aliases"     => [ "alias-one", "alias-two" ]
      }
    end

    # -------------------------------------------------------------------------
    # Form contract — PATCH /notes/:id, scoped to note-pane turbo-frame
    # -------------------------------------------------------------------------
    describe "<form> wrapper" do
      it "renders a <form> element" do
        expect(doc).to have_css("form")
      end

      it "posts to /notes/:id" do
        # The action should resolve to /notes/n-edit-1 — match against the
        # form's `action` attribute so the URL helper indirection is visible.
        form = doc.find("form")
        expect(form[:action]).to eq("/notes/n-edit-1")
      end

      it "uses method=post with a Rails _method=patch override input" do
        # Rails serialises PATCH/PUT via a hidden _method input on POST.
        form = doc.find("form")
        expect(form[:method].to_s.downcase).to eq("post")
        expect(doc).to have_css("form input[name='_method'][value='patch']", visible: :all)
      end

      it "scopes its Turbo Frame submit to data-turbo-frame='note-pane'" do
        # So the response (turbo_frame#note-pane in the controller) swaps in place.
        form = doc.find("form")
        expect(form["data-turbo-frame"]).to eq("note-pane")
      end
    end

    # -------------------------------------------------------------------------
    # Frontmatter header — collapsible
    # -------------------------------------------------------------------------
    describe "collapsible frontmatter header" do
      it "renders a frontmatter region with a Stimulus controller for collapse/expand" do
        # The contract: SOME element in the frontmatter region carries
        # data-controller including 'frontmatter' (the Stimulus identifier).
        # GREEN may pick a different controller name — but if so they must
        # update this spec deliberately.
        expect(doc).to have_css('[data-controller~="frontmatter"]')
      end

      it "renders an input named note[title] with the note title prefilled" do
        expect(doc).to have_css('input[name="note[title]"]')
        input = doc.find('input[name="note[title]"]')
        expect(input[:value]).to eq("Edit Me")
      end

      it "renders an input named note[aliases] with the array joined as a comma-separated string" do
        expect(doc).to have_css('input[name="note[aliases]"]')
        input = doc.find('input[name="note[aliases]"]')
        # Either "alias-one, alias-two" or "alias-one,alias-two" — both
        # are valid since the controller trims on split.
        expect(input[:value]).to match(/alias-one\s*,\s*alias-two/)
      end

      it "renders a collapsed summary showing the title" do
        expect(doc).to have_css('[data-frontmatter-target="summary"]', visible: :all)
        summary = doc.find('[data-frontmatter-target="summary"]', visible: :all)
        expect(summary.text).to include("Edit Me")
      end

      # -------------------------------------------------------------------------
      # Disclosure wiring — summary toggles fields; chevron rotates on state.
      # Without these guards a future edit could re-introduce the "click does
      # nothing visible" bug where the action fires but the fields region was
      # never hidden in the first place.
      # -------------------------------------------------------------------------
      it "wires the summary's click action to frontmatter#toggle" do
        summary = doc.find('[data-frontmatter-target="summary"]', visible: :all)
        expect(summary["data-action"].to_s).to include("click->frontmatter#toggle")
      end

      it "hides the fields region by default (so toggle has something to reveal)" do
        fields = doc.find('[data-frontmatter-target="fields"]', visible: :all)
        # Tailwind's `hidden` utility — combined with the controller's
        # classList.toggle("hidden") — is the disclosure mechanism.
        expect(fields[:class].to_s).to match(/\bhidden\b/)
      end

      it "renders a chevron target so the controller can rotate it on toggle" do
        expect(doc).to have_css('[data-frontmatter-target="chevron"]', visible: :all)
      end
    end

    # -------------------------------------------------------------------------
    # Markdown body region — click-to-edit + blur-to-render
    # -------------------------------------------------------------------------
    describe "markdown body region" do
      it "renders a host element with data-controller='note-body'" do
        expect(doc).to have_css('[data-controller~="note-body"]')
      end

      it "embeds the raw markdown source in data-markdown-source on the host element" do
        host = doc.find('[data-controller~="note-body"]')
        expect(host["data-markdown-source"]).to eq("# Heading\n\nSome **bold** body.")
      end

      it "renders the SERVER-RENDERED HTML preview by default (heading + bold)" do
        # The preview is the default visible state. Heading from `# Heading`
        # becomes <h1>; **bold** becomes <strong>. These come from the
        # MarkdownRenderer service (the pane composes it server-side).
        host = doc.find('[data-controller~="note-body"]')
        expect(host).to have_css("h1", text: /Heading/)
        expect(host).to have_css("strong", text: "bold")
      end

      it "exposes a 'preview' Stimulus target inside the body host" do
        # Convention: the rendered HTML preview lives inside
        # [data-note-body-target="preview"] so the controller can swap it.
        expect(doc).to have_css('[data-note-body-target="preview"]', visible: :all)
      end

      it "exposes an 'editor' Stimulus target inside the body host (the textarea)" do
        # The textarea is always present in the DOM (so non-JS submits work);
        # the controller toggles its visibility against the preview.
        expect(doc).to have_css('[data-note-body-target="editor"]', visible: :all)
      end

      it "renders a textarea named note[body] populated with the raw markdown source" do
        expect(doc).to have_css('textarea[name="note[body]"]', visible: :all)
        textarea = doc.find('textarea[name="note[body]"]', visible: :all)
        expect(textarea.value).to eq("# Heading\n\nSome **bold** body.")
      end
    end

    # -------------------------------------------------------------------------
    # Negative — empty / nil note states must not regress
    # -------------------------------------------------------------------------
    describe "empty-state regression guards" do
      it "does NOT render the editor form when note is nil" do
        empty_doc = render_pane(note: nil)
        expect(empty_doc).not_to have_css("form")
      end

      it "does NOT render the body region when note is nil" do
        empty_doc = render_pane(note: nil)
        expect(empty_doc).not_to have_css('[data-controller~="note-body"]')
      end
    end

    # -------------------------------------------------------------------------
    # When error_message is set, body region must open in EDITOR mode (textarea
    # visible), not preview.
    #
    # Today, the `EDITOR_CLASS = "hidden"` constant keeps the textarea hidden
    # by default (Stimulus toggles to it on click). On a 422 rerender we want
    # the user back in edit mode so they can immediately fix and resubmit
    # without an extra click. The component should derive this from
    # `error_message:` being non-nil (or accept an explicit `editing: true`
    # kwarg). The contract this spec pins:
    #   - editor target wrapper does NOT carry the `hidden` utility class
    #   - preview target wrapper IS hidden
    # -------------------------------------------------------------------------
    describe "error_message rerender opens body region in editor mode" do
      def render_pane_with_error(note: nil, error_message: nil)
        component = Notes::NotePaneComponent.new(note: note, error_message: error_message)
        controller = ApplicationController.new
        controller.request = ActionDispatch::TestRequest.create
        Capybara::Node::Simple.new(component.render_in(controller.view_context))
      end

      subject(:doc) { render_pane_with_error(note: note, error_message: "title is required") }

      let(:note) do
        {
          "id"          => "n-edit-1",
          "project_id"  => "5e2ef45a-0000-0000-0000-aaaaaaaaaaaa",
          "title"       => "Edit Me",
          "type"        => "spec",
          "body"        => "# Heading\n\nUser was mid-edit.",
          "frontmatter" => { "tags" => [ "alpha" ] },
          "aliases"     => []
        }
      end

      it "shows the editor target (textarea wrapper) by removing the 'hidden' utility class" do
        editor = doc.find('[data-note-body-target="editor"]', visible: :all)
        expect(editor[:class].to_s).not_to match(/\bhidden\b/)
      end

      # Structural pin (mutation guard): the textarea must live INSIDE the editor
      # wrapper, so toggling `hidden` on the wrapper actually toggles the
      # textarea's visibility. Without this, a mutation that moves the textarea
      # out of the wrapper (or drops the wrapper) would silently pass the
      # class-only assertion above.
      it "renders the textarea[name='note[body]'] as a descendant of the editor wrapper" do
        editor = doc.find('[data-note-body-target="editor"]', visible: :all)
        expect(editor.find('textarea[name="note[body]"]', visible: :all)).to be_present
      end

      it "hides the preview target (so the textarea is the visible element)" do
        preview = doc.find('[data-note-body-target="preview"]', visible: :all)
        expect(preview[:class].to_s).to match(/\bhidden\b/)
      end

      it "still renders the textarea[name='note[body]'] with the user's typing" do
        # Sanity — the textarea content must round-trip the raw markdown so the
        # user can keep editing.
        textarea = doc.find('textarea[name="note[body]"]', visible: :all)
        expect(textarea.value).to eq("# Heading\n\nUser was mid-edit.")
      end

      it "still renders the inline error message above the form" do
        expect(doc).to have_css('[role="alert"]', text: "title is required")
      end

      # Negative regression guard: when error_message is NIL, the default
      # preview-first behaviour must remain intact
      # (here we pin the toggle direction is actually conditional).
      it "keeps the editor hidden by default when error_message is nil" do
        clean_doc = render_pane_with_error(note: note, error_message: nil)
        editor = clean_doc.find('[data-note-body-target="editor"]', visible: :all)
        expect(editor[:class].to_s).to match(/\bhidden\b/)
      end

      it "keeps the preview visible by default when error_message is nil" do
        clean_doc = render_pane_with_error(note: note, error_message: nil)
        preview = clean_doc.find('[data-note-body-target="preview"]', visible: :all)
        expect(preview[:class].to_s).not_to match(/\bhidden\b/)
      end
    end

    # -------------------------------------------------------------------------
    # render_editor guards against a non-Hash frontmatter value via
    # `fm = @note["frontmatter"].is_a?(Hash) ? ... : {}`.
    # If a malformed Brain payload (or a stub typo) ever puts a scalar there,
    # the component must NOT crash on `fm["tags"]` and the tags input must
    # render with an empty value (not raise NoMethodError). Pins the defensive
    # branch so a refactor that drops the `is_a?(Hash)` guard regresses here.
    # -------------------------------------------------------------------------
    describe "frontmatter is not a Hash (defensive)" do
      it "renders without raising when frontmatter is a non-Hash value" do
        expect {
          render_pane(note: { "id" => "n1", "title" => "T", "frontmatter" => "not-a-hash" })
        }.not_to raise_error
      end
    end

    # -------------------------------------------------------------------------
    # `error_message:` kwarg renders the inline alert with the supplied message
    # text. The error_message-rerender group above exercises the body-region
    # toggle direction (editor vs preview) when error_message is set; this
    # group pins the visible MESSAGE TEXT inside the [role="alert"] element so
    # a mutation that drops `div(role: "alert", class: ERROR_CLASS) { @error_message.to_s }`
    # (or replaces the message with a constant string) is caught.
    # -------------------------------------------------------------------------
    describe "error_message kwarg" do
      it "renders the inline error alert with the supplied message" do
        component = Notes::NotePaneComponent.new(
          note: { "id" => "n1", "title" => "T", "body" => "" },
          error_message: "Save failed — Brain is currently unavailable. Try again."
        )
        controller = ApplicationController.new
        controller.request = ActionDispatch::TestRequest.create
        doc = Capybara::Node::Simple.new(component.render_in(controller.view_context))
        expect(doc).to have_css('[role="alert"]', text: /Save failed/)
      end
    end

    # -------------------------------------------------------------------------
    # F37 (TC-ComponentVersionDefense) — hidden note[version] field MUST be
    # absent when the note hash has no version (or version is nil).
    #
    # During the pre-migration deploy window, Brain may not yet expose a
    # `version` column on the note payload. The current component does
    # `@note["version"].to_i.to_s`, which silently coerces nil -> "0" and
    # renders `name="note[version]" value="0"`. The design contract is
    # "0 is never a valid version" — the form should simply OMIT the input
    # when no real version exists, so the controller's missing-version path
    # (no If-Match) is exercised cleanly without a misleading "0" in the DOM.
    #
    # Positive: when version is a positive integer (3), the hidden input is
    # rendered with that exact value.
    # -------------------------------------------------------------------------
    describe "F37 — hidden note[version] field defensive rendering" do
      it "does NOT render an input named note[version] when @note has no 'version' key" do
        doc = render_pane(note: { "id" => "n-v-missing", "title" => "No Version Key" })
        expect(doc).not_to have_css('input[name="note[version]"]', visible: :all)
      end

      it "does NOT render an input named note[version] when @note['version'] is nil" do
        doc = render_pane(note: { "id" => "n-v-nil", "title" => "Nil Version", "version" => nil })
        expect(doc).not_to have_css('input[name="note[version]"]', visible: :all)
      end

      it "renders the hidden note[version] input with the exact integer value when version is a positive integer" do
        doc = render_pane(note: { "id" => "n-v-3", "title" => "Versioned", "version" => 3 })
        expect(doc).to have_css('input[name="note[version]"]', visible: :all)
        input = doc.find('input[name="note[version]"]', visible: :all)
        expect(input[:value]).to eq("3")
        expect(input[:type]).to eq("hidden")
      end

      # Mutation guard: drops `vsn > 0` from the guard or swaps `>` for `>=`.
      # 0 is never a valid Brain note version — emitting `note[version]=0` would
      # force the controller's optimistic-lock path with a sentinel that Brain
      # would (correctly) reject. The form must omit the input entirely.
      it "does NOT render an input named note[version] when @note['version'] is 0" do
        doc = render_pane(note: { "id" => "n-v-zero", "title" => "Zero Version", "version" => 0 })
        expect(doc).not_to have_css('input[name="note[version]"]', visible: :all)
      end

      # Mutation guard: relaxes `is_a?(Integer)` to a looser predicate (e.g.
      # `!nil?` or `present?`). A String "3" arriving from a malformed Brain
      # payload must NOT silently flow into the form as a version — the type
      # contract is "Integer or absent". Pinning this also documents that the
      # component does not coerce strings to integers.
      it "does NOT render an input named note[version] when @note['version'] is a String" do
        doc = render_pane(note: { "id" => "n-v-str", "title" => "Str Version", "version" => "3" })
        expect(doc).not_to have_css('input[name="note[version]"]', visible: :all)
      end
    end

    # -------------------------------------------------------------------------
    # Defensive — note hash with missing optional fields
    # -------------------------------------------------------------------------
    describe "missing optional fields" do
      it "renders without raising when note has no body, no frontmatter, no aliases" do
        sparse = { "id" => "sparse-1", "title" => "Just a title" }
        expect { render_pane(note: sparse) }.not_to raise_error
      end

      it "renders the body region with an empty markdown source when body is nil" do
        sparse = { "id" => "sparse-1", "title" => "X" }
        sparse_doc = render_pane(note: sparse)
        host = sparse_doc.find('[data-controller~="note-body"]')
        # Empty string, NOT the literal "nil" or unset attribute.
        expect(host["data-markdown-source"].to_s).to eq("")
      end

      it "renders aliases input with empty value when note has no aliases array" do
        sparse = { "id" => "sparse-1", "title" => "X" }
        sparse_doc = render_pane(note: sparse)
        expect(sparse_doc.find('input[name="note[aliases]"]')[:value].to_s).to eq("")
      end
    end
  end

  # ---------------------------------------------------------------------------
  # Overlay highlighting — apply_overlay_highlights
  # ---------------------------------------------------------------------------
  describe "overlay highlighting" do
    def render_pane_with_overlays(note:, overlays:)
      component = Notes::NotePaneComponent.new(note: note, overlays: overlays)
      controller = ApplicationController.new
      controller.request = ActionDispatch::TestRequest.create
      Capybara::Node::Simple.new(component.render_in(controller.view_context))
    end

    let(:base_note) do
      {
        "id"         => "note-1",
        "project_id" => "proj-1",
        "title"      => "Test Note",
        "body"       => "The Context Engine powers Collibra governance workflows."
      }
    end

    let(:overlays) do
      [
        {
          "id"          => "concept-1",
          "title"       => "Context Engine",
          "body"        => "A knowledge graph system for Collibra.",
          "type"        => "ce:ConceptNote",
          "aliases"     => [ "CE" ],
          "frontmatter" => { "domain" => "technology", "entityType" => "System", "sourceNote" => "note-1" }
        },
        {
          "id"          => "concept-2",
          "title"       => "Collibra",
          "body"        => "Data intelligence company and Context Engine creator.",
          "type"        => "ce:ConceptNote",
          "aliases"     => [],
          "frontmatter" => { "domain" => "organization", "entityType" => "Organization", "sourceNote" => "note-1" }
        }
      ]
    end

    it "wraps matching terms in concept-highlight spans" do
      doc = render_pane_with_overlays(note: base_note, overlays: overlays)
      expect(doc).to have_css("span.concept-highlight", minimum: 2)
    end

    it "sets RDFa typeof attribute on highlight spans" do
      doc = render_pane_with_overlays(note: base_note, overlays: overlays)
      span = doc.first("span.concept-highlight")
      expect(span["typeof"]).to eq("ce:ConceptNote")
    end

    it "sets data-note-id to the concept's id" do
      doc = render_pane_with_overlays(note: base_note, overlays: overlays)
      ids = doc.all("span.concept-highlight").map { |s| s["data-note-id"] }
      expect(ids).to include("concept-1", "concept-2")
    end

    it "escapes regex metacharacters in overlay terms" do
      tricky_overlay = [ {
        "id"          => "concept-rx",
        "title"       => "C++ (lang)",
        "body"        => "Programming language",
        "type"        => "ce:ConceptNote",
        "aliases"     => [],
        "frontmatter" => { "domain" => "tech", "sourceNote" => "note-1" }
      } ]
      note = base_note.merge("body" => "We use C++ (lang) for systems code.")
      expect {
        render_pane_with_overlays(note: note, overlays: tricky_overlay)
      }.not_to raise_error
    end

    it "returns body unchanged when overlays are empty" do
      doc = render_pane_with_overlays(note: base_note, overlays: [])
      expect(doc).not_to have_css("span.concept-highlight")
      expect(doc).to have_text("Context Engine")
    end

    it "does not highlight terms inside code blocks" do
      code_note = base_note.merge("body" => "Use `Context Engine` in code.")
      doc = render_pane_with_overlays(note: code_note, overlays: overlays)
      code_el = doc.first("code")
      next unless code_el
      expect(code_el).not_to have_css("span.concept-highlight")
    end

    it "escapes script-tag content in concept data JSON" do
      xss_overlay = [ {
        "id"          => "concept-xss",
        "title"       => "Exploit",
        "body"        => '</script><script>alert("xss")</script>',
        "type"        => "ce:ConceptNote",
        "aliases"     => [],
        "frontmatter" => { "domain" => "security", "sourceNote" => "note-1" }
      } ]
      note = base_note.merge("body" => "The Exploit was found.")
      doc = render_pane_with_overlays(note: note, overlays: xss_overlay)
      scripts = doc.all("script[type='application/json']", visible: :all)
      scripts.each do |s|
        expect(s.text(:all)).not_to include("</script>")
      end
    end

    it "renders a domain legend when overlays span multiple domains" do
      doc = render_pane_with_overlays(note: base_note, overlays: overlays)
      expect(doc).to have_css(".concept-legend-chip", minimum: 2)
    end
  end
end
