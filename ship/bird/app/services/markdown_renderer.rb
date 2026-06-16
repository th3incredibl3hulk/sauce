# frozen_string_literal: true

require "cgi"
require "commonmarker"

# MarkdownRenderer — server-side commonmark renderer.
#
# Thin wrapper around `commonmarker` for the Notes editor preview pane.
# - GFM extensions on (tables, strikethrough, task lists, autolinks).
# - Raw HTML stays escaped (commonmarker's default safe behaviour — we do
#   NOT pass any "unsafe" option). Inline event handlers and javascript:
#   URLs in markdown source therefore never reach the rendered output.
# - Empty/nil inputs return an html_safe empty string instead of raising.
class MarkdownRenderer
  OPTIONS = {
    extension: {
      table:         true,
      strikethrough: true,
      tasklist:      true,
      autolink:      true,
      # header_ids defaults to a non-empty prefix in commonmarker, which
      # injects an anchor <a> inside every heading. Disable so headings
      # render as the plain `<h1>Text</h1>` shape the spec contract expects
      # and the editor preview prefers.
      header_ids:    nil
    }
  }.freeze
  private_constant :OPTIONS

  PLUGINS = {
    # Disable the syntax-highlighting plugin so fenced code blocks render as
    # plain `<pre><code>` (no inline color styles); the editor preview keeps
    # output minimal and lets app CSS control presentation.
    syntax_highlighter: nil
  }.freeze
  private_constant :PLUGINS

  def self.render(source)
    return "".html_safe if source.nil?
    text = source.to_s
    return "".html_safe if text.empty?
    Commonmarker.to_html(text, options: OPTIONS, plugins: PLUGINS).html_safe
  rescue StandardError => e
    Rails.logger.warn("[MarkdownRenderer] commonmarker raised #{e.class.name}: #{e.message}")
    CGI.escapeHTML(source.to_s).html_safe
  end
end
