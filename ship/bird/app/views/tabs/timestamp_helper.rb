# frozen_string_literal: true

module Tabs
  # Shared timestamp formatting for MCP tab components.
  # Extracted from McpLogsFrameComponent, McpLogDetailComponent, and
  # McpServerRowComponent to eliminate duplication.
  module TimestampHelper
    # Format a timestamp for display.
    #
    # - Returns "—" for nil/empty input.
    # - Uses Time.iso8601 (not Time.parse) to be strict about format; rescues
    #   ArgumentError only (not broad StandardError).
    # - Always converts to UTC before strftime.
    # - Today (UTC): "HH:MM". Any other date: "%-d %b %Y %H:%M".
    # - today is pre-computed once per call-site (passed in) to avoid calling
    #   Time.now.utc.to_date on every row in a loop.
    #   Callers that render a single timestamp can omit today; it defaults to
    #   the current UTC date.
    def format_time(ts, today: Time.now.utc.to_date)
      return "—" if ts.nil? || ts.to_s.empty?

      time = ts.respond_to?(:utc) ? ts : Time.iso8601(ts.to_s)
      time.utc.to_date == today ? time.utc.strftime("%H:%M") : time.utc.strftime("%-d %b %Y %H:%M")
    rescue ArgumentError
      ts.to_s
    end
  end
end
