# frozen_string_literal: true

# Tabs::SearchPanelComponent — search tab.
#
# Pure view: takes pre-fetched results from the controller and renders them.
# Does NOT call BrainClient. Mirrors NotesPanelComponent's a11y pattern
# (role=tabpanel + role=alert for the unavailable state). The actual
# results region (turbo-frame#search-results + result rows / empty states)
# is delegated to SearchResultsFrameComponent so the same markup can be
# rendered standalone for typeahead frame swaps.
module Tabs
  class SearchPanelComponent < ApplicationView
    PANEL          = "py-10"
    EYEBROW        = "text-[10px] uppercase tracking-[0.18em] text-foreground/45 mb-6"
    FORM_WRAP      = "mb-8"
    FORM_INPUT     = "w-full bg-transparent border-b border-foreground/15 py-2.5 text-base text-foreground " \
                     "placeholder:text-foreground/30 placeholder:font-light " \
                     "focus:outline-none focus:border-foreground/40 transition-all"
    FORM_BUTTON    = "sr-only"
    FORM_HINT      = "mt-3 text-[10px] tracking-[0.08em] text-foreground/30 font-light"

    RESULTS_FRAME_ID = SearchResultsFrameComponent::FRAME_ID
    MIN_QUERY_LENGTH = 2
    FACETS_WRAP  = "flex flex-wrap gap-2 mt-6 mb-2"
    FACET_LABEL  = "text-[9px] uppercase tracking-[0.18em] text-foreground/35 font-medium w-full mb-1"
    FACET_CHIP   = "inline-flex items-center gap-2.5 px-3 py-1 rounded-full text-[11px] font-medium " \
                   "bg-foreground/[0.04] border border-foreground/8 text-foreground/50 " \
                   "hover:bg-foreground/[0.07] hover:text-foreground/70 hover:border-foreground/15 cursor-pointer " \
                   "transition-all duration-150 select-none"
    FACET_CHIP_ACTIVE = "inline-flex items-center gap-2.5 px-3 py-1 rounded-full text-[11px] font-medium " \
                        "bg-foreground/15 border border-foreground/25 text-foreground " \
                        "cursor-pointer transition-all duration-150 select-none"
    FACET_COUNT  = "text-[10px] tabular-nums text-foreground/25 font-normal"
    DOMAIN_CHIP  = "inline-flex items-center gap-2.5 px-3 py-1 rounded-full text-[11px] font-medium " \
                   "bg-[oklch(0.55_0.12_250/0.06)] border border-[oklch(0.55_0.12_250/0.15)] text-[oklch(0.45_0.10_250)] " \
                   "hover:bg-[oklch(0.55_0.12_250/0.10)] hover:text-[oklch(0.35_0.12_250)] hover:border-[oklch(0.55_0.12_250/0.25)] cursor-pointer " \
                   "transition-all duration-150 select-none"
    DOMAIN_CHIP_ACTIVE = "inline-flex items-center gap-2.5 px-3 py-1 rounded-full text-[11px] font-medium " \
                         "bg-[oklch(0.55_0.12_250/0.15)] border border-[oklch(0.55_0.12_250/0.30)] text-[oklch(0.35_0.14_250)] " \
                         "cursor-pointer transition-all duration-150 select-none"
    DOMAIN_COUNT = "text-[10px] tabular-nums text-[oklch(0.55_0.12_250/0.35)] font-normal"

    def initialize(active:, project_id:, query:, results:, unavailable:, note_paths: {}, active_note_id: nil, notes: [],
                   entity_type_filter: nil, domain_filter: nil, active_entity_types: nil)
      @active              = active
      @project_id          = project_id
      @query               = query.to_s
      @results             = results || []
      @unavailable         = unavailable
      @note_paths          = note_paths || {}
      @active_note_id      = active_note_id
      @notes               = notes || []
      @entity_type_filter  = entity_type_filter
      @domain_filter       = domain_filter
      @active_entity_types = active_entity_types
    end

    def view_template
      section(
        role:  "tabpanel",
        data:  { tab_panel: "search" },
        class: "#{PANEL}#{@active ? "" : " hidden"}"
      ) do
        render_form
        render_facets
        render SearchResultsFrameComponent.new(
          project_id:        @project_id,
          query:             @query,
          results:           @results,
          unavailable:       @unavailable,
          note_paths:        @note_paths,
          eager_src:         true,
          active_note_id:    @active_note_id,
          entity_type_label: @entity_type_filter,
          domain_label:      @domain_filter
        )
      end
    end

    private

    def render_form
      form(action: "/projects/#{@project_id}", method: "get", class: FORM_WRAP) do
        input(type: "hidden", name: "tab", value: "search")
        input(type: "hidden", name: "note", value: @active_note_id.to_s) if @active_note_id
        input(
          type:        "text",
          name:        "q",
          id:          "search-query-input",
          value:       @query,
          placeholder: "Search notes...",
          class:       FORM_INPUT,
          autocomplete: "off",
          spellcheck:   "false",
          data: {
            controller:                          "search-typeahead",
            action:                              "input->search-typeahead#queryChanged change->search-typeahead#queryChanged",
            "search-typeahead-project-id-value": @project_id.to_s,
            "search-typeahead-min-length-value": MIN_QUERY_LENGTH.to_s,
            "search-typeahead-frame-id-value":   RESULTS_FRAME_ID
          }
        )
        button(type: "submit", class: FORM_BUTTON, aria_label: "Submit search") do
          plain("Search")
        end
        p(class: FORM_HINT) { plain("Press Enter to search") }
      end
    end

    def render_facets
      return if entity_type_facets.empty? && domain_facets.empty?

      unless entity_type_facets.empty?
        div(class: FACETS_WRAP) do
          span(class: FACET_LABEL) { "Entity Types" }
          entity_type_facets.each do |name, count|
            active = name == @entity_type_filter
            a(href: facet_href(entity_type: active ? nil : name, domain: @domain_filter),
              class: active ? FACET_CHIP_ACTIVE : FACET_CHIP) do
              span { name }
              span(class: FACET_COUNT) { count.to_s }
            end
          end
        end
      end

      unless domain_facets.empty?
        div(class: FACETS_WRAP) do
          span(class: FACET_LABEL) { "Domains" }
          domain_facets.each do |name, count|
            active = name == @domain_filter
            a(href: facet_href(entity_type: @entity_type_filter, domain: active ? nil : name),
              class: active ? DOMAIN_CHIP_ACTIVE : DOMAIN_CHIP) do
              span { name }
              span(class: DOMAIN_COUNT) { count.to_s }
            end
          end
        end
      end
    end

    def facet_href(entity_type:, domain:)
      parts = [ "/projects/#{@project_id}?tab=search" ]
      parts << "entity_type=#{ERB::Util.url_encode(entity_type)}" if entity_type
      parts << "domain=#{ERB::Util.url_encode(domain)}" if domain
      parts.join("&")
    end

    def filtered_notes
      @filtered_notes ||= @notes.select do |n|
        next false if @entity_type_filter && n.dig("frontmatter", "entityType").to_s != @entity_type_filter
        next false if @domain_filter && n.dig("frontmatter", "domain").to_s.strip.downcase != @domain_filter
        true
      end
    end

    def notes_by_entity_type
      @notes_by_entity_type ||= if @domain_filter
        @notes.select { |n| normalize_domain(n.dig("frontmatter", "domain")) == @domain_filter }
      else
        @notes
      end
    end

    def notes_by_domain
      @notes_by_domain ||= if @entity_type_filter
        @notes.select { |n| n.dig("frontmatter", "entityType").to_s == @entity_type_filter }
      else
        @notes
      end
    end

    def normalize_domain(raw)
      raw.to_s.strip.downcase
    end

    def entity_type_facets
      @entity_type_facets ||= begin
        facets = notes_by_entity_type
          .filter_map { |n| n.dig("frontmatter", "entityType").to_s.presence }
          .tally
        facets = facets.select { |name, _| @active_entity_types.include?(name) } if @active_entity_types&.any?
        facets.sort_by { |_, c| -c }
      end
    end

    def domain_facets
      @domain_facets ||= notes_by_domain
        .filter_map { |n| n.dig("frontmatter", "domain").to_s.strip.downcase.presence }
        .tally
        .sort_by { |_, c| -c }
    end
  end
end
