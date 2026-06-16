import { Controller } from "@hotwired/stimulus"

const FEEDBACK_DURATION_MS = 1500
const LABEL_SUCCESS = "Copied!"
const LABEL_FAILURE = "Copy failed — select manually"

export default class extends Controller {
  static targets = ["source"]

  disconnect() {
    if (this._timer) {
      clearTimeout(this._timer)
      this._timer = null
    }
  }

  select() {
    this.sourceTarget.select()
  }

  async copy() {
    const button = this.element.querySelector("button[data-action]")
    const original = button ? button.textContent : null
    try {
      await navigator.clipboard.writeText(this.sourceTarget.value)
      this._showFeedback(button, LABEL_SUCCESS, original)
    } catch (_e) {
      this._showFeedback(button, LABEL_FAILURE, null)
      this._selectFallback()
    }
  }

  _showFeedback(button, label, resetTo) {
    if (!button) return
    button.textContent = label
    if (resetTo === null) return
    this._timer = setTimeout(() => { button.textContent = resetTo }, FEEDBACK_DURATION_MS)
  }

  // The target may be detached (e.g. Turbo morph mid-copy); guard the
  // synchronous focus/select against that case.
  _selectFallback() {
    try {
      this.sourceTarget.focus()
      this.sourceTarget.select()
    } catch (_e) { /* target detached — nothing to do */ }
  }
}
