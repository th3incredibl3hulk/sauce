# frozen_string_literal: true

module Tabs
  # Inner content for the MCP log detail right pane. Rendered inside
  # Tabs::McpLogDetailFrameComponent (which owns the turbo_frame wrapper).
  class McpLogDetailComponent < ApplicationView
    include Tabs::TimestampHelper
    # Header: tool name large + mono, server slug small + muted — mirrors
    # the server detail header pattern for visual consistency.
    HEADER_WRAP   = "mb-6 pb-5 border-b border-foreground/10"
    TOOL_NAME     = "text-lg font-medium font-mono text-foreground tracking-tight"
    TOOL_SUB      = "mt-1 text-[10px] uppercase tracking-[0.18em] text-foreground/35 font-sans"
    # Meta key/value list: tighter, tabular feel.
    META_GRID     = "grid grid-cols-[5.5rem_1fr] gap-x-2 gap-y-1.5 text-xs mb-6"
    META_LABEL    = "text-foreground/35 uppercase tracking-[0.14em] font-mono text-[10px] pt-px"
    META_VALUE    = "text-foreground/70"
    SECTION_HEAD  = "text-[10px] uppercase tracking-[0.18em] text-foreground/40 mb-2 mt-6 first:mt-0"
    # Pre blocks: slightly darker bg so they read as distinct code regions on
    # the warm off-white surface; left border accent gives them editorial weight.
    PRE_CLASS     = "bg-foreground/[0.055] border-l-2 border-foreground/12 rounded-sm px-4 py-3 text-[11px] font-mono text-foreground/80 overflow-x-auto whitespace-pre-wrap leading-relaxed"
    ERROR_WRAP    = "border-l-4 border-accent bg-foreground/5 px-4 py-3 text-sm text-foreground mb-5"

    def initialize(log:)
      @log = log || {}
    end

    def view_template
      div do
        render_header
        render_meta
        render_error if has_error?
        render_input
        render_output if @log["output"]
      end
    end

    private

    def has_error?
      @log["has_error"] && !@log["error"].to_s.empty?
    end

    def render_header
      div(class: HEADER_WRAP) do
        h3(class: TOOL_NAME) { plain(@log["tool_name"].to_s) }
        p(class: TOOL_SUB) { plain(@log["server_id"].to_s) }
      end
    end

    def render_meta
      dl(class: META_GRID) do
        dt(class: META_LABEL) { plain("Time") }
        dd(class: META_VALUE) { plain(format_time(@log["created_at"])) }
        dt(class: META_LABEL) { plain("Duration") }
        dd(class: META_VALUE) { plain(format_duration(@log["duration_ms"])) }
        if @log["principal"] && !@log["principal"].to_s.empty?
          dt(class: META_LABEL) { plain("Principal") }
          dd(class: META_VALUE) { plain(@log["principal"].to_s) }
        end
      end
    end

    def render_error
      div(role: "alert", class: ERROR_WRAP) { plain(@log["error"].to_s) }
    end

    def render_input
      h4(class: SECTION_HEAD) { plain("Input") }
      pre(class: PRE_CLASS) { raw safe(pretty_json(@log["input"])) }
    end

    def render_output
      h4(class: SECTION_HEAD) { plain("Output") }
      pre(class: PRE_CLASS) { raw safe(pretty_json(@log["output"])) }
    end

    def pretty_json(value)
      return "" if value.nil?
      CGI.escape_html(JSON.pretty_generate(value))
    rescue JSON::GeneratorError, Encoding::UndefinedConversionError
      "(unable to format)"
    end

    def format_duration(ms)
      ms.nil? ? "—" : "#{ms}ms"
    end
  end
end
