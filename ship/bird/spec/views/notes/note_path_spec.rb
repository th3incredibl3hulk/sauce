# frozen_string_literal: true

# Notes::NotePath — dedicated unit spec.
#
# NotePath is tested indirectly by the search panel and tree component specs;
# this file pins its own contract so mutations to the module's three public
# methods are caught without relying on integration paths.
require "rails_helper"

RSpec.describe "Notes::NotePath", type: :unit do
  # ---------------------------------------------------------------------------
  # derive(note) — string representation of the path
  # ---------------------------------------------------------------------------
  describe ".derive" do
    it "returns the frontmatter path segments joined by '/' when path is present" do
      note = { "frontmatter" => { "path" => "docs/internals" } }
      expect(Notes::NotePath.derive(note)).to eq("docs/internals")
    end

    it "returns '' when frontmatter key is missing entirely" do
      note = { "title" => "No frontmatter" }
      expect(Notes::NotePath.derive(note)).to eq("")
    end

    it "returns '' when frontmatter is present but the path key is absent" do
      note = { "frontmatter" => { "author" => "bird" } }
      expect(Notes::NotePath.derive(note)).to eq("")
    end

    it "strips a leading slash so the result never begins with '/'" do
      note = { "frontmatter" => { "path" => "/docs/internals/" } }
      result = Notes::NotePath.derive(note)
      expect(result).not_to start_with("/")
    end

    it "strips a trailing slash so the result never ends with '/'" do
      note = { "frontmatter" => { "path" => "/docs/internals/" } }
      result = Notes::NotePath.derive(note)
      expect(result).not_to end_with("/")
    end

    it "returns the correct segment string when path has leading and trailing slashes" do
      note = { "frontmatter" => { "path" => "/docs/internals/" } }
      expect(Notes::NotePath.derive(note)).to eq("docs/internals")
    end

    it "returns '' when path is an empty string" do
      note = { "frontmatter" => { "path" => "" } }
      expect(Notes::NotePath.derive(note)).to eq("")
    end

    it "returns '' when path is nil" do
      note = { "frontmatter" => { "path" => nil } }
      expect(Notes::NotePath.derive(note)).to eq("")
    end
  end

  # ---------------------------------------------------------------------------
  # segments(note) — array of individual path parts
  # ---------------------------------------------------------------------------
  describe ".segments" do
    it "returns an array of path segments for a well-formed path" do
      note = { "frontmatter" => { "path" => "docs/internals" } }
      expect(Notes::NotePath.segments(note)).to eq([ "docs", "internals" ])
    end

    it "returns [] when frontmatter is missing" do
      note = {}
      expect(Notes::NotePath.segments(note)).to eq([])
    end

    it "returns [] when path is blank" do
      note = { "frontmatter" => { "path" => "" } }
      expect(Notes::NotePath.segments(note)).to eq([])
    end

    it "drops empty segments caused by leading/trailing slashes" do
      note = { "frontmatter" => { "path" => "/a/b/" } }
      expect(Notes::NotePath.segments(note)).to eq([ "a", "b" ])
    end

    it "drops '..' segments defensively" do
      note = { "frontmatter" => { "path" => "docs/../internals" } }
      result = Notes::NotePath.segments(note)
      expect(result).not_to include("..")
      expect(result).to eq([ "docs", "internals" ])
    end

    it "returns a single-element array for a flat (root-level) path" do
      note = { "frontmatter" => { "path" => "toplevel" } }
      expect(Notes::NotePath.segments(note)).to eq([ "toplevel" ])
    end
  end

  # ---------------------------------------------------------------------------
  # map_for(notes) — {note_id => path_string} hash
  # ---------------------------------------------------------------------------
  describe ".map_for" do
    it "builds a hash keyed by note_id with path strings as values" do
      notes = [
        { "id" => "n-1", "frontmatter" => { "path" => "docs/internals" } },
        { "id" => "n-2", "frontmatter" => { "path" => "guides" } }
      ]
      expect(Notes::NotePath.map_for(notes)).to eq(
        "n-1" => "docs/internals",
        "n-2" => "guides"
      )
    end

    it "includes notes with an empty path as '' (so callers can distinguish known-root from unknown)" do
      notes = [ { "id" => "n-3", "frontmatter" => {} } ]
      result = Notes::NotePath.map_for(notes)
      expect(result).to have_key("n-3")
      expect(result["n-3"]).to eq("")
    end

    it "skips notes whose id key is nil (no nil key leaks into the hash)" do
      notes = [ { "frontmatter" => { "path" => "orphan" } } ]
      result = Notes::NotePath.map_for(notes)
      expect(result).not_to have_key(nil)
      expect(result).to be_empty
    end

    it "returns an empty hash for an empty notes array" do
      expect(Notes::NotePath.map_for([])).to eq({})
    end

    it "returns an empty hash when passed nil (Array() coercion)" do
      expect(Notes::NotePath.map_for(nil)).to eq({})
    end

    it "handles a mix of notes with and without paths correctly" do
      notes = [
        { "id" => "n-a", "frontmatter" => { "path" => "docs" } },
        { "id" => "n-b" },
        { "frontmatter" => { "path" => "orphan" } }
      ]
      result = Notes::NotePath.map_for(notes)
      expect(result.size).to eq(2)
      expect(result["n-a"]).to eq("docs")
      expect(result["n-b"]).to eq("")
    end
  end
end
