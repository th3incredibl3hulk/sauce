import { Controller } from "@hotwired/stimulus"

const MENU_CLS  = "absolute right-0 top-full mt-1 z-50 bg-background border border-foreground/10 rounded shadow-lg py-1 min-w-[140px] max-h-[200px] overflow-y-auto"
const ITEM_CLS  = "block w-full text-left px-3 py-1.5 text-xs text-foreground hover:bg-foreground/5 cursor-pointer truncate"
const ACTIVE_CLS = "block w-full text-left px-3 py-1.5 text-xs text-foreground/30 cursor-default truncate"

export default class extends Controller {
  static values = { noteId: String, current: String, domains: Array }

  connect() {
    this._onClickOutside = (e) => {
      if (!this.element.contains(e.target)) this._close()
    }
    document.addEventListener("click", this._onClickOutside)
  }

  disconnect() {
    document.removeEventListener("click", this._onClickOutside)
    this._menu?.remove()
  }

  toggle(event) {
    event.preventDefault()
    event.stopPropagation()
    this._menu ? this._close() : this._open()
  }

  _open() {
    const menu = document.createElement("div")
    menu.className = MENU_CLS

    for (const domain of this.domainsValue) {
      if (domain === this.currentValue) {
        const span = document.createElement("span")
        span.className = ACTIVE_CLS
        span.textContent = domain.replaceAll("-", " ")
        menu.appendChild(span)
      } else {
        const btn = document.createElement("button")
        btn.type = "button"
        btn.className = ITEM_CLS
        btn.textContent = domain.replaceAll("-", " ")
        btn.addEventListener("click", (e) => { e.stopPropagation(); this._select(domain) })
        menu.appendChild(btn)
      }
    }

    if (this.currentValue) {
      const sep = document.createElement("div")
      sep.className = "border-t border-foreground/10 mt-1 pt-1"
      const btn = document.createElement("button")
      btn.type = "button"
      btn.className = ITEM_CLS
      btn.textContent = "Remove from domain"
      btn.addEventListener("click", (e) => { e.stopPropagation(); this._select("") })
      sep.appendChild(btn)
      menu.appendChild(sep)
    }

    this.element.appendChild(menu)
    this._menu = menu
  }

  _close() {
    this._menu?.remove()
    this._menu = null
  }

  async _select(domain) {
    this._close()
    const token = document.querySelector('meta[name="csrf-token"]')?.content
    const resp = await fetch(`/notes/${this.noteIdValue}/update_domain`, {
      method: "PATCH",
      headers: {
        "Content-Type": "application/x-www-form-urlencoded",
        "X-CSRF-Token": token,
      },
      body: `domain=${encodeURIComponent(domain)}`,
    })

    if (resp.ok) {
      window.Turbo.visit(window.location.href, { action: "replace" })
    }
  }
}
