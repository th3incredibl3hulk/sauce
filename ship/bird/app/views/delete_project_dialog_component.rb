# frozen_string_literal: true

class DeleteProjectDialogComponent < ApplicationView
  DIALOG     = "bg-background text-foreground p-10 rounded border border-foreground/15 max-w-lg w-full backdrop:bg-foreground/50"
  TITLE      = "text-2xl font-semibold tracking-tight mb-4"
  BODY       = "text-sm text-muted mb-8"
  FOOTER     = "flex justify-end gap-3"
  CANCEL_BTN = "inline-flex items-center justify-center border border-foreground/15 px-5 py-2 rounded text-sm hover:bg-foreground/5 focus:outline-none focus:ring-2 focus:ring-foreground/30 transition-colors"
  DELETE_BTN = "inline-flex items-center justify-center bg-accent text-background font-medium px-5 py-2 rounded text-sm tracking-wide hover:bg-accent/90 focus:outline-none focus:ring-2 focus:ring-accent focus:ring-offset-2 focus:ring-offset-background transition-colors"

  def initialize(project:)
    @project = project
  end

  def view_template
    dialog(class: DIALOG, data: { dialog_target: "dialog" }) do
      h2(class: TITLE) { "Delete project" }
      p(class: BODY) do
        "This will permanently delete \"#{@project['name']}\" and all of its notes. This cannot be undone."
      end

      form(action: project_path(@project["id"]), method: "post", data: { action: "submit->dialog#submit" }) do
        input(type: "hidden", name: "_method", value: "delete")
        input(type: "hidden", name: "authenticity_token", value: form_authenticity_token)

        div(class: FOOTER) do
          button(type: "button", class: CANCEL_BTN, data: { action: "dialog#close" }) { "Cancel" }
          button(type: "submit", class: DELETE_BTN) { "Delete project" }
        end
      end
    end
  end
end
