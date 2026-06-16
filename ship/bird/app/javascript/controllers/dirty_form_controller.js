import { Controller } from "@hotwired/stimulus"

export default class extends Controller {
  static targets = ["submit"]
  static values = { hasErrors: Boolean }

  connect() {
    this.initialValues = new Map()
    this.element.querySelectorAll("input, textarea, select").forEach((el) => {
      this.initialValues.set(el, el.value)
    })
    this.boundCheck = this.check.bind(this)
    this.element.addEventListener("input", this.boundCheck)
    if (this.hasErrorsValue) this.setDirty(); else this.setClean()
  }

  disconnect() {
    if (this.boundCheck) this.element.removeEventListener("input", this.boundCheck)
  }

  check() {
    const dirty = Array.from(this.initialValues).some(([el, initial]) => el.value !== initial)
    if (dirty) this.setDirty(); else this.setClean()
  }

  setClean() {
    if (!this.hasSubmitTarget) return
    this.submitTarget.setAttribute("inert", "")
    this.submitTarget.classList.add("opacity-0")
  }

  setDirty() {
    if (!this.hasSubmitTarget) return
    this.submitTarget.removeAttribute("inert")
    this.submitTarget.classList.remove("opacity-0")
  }
}
