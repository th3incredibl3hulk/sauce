# frozen_string_literal: true

# Tabs::SearchResultsFrameComponent — search tab.
#
# Covers defence-in-depth cases:
#   - empty note_id row produces broken anchor
#   - nil score raises TypeError
#   - project_id not URL-encoded in frame_src
require "rails_helper"

RSpec.describe "Tabs::SearchResultsFrameComponent", type: :unit do
  def render_frame(project_id: "proj-1", query: "x", results: [], unavailable: false,
                   note_paths: {}, eager_src: false, active_note_id: nil)
    component = Tabs::SearchResultsFrameComponent.new(
      project_id:     project_id,
      query:          query,
      results:        results,
      unavailable:    unavailable,
      note_paths:     note_paths,
      eager_src:      eager_src,
      active_note_id: active_note_id
    )
    controller = ApplicationController.new
    controller.request = ActionDispatch::TestRequest.create
    component.render_in(controller.view_context)
  end

  # ---------------------------------------------------------------------------
  # Empty note_id must not emit a broken anchor
  # ---------------------------------------------------------------------------
  describe "empty note_id row" do
    it "skips the result row entirely when note_id is empty string" do
      html = render_frame(
        query:   "hello",
        results: [ { "note_id" => "", "title" => "X", "score" => 0.5, "snippet" => "y" } ]
      )
      doc = Capybara::Node::Simple.new(html)
      expect(doc).not_to have_css('[data-search-result]', visible: :all)
    end

    it "does not emit an anchor with href='/notes/'" do
      html = render_frame(
        query:   "hello",
        results: [ { "note_id" => "", "title" => "X", "score" => 0.5, "snippet" => "y" } ]
      )
      expect(html).not_to include('href="/notes/"')
    end

    it "still renders valid rows for results that DO have a note_id" do
      html = render_frame(
        query:   "hello",
        results: [
          { "note_id" => "",         "title" => "Bad",  "score" => 0.5, "snippet" => "skip" },
          { "note_id" => "note-good", "title" => "Good", "score" => 0.9, "snippet" => "keep" }
        ]
      )
      doc = Capybara::Node::Simple.new(html)
      expect(doc.all('[data-search-result]', visible: :all).size).to eq(1)
      expect(doc).to have_css('[data-search-result="note-good"]', visible: :all)
    end
  end

  # ---------------------------------------------------------------------------
  # Nil score must not raise TypeError
  # ---------------------------------------------------------------------------
  describe "nil score guard" do
    it "renders without raising when score is nil" do
      expect do
        render_frame(
          query:   "hello",
          results: [ { "note_id" => "note-1", "title" => "T", "score" => nil, "snippet" => "s" } ]
        )
      end.not_to raise_error
    end

    it "omits the score span when score is nil" do
      html = render_frame(
        query:   "hello",
        results: [ { "note_id" => "note-1", "title" => "T", "score" => nil, "snippet" => "s" } ]
      )
      doc = Capybara::Node::Simple.new(html)
      # The score span carries font-mono; assert it is absent
      expect(doc).not_to have_css("span.font-mono", visible: :all)
    end

    it "still renders the result row and title when score is nil" do
      html = render_frame(
        query:   "hello",
        results: [ { "note_id" => "note-1", "title" => "NoScore", "score" => nil, "snippet" => "s" } ]
      )
      doc = Capybara::Node::Simple.new(html)
      expect(doc).to have_css('[data-search-result="note-1"]', visible: :all)
      expect(doc).to have_text("NoScore")
    end
  end

  # ---------------------------------------------------------------------------
  # Frame_src URL encoding with special chars in query.
  #
  # Confirms that URL-special characters in the query string are actually
  # encoded in the turbo-frame src attribute — not just that the attribute
  # exists. Pins the specific encoding the implementation uses (ERB::Util
  # url_encode, which produces %XX for most characters).
  # ---------------------------------------------------------------------------
  describe "frame_src query URL encoding with special characters" do
    it "encodes '&' in the query as %26 so the src attribute is a valid URL" do
      html = render_frame(project_id: "proj-1", query: "foo & bar", eager_src: true)
      doc = Capybara::Node::Simple.new(html)
      frame = doc.find("turbo-frame#search-results", visible: :all)
      src = frame["src"].to_s
      expect(src).not_to include("foo & bar"),
        "raw '&' must not appear in src; got: #{src}"
      expect(src).to include("%26"),
        "expected '%26' encoding of '&' in src; got: #{src}"
    end

    it "encodes '/' in the query as %2F so the path segment is unambiguous" do
      html = render_frame(project_id: "proj-1", query: "foo / bar", eager_src: true)
      doc = Capybara::Node::Simple.new(html)
      frame = doc.find("turbo-frame#search-results", visible: :all)
      src = frame["src"].to_s
      expect(src).not_to include("foo / bar"),
        "raw '/' must not appear literally in the q value; got: #{src}"
      expect(src).to match(/%2[Ff]/),
        "expected '%2F' encoding of '/' in q value; got: #{src}"
    end

    it "renders a turbo-frame with a non-empty src when query contains special chars and eager_src is true" do
      html = render_frame(project_id: "proj-1", query: "foo & bar", eager_src: true)
      doc = Capybara::Node::Simple.new(html)
      frame = doc.find("turbo-frame#search-results", visible: :all)
      expect(frame["src"].to_s).not_to be_empty
    end
  end

  # ---------------------------------------------------------------------------
  # Project_id must be URL-encoded in frame_src
  # ---------------------------------------------------------------------------
  describe "frame_src project_id URL-encoding" do
    it "URL-encodes the query segment in the frame src" do
      html = render_frame(project_id: "proj-1", query: "foo & bar", eager_src: true)
      doc = Capybara::Node::Simple.new(html)
      frame = doc.find("turbo-frame#search-results", visible: :all)
      src = frame["src"].to_s
      expect(src).not_to include("foo & bar")
      # ERB::Util.url_encode uses %XX encoding
      expect(src).to match(/q=foo/)
      expect(src).to match(/%26|%2B/)
    end

    it "URL-encodes special characters in project_id in the frame src" do
      # Inject a character that needs encoding to verify the guard is active.
      html = render_frame(project_id: "proj/special+id", query: "x", eager_src: true)
      doc = Capybara::Node::Simple.new(html)
      frame = doc.find("turbo-frame#search-results", visible: :all)
      src = frame["src"].to_s
      expect(src).not_to include("proj/special+id")
      expect(src).to include("proj%2Fspecial%2Bid")
    end

    it "UUID project_ids (typical case) are preserved intact after encoding" do
      uuid = "550e8400-e29b-41d4-a716-446655440000"
      html = render_frame(project_id: uuid, query: "bird", eager_src: true)
      doc = Capybara::Node::Simple.new(html)
      frame = doc.find("turbo-frame#search-results", visible: :all)
      src = frame["src"].to_s
      expect(src).to include(uuid)
    end
  end
end
