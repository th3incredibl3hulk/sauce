# frozen_string_literal: true

module Tabs
  class OverlaysPanelComponent < ApplicationView
    include SharedClasses

    PANEL       = "py-10"
    LIST_COL    = "overflow-y-auto pr-3 max-h-[calc(100vh-16rem)]"

    CARD        = "border border-foreground/10 rounded p-5 mb-3 transition-colors hover:border-foreground/25"
    CARD_APPLIED = "border border-green-500/25 bg-green-500/[0.02] rounded p-5 mb-3"
    CARD_NAME   = "text-sm font-semibold tracking-tight text-foreground"
    CARD_VER    = "ml-2 text-[10px] uppercase tracking-[0.1em] text-foreground/40"
    CARD_META   = "mt-2 flex gap-4"
    CARD_STAT   = "text-[10px] uppercase tracking-[0.12em] text-foreground/40"
    CARD_COUNT  = "text-foreground/70 font-medium"

    STATUS_WRAP = "mt-3 flex items-center justify-between"
    STATUS_PILL = "flex items-center gap-1.5"
    STATUS_DOT_ON  = "inline-block w-2 h-2 rounded-full bg-green-500"
    STATUS_DOT_OFF = "inline-block w-2 h-2 rounded-full bg-foreground/15"
    STATUS_LABEL   = "text-[10px] uppercase tracking-[0.12em] text-foreground/40"

    ACTION_BTN     = "text-[10px] uppercase tracking-[0.12em] font-medium px-2.5 py-1 rounded border transition-colors"
    APPLY_BTN      = "#{ACTION_BTN} border-foreground/15 text-foreground/50 hover:bg-foreground/5"
    DEACTIVATE_BTN = "#{ACTION_BTN} border-foreground/15 text-foreground/40 hover:bg-foreground/5"
    ACTIVATE_BTN   = "#{ACTION_BTN} border-green-500/30 text-green-600 hover:bg-green-500/5"

    def initialize(active:, project:, ontologies:, unavailable:, applied_overlays: Set.new, active_overlays: Set.new)
      @active           = active
      @project          = project
      @ontologies       = ontologies || []
      @unavailable      = unavailable
      @applied_overlays = applied_overlays || Set.new
      @active_overlays  = active_overlays || Set.new
    end

    def view_template
      section(
        role:  "tabpanel",
        data:  { tab_panel: "overlays" },
        class: "#{PANEL}#{@active ? '' : ' hidden'}"
      ) do
        if @unavailable
          render_unavailable
        elsif @ontologies.empty?
          render_empty
        else
          render_list
        end
      end
    end

    private

    def render_unavailable
      div(role: "alert", class: ALERT_WRAP) { "Ontologies unavailable" }
    end

    def render_empty
      div(class: EMPTY_WRAP) do
        p(class: EMPTY_HEAD) { "No ontologies available." }
        p(class: EMPTY_SUB)  { "Ontologies define entity types and relationships." }
      end
    end

    def render_list
      div(class: LIST_COL) do
        @ontologies.each do |ont|
          name = ont["name"].to_s
          applied = @applied_overlays.include?(name)
          has_entities = Array(ont["entity_types"]).size.positive?

          is_active = applied && @active_overlays.include?(name)

          div(class: is_active ? CARD_APPLIED : CARD) do
            a(
              href:  project_path(@project["id"], tab: "overlays", overlay: name),
              class: "block",
              data:  { turbo_frame: "overlay-schema" }
            ) do
              div(class: "flex items-center") do
                span(class: CARD_NAME) { display_name(name) }
                if ont["version"].to_s.present?
                  span(class: CARD_VER) { "v#{ont['version']}" }
                end
              end

              div(class: CARD_META) do
                entity_count = Array(ont["entity_types"]).size
                edge_count = Array(ont["edge_types"]).size

                span(class: CARD_STAT) do
                  span(class: CARD_COUNT) { entity_count.to_s }
                  plain " entities"
                end
                span(class: CARD_STAT) do
                  span(class: CARD_COUNT) { edge_count.to_s }
                  plain " relations"
                end
              end
            end

            div(class: STATUS_WRAP) do
              div(class: STATUS_PILL) do
                if is_active
                  span(class: STATUS_DOT_ON) { }
                  span(class: STATUS_LABEL) { "Active" }
                elsif applied
                  span(class: STATUS_DOT_OFF) { }
                  span(class: STATUS_LABEL) { "Applied" }
                else
                  span(class: STATUS_DOT_OFF) { }
                  span(class: STATUS_LABEL) { "Not applied" }
                end
              end

              if is_active
                render_toggle_button(name, deactivate: true)
              elsif applied
                render_toggle_button(name, deactivate: false)
              elsif has_entities
                render_apply_button(name)
              end
            end
          end
        end
      end
    end

    def render_toggle_button(name, deactivate:)
      form(
        action: project_toggle_overlay_path(@project["id"], overlay: name),
        method: "post",
        class: "inline",
        data: { turbo: "false" }
      ) do
        input(type: "hidden", name: "authenticity_token", value: form_authenticity_token)
        button(type: "submit", class: deactivate ? DEACTIVATE_BTN : ACTIVATE_BTN) do
          plain(deactivate ? "Deactivate" : "Activate")
        end
      end
    end

    def render_apply_button(name)
      form(
        action: project_apply_overlay_path(@project["id"], overlay: name),
        method: "post",
        class: "inline",
        data: { turbo: "false" }
      ) do
        input(type: "hidden", name: "authenticity_token", value: form_authenticity_token)
        button(type: "submit", class: APPLY_BTN) { "Apply" }
      end
    end

    def display_name(name)
      name
    end
  end
end
