# frozen_string_literal: true

# Modal "Create Project" dialog rendered inside ProjectsIndexView.
#
# Initial state — no kwargs: an empty, closed <dialog> ready for the
# `+ New Project` button click to call dialog#open (Stimulus showModal()).
#
# Validation-error state — `open: true`, `alert: <msg>`, plus `form_name` /
# `form_description`: the dialog re-renders open with the user's typed
# values preserved and an inline alert visible inside the dialog so the
# 422 path keeps the full page chrome intact (header, project list, CTA)
# instead of replacing the document with just the dialog frame.
#
# The form posts via default Turbo Drive (no turbo-frame wrapper, no
# `data-turbo-frame=_top`) so a 422 response simply re-renders the full
# ProjectsIndexView and a 302 redirect navigates as usual.
class NewProjectDialogComponent < ApplicationView
  include SharedClasses

  DIALOG      = "bg-background text-foreground p-10 rounded border border-foreground/15 max-w-lg w-full backdrop:bg-foreground/50"
  TITLE       = "text-3xl font-semibold tracking-tight mb-2"
  HELPER      = "text-sm text-muted mb-8"
  FIELD_GROUP = "mb-6"
  LABEL       = "block text-xs font-medium tracking-[0.12em] uppercase text-muted mb-2"
  INPUT       = "w-full border border-foreground/15 rounded px-3 py-2 bg-transparent text-foreground placeholder-muted focus:outline-none focus:border-accent focus:ring-1 focus:ring-accent transition-colors"
  TEXTAREA    = "w-full border border-foreground/15 rounded px-3 py-2 bg-transparent text-foreground placeholder-muted min-h-[6rem] focus:outline-none focus:border-accent focus:ring-1 focus:ring-accent transition-colors resize-y"
  FOOTER      = "flex justify-end gap-3 mt-8"
  CANCEL_BTN  = "inline-flex items-center justify-center border border-foreground/15 px-5 py-2 rounded text-sm hover:bg-foreground/5 focus:outline-none focus:ring-2 focus:ring-foreground/30 transition-colors"
  SUBMIT_BTN  = "inline-flex items-center justify-center bg-accent text-background font-medium px-5 py-2 rounded text-sm tracking-wide hover:bg-accent/90 focus:outline-none focus:ring-2 focus:ring-accent focus:ring-offset-2 focus:ring-offset-background transition-colors"

  def initialize(form_name: nil, form_use_case: nil, open: false, alert: nil)
    @form_name        = form_name.to_s
    @form_use_case    = form_use_case.to_s
    @open             = open
    @alert            = alert
  end

  def view_template
    dialog_attrs = { class: DIALOG, data: { dialog_target: "dialog" } }
    dialog_attrs[:open] = true if @open

    dialog(**dialog_attrs) do
      if @alert
        div(id: "flash-alert", class: FLASH_ALERT, role: "alert") { @alert }
      end

      h2(class: TITLE) { "Create Project" }
      p(class: HELPER) do
        "Give your project a name and describe the use case."
      end

      form(action: projects_path, method: "post", data: { action: "submit->dialog#submit" }) do
        input(type: "hidden", name: "authenticity_token", value: form_authenticity_token)

        div(class: FIELD_GROUP) do
          label(for: "project_name", class: LABEL) { "Name" }
          input(
            type:        "text",
            id:          "project_name",
            name:        "project[name]",
            class:       INPUT,
            placeholder: "e.g. Demo project",
            required:    true,
            value:       @form_name
          )
        end

        div(class: FIELD_GROUP) do
          label(for: "project_use_case", class: LABEL) { "Use case" }
          textarea(
            id:          "project_use_case",
            name:        "project[use_case]",
            class:       TEXTAREA,
            placeholder: "e.g. solar panel monitoring, data governance"
          ) { @form_use_case }
        end

        div(class: FOOTER) do
          button(
            type:  "button",
            class: CANCEL_BTN,
            data:  { action: "dialog#close" }
          ) { "Cancel" }
          button(type: "submit", class: SUBMIT_BTN) { "Create" }
        end
      end
    end
  end
end
