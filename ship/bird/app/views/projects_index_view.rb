# frozen_string_literal: true

class ProjectsIndexView < ApplicationView
  include SharedClasses

  HEADER_ROW = "flex flex-col gap-4 md:flex-row md:items-center md:justify-between mb-10"
  SUBTITLE   = "mt-2 text-sm text-foreground/50 max-w-xl"
  CTA_BUTTON = "inline-flex items-center justify-center border border-foreground/15 text-foreground font-medium px-4 py-2 rounded text-sm hover:bg-foreground/5 focus:outline-none focus:ring-2 focus:ring-foreground/20 transition-colors"
  EMPTY_WRAPPER    = "py-20 border-t border-foreground/10"
  EMPTY_HEADLINE   = "text-3xl font-light text-foreground/30 tracking-tight"
  EMPTY_SUBLINE    = "mt-3 text-xs tracking-[0.14em] uppercase text-foreground/40"
  CARD_GRID        = "grid grid-cols-1 md:grid-cols-2 lg:grid-cols-3 gap-px bg-foreground/10 border border-foreground/10 rounded"
  CARD             = "group relative block bg-background p-6 hover:bg-foreground/[0.02] transition-colors duration-150"
  CARD_TITLE       = "text-sm font-semibold tracking-tight text-foreground"
  CARD_DESCRIPTION = "mt-1.5 text-xs text-foreground/40 line-clamp-2"
  DELETE_WRAP      = "absolute top-3 right-3 opacity-0 group-hover:opacity-100 transition-opacity duration-150"
  DELETE_BTN       = "p-1.5 rounded text-foreground/30 hover:text-foreground/70 hover:bg-foreground/10 transition-colors focus:outline-none"
  CONFIRM_DIALOG   = "bg-background text-foreground p-6 rounded border border-foreground/15 max-w-sm w-full backdrop:bg-foreground/50"
  CONFIRM_MSG      = "text-sm text-foreground mb-5"
  CONFIRM_BTNS     = "flex justify-end gap-2"
  CONFIRM_CANCEL   = "inline-flex items-center justify-center border border-foreground/15 px-4 py-2 rounded text-sm hover:bg-foreground/5 transition-colors"
  CONFIRM_DELETE   = "inline-flex items-center justify-center bg-accent text-background font-medium px-4 py-2 rounded text-sm hover:bg-accent/90 transition-colors"

  def initialize(
    projects:,
    flash_alert:             nil,
    flash_notice:            nil,
    dialog_open:             false,
    dialog_alert:            nil,
    dialog_form_name:        nil,
    dialog_form_use_case:    nil
  )
    @projects             = projects
    @flash_alert          = flash_alert
    @flash_notice         = flash_notice
    @dialog_open          = dialog_open
    @dialog_alert         = dialog_alert
    @dialog_form_name     = dialog_form_name
    @dialog_form_use_case = dialog_form_use_case
  end

  def view_template
    div(class: PAGE_CONTAINER, data: { controller: "dialog" }) do
      header(class: HEADER_ROW) do
        div do
          h1(class: HEADING) { "Projects" }
          p(class: SUBTITLE) do
            "Gather context (knowledge, facts, ontologies) and expose it to your agents."
          end
        end
        button(
          class: CTA_BUTTON,
          data: { action: "click->dialog#open" }
        ) { "+ New Project" }
      end

      if @flash_alert
        div(id: "flash-alert", class: FLASH_ALERT, role: "alert") { @flash_alert }
      end
      if @flash_notice
        div(id: "flash-notice", class: FLASH_NOTICE, role: "status") { @flash_notice }
      end

      if @projects.empty?
        div(class: EMPTY_WRAPPER) do
          p(class: EMPTY_HEADLINE) { "No projects yet." }
          p(class: EMPTY_SUBLINE) { "Click + New Project to begin." }
        end
      else
        div(class: CARD_GRID) do
          @projects.each do |project|
            if project["id"].blank?
              Rails.logger.warn("[ProjectsIndexView] project missing id, skipping card")
              next
            end

            div(class: CARD, data: { project_card: "", controller: "confirm-delete" }) do
              a(href: project_path(project["id"]), class: "block") do
                h2(class: CARD_TITLE) { project["name"] }
                if project["description"].present?
                  p(class: CARD_DESCRIPTION) { project["description"] }
                end
              end

              div(class: DELETE_WRAP) do
                button(
                  type:           "button",
                  class:          DELETE_BTN,
                  "aria-label":   "Delete project",
                  data:           { action: "click->confirm-delete#open" }
                ) do
                  raw(<<~SVG.html_safe)
                    <svg xmlns="http://www.w3.org/2000/svg" width="16" height="16" fill="none" viewBox="0 0 24 24" stroke="currentColor" stroke-width="1.5">
                      <path stroke-linecap="round" stroke-linejoin="round" d="m14.74 9-.346 9m-4.788 0L9.26 9m9.968-3.21c.342.052.682.107 1.022.166m-1.022-.165L18.16 19.673a2.25 2.25 0 0 1-2.244 2.077H8.084a2.25 2.25 0 0 1-2.244-2.077L4.772 5.79m14.456 0a48.108 48.108 0 0 0-3.478-.397m-12 .562c.34-.059.68-.114 1.022-.165m0 0a48.11 48.11 0 0 1 3.478-.397m7.5 0v-.916c0-1.18-.91-2.164-2.09-2.201a51.964 51.964 0 0 0-3.32 0c-1.18.037-2.09 1.022-2.09 2.201v.916m7.5 0a48.667 48.667 0 0 0-7.5 0" />
                    </svg>
                  SVG
                end
              end

              dialog(class: CONFIRM_DIALOG, data: { confirm_delete_target: "dialog" }) do
                p(class: CONFIRM_MSG) { "Delete #{project['name']}?" }
                p(class: "text-xs text-muted mb-5") { "This cannot be undone." }
                div(class: CONFIRM_BTNS) do
                  button(
                    type:  "button",
                    class: CONFIRM_CANCEL,
                    data:  { action: "click->confirm-delete#close" }
                  ) { "Cancel" }
                  form(
                    action: project_path(project["id"]),
                    method: "post",
                    class:  "inline"
                  ) do
                    input(type: "hidden", name: "_method", value: "delete")
                    input(type: "hidden", name: "authenticity_token", value: form_authenticity_token)
                    button(type: "submit", class: CONFIRM_DELETE) { "Delete" }
                  end
                end
              end
            end
          end
        end
      end

      render NewProjectDialogComponent.new(
        form_name:     @dialog_form_name,
        form_use_case: @dialog_form_use_case,
        open:          @dialog_open,
        alert:         @dialog_alert
      )
    end
  end
end
