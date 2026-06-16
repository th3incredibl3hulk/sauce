import { Controller } from "@hotwired/stimulus"

export default class extends Controller {
  collapseAll() {
    this.element.querySelectorAll('[data-folder-toggle-target="children"]').forEach(el => {
      el.classList.add("hidden")
    })
    this.element.querySelectorAll('[data-folder-toggle-target="chevron"]').forEach(el => {
      el.classList.add("-rotate-90")
    })
  }

  expandAll() {
    this.element.querySelectorAll('[data-folder-toggle-target="children"]').forEach(el => {
      el.classList.remove("hidden")
    })
    this.element.querySelectorAll('[data-folder-toggle-target="chevron"]').forEach(el => {
      el.classList.remove("-rotate-90")
    })
  }
}
