import { Controller } from "@hotwired/stimulus"

export default class extends Controller {
  static targets = ["children", "chevron"]

  toggle(event) {
    if (event) event.preventDefault()
    if (!this.hasChildrenTarget) return
    this.childrenTarget.classList.toggle("hidden")
    if (this.hasChevronTarget) {
      this.chevronTarget.classList.toggle("-rotate-90")
    }
  }
}
