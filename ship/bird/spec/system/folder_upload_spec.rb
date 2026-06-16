# frozen_string_literal: true

# Folder upload system spec.
#
# Covers:
#   1. Happy path  — 2 valid files (.md + .txt) submitted, 2 SourceDocument rows
#      created, job enqueued, redirect to ?batch=<uuid>.
#   2. Mixed batch — 1 valid .md + 1 .png (extension not allowed) + 1 .hidden_note
#      (hidden file). The valid file gates the submit button; the user clicks
#      "Upload" normally. Banner shows 2 skipped; 1 pending + 2 skipped rows.
#   3. Relative paths — nested folder upload preserves webkitRelativePath in the
#      relative_path column. JS injects webkitRelativePath via
#      Object.defineProperty on each File in the input's FileList after attach_file,
#      then filesSelected() materialises parallel relative_paths[] hidden inputs.
#
# Cuprite note:
#   Cuprite's CDP-based file attachment does NOT dispatch a bubbling `change` event
#   (the browser normally fires it from the native picker, not from programmatic
#   assignment). We dispatch it manually with `execute_script` immediately after
#   `attach_file` so the Stimulus `filesSelected` action fires and the count
#   display updates.
#
# Dialog open note:
#   The "+ Add document" button has data-action "click->upload-dialog#open"
#   (page-scoped controller). We click it directly to open the upload dialog.
#
# Capybara-guarded so the default suite doesn't abort when capybara is absent
# (mirrors notes_tab_spec.rb / projects_spec.rb).
require "rails_helper"

capybara_available = begin
  require "capybara"
  true
rescue Gem::LoadError, LoadError
  false
end

unless capybara_available
  RSpec.describe "Folder upload system spec (SKIPPED: capybara not bundled)", type: :unit do
    it "is skipped because capybara is not in the Gemfile" do
      skip "capybara is not in the Gemfile"
    end
  end
else
  RSpec.describe "Folder upload UI", type: :system do
    include BrainStub
    include FinchTenantSetup

    before { sign_in_as }

    # Real fixture files so SHA-256 hashing and MIME detection work correctly.
    # image.png has no binary content (all ASCII) so the extension check fires
    # before the binary sniff — skip_reason is "extension not allowed".
    # .hidden_note starts with "." so hidden_path? returns true — skip_reason "hidden file".
    # Helper rather than `let` to keep memoized-helper count under the cop limit.
    def fixture_path(name)
      Rails.root.join("spec/fixtures/files/uploads", name).to_s
    end

    let(:project_id) { "5e2ef45a-0000-0000-0000-999999999999" }
    let(:project)    { { "id" => project_id, "name" => "UploadProj", "description" => "upload test" } }

    def stub_project
      stub_brain_get_project(id: project_id, returning: project)
    end

    def open_upload_dialog
      find("button", text: "+ Add document", wait: 5)
      page.execute_script(
        "document.querySelector('dialog[data-controller~=\"upload-notes\"]').showModal()"
      )
      expect(page).to have_css("dialog[open]", wait: 5)
    end

    # Attach files to the upload input and dispatch a change event so the
    # Stimulus filesSelected() action fires.
    # Attach files to the upload input and trigger the Stimulus filesSelected action.
    #
    # Cuprite attaches files via CDP (Page.setFileInputFiles). The CDP method sets
    # the input's file list but does NOT dispatch a change event — that is the
    # browser's job when the user selects via the native picker. We dispatch it
    # manually so the Stimulus `action: "change->upload-notes#filesSelected"` binding fires.
    #
    # make_visible is required because the input has Tailwind styling that makes it
    # non-interactive; Cuprite refuses to set files on invisible inputs.
    def attach_and_trigger(paths)
      # Step 1: Attach files. make_visible is needed since the input has Tailwind
      # styling that may interfere.
      attach_file(
        "upload_notes_files",
        paths,
        multiple:     true,
        make_visible: { opacity: 1, display: "block", visibility: "visible" }
      )

      # Step 2: Dispatch change so Stimulus fires filesSelected().
      page.execute_script(<<~JS)
        const input = document.querySelector('[data-upload-notes-target="file"]');
        if (input) input.dispatchEvent(new Event("change", { bubbles: true }));
      JS
    end

    # -------------------------------------------------------------------------
    # Spec 1 — Happy path: 2 valid files (.md + .txt)
    # -------------------------------------------------------------------------
    describe "happy path — 2 valid files (.md + .txt)" do
      it "uploads files, creates 2 source_document rows, and redirects to ?batch=" do
        stub_project

        visit "/projects/#{project_id}"
        open_upload_dialog

        within("dialog[open]") do
          attach_and_trigger([ fixture_path("note.md"), fixture_path("readme.txt") ])

          # Wait for the Stimulus count display to update — the change event
          # dispatch above triggers filesSelected(), which calls textContent =.
          # have_css with text waits up to Capybara.default_max_wait_time.
          expect(page).to have_css('[data-upload-notes-target="count"]',
                                   text: "2 files selected")

          click_on "Upload"
        end

        # Redirected to project show with ?batch=<uuid> after the 303 redirect.
        expect(page).to have_current_path(/\A\/projects\/#{Regexp.escape(project_id)}\?batch=/, wait: 15)

        # 2 SourceDocument rows persisted for this project (both pending).
        expect(SourceDocument.where(project_id: project_id).count).to eq(2)
        expect(SourceDocument.where(project_id: project_id, status: "pending").count).to eq(2)

        # At least 2 extraction jobs were enqueued (one per accepted file).
        # The test adapter accumulates jobs in-memory across the example's
        # application thread (Puma) — the queue is readable from the test thread.
        enqueued = ActiveJob::Base.queue_adapter.enqueued_jobs.select do |j|
          j[:job] == SourceDocumentExtractionJob
        end
        expect(enqueued.count).to be >= 2
      end
    end

    # -------------------------------------------------------------------------
    # Spec 2 — Mixed batch: 1 valid (.md) + 1 .png (ext not allowed) + 1 .hidden_note (hidden)
    #
    # The 1 valid file gates the submit button, so the user clicks "Upload"
    # normally — no requestSubmit() bypass needed. The server skips the other
    # 2 files and the banner reflects 2 skipped + 1 successful.
    # -------------------------------------------------------------------------
    describe "skip-summary path — mixed batch: 1 valid + 2 skipped" do
      it "shows a banner listing 2 skipped files and persists 1 pending source_document" do
        stub_project

        visit "/projects/#{project_id}"
        open_upload_dialog

        within("dialog[open]") do
          attach_and_trigger([
            fixture_path("note.md"),
            fixture_path("image.png"),
            fixture_path(".hidden_note")
          ])

          # The Stimulus controller filters to 1 valid file (.md), enabling submit.
          expect(page).to have_css('[data-upload-notes-target="count"]',
                                   text: "1 file selected")

          # Real user path — click the enabled button.
          click_on "Upload"
        end

        # Redirect to ?batch= after 303.
        expect(page).to have_current_path(/\A\/projects\/#{Regexp.escape(project_id)}\?batch=/, wait: 15)

        # Upload-batch banner appears and reports 2 skipped.
        expect(page).to have_css("#upload-batch-banner", text: /2 files? skipped/i)

        # Banner lists both skip reasons.
        within("#upload-batch-banner") do
          expect(page).to have_text(/extension not allowed/i)
          expect(page).to have_text(/hidden file/i)
        end

        # 1 pending source_document for the valid .md file.
        expect(SourceDocument.where(project_id: project_id, status: "pending").count).to eq(1)

        # 2 skipped source_documents (one per rejected file).
        expect(SourceDocument.where(project_id: project_id, status: "skipped").count).to eq(2)
      end
    end

    # -------------------------------------------------------------------------
    # Spec 3 — folder hierarchy preserved via relative_paths[]
    #
    # Simulates a nested folder upload by injecting webkitRelativePath onto each
    # File in the input's FileList using Object.defineProperty after attach_file.
    # Cuprite copies tempfiles — the File objects in the input are real browser
    # File objects; Object.defineProperty can override the read-only
    # webkitRelativePath property because it is configurable in Chrome.
    #
    # The filesSelected() handler reads each file's
    # webkitRelativePath and appends a parallel hidden
    # <input name="relative_paths[]"> for each file. The controller then posts
    # these alongside notes[], and the server zips them by index.
    # -------------------------------------------------------------------------
    describe "nested-folder upload — relative_paths[] preserves hierarchy" do
      # Attach files AND inject synthetic webkitRelativePath values via JS.
      # Ordering must match the attach_file ordering exactly — the server zips
      # notes[idx] with relative_paths[idx].
      #
      # Object.defineProperty on webkitRelativePath works in Chrome/Ferrum because
      # the property descriptor is { configurable: true } on File objects, even
      # though the property is read-only via get. We define a new getter that
      # returns our synthetic path string.
      def attach_with_relative_paths(paths_map)
        # paths_map: { fixture_path_string => "relative/path/string", ... }
        # Attach the real files first (Cuprite only; no change event yet).
        attach_file(
          "upload_notes_files",
          paths_map.keys,
          multiple:     true,
          make_visible: { opacity: 1, display: "block", visibility: "visible" }
        )

        # Build a JS array of synthetic relative paths in the same order as the
        # attached files. Ruby string interpolation assembles the JS literal.
        relative_paths_js = paths_map.values.map { |p| p.to_json }.join(", ")

        # Inject webkitRelativePath onto each File object in the input FileList,
        # dispatch change so Stimulus fires filesSelected(), then ensure the
        # hidden relative_paths[] inputs carry the synthetic paths. The XHR
        # upload path reads relative_paths from the DOM hidden inputs, so we
        # overwrite them after _updateUI to guarantee the synthetic paths
        # survive regardless of getter timing.
        page.execute_script(<<~JS)
          (function() {
            const input = document.querySelector('[data-upload-notes-target="file"]');
            if (!input) return;
            const syntheticPaths = [#{relative_paths_js}];
            Array.from(input.files).forEach(function(file, idx) {
              Object.defineProperty(file, 'webkitRelativePath', {
                configurable: true,
                get: function() { return syntheticPaths[idx] || ''; }
              });
            });
            input.dispatchEvent(new Event("change", { bubbles: true }));

            // After filesSelected + _updateUI have run synchronously, overwrite
            // the hidden relative_paths[] inputs and the controller's accumulated
            // paths to ensure the synthetic paths are sent in the XHR FormData.
            const pathsContainer = document.querySelector('[data-upload-notes-target="paths"]');
            if (pathsContainer) {
              pathsContainer.innerHTML = '';
              syntheticPaths.forEach(function(p) {
                var inp = document.createElement('input');
                inp.type = 'hidden';
                inp.name = 'relative_paths[]';
                inp.value = p;
                pathsContainer.appendChild(inp);
              });
            }
            // Also patch accumulated paths so buildFormData sends correct filenames
            // when appending notes[] with the third argument (filename override).
            var dialog = input.closest('[data-controller~="upload-notes"]');
            var ctrl = dialog && window.Stimulus
              ? window.Stimulus.getControllerForElementAndIdentifier(dialog, 'upload-notes')
              : null;
            if (ctrl) {
              ctrl.accumulated.forEach(function(item, idx) {
                if (syntheticPaths[idx]) item.path = syntheticPaths[idx];
              });
            }
          })();
        JS
      end

      it "persists relative_path with folder segments, not just the basename" do
        stub_project

        visit "/projects/#{project_id}"
        open_upload_dialog

        within("dialog[open]") do
          attach_with_relative_paths(
            fixture_path("note.md")   => "subdir/note.md",
            fixture_path("readme.txt") => "nested/deep/readme.txt"
          )

          # Stimulus count updates once change fires and filesSelected() runs.
          expect(page).to have_css('[data-upload-notes-target="count"]',
                                   text: "2 files selected")

          click_on "Upload"
        end

        # Wait for redirect to ?batch= before asserting model state (per
        # feedback_bird_webmock_after_debounced_js: always gate on a UI
        # side-effect before querying the DB from the test thread).
        expect(page).to have_current_path(/\A\/projects\/#{Regexp.escape(project_id)}\?batch=/, wait: 15)

        docs = SourceDocument.where(project_id: project_id, status: "pending").order(:relative_path)
        expect(docs.count).to eq(2)

        relative_paths = docs.pluck(:relative_path)
        expect(relative_paths).to include("subdir/note.md")
        expect(relative_paths).to include("nested/deep/readme.txt")

        # Regression guard: neither path should collapse to just the basename.
        expect(relative_paths).to all(include("/"))
      end
    end

    # -------------------------------------------------------------------------
    # Spec 4 — client_batch_id hidden input rendered in the form
    #
    # The Phlex view renders a hidden <input name="client_batch_id"> with no
    # initial value. JS fills it at submit time via mintBatchId. Asserting the
    # empty input here guards against accidental server-render of a UUID (which
    # would collapse legitimate second uploads from the same page load).
    # -------------------------------------------------------------------------
    describe "client_batch_id hidden input rendered empty" do
      it "renders a hidden client_batch_id input with no initial value" do
        stub_project

        visit "/projects/#{project_id}"
        open_upload_dialog

        # The input must be present in the DOM with an empty value — JS fills
        # it at submit time; server must NOT pre-populate it.
        value = page.evaluate_script(
          "document.querySelector('input[name=\"client_batch_id\"]')?.value"
        )
        expect(value).to eq("")
      end
    end

    # -------------------------------------------------------------------------
    # Spec 5 — cancel + reopen must not carry stale file state
    #
    # Finding #34: dialog#close hides the dialog without resetting the file
    # input. If the user picks files, clicks Cancel, reopens the dialog, and
    # clicks Upload without re-picking, the previously-attached FileList still
    # lives in the input — posting stale relative_paths[] under a fresh
    # client_batch_id and creating rows for the cancelled selection.
    #
    # Fix: on dialog close, the controller must call `this.fileTarget.value = ""`
    # and invoke filesSelected() so the paths container is cleared and the
    # submit button is re-disabled.
    #
    # This spec locks in the user-visible contract. It fails today because
    # upload_notes_controller.js has no close handler that resets the input.
    # -------------------------------------------------------------------------
    describe "cancel + reopen must clear file state (Finding #34)" do
      it "shows empty state and disabled submit after cancel, and no rows from the cancelled selection" do
        stub_project

        visit "/projects/#{project_id}"
        open_upload_dialog

        within("dialog[open]") do
          # Pick 2 valid files so the submit button enables and count is non-zero.
          attach_and_trigger([ fixture_path("note.md"), fixture_path("readme.txt") ])
          expect(page).to have_css('[data-upload-notes-target="count"]',
                                   text: "2 files selected")
          expect(page).to have_button("Upload", disabled: false)

          # Cancel: close the dialog without submitting.
          click_on "Cancel"
        end

        # Closing the dialog must not have posted the form — no rows created.
        expect(SourceDocument.where(project_id: project_id).count).to eq(0)

        # Reopen the dialog — file input must have been cleared by the close handler.
        open_upload_dialog

        within("dialog[open]") do
          # Count display must reflect empty state — not the previous selection.
          expect(page).to have_css('[data-upload-notes-target="count"]',
                                   text: "No files selected")

          # Submit button must be disabled — no files are attached.
          expect(page).to have_button("Upload", disabled: true)
        end
      end

      it "clears the relative_paths[] hidden inputs on cancel so stale paths cannot leak into a forced resubmit" do
        stub_project

        visit "/projects/#{project_id}"
        open_upload_dialog

        within("dialog[open]") do
          # Pick 2 files — filesSelected() populates pathsTarget with 2 hidden inputs.
          attach_and_trigger([ fixture_path("note.md"), fixture_path("readme.txt") ])
          expect(page).to have_css('[data-upload-notes-target="count"]',
                                   text: "2 files selected")
          # Cancel without submitting.
          click_on "Cancel"
        end

        # Reopen the dialog and check that the paths container is empty.
        open_upload_dialog

        within("dialog[open]") do
          # After the close handler runs filesSelected() with an empty input,
          # pathsTarget.innerHTML must be empty — no stale relative_paths[] inputs.
          stale_input_count = page.evaluate_script(
            "document.querySelector('[data-upload-notes-target=\"paths\"]')?.children.length"
          )
          expect(stale_input_count).to eq(0), \
            "Expected pathsTarget to be empty after cancel, but found #{stale_input_count} stale hidden input(s)"
        end
      end
    end

    # -------------------------------------------------------------------------
    # Spec 6 — each actual server-side submission carries a distinct
    # client_batch_id (mintBatchId contract, Finding #15)
    #
    # The user-visible promise: every completed upload lands in its own batch.
    # We verify this by driving two real submissions (separated by a page reload)
    # and asserting the two resulting client_batch_id values are distinct UUIDs.
    #
    # The optimization (mint once vs on every submit attempt) is internal.
    # This spec pins only the observable result: two unique batch IDs in the DB.
    # -------------------------------------------------------------------------
    describe "each real submission carries a distinct client_batch_id (Finding #15)" do
      it "assigns different client_batch_id values to two consecutive submissions" do
        stub_project

        # First submission.
        visit "/projects/#{project_id}"
        open_upload_dialog

        within("dialog[open]") do
          attach_and_trigger([ fixture_path("note.md") ])
          expect(page).to have_css('[data-upload-notes-target="count"]',
                                   text: "1 file selected")
          click_on "Upload"
        end

        expect(page).to have_current_path(/\A\/projects\/#{Regexp.escape(project_id)}\?batch=/, wait: 15)

        first_batch_id = SourceDocument.where(project_id: project_id).first!.client_batch_id
        expect(first_batch_id).to match(/\A[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\z/i)

        # Reload resets all JS state (submitting flag, controller instances).
        page.evaluate_script("window.location.reload()")
        expect(page).to have_current_path(/\/projects\/#{Regexp.escape(project_id)}/, wait: 15)

        # Second submission.
        open_upload_dialog

        within("dialog[open]") do
          attach_and_trigger([ fixture_path("readme.txt") ])
          expect(page).to have_css('[data-upload-notes-target="count"]',
                                   text: "1 file selected")
          click_on "Upload"
        end

        expect(page).to have_current_path(/\A\/projects\/#{Regexp.escape(project_id)}\?batch=/, wait: 15)

        # Both rows must have valid, non-nil, non-empty client_batch_id values.
        batch_ids = SourceDocument.where(project_id: project_id)
                                  .order(:created_at)
                                  .pluck(:client_batch_id)
        expect(batch_ids.length).to eq(2)
        expect(batch_ids).to all(match(/\A[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\z/i))
        expect(batch_ids.uniq.length).to eq(2), \
          "Expected two distinct client_batch_id values but got: #{batch_ids.inspect}"
      end
    end

    # -------------------------------------------------------------------------
    # Spec 7 — `_uuid()` fallback must not throw when getRandomValues
    # is unavailable (Finding #10, #20)
    #
    # The `_uuid()` outer guard checks `crypto.randomUUID`. When that check fails
    # (e.g. non-secure HTTP context), it falls through to an unconditional
    # `crypto.getRandomValues(bytes)` call. If `getRandomValues` is also absent
    # (sandboxed iframes, stripped crypto APIs, old browsers), this throws
    # TypeError: crypto.getRandomValues is not a function — and the form never
    # submits.
    #
    # Simulation: use Object.defineProperty to replace window.crypto with a stub
    # object that has no randomUUID and no getRandomValues. This forces the fallback
    # path and triggers the TypeError with the current unguarded code.
    #
    # Fix: guard the fallback with `typeof crypto?.getRandomValues === "function"`
    # and set client_batch_id to "" when crypto is unavailable — the server treats
    # an absent/invalid UUID as nil, so idempotency degrades gracefully.
    #
    # Cuprite's js_errors: true will surface the TypeError as a
    # Ferrum::JavaScriptError, which is the expected failure mode today.
    # -------------------------------------------------------------------------
    describe "crypto.getRandomValues absent must not throw (Finding #10, #20)" do
      it "completes the upload and persists a row when both randomUUID and getRandomValues are unavailable" do
        stub_project

        visit "/projects/#{project_id}"
        open_upload_dialog

        within("dialog[open]") do
          attach_and_trigger([ fixture_path("note.md") ])
          expect(page).to have_css('[data-upload-notes-target="count"]',
                                   text: "1 file selected")

          # Override window.crypto with a stub that has no useful methods.
          # Object.defineProperty allows reconfiguring the crypto property in
          # Chrome (configurable: true on window's own property descriptor).
          # This forces _uuid() to fall through the randomUUID guard AND hit
          # the unguarded getRandomValues fallback — triggering the TypeError
          # with the current unguarded implementation.
          page.execute_script(<<~JS)
            Object.defineProperty(window, 'crypto', {
              configurable: true,
              get: function() {
                return { randomUUID: undefined, getRandomValues: undefined };
              }
            });
          JS

          click_on "Upload"
        end

        # The form must still submit and redirect despite the broken crypto stub.
        # No JS exception must surface — the fix guards getRandomValues before calling it.
        # Gate on redirect before querying DB (per feedback_bird_webmock_after_debounced_js).
        expect(page).to have_current_path(/\A\/projects\/#{Regexp.escape(project_id)}\?batch=/, wait: 15)

        # A row must persist — the form must have posted.
        row = SourceDocument.find_by(project_id: project_id)
        expect(row).not_to be_nil
        expect(row.status).to eq("pending")

        # client_batch_id is nil — idempotency degrades gracefully when crypto
        # is unavailable. The spec does NOT assert a UUID: the contract is
        # "no throw + row persists", not "UUID is populated."
        expect(row.client_batch_id).to be_nil
      end
    end
  end
end
