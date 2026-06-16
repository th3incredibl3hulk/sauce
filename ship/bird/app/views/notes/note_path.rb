# frozen_string_literal: true

module Notes
  # Shared helper for deriving a note's folder path string from its frontmatter.
  # Used by NoteTreeComponent (to nest notes under folder rows) and by
  # ProjectsController (to thread {note_id => path} into the search panel for
  # breadcrumbs on result rows). Keeping the segmentation rules in one place
  # ensures the search breadcrumb format matches the tree visually.
  module NotePath
    module_function

    # Returns the segment array (e.g. ["docs", "internals"]) — empty when no
    # path is set. Drops empty and ".." segments defensively.
    def segments(note)
      fm = note["frontmatter"] || {}
      raw = fm["path"]
      return [] if raw.nil? || raw.to_s.empty?
      raw.to_s.split("/").reject { |s| s.empty? || s == ".." }
    end

    # Returns the path as a single string ("docs/internals") — empty string
    # when the note has no path. Suitable for {note_id => string} maps.
    def derive(note)
      segments(note).join("/")
    end

    # Build a {note_id => path_string} map from a list of note hashes.
    # Notes whose path resolves to empty are still included with "" so callers
    # can distinguish "known but root" from "unknown".
    def map_for(notes)
      Array(notes).each_with_object({}) do |note, acc|
        id = note["id"]
        next if id.nil?
        acc[id] = derive(note)
      end
    end
  end
end
