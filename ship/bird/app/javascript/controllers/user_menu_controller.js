import { Controller } from "@hotwired/stimulus"

export default class extends Controller {
  static targets = ["trigger", "panel", "caret"]

  toggle(event) {
    event.preventDefault()
    event.stopPropagation()
    if (this._isClosed()) {
      this._open()
    } else {
      this._close()
    }
  }

  close() {
    this._close()
  }

  closeOnEscape(event) {
    if (event.key === "Escape" && !this._isClosed()) {
      this._close()
      // §2: Return focus to trigger on Esc only. Outside-click does NOT
      // steal focus back — the click already moved it (design §2).
      this.triggerTarget.focus()
    }
  }

  closeOnOutsideClick(event) {
    if (!this._isClosed() && !this.element.contains(event.target)) {
      this._close()
    }
  }

  disableOnSubmit(event) {
    const btn = event.target.querySelector("button[type=submit]")
    if (btn) btn.disabled = true
  }

  _isClosed() {
    return this.panelTarget.classList.contains("hidden")
  }

  _open() {
    this.panelTarget.classList.remove("hidden")
    this.triggerTarget.setAttribute("aria-expanded", "true")
    this.caretTarget.classList.add("rotate-180")
  }

  _close() {
    this.panelTarget.classList.add("hidden")
    this.triggerTarget.setAttribute("aria-expanded", "false")
    this.caretTarget.classList.remove("rotate-180")
  }
}
