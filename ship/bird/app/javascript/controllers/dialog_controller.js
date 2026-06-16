import { Controller } from "@hotwired/stimulus"

export default class extends Controller {
  static targets = ["dialog"]

  connect() {
    this._onClose = () => {
      this.dialogTarget.dispatchEvent(new CustomEvent("dialog:closed", { bubbles: true }))
    }
    this.dialogTarget.addEventListener("close", this._onClose)

    // When the server renders the dialog with the bare HTML `open`
    // attribute on a 422 re-render, the dialog appears but is non-modal — no
    // backdrop, page content behind stays interactive. Re-promote to modal
    // semantics by close()+showModal(). The flash is imperceptible because
    // connect() runs synchronously on document load.
    if (this.dialogTarget.open) {
      this.dialogTarget.close()
      this.dialogTarget.showModal()
    }
  }

  disconnect() {
    this.dialogTarget.removeEventListener("close", this._onClose)
  }

  open() {
    // Clear any stale form values from a prior validation-error render so a
    // fresh "+ New Project" click yields an empty dialog.
    // The server preserves typed values via `value="..."` attributes on a 422
    // re-render, so form.reset() would restore the stale values — clear the
    // fields explicitly instead.
    this.dialogTarget
      .querySelector("form")
      ?.querySelectorAll("input:not([type=hidden]), textarea")
      .forEach((field) => { field.value = "" })
    if (!this.dialogTarget.open) {
      this.dialogTarget.showModal()
    }
  }

  close() {
    this.dialogTarget.close()
  }

  submit(event) {
    const button = event.target.querySelector('button[type="submit"]')
    if (button) {
      button.disabled = true
      button.setAttribute("aria-busy", "true")
    }
  }
}
