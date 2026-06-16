import { Controller } from "@hotwired/stimulus"

const VALID = ["notes", "source_docs", "search", "graph", "overlays", "mcp", "mcp_logs"]

export default class extends Controller {
  static targets = ["tab"]

  connect() {
    const params = new URLSearchParams(window.location.search)
    const requested = params.get("tab")
    if (requested && !VALID.includes(requested)) {
      console.warn(`[tabs] invalid tab name '${requested}' — falling back to 'source_docs'`)
    }
    const name = VALID.includes(requested) ? requested : "source_docs"
    this.activate(name, { updateUrl: false })
  }

  select(event) {
    event.preventDefault()
    const target = event.currentTarget
    const name = target.dataset.tab
    if (!VALID.includes(name)) {
      console.warn(`[tabs] invalid tab name '${name}' — falling back to 'notes'`)
      return
    }
    this.activate(name, { updateUrl: true })
  }

  activate(name, { updateUrl }) {
    // Every element with [data-tab-panel] in scope is toggled on each tab switch —
    // hidden unless its tab-name list includes the active tab.
    // `data-tab-panel` may carry one or more space-separated tab names, so
    // a single panel can be visible for multiple tabs (e.g. "notes search"
    // shares a right-pane editor across the notes and search tabs).
    Array.from(this.element.querySelectorAll("[data-tab-panel]"))
      .filter((el) => el.closest("[data-controller~='tabs']") === this.element)
      .forEach((panel) => {
        const matches = panel.dataset.tabPanel.split(" ").includes(name)
        panel.classList.toggle("hidden", !matches)
      })
    this.tabTargets.forEach((tab) => {
      const matches = tab.dataset.tab === name
      tab.setAttribute("aria-selected", matches ? "true" : "false")
    })
    if (updateUrl) {
      const url = new URL(window.location.href)
      url.searchParams.set("tab", name)
      window.history.replaceState({}, "", url)
    }
  }
}
