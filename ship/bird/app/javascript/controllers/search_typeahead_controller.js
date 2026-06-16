import { Controller } from "@hotwired/stimulus"

// Search typeahead — debounces input on the search
// query field and swaps the search-results turbo-frame as the user types.
//
// Values:
//   projectId — the project UUID (used to build the swap URL).
//   minLength — minimum query length before a fetch fires (default 2).
//   frameId   — the id of the turbo-frame to drive (default search-results).
//
// Behavior:
//   - input → leading-edge fire (first keystroke at/above min-length is
//     applied immediately) + trailing-edge debounce 120ms for the rest of
//     the burst. Feels real-time without spamming Brain mid-burst.
//   - history.replaceState keeps the URL in sync without a full reload so
//     refresh / browser-back work; URL is stripped of q when query is short.
//   - Form submit (Enter / button click) is NOT touched — the existing GET
//     form keeps working as a no-JS / fallback path.
const DEBOUNCE_MS = 120

// Inline copy of the instructional empty state. Kept in sync with
// SearchResultsFrameComponent#render_initial_hint — the system spec
// asserts the frame text matches /search|enter|query|type/i, so any
// rewording here must stay within that contract.
const INITIAL_HINT_HTML = `<div class="py-16"></div>`

export default class extends Controller {
  static values = {
    projectId: String,
    minLength: { type: Number, default: 2 },
    frameId:   { type: String, default: "search-results" },
    tab:       { type: String, default: "search" }
  }

  connect() {
    this._timer = null
    // Tracks the last value we actually fired against. Used to decide
    // whether the next keystroke is the leading edge of a burst (fire
    // immediately) or part of an in-flight burst (debounce).
    this._lastFired = null
    this._lastFiredAt = 0

    // Defer URL update until the note-pane frame successfully renders so a
    // failed fetch (Brain 500) never incorrectly updates the URL.
    // We use turbo:frame-render (not turbo:frame-load) because the render
    // event carries the fetchResponse — we can gate on succeeded.
    this._noteFrame = document.getElementById("note-pane")
    this._noteFrameRendered = this._onNoteFrameRendered.bind(this)
    if (this._noteFrame) {
      this._noteFrame.addEventListener("turbo:frame-render", this._noteFrameRendered)
    }
  }

  disconnect() {
    if (this._timer) {
      clearTimeout(this._timer)
      this._timer = null
    }
    if (this._noteFrame) {
      this._noteFrame.removeEventListener("turbo:frame-render", this._noteFrameRendered)
      this._noteFrame = null
    }
  }

  queryChanged(event) {
    if (this._timer) clearTimeout(this._timer)
    const value = (event && event.target && event.target.value) || ""
    const trimmed = value.trim()

    // Leading-edge: if we haven't fired yet OR the user paused long enough
    // that the previous burst is "finished", fire immediately. The trailing
    // debounce still runs to catch any keystrokes that follow within 120ms.
    const now = Date.now()
    const burstFinished = (now - this._lastFiredAt) > (DEBOUNCE_MS * 4)
    const reachedMinLength = trimmed.length >= this.minLengthValue
    const shouldLeadingFire =
      reachedMinLength &&
      (this._lastFired === null || burstFinished) &&
      trimmed !== this._lastFired

    if (shouldLeadingFire) {
      this._apply(value)
    }

    this._timer = setTimeout(() => this._apply(value), DEBOUNCE_MS)
  }

  // Called when the note-pane turbo-frame renders a response. Updates the URL
  // with ?note=:id only when the fetch succeeded — a Brain 500 renders into
  // the frame but fetchResponse.succeeded is false, so the URL stays clean.
  _onNoteFrameRendered(event) {
    const fetchResponse = event.detail && event.detail.fetchResponse
    if (!fetchResponse || !fetchResponse.succeeded) return
    const src = event.target.getAttribute("src") || ""
    const match = src.match(/\/notes\/([^?#/]+)/)
    if (!match) return
    const noteId = match[1]
    const url = new URL(window.location.href)
    url.searchParams.set("note", noteId)
    this._replaceUrl(url.pathname + url.search)
  }

  _apply(rawValue) {
    const value = rawValue.trim()
    // Skip if we already fired this exact value (e.g., leading-edge already
    // ran and the trailing-edge timer fired with the same trimmed string).
    if (value === this._lastFired) return
    const frame = document.getElementById(this.frameIdValue)
    const projectPath = `/projects/${this.projectIdValue}`
    if (value.length < this.minLengthValue) {
      // Below min-length: re-render the instructional state directly so any
      // previously-rendered result rows disappear immediately. Setting
      // src='' would not clear the frame's existing children, and dropping
      // the attribute leaves the inline-rendered results in place.
      if (frame) {
        frame.removeAttribute("src")
        frame.innerHTML = INITIAL_HINT_HTML
      }
      this._replaceUrl(`${projectPath}?tab=${this.tabValue}`)
      this._lastFired = value
      this._lastFiredAt = Date.now()
      return
    }
    const url = `${projectPath}?tab=${this.tabValue}&q=${encodeURIComponent(value)}`
    if (frame) frame.src = url
    this._replaceUrl(url)
    this._lastFired = value
    this._lastFiredAt = Date.now()
  }

  _replaceUrl(url) {
    try {
      window.history.replaceState({}, "", url)
    } catch (_) {
      // history may be unavailable in some test contexts; ignore.
    }
  }
}
