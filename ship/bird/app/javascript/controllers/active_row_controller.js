import { Controller } from "@hotwired/stimulus"

const ACTIVE_CLASSES = ["bg-foreground/5"]
const ACTIVE_ATTR = "data-active-row-active"

export default class extends Controller {
  mark() {
    document.querySelectorAll(`[${ACTIVE_ATTR}]`).forEach(el => {
      el.removeAttribute(ACTIVE_ATTR)
      ACTIVE_CLASSES.forEach(c => el.classList.remove(c))
    })
    this.element.setAttribute(ACTIVE_ATTR, "")
    ACTIVE_CLASSES.forEach(c => this.element.classList.add(c))
  }
}
