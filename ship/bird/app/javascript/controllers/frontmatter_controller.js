import { Controller } from "@hotwired/stimulus"

const EDITOR_FRAME_ID = 'note-pane'
const DEBOUNCE_MS = 400 // 400ms — well below the typing-cadence of a deliberate user, well above a single keystroke burst
const MAX_DEFERS = 30   // ~12s at DEBOUNCE_MS — bound the busy-poll while body editor is open

// Frontmatter — disclosure-style header for the note editor.
//
// Targets:
//   summary   — the always-visible summary line (click target for toggle)
//   fields    — the wrapper for the structured inputs (hidden by default)
//   chevron   — the ▾/▴ glyph that rotates to mirror the open/closed state
//
// Actions:
//   click->frontmatter#toggle  (on the summary line)
//   input->frontmatter#mark    (on the frontmatter wrapper — bubbles from inputs)
//
// Save model: every keystroke in a frontmatter input marks the form dirty
// and schedules a debounced submit. focusout proved unreliable because Turbo
// Frame navs (clicking another note in the tree) replace the pane before the
// browser dispatches focusout — the input is removed from the DOM, the
// focus event never fires, and the save never happens.
//
// To prevent the Turbo nav from clobbering an in-flight save (or losing the
// dirty state entirely), `connect` installs a document-level click interceptor
// that suppresses note-pane frame navs while the form is dirty — mirrors the
// pattern in note_body_controller. The pending save fires immediately on
// intercept; the save's response replaces the frame with the updated note.
//
// Two save paths converge on _submitForm:
//
//   1. Deferred timer path (_flush via setTimeout):
//      Marks dirty on input → _scheduleSave starts a 400ms debounce timer →
//      _flush either submits, or — if the body editor is open — reschedules
//      itself so we don't kick the user out of body edit mode mid-typing.
//
//   2. Inline nav-intercept path (_maybeInterceptClick on capture):
//      User clicks a tree row to navigate while frontmatter is dirty →
//      we cancel the click, cancel the timer, and submit synchronously.
//      Bypasses the body-editor-open deferral because the user has signaled
//      explicit intent to leave the editor — mirrors note_body_controller#maybeSave
//      submitting on textarea blur.
export default class extends Controller {
  static targets = ["summary", "fields", "chevron"]
  static values = { debounce: { type: Number, default: DEBOUNCE_MS } }

  connect() {
    this._dirty = false
    this._saveTimer = null
    this._deferCount = 0
    this._clickHandler = (event) => this._maybeInterceptClick(event)
    document.addEventListener("click", this._clickHandler, true)
  }

  disconnect() {
    if (this._saveTimer) {
      clearTimeout(this._saveTimer)
      this._saveTimer = null
    }
    if (this._clickHandler) {
      document.removeEventListener("click", this._clickHandler, true)
      this._clickHandler = null
    }
  }

  toggle(event) {
    if (event) event.preventDefault()
    if (!this.hasFieldsTarget) return
    const willOpen = this.fieldsTarget.classList.contains("hidden")
    this.fieldsTarget.classList.toggle("hidden")
    if (this.hasChevronTarget) {
      this.chevronTarget.classList.toggle("rotate-180", willOpen)
    }
    if (this.hasSummaryTarget) {
      this.summaryTarget.setAttribute("aria-expanded", willOpen ? "true" : "false")
    }
  }

  // Fires on every keystroke inside a frontmatter input. Marks the form
  // dirty and (re)schedules a debounced submit.
  mark(event) {
    if (!event || !event.target) return
    if (event.target.closest && !this.element.contains(event.target)) return
    this._dirty = true
    this._scheduleSave()
  }

  _scheduleSave() {
    if (this._saveTimer) clearTimeout(this._saveTimer)
    this._saveTimer = setTimeout(() => {
      this._saveTimer = null
      this._flush()
    }, this.debounceValue)
  }

  _flush() {
    this._saveTimer = null
    if (!this._dirty) return
    // If the body editor is open, defer — submitting now would kick the user
    // out of body edit mode (the form re-renders the whole pane, replacing
    // the open textarea with a fresh preview). Reschedule; the next tick
    // re-checks, and once the body has been blurred/saved we'll fire.
    if (this._bodyEditorOpen()) {
      const cap = this._maxDefers ?? MAX_DEFERS
      if (this._deferCount >= cap) return  // give up; let body's maybeSave land it
      this._deferCount++
      this._scheduleSave()
      return
    }
    // Success path: reset counter so a fresh edit cycle starts from zero.
    this._deferCount = 0
    this._submitForm()
  }

  _bodyEditorOpen() {
    return document.querySelector('[data-note-body-target="editor"]:not(.hidden)') !== null
  }

  // Submit the parent form and clear dirty state. Shared by both save paths
  // (_flush deferred-timer and _maybeInterceptClick nav-intercept). No-op
  // if the controller is already detached from a form (defensive).
  _submitForm() {
    const form = this.element.closest("form")
    if (!form) return
    this._dirty = false
    form.requestSubmit()
  }

  // Suppress note-pane frame navs while the frontmatter is dirty — the
  // pending save would otherwise be clobbered by the new note loading
  // into the same frame. The click is explicit nav-intent: the user is
  // already leaving the editor, so we submit synchronously (bypassing the
  // body-editor-open deferral in _flush) — this is the consolidated flush
  // point, mirroring note_body_controller#maybeSave on textarea blur.
  _maybeInterceptClick(event) {
    if (event.metaKey || event.ctrlKey || event.shiftKey || event.altKey || event.button !== 0) return
    if (!this._dirty && !this._saveTimer) return
    const target = event.target
    if (!target || !target.closest) return
    if (this.element.contains(target)) return
    const anchor = target.closest("a[data-turbo-frame]")
    if (!anchor) return
    if (anchor.getAttribute("data-turbo-frame") !== EDITOR_FRAME_ID) return
    event.preventDefault()
    event.stopPropagation()
    if (this._saveTimer) {
      clearTimeout(this._saveTimer)
      this._saveTimer = null
    }
    if (!this._dirty) return
    this._submitForm()
  }
}
