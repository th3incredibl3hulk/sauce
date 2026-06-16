# frozen_string_literal: true

# Note editor system spec — click-to-edit / blur-to-render flow.
#
# End-to-end browser test of the right-pane editor:
#   1. Loaded note → preview is visible by default (server-rendered HTML)
#   2. Click on the preview → swap to a focused textarea showing the
#      raw markdown source
#   3. Type → click outside the body region (e.g. on the file tree) →
#      a PUT is sent to Brain and the preview re-renders with the new
#      content
#
# Capybara-guarded so the default suite doesn't abort if capybara is absent
# (mirrors notes_tab_spec.rb / project_detail_spec.rb).
require "rails_helper"

capybara_available = begin
  require "capybara"
  true
rescue Gem::LoadError, LoadError
  false
end

unless capybara_available
  RSpec.describe "Note editor system spec (SKIPPED: capybara not bundled)", type: :unit do
    it "is skipped because capybara is not in the Gemfile" do
      skip "capybara is not in the Gemfile"
    end
  end
else
  RSpec.describe "Note editor — click-to-edit / blur-to-render", type: :system do
    include BrainStub
    include FinchTenantSetup

    before { sign_in_as }

    let(:project_id)    { "5e2ef45a-0000-0000-0000-444444444444" }
    let(:note_id)       { "n-edit-flow" }
    let(:original_body) { "# Original\n\nOriginal **markdown** body." }
    let(:updated_body)  { "# Updated\n\nUpdated body!" }

    def original_note
      {
        "id"          => note_id,
        "project_id"  => project_id,
        "title"       => "Editor Note",
        "type"        => "spec",
        "body"        => original_body,
        "frontmatter" => {},
        "aliases"     => []
      }
    end

    # Sibling row in the tree, used as the "outside the body region" blur
    # target — gives the textarea a stable focus-target to leave to.
    def sibling_note
      {
        "id"          => "n-sibling",
        "project_id"  => project_id,
        "title"       => "Sibling",
        "frontmatter" => {}
      }
    end

    def stub_editor_load(&block)
      stub_brain_get_project(id: project_id,
        returning: { "id" => project_id, "name" => "EditorProj", "description" => "system test" })
      stub_brain_get_note(id: note_id, returning: original_note)
      stub_brain_get_note(id: "n-sibling", returning: sibling_note)
      # Yield so callers can register stubs whose companions overwrite
      # list_notes (e.g. stub_brain_replace_note) before we re-register
      # the populated list — WebMock LIFO means last-registered wins.
      yield if block_given?
      stub_brain_list_notes(project_id: project_id, returning: [
        original_note.slice("id", "project_id", "title", "frontmatter"),
        sibling_note
      ])
      stub_brain_get_note(id: note_id, returning: original_note, stub_companions: false)
      stub_brain_get_note(id: "n-sibling", returning: sibling_note, stub_companions: false)
    end

    # -------------------------------------------------------------------------
    # Default: preview visible, textarea hidden
    # -------------------------------------------------------------------------
    describe "default render" do
      it "shows the rendered HTML preview by default (no textarea visible)" do
        stub_editor_load

        visit "/projects/#{project_id}?tab=notes"
        click_on("Editor Note")

        within("turbo-frame#note-pane") do
          # Preview is visible.
          expect(page).to have_css('[data-note-body-target="preview"]', visible: true)
          # The rendered <h1> from "# Original" is in the DOM.
          expect(page).to have_css("h1", text: /Original/)
          # The textarea is in the DOM (so non-JS submits work) but NOT
          # the visible interaction surface.
          expect(page).to have_css('textarea[name="note[body]"]', visible: :all)
          expect(page).not_to have_css('textarea[name="note[body]"]', visible: true)
        end
      end
    end

    # -------------------------------------------------------------------------
    # Click-to-edit
    # -------------------------------------------------------------------------
    describe "click-to-edit swap" do
      it "swaps the preview for a focused textarea on click, prefilled with the markdown source" do
        stub_editor_load

        visit "/projects/#{project_id}?tab=notes"
        click_on("Editor Note")

        within("turbo-frame#note-pane") do
          find('[data-note-body-target="preview"]').click

          # Preview hidden, textarea now visible and focused.
          expect(page).to have_css('textarea[name="note[body]"]', visible: true)
          # Textarea contents = the raw markdown source (NOT the rendered HTML).
          textarea = find('textarea[name="note[body]"]', visible: true)
          expect(textarea.value).to eq(original_body)
          # Focus is on the textarea (so the user can immediately type).
          # Cuprite exposes document.activeElement via evaluate_script.
          focused_name = page.evaluate_script("document.activeElement && document.activeElement.name")
          expect(focused_name).to eq("note[body]")
        end
      end
    end

    # -------------------------------------------------------------------------
    # Blur-to-save
    # -------------------------------------------------------------------------
    describe "blur outside the body region triggers save + preview re-render" do
      it "submits PUT to Brain and re-renders the preview with the new content" do
        stub_editor_load do
          stub_brain_replace_note(id: note_id, returning: original_note.merge("body" => updated_body))
        end

        visit "/projects/#{project_id}?tab=notes"
        click_on("Editor Note")

        within("turbo-frame#note-pane") do
          find('[data-note-body-target="preview"]').click

          textarea = find('textarea[name="note[body]"]', visible: true)
          textarea.set(updated_body)
        end

        # Click on the file tree (outside the body region) → blur fires.
        click_on("Sibling")

        # Brain received the PUT.
        expect(WebMock).to have_requested(:put, %r{/v1/notes/#{Regexp.escape(note_id)}\z})
          .with(body: hash_including("body" => updated_body)).once

        # The pane re-renders with the new preview.
        within("turbo-frame#note-pane") do
          expect(page).to have_css('[data-note-body-target="preview"]', visible: true)
          expect(page).to have_css("h1", text: /Updated/)
        end
      end
    end

    # -------------------------------------------------------------------------
    # Frontmatter form is INSIDE the same form, but moving focus to a
    # frontmatter input does NOT trigger the body save (the body region's
    # blur boundary excludes the frontmatter header).
    # -------------------------------------------------------------------------
    describe "blur boundary excludes the frontmatter form" do
      it "does NOT submit when focus moves from textarea to a frontmatter input" do
        stub_editor_load do
          # Register a stub but assert it was NOT called.
          stub_brain_replace_note(id: note_id, returning: original_note.merge("body" => updated_body))
        end

        visit "/projects/#{project_id}?tab=notes"
        click_on("Editor Note")

        within("turbo-frame#note-pane") do
          # Expand the frontmatter disclosure so the title input is reachable.
          find('[data-frontmatter-target="summary"]').click
          find('[data-note-body-target="preview"]').click
          find('textarea[name="note[body]"]', visible: true).set(updated_body)

          # Move focus into the title input (still within the editor form,
          # but inside the frontmatter region — outside the body's blur scope).
          find('input[name="note[title]"]').click
        end

        expect(WebMock).not_to have_requested(:put, %r{/v1/notes/#{Regexp.escape(note_id)}\z})
      end
    end

    # -------------------------------------------------------------------------
    # Frontmatter edits persist via debounced input events. focusout is
    # unreliable here: clicking another note in the tree triggers a Turbo
    # Frame nav that removes the input from the DOM before the browser
    # dispatches focusout, so the save would never fire. Debounced `input`
    # events fire on every keystroke regardless of focus behavior.
    # -------------------------------------------------------------------------
    describe "frontmatter input triggers debounced save" do
      it "submits PUT with the edited title after the user stops typing" do
        stub_editor_load do
          stub_brain_replace_note(
            id: note_id,
            returning: original_note.merge("title" => "Renamed via frontmatter")
          )
        end

        visit "/projects/#{project_id}?tab=notes"
        click_on("Editor Note")

        within("turbo-frame#note-pane") do
          find('[data-frontmatter-target="summary"]').click
          # Set value AND dispatch a synthetic 'input' event — Cuprite's set()
          # writes the value via JS but doesn't always fire bubbling input
          # events that Stimulus action delegation listens for.
          page.execute_script(<<~JS)
            const inp = document.querySelector('input[name="note[title]"]');
            inp.value = "Renamed via frontmatter";
            inp.dispatchEvent(new Event("input", { bubbles: true }));
          JS
        end

        # Capybara-anchored wait: the PUT response re-renders the note pane Turbo
        # Frame. The frontmatter summary line is server-rendered and includes the
        # saved title — it updates only after the frame swap completes. The
        # summary has CSS text-transform:uppercase so match case-insensitively.
        # Waiting for it covers the full debounce→request→re-render cycle without
        # any manual sleep/polling.
        within("turbo-frame#note-pane") do
          expect(page).to have_css('[data-frontmatter-target="summary"]',
                                   text: /renamed via frontmatter/i)
        end

        # Load-bearing assertion: the PUT was actually sent to Brain with the
        # correct payload, exactly once (not on every keystroke).
        expect(WebMock).to have_requested(:put, %r{/v1/notes/#{Regexp.escape(note_id)}\z})
          .with(body: hash_including("title" => "Renamed via frontmatter")).once
      end
    end

    # -------------------------------------------------------------------------
    # Click-interceptor with CLEAN frontmatter must not fire a spurious save.
    # The frontmatter controller's `_maybeInterceptClick` short-circuits via
    # `if (!this._dirty && !this._saveTimer) return` — meaning clicking on a
    # tree row (sibling note) when the user has made no edits and no save is
    # pending must NOT submit the form. Without this, every navigation between
    # notes would fire a no-op PUT to Brain.
    # -------------------------------------------------------------------------
    describe "click-interceptor with clean frontmatter" do
      it "does NOT submit when user clicks a tree row with no pending edits" do
        stub_editor_load do
          # Stub registered (and asserted not-called) so a regression that
          # actually submits surfaces as a WebMock hit, not a stub-not-found.
          stub_brain_replace_note(id: note_id, returning: original_note)
        end

        visit "/projects/#{project_id}?tab=notes"
        click_on("Editor Note")

        # Wait for the editor to paint inside the right pane before the
        # navigation click — otherwise a fast click_on could race the
        # frame swap.
        within("turbo-frame#note-pane") do
          expect(page).to have_css('[data-controller~="note-body"]')
        end

        # No edits made — just navigate to sibling. The click-interceptor's
        # clean-and-no-timer branch must short-circuit BEFORE submitting.
        click_on("Sibling")

        expect(WebMock).not_to have_requested(:put, %r{/v1/notes/#{Regexp.escape(note_id)}\z})
      end
    end

    # -------------------------------------------------------------------------
    # Cap the defer-reschedule loop so the timer does not busy-poll
    # indefinitely while the body editor stays open. MAX_DEFERS is overridden
    # to 1 via prototype mutation so the cap is reached quickly without
    # sleeping for the real ~12s window.
    # -------------------------------------------------------------------------
    describe "frontmatter defer cap" do
      it "stops rescheduling after MAX_DEFERS attempts when body stays open" do
        stub_editor_load

        visit "/projects/#{project_id}?tab=notes"
        click_on("Editor Note")

        within("turbo-frame#note-pane") do
          # Override MAX_DEFERS to 1 on this controller instance only.
          page.execute_script(<<~JS)
            const el = document.querySelector('[data-controller~="frontmatter"]')
            const c = window.Stimulus.getControllerForElementAndIdentifier(el, "frontmatter")
            c.constructor.prototype._maxDefers = 1
            c._deferCount = 0
          JS

          # Open body editor.
          find('[data-note-body-target="preview"]').click
          expect(page).to have_css('[data-note-body-target="editor"]:not(.hidden)')

          # Expand frontmatter and dispatch a synthetic input event.
          find('[data-frontmatter-target="summary"]').click
          page.execute_script(<<~JS)
            const inp = document.querySelector('input[name="note[title]"]')
            inp.value = "capped edit"
            inp.dispatchEvent(new Event("input", { bubbles: true }))
          JS
        end

        # Wait long enough for the cap to be reached and a final tick to pass.
        sleep 1.0

        # No PUT should have fired — cap stopped the reschedule loop.
        expect(WebMock).not_to have_requested(:put, %r{/v1/notes/#{Regexp.escape(note_id)}\z})

        # Dirty flag remains set so body's maybeSave will still land the save.
        # evaluate_script requires a single expression; use var to avoid const-in-eval restrictions.
        dirty = page.evaluate_script(
          "window.Stimulus.getControllerForElementAndIdentifier(" \
          "document.querySelector('[data-controller~=\"frontmatter\"]'), \"frontmatter\")._dirty"
        )
        expect(dirty).to be true
      end
    end

    # -------------------------------------------------------------------------
    # Frontmatter debounced save must be DEFERRED while the body editor is
    # open. Otherwise the user mid-typing in the body gets kicked back to
    # preview mode when the form re-renders. The body's focusout-based save is
    # the consolidated flush point: it picks up frontmatter changes too, since
    # both regions share the same form.
    #
    # Known mutation-coverage gap (documented, not closed):
    #   The branch in _flush() that calls _scheduleSave() to RESCHEDULE the
    #   timer while the body editor is open is not directly exercised end-to-end
    #   here. The save in this spec lands via the click-intercept inline path
    #   in _maybeInterceptClick (triggered by click_on("Sibling")), not via the
    #   timer-reschedule path. Mutating `this._scheduleSave()` to a no-op
    #   `return` in _flush would still pass this test.
    #
    #   Why we don't close it: in this UI, the body editor only closes via
    #   form submission re-render, and any click that closes it (a tree row
    #   anchor) is also intercepted by _maybeInterceptClick. There is no
    #   user-realistic interaction path that closes body without going through
    #   either body_controller#maybeSave or frontmatter#_maybeInterceptClick —
    #   both of which submit the form themselves. The reschedule branch is a
    #   defensive safety net for an extremely unlikely race; testing it in
    #   isolation would require either a JS unit-test harness (none exists in
    #   this Bird repo) or white-box probing of `_saveTimer` via window.Stimulus,
    #   which we judged not worth the hack.
    # -------------------------------------------------------------------------
    describe "frontmatter save deferred while body editor is open" do
      it "does not submit while body is in edit mode; flushes when body blurs" do
        stub_editor_load do
          stub_brain_replace_note(
            id: note_id,
            returning: original_note.merge("title" => "Renamed during body edit")
          )
        end

        visit "/projects/#{project_id}?tab=notes"
        click_on("Editor Note")

        within("turbo-frame#note-pane") do
          # 1. Enter body edit mode (textarea visible, preview hidden).
          find('[data-note-body-target="preview"]').click
          expect(page).to have_css('[data-note-body-target="editor"]:not(.hidden)')

          # 2. Expand frontmatter and edit the title input.
          find('[data-frontmatter-target="summary"]').click
          page.execute_script(<<~JS)
            const inp = document.querySelector('input[name="note[title]"]');
            inp.value = "Renamed during body edit";
            inp.dispatchEvent(new Event("input", { bubbles: true }));
          JS
        end

        # 3. Wait well past the debounce window (DEBOUNCE_MS = 400ms). The
        # negative assertion can't use Capybara's auto-wait, so we sleep
        # briefly to give a buggy implementation a chance to fire its PUT.
        sleep 0.6

        # 4. No PUT should have been sent yet — the body editor is open.
        expect(WebMock).not_to have_requested(:put, %r{/v1/notes/#{Regexp.escape(note_id)}\z})

        # 5. Trigger body blur by clicking the sibling tree row, which is
        # outside the body region.
        click_on("Sibling")

        # 6. The consolidated save now fires and includes the frontmatter
        # title — Capybara waits for the frame swap to complete.
        within("turbo-frame#note-pane") do
          expect(page).to have_css('[data-frontmatter-target="summary"]',
                                   text: /renamed during body edit/i, wait: 2)
        end
        expect(WebMock).to have_requested(:put, %r{/v1/notes/#{Regexp.escape(note_id)}\z})
          .with(body: hash_including("title" => "Renamed during body edit")).once
      end
    end
  end
end
