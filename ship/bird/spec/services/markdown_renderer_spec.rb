# frozen_string_literal: true

# MarkdownRenderer — server-side commonmark renderer.
#
# A thin wrapper around the `commonmarker` gem that converts a markdown
# string into HTML safe to inject into the right-pane preview. Used by:
#   - Notes::NotePaneComponent (renders the preview on first paint and
#     after every save)
#   - NotesController#update (re-renders the preview server-side after
#     PUT to Brain succeeds)
#
# Hard requirements:
#   - GFM extensions ON: tables, strikethrough, task lists, autolinks
#   - Raw HTML in the source is ESCAPED, not passed through (security —
#     a `<script>alert(1)</script>` in markdown source must NEVER produce
#     a real <script> tag in the rendered output)
#   - Empty/nil input returns "" (never nil, never raises)
#   - Returns an html_safe String so Phlex's `raw` won't double-escape
#
# This file is RED: it deliberately fails to load until the
# `commonmarker` gem is added and `app/services/markdown_renderer.rb`
# is created. The failure mode IS the red signal.
require "rails_helper"

RSpec.describe MarkdownRenderer, type: :unit do
  describe ".render" do
    # -------------------------------------------------------------------------
    # Constant + class shape
    # -------------------------------------------------------------------------
    describe "the constant" do
      it "is defined" do
        expect(described_class).to be_a(Class)
      end

      it "responds to .render" do
        expect(described_class).to respond_to(:render)
      end
    end

    # -------------------------------------------------------------------------
    # Empty / nil input
    # -------------------------------------------------------------------------
    describe "empty / nil input" do
      it "returns empty string for nil input" do
        expect(described_class.render(nil)).to eq("")
      end

      it "returns empty string for empty string input" do
        expect(described_class.render("")).to eq("")
      end

      it "returns html_safe '' for nil input (still safe to splat with raw)" do
        expect(described_class.render(nil)).to be_html_safe
      end

      it "does not raise for nil" do
        expect { described_class.render(nil) }.not_to raise_error
      end

      it "does not raise for empty string" do
        expect { described_class.render("") }.not_to raise_error
      end
    end

    # -------------------------------------------------------------------------
    # Return-type contract
    # -------------------------------------------------------------------------
    describe "return-type contract" do
      it "returns a String" do
        expect(described_class.render("# Hi")).to be_a(String)
      end

      it "returns an html_safe String so Phlex's `raw` does not double-escape" do
        # If this returns a non-html_safe string, Phlex's `raw(...)` (or
        # whatever the codebase uses) will escape the HTML tags and the
        # preview will show literal `<h1>Hi</h1>` text. html_safe is the
        # bridge contract.
        expect(described_class.render("# Hi")).to be_html_safe
      end
    end

    # -------------------------------------------------------------------------
    # Basic CommonMark — heading, bold, italic, code, link, list, blockquote
    # -------------------------------------------------------------------------
    describe "basic CommonMark" do
      it "renders an h1 heading" do
        html = described_class.render("# Hello")
        expect(html).to include("<h1>")
        expect(html).to include("Hello")
        expect(html).to include("</h1>")
      end

      it "renders headings as plain <h1>Text</h1> with no injected anchor link" do
        # commonmarker's default `header_ids` injects an empty
        # <a href="#..." class="anchor"> inside every heading. The editor
        # preview wants the heading content directly inside <h1>, no anchor.
        # Pin the contract so a regression to the default header_ids would
        # surface here rather than landing silently in the preview.
        html = described_class.render("# Hello")
        expect(html).not_to match(/<h1[^>]*>\s*<a\b/)
        expect(html).to match(%r{<h1[^>]*>\s*Hello\s*</h1>}m)
      end

      it "renders an h2 heading" do
        html = described_class.render("## Subheading")
        expect(html).to include("<h2>")
        expect(html).to include("Subheading")
        expect(html).to include("</h2>")
      end

      it "renders bold text via <strong>" do
        html = described_class.render("**bold**")
        expect(html).to match(%r{<strong>bold</strong>})
      end

      it "renders italic text via <em>" do
        html = described_class.render("*italic*")
        expect(html).to match(%r{<em>italic</em>})
      end

      it "renders inline code via <code>" do
        html = described_class.render("use `puts`")
        expect(html).to match(%r{<code>puts</code>})
      end

      it "renders fenced code blocks via <pre><code>" do
        html = described_class.render("```\nx = 1\n```")
        expect(html).to include("<pre>")
        expect(html).to include("<code")
        expect(html).to include("x = 1")
      end

      # `PLUGINS = { syntax_highlighter: nil }` keeps commonmarker's
      # syntax-highlighter plugin disabled so fenced code blocks render as plain
      # `<pre><code>` without inline-color spans. Pin the negative so a future
      # refactor that re-enables the plugin (and starts leaking
      # `<span style="color:...">` into the editor preview) surfaces here.
      it "does not inject syntax-highlighter inline color styles" do
        html = described_class.render("```ruby\nputs 1\n```")
        expect(html).not_to match(/<span\s+style="color:/i)
      end

      it "renders links via <a href>" do
        html = described_class.render("[click](https://example.com)")
        expect(html).to include('<a href="https://example.com">')
        expect(html).to include("click")
        expect(html).to include("</a>")
      end

      it "renders unordered lists via <ul><li>" do
        html = described_class.render("- one\n- two\n")
        expect(html).to include("<ul>")
        expect(html).to include("<li>one</li>")
        expect(html).to include("<li>two</li>")
        expect(html).to include("</ul>")
      end

      it "renders ordered lists via <ol><li>" do
        html = described_class.render("1. first\n2. second\n")
        expect(html).to include("<ol>")
        expect(html).to include("<li>first</li>")
        expect(html).to include("<li>second</li>")
      end

      it "renders blockquotes via <blockquote>" do
        html = described_class.render("> quoted line")
        expect(html).to include("<blockquote>")
        expect(html).to include("quoted line")
        expect(html).to include("</blockquote>")
      end
    end

    # -------------------------------------------------------------------------
    # GFM extensions
    # -------------------------------------------------------------------------
    describe "GFM extensions" do
      it "renders pipe tables via <table>/<thead>/<tbody>" do
        source = <<~MD
          | A | B |
          |---|---|
          | 1 | 2 |
        MD
        html = described_class.render(source)
        expect(html).to include("<table>")
        expect(html).to include("<th>A</th>")
        expect(html).to include("<th>B</th>")
        expect(html).to include("<td>1</td>")
        expect(html).to include("<td>2</td>")
        expect(html).to include("</table>")
      end

      it "renders strikethrough via <del> for ~~text~~" do
        html = described_class.render("~~old~~")
        expect(html).to match(%r{<del>old</del>})
      end

      it "renders GFM task lists with disabled checkboxes" do
        source = "- [ ] todo\n- [x] done\n"
        html = described_class.render(source)
        # GFM task list outputs <input type="checkbox" disabled> per item.
        expect(html.scan(/<input[^>]+type="checkbox"/).size).to eq(2)
        expect(html).to match(/<input[^>]+disabled/)
        # Done item is checked.
        expect(html).to match(/<input[^>]+checked/)
      end

      it "autolinks bare https URLs" do
        html = described_class.render("see https://example.com for more")
        # GFM autolink wraps the bare URL into an <a href> without [text](url) syntax.
        expect(html).to include('href="https://example.com"')
        expect(html).to match(%r{<a[^>]*href="https://example\.com"[^>]*>https://example\.com</a>})
      end
    end

    # -------------------------------------------------------------------------
    # Security — raw HTML in source is ESCAPED, not rendered
    # -------------------------------------------------------------------------
    describe "raw-HTML safety (commonmarker safe defaults)" do
      it "does NOT emit a real <script> tag for embedded <script> markdown" do
        html = described_class.render("hello <script>alert(1)</script> world")
        # Critical: the rendered HTML must not contain the literal
        # opening <script> tag — it should be escaped or stripped.
        expect(html).not_to include("<script>")
        expect(html).not_to include("</script>")
        # The visible text content survives.
        expect(html).to include("hello")
        expect(html).to include("world")
      end

      it "does NOT execute <iframe> tags from markdown source" do
        html = described_class.render('<iframe src="https://evil.example.com"></iframe>')
        expect(html).not_to include("<iframe")
        expect(html).not_to include("</iframe>")
      end

      it "does NOT pass through inline event handlers" do
        # Even if an <img> tag survives, an `onerror` attribute must not.
        html = described_class.render('<img src=x onerror="alert(1)">')
        expect(html).not_to match(/onerror=/i)
      end

      it "does NOT pass through javascript: URLs in links" do
        html = described_class.render("[click](javascript:alert(1))")
        # The href attribute should not retain a javascript: scheme.
        expect(html).not_to match(/href="javascript:/i)
      end
    end

    # -------------------------------------------------------------------------
    # Commonmarker rescue
    #
    # `commonmarker` is a Rust C-extension. On pathological input
    # (extremely deep nesting, malformed UTF-8, OOM at the FFI boundary)
    # it can raise. The renderer must NOT propagate — a crash here would
    # 500 the entire NotesController#update flow even though the request
    # itself is otherwise valid. Pin: rescue StandardError, log, return a
    # safe HTML-escaped fallback so a `<script>` in the unrendered body
    # doesn't become live HTML when Phlex `raw(...)`s the result.
    # -------------------------------------------------------------------------
    describe "rescues Commonmarker exceptions" do
      it "returns an html_safe escaped fallback when Commonmarker.to_html raises" do
        # Stub the C-extension call so we can exercise the rescue path
        # deterministically without hunting for pathological input.
        allow(Commonmarker).to receive(:to_html).and_raise(RuntimeError, "boom")
        # Suppress the log call so the spec output stays clean; the log
        # contract is pinned in the next example.
        allow(Rails.logger).to receive(:warn)
        allow(Rails.logger).to receive(:error)

        result = described_class.render("<script>alert(1)</script>")

        # Must not propagate the exception.
        expect(result).to be_a(String)
        expect(result).to be_html_safe
        # The script payload must be ESCAPED, not live: a `<script>` tag
        # in the unrendered fallback would become an XSS vector when
        # Phlex `raw(...)`s the html_safe string into the page.
        expect(result).not_to include("<script>")
        expect(result).not_to include("</script>")
        expect(result).to include("&lt;script&gt;")
        expect(result).to include("alert(1)")
      end

      it "does not raise when Commonmarker.to_html raises" do
        allow(Commonmarker).to receive(:to_html).and_raise(RuntimeError, "boom")
        allow(Rails.logger).to receive(:warn)
        allow(Rails.logger).to receive(:error)

        expect { described_class.render("# Hello") }.not_to raise_error
      end

      it "logs the exception class and message in a single tagged warn call" do
        # Use a distinct class name so the regex can pin it without
        # colliding with RuntimeError noise from elsewhere.
        stub_const("MyFakeRendererError", Class.new(StandardError))
        allow(Commonmarker).to receive(:to_html).and_raise(MyFakeRendererError, "exploded")
        allow(Rails.logger).to receive(:warn)

        described_class.render("# anything")

        # Tightened in REFACTOR: require a single warn call carrying the
        # `[MarkdownRenderer]` tag and BOTH the exception class name and
        # message inline. Catches mutations that split the log into two
        # calls or drop the tag.
        expect(Rails.logger).to have_received(:warn)
          .with(matching(/\[MarkdownRenderer\] .*MyFakeRendererError.*exploded/))
          .once
      end

      it "still returns an empty html_safe string for nil source even if Commonmarker would raise" do
        # The nil short-circuit MUST run before reaching Commonmarker —
        # this pins the early-return guard in `.render`. If a refactor
        # moves the rescue but loses the `return "".html_safe if source.nil?`
        # guard, this test will fail because the rescue path produces an
        # html_safe "" via CGI.escapeHTML(nil.to_s) — which happens to
        # also be empty — so we additionally assert Commonmarker was NOT
        # called.
        allow(Commonmarker).to receive(:to_html).and_raise(RuntimeError, "should not be reached")

        result = described_class.render(nil)

        expect(result).to eq("")
        expect(result).to be_html_safe
        expect(Commonmarker).not_to have_received(:to_html)
      end
    end

    # -------------------------------------------------------------------------
    # Edge cases
    # -------------------------------------------------------------------------
    describe "edge cases" do
      it "handles a multi-paragraph document with mixed elements without raising" do
        source = <<~MD
          # Title

          Para with **bold** and *italic*.

          - one
          - two

          ```
          code
          ```

          > quote
        MD
        expect { described_class.render(source) }.not_to raise_error
      end

      it "handles a string with only whitespace and returns html_safe output" do
        # Whitespace-only input: do not crash; non-content-bearing output is fine.
        result = described_class.render("   \n\n  \t  ")
        expect(result).to be_a(String)
        expect(result).to be_html_safe
      end

      # Explicit html_safe pin for the whitespace-only path. The previous
      # example asserts both `String` and `html_safe`, but if the empty-string
      # short-circuit ever drifts to land BEFORE the whitespace branch (e.g.
      # `text.empty?` swapped for `text.blank?`), the whitespace input would
      # skip the Commonmarker call but still need the html_safe wrapper for
      # `raw(...)` not to double-escape.
      it "returns html_safe for whitespace-only input" do
        expect(described_class.render("   \n\n  \t  ")).to be_html_safe
      end

      it "handles non-ASCII unicode (emoji, accented chars) without mangling" do
        html = described_class.render("# Café 🎉")
        expect(html).to include("Café")
        expect(html).to include("🎉")
      end
    end
  end
end
