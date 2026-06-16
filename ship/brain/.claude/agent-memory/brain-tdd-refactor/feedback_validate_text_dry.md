---
name: validateText is the shared input-hardening helper
description: Reuse api.validateText for UTF-8/null-byte/rune-cap checks in any new handler in ship/brain/internal/api/
type: feedback
---

`validateText(w, value, fieldLabel, maxRunes)` in `internal/api/notes.go` is the canonical "this string is safe and within cap" gate. It writes a 400 with `code=invalid_request` and a message of the form `"<fieldLabel> contains invalid characters"` or `"<fieldLabel> too long"`.

**Why:** Before sauce-dk3 refactor, projects.go had four hand-rolled check blocks for the same invariants. Notes.go shipped with a helper. The refactor unified projects.go onto the helper, deleting ~12 lines and dropping the `strings`/`unicode/utf8` imports. Future handlers (search, wikilinks) should reach for this rather than re-rolling.

**How to apply:** When adding a new handler that accepts string input, call `validateText` after the empty-check and before any store call. If the field's "empty is OK" semantics differ, gate the call behind `if value != ""` (this is the pattern for optional `Type` in notes).
