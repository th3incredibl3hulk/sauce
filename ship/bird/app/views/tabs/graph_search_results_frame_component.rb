# frozen_string_literal: true

module Tabs
  class GraphSearchResultsFrameComponent < ApplicationView
    FRAME_ID         = "graph-search-results"
    NOTE_PANE_FRAME  = "note-pane"

    RESULTS_LIST     = "flex flex-col divide-y divide-foreground/8"
    RESULT_ROW       = "py-4 first:pt-0"
    RESULT_HEADER    = "flex items-baseline justify-between gap-4"
    RESULT_TITLE     = "text-sm font-medium text-foreground hover:text-accent transition-colors leading-snug"
    RESULT_SCORE     = "flex-shrink-0 font-mono text-[10px] tracking-wider text-foreground/30 tabular-nums"
    RESULT_SNIPPET   = "mt-1.5 text-xs text-foreground/55 leading-relaxed line-clamp-2"
    ALERT_WRAP       = "border-l-4 border-accent bg-foreground/5 px-6 py-4 text-sm text-foreground"
    EMPTY_WRAP       = "py-20 text-center"
    EMPTY_HEAD       = "text-4xl font-light text-foreground/35 tracking-tight"
    EMPTY_SUB        = "mt-3 text-xs uppercase tracking-[0.18em] text-foreground/40"
    HINT_WRAP        = "py-20 text-center"
    HINT_HEAD        = "text-4xl font-light text-foreground/35 tracking-tight"
    HINT_SUB         = "mt-3 text-xs uppercase tracking-[0.18em] text-foreground/40"

    MARK_RE = /<mark>(.*?)<\/mark>/m

    def initialize(query:, results:, unavailable:)
      @query       = query.to_s
      @results     = results || []
      @unavailable = unavailable
    end

    def view_template
      turbo_frame(id: FRAME_ID) do
        if @unavailable
          render_unavailable
        elsif @query.strip.empty?
          render_initial_hint
        elsif @results.empty?
          render_no_matches
        else
          render_results
        end
      end
    end

    private

    def render_initial_hint
      div(class: HINT_WRAP) do
        p(class: HINT_HEAD) { plain("Search entities.") }
        p(class: HINT_SUB)  { plain("Enter a query above.") }
      end
    end

    def render_no_matches
      div(class: EMPTY_WRAP) do
        p(class: EMPTY_HEAD) { plain("No matches.") }
        p(class: EMPTY_SUB)  { plain("Try a different query.") }
      end
    end

    def render_unavailable
      div(role: "alert", class: ALERT_WRAP) { plain("Search unavailable — Brain is currently down. Try again later.") }
    end

    def render_results
      div(class: RESULTS_LIST) do
        @results.each { |result| render_result(result) }
      end
    end

    def render_result(result)
      note_id = result["note_id"].to_s
      return if note_id.empty?

      title   = result["title"].to_s
      score   = result["score"]
      snippet = result["snippet"].to_s

      div(class: RESULT_ROW) do
        div(class: RESULT_HEADER) do
          a(
            href:  "/notes/#{note_id}",
            class: RESULT_TITLE,
            data:  { turbo_frame: NOTE_PANE_FRAME }
          ) { plain(title) }
          span(class: RESULT_SCORE) { plain(Kernel.format("%.3f", score)) } unless score.nil?
        end
        p(class: RESULT_SNIPPET) { render_snippet(snippet) } unless snippet.empty?
      end
    end

    def render_snippet(snippet)
      cursor = 0
      snippet.scan(MARK_RE) do
        match = Regexp.last_match
        emit_text(snippet[cursor...match.begin(0)])
        mark(class: "bg-accent/15 text-foreground not-italic") { emit_text(match[1]) }
        cursor = match.end(0)
      end
      emit_text(snippet[cursor..])
    end

    def emit_text(text)
      return if text.nil? || text.empty?
      plain(text)
    end
  end
end
