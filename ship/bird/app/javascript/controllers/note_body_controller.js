import { Controller } from "@hotwired/stimulus"

const EDITOR_FRAME_ID = 'note-pane'

// Note body — click-to-edit / blur-to-save controller.
//
// Targets:
//   preview  — the rendered-HTML preview block (default visible state)
//   editor   — wrapper around the textarea (hidden until startEdit)
//   textarea — the <textarea name="note[body]"> the user types into
//
// Actions:
//   click->note-body#startEdit       (on the preview)
//   focusout->note-body#maybeSave    (on the host element)
//
// On startEdit: hide preview, show editor, focus textarea (cursor at end).
// On focusout: if focus moves outside the controller's host element AND
//   outside the parent <form> (so the frontmatter inputs are excluded from
//   the save boundary), submit the form. Focus moves within the host or to
//   any other input in the same form are ignored — only a true blur away
//   from the editor (e.g. clicking the file tree) triggers a save.
export default class extends Controller {
  static targets = ["preview", "editor", "textarea"]

  connect() {
    // While the editor is active, suppress any document-level click that
    // would navigate the note-pane Turbo Frame so the save's response
    // stays visible. The textarea still blurs (firing maybeSave) but the
    // click that triggered the blur cannot replace the pane mid-flight.
    this._clickHandler = (event) => this._maybeInterceptClick(event)
    document.addEventListener("click", this._clickHandler, true)
  }

  disconnect() {
    if (this._clickHandler) {
      document.removeEventListener("click", this._clickHandler, true)
      this._clickHandler = null
    }
  }

  startEdit(event) {
    if (event) event.preventDefault()
    if (!this.hasPreviewTarget || !this.hasEditorTarget) return
    this.previewTarget.classList.add("hidden")
    this.editorTarget.classList.remove("hidden")
    if (this.hasTextareaTarget) {
      const ta = this.textareaTarget
      ta.focus()
      const len = ta.value.length
      try { ta.setSelectionRange(len, len) } catch (_) { /* not supported */ }
    }
  }

  maybeSave(event) {
    // Only consider saves while the editor is visible. _editorOpen is the
    // load-bearing gate here — without it we'd save on every focus loss.
    if (!this._editorOpen()) return
    const next = event && event.relatedTarget
    // Ignore focus moves WITHIN the body host element.
    if (next && this.element.contains(next)) return
    // Ignore focus moves to anywhere within the same form (e.g. the
    // frontmatter inputs — they share the parent <form> but live outside
    // this controller's host). The blur boundary excludes the frontmatter
    // region boundary. NOTE: do not bail when next is
    // null — anchors with data-turbo-frame don't transfer focus on click
    // in Chrome, and the click-interceptor below keeps the textarea in the
    // DOM long enough for this focusout to land. Saving on null
    // relatedTarget is the load-bearing path for "click tree row to save".
    const form = this.element.closest("form")
    if (form && next && form.contains(next)) return
    if (form) form.requestSubmit()
  }

  _editorOpen() {
    return this.hasEditorTarget && !this.editorTarget.classList.contains("hidden")
  }

  // If the user clicks a note-pane–targeting anchor while the editor is
  // open, suppress the frame-nav so the save's response stays visible.
  // The textarea has already fired focusout → maybeSave by the time click
  // bubbles, so the PUT is in flight before this cancels the navigation.
  _maybeInterceptClick(event) {
    if (event.metaKey || event.ctrlKey || event.shiftKey || event.altKey || event.button !== 0) return
    if (!this._editorOpen()) return
    const target = event.target
    if (!target || !target.closest) return
    if (this.element.contains(target)) return
    const anchor = target.closest("a[data-turbo-frame]")
    if (!anchor) return
    if (anchor.getAttribute("data-turbo-frame") !== EDITOR_FRAME_ID) return
    event.preventDefault()
    event.stopPropagation()
  }
}
