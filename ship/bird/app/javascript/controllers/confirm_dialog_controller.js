import { Controller } from "@hotwired/stimulus"

// Lightweight confirm dialog that toggles inline display on a wrapper div.
// Avoids native <dialog>/showModal() (which Cuprite's `click_button` does not
// always reach without a `within dialog[open]` scope) and avoids the `hidden`
// Tailwind utility (which interacts with [hidden] attribute semantics).
//
// Accessibility features:
//   - aria-modal="true" is set on the panel element in the markup.
//   - Focus is trapped within the panel while it is open.
//   - Esc key closes the dialog and restores focus to the trigger.
//   - Cross-dialog coordination: fires `confirm-dialog:opened` on window when
//     opened; listens for the same event to close any other open dialog.
export default class extends Controller {
  static targets = ["panel"]

  connect() {
    if (this.hasPanelTarget) {
      this.panelTarget.style.display = "none"
    }
    this._onKeyDown = this._handleKeyDown.bind(this)
    this._onOtherOpened = this._handleOtherOpened.bind(this)
    window.addEventListener("confirm-dialog:opened", this._onOtherOpened)
  }

  disconnect() {
    window.removeEventListener("confirm-dialog:opened", this._onOtherOpened)
    document.removeEventListener("keydown", this._onKeyDown)
  }

  // Open the dialog. When called with an event, sets _triggerElement to
  // event.currentTarget so close() can restore focus to it.
  //
  // Ordering contract for callers passing null (event === null): they MUST
  // set _triggerElement on this controller themselves BEFORE invoking
  // open(null). open() will not overwrite _triggerElement in that case, so
  // a stale value from a prior open/close cycle could otherwise leak
  // through and focus would restore to the wrong element on close.
  //
  // Today the only null-event caller is openById, which assigns
  // target._triggerElement before calling target.open(null).
  open(event) {
    event?.preventDefault()
    // Only overwrite when an event is supplied; openById hands off its own
    // currentTarget before calling open(null), so a null event must not
    // clobber that assignment — otherwise focus restoration on close breaks.
    if (event) this._triggerElement = event.currentTarget
    this.panelTarget.style.display = "flex"
    document.addEventListener("keydown", this._onKeyDown)
    window.dispatchEvent(new CustomEvent("confirm-dialog:opened", { detail: { controller: this } }))
    this._trapFocus()
  }

  // Open a confirm-dialog controller by the id of its wrapper element.
  // Usage: data-action="click->confirm-dialog#openById"
  //        data-confirm-dialog-target-id-param="<wrapper-element-id>"
  // The trigger button can live anywhere in the DOM; it does not need to be
  // a descendant of the target confirm-dialog controller.
  openById(event) {
    event?.preventDefault()
    const targetId = event?.params?.targetId ?? event?.currentTarget?.dataset?.confirmDialogTargetId
    if (!targetId) return
    const wrapperEl = document.getElementById(targetId)
    if (!wrapperEl) return
    const target = this.application.getControllerForElementAndIdentifier(wrapperEl, this.identifier)
    if (!target) return
    target._triggerElement = event?.currentTarget ?? null
    target.open(null)
  }

  close(event) {
    event?.preventDefault()
    this.panelTarget.style.display = "none"
    document.removeEventListener("keydown", this._onKeyDown)
    this._triggerElement?.focus()
    this._triggerElement = null
  }

  // Focus trap: cycle focus within the panel's focusable elements.
  _trapFocus() {
    const focusable = this._focusableElements()
    if (focusable.length > 0) {
      focusable[0].focus()
    }
  }

  _handleKeyDown(event) {
    if (event.key === "Escape") {
      event.preventDefault()
      this.close()
      return
    }
    if (event.key === "Tab") {
      const focusable = this._focusableElements()
      if (focusable.length === 0) return
      const first = focusable[0]
      const last = focusable[focusable.length - 1]
      if (event.shiftKey) {
        if (document.activeElement === first) {
          event.preventDefault()
          last.focus()
        }
      } else {
        if (document.activeElement === last) {
          event.preventDefault()
          first.focus()
        }
      }
    }
  }

  _handleOtherOpened(event) {
    if (event.detail?.controller !== this && this.panelTarget.style.display !== "none") {
      this.close()
    }
  }

  _focusableElements() {
    return Array.from(
      this.panelTarget.querySelectorAll(
        'button:not([disabled]), [href], input:not([disabled]), select:not([disabled]), textarea:not([disabled]), [tabindex]:not([tabindex="-1"])'
      )
    )
  }
}
