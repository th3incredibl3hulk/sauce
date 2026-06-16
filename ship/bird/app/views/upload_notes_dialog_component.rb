# frozen_string_literal: true

# UploadNotesDialogComponent
#
# Phlex dialog for uploading a folder of notes. Mirrors the structure of
# NewProjectDialogComponent. Stage 3 will mount this on the project show
# page; for now it just needs to render correctly in isolation.
#
# TODO: designer pass over upload dialog UX
class UploadNotesDialogComponent < ApplicationView
  include SharedClasses

  DIALOG        = "bg-background text-foreground p-10 rounded border border-foreground/15 max-w-lg w-full backdrop:bg-foreground/50"
  TITLE         = "text-3xl font-semibold tracking-tight mb-3"
  HELPER        = "text-sm text-muted mb-6"
  FIELD_GROUP   = "mb-6"
  LABEL         = "block text-xs font-medium tracking-[0.12em] uppercase text-muted mb-2"
  DROP_ZONE     = "flex flex-col items-center justify-center gap-3 w-full border border-dashed border-foreground/25 rounded px-4 py-6 transition-colors text-center"
  DROP_ZONE_ICO = "text-muted"
  DROP_ZONE_BTN     = "inline-flex items-center gap-1.5 px-4 py-2 rounded border border-foreground/15 text-sm font-medium hover:bg-foreground/5 transition-colors cursor-pointer"
  MODE_TOGGLE       = "text-xs text-muted hover:text-foreground underline underline-offset-2 cursor-pointer transition-colors"
  DROP_ZONE_SUB = "text-xs text-muted"
  COUNT         = "text-xs text-muted mt-2"
  FOOTER        = "flex flex-col items-end gap-2 mt-8"
  FOOTER_BTNS   = "flex justify-end gap-3 w-full"
  HINT          = "text-xs text-muted"
  CANCEL_BTN    = "inline-flex items-center justify-center border border-foreground/15 px-5 py-2 rounded text-sm hover:bg-foreground/5 focus:outline-none focus:ring-2 focus:ring-foreground/30 transition-colors"
  SUBMIT_BTN    = "inline-flex items-center justify-center bg-accent text-background font-medium px-5 py-2 rounded text-sm tracking-wide hover:bg-accent/90 focus:outline-none focus:ring-2 focus:ring-accent focus:ring-offset-2 focus:ring-offset-background transition-colors disabled:opacity-50 disabled:cursor-not-allowed"

  SELECT_WRAP   = "mb-6"
  SELECT_LABEL  = "block text-xs font-medium tracking-[0.12em] uppercase text-muted mb-2"
  SELECT_FIELD  = "w-full appearance-none rounded border border-foreground/15 bg-background px-3 py-2 pr-8 text-sm text-foreground focus:outline-none focus:ring-2 focus:ring-accent/30 transition-colors cursor-pointer"

  def initialize(project:, ontologies: [], active_overlays: Set.new)
    @project = project
    @ontologies = ontologies || []
    @active_overlays = active_overlays || Set.new
  end

  # TODO: designer pass over upload dialog UX
  def view_template
    dialog(
      class: DIALOG,
      data:  { controller: "upload-notes" }
    ) do
      h2(class: TITLE) { "Upload Document" }
      p(class: HELPER) do
        "Pick files or a folder to upload. Markdown and text files will be extracted; other files are skipped."
      end

      form(
        action:  project_notes_upload_path(@project["id"]),
        method:  "post",
        enctype: "multipart/form-data",
        data:    { action: "submit->upload-notes#mintBatchId submit->upload-dialog#submit" }
      ) do
        input(type: "hidden", name: "authenticity_token", value: form_authenticity_token)
        # client_batch_id idempotency guard — value left blank here;
        # upload-notes#mintBatchId fills it with crypto.randomUUID() on submit
        # so each form submission gets a fresh UUID (page-reload = new batch).
        input(type: "hidden", name: "client_batch_id", data: { upload_notes_target: "clientBatchId" })

        div(class: FIELD_GROUP) do
          label(for: "upload_notes_files", class: LABEL) { "Files" }

          div(class: DROP_ZONE) do
            span(class: DROP_ZONE_ICO, "aria-hidden": "true") do
              raw(<<~SVG.html_safe)
                <svg xmlns="http://www.w3.org/2000/svg" width="24" height="24" fill="none" viewBox="0 0 24 24" stroke="currentColor" stroke-width="1.5" aria-hidden="true">
                  <path stroke-linecap="round" stroke-linejoin="round" d="M3 16.5v2.25A2.25 2.25 0 0 0 5.25 21h13.5A2.25 2.25 0 0 0 21 18.75V16.5m-13.5-9L12 3m0 0 4.5 4.5M12 3v13.5" />
                </svg>
              SVG
            end

            label(
              for: "upload_notes_files",
              class: DROP_ZONE_BTN,
              data: { upload_notes_target: "browseLabel" }
            ) { "Add files" }

            button(
              type: "button",
              class: MODE_TOGGLE,
              data: { action: "upload-notes#switchMode", upload_notes_target: "modeToggle" }
            ) { "or add a folder" }

            span(class: DROP_ZONE_SUB) { ".md, .txt, and other text formats" }
          end

          input(
            type:     "file",
            id:       "upload_notes_files",
            name:     "notes[]",
            class:    "sr-only",
            multiple: true,
            data:     {
              upload_notes_target:      "file",
              action:                   "change->upload-notes#filesSelected",
              allowed_extensions:       SourceDocument::ALLOWED_EXTENSIONS.to_a.join(",")
            }
          )
          input(
            type:     "file",
            id:       "upload_notes_folder",
            name:     "notes[]",
            class:    "sr-only",
            webkitdirectory: true,
            data:     {
              upload_notes_target:      "folder",
              action:                   "change->upload-notes#filesSelected",
              allowed_extensions:       SourceDocument::ALLOWED_EXTENSIONS.to_a.join(",")
            }
          )
          # Container for relative_paths[] hidden inputs populated by the
          # upload-notes Stimulus controller at filesSelected() time.
          # One hidden input per file preserves webkitRelativePath folder hierarchy.
          span(class: "hidden", data: { upload_notes_target: "paths" })
          p(
            class: COUNT,
            data:  { upload_notes_target: "count" }
          ) { "No files selected" }

          div(
            class: "mt-3 max-h-[160px] overflow-y-auto",
            data: { upload_notes_target: "fileList" }
          )
        end

        render_overlay_select if @ontologies.any?

        div(class: FOOTER) do
          # Hint shown when no valid files are selected; Stimulus toggles visibility.
          p(
            class: "#{HINT} hidden",
            data:  { upload_notes_target: "hint" }
          ) { "Pick at least one .md, .txt, or other allowed file" }

          div(class: FOOTER_BTNS) do
            button(
              type:  "button",
              class: CANCEL_BTN,
              data:  { action: "upload-dialog#close" }
            ) { "Cancel" }
            button(
              type:     "submit",
              class:    SUBMIT_BTN,
              disabled: true,
              data:     { upload_notes_target: "submit" }
            ) { "Upload" }
          end
        end
      end
    end
  end

  private

  def render_overlay_select
    default_overlay = @ontologies.find { |o| @active_overlays.include?(o["name"]) }
    default_name = default_overlay&.dig("name") ||
                   @ontologies.find { |o| o["name"] == Ontology::DEFAULT_OVERLAY }&.dig("name") ||
                   @ontologies.first&.dig("name")

    div(class: SELECT_WRAP) do
      label(for: "upload_overlay", class: SELECT_LABEL) { "Ontology" }
      div(class: "relative") do
        select(
          id:    "upload_overlay",
          name:  "overlay",
          class: SELECT_FIELD,
          style: "-webkit-appearance: none; -moz-appearance: none; appearance: none"
        ) do
          @ontologies.each do |ont|
            name = ont["name"]
            if name == default_name
              option(value: name, selected: true) { name }
            else
              option(value: name) { name }
            end
          end
        end
        # Custom chevron (the native one is hidden by appearance-none)
        div(class: "pointer-events-none absolute inset-y-0 right-0 flex items-center pr-3 text-foreground/30") do
          raw(<<~SVG.html_safe)
            <svg width="12" height="12" viewBox="0 0 12 12" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round"><path d="M3 4.5L6 7.5L9 4.5"/></svg>
          SVG
        end
      end
    end
  end
end
