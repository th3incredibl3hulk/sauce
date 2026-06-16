import { Controller } from "@hotwired/stimulus"

export default class extends Controller {
  static targets = ["store", "detail"]

  connect() {
    this._concepts = {}
    if (this.hasStoreTarget) {
      try { this._concepts = JSON.parse(this.storeTarget.textContent) } catch (_) {}
    }
    this._activeId = null
    this._onClick = (e) => {
      const span = e.target.closest(".concept-highlight")
      if (span) {
        e.preventDefault()
        e.stopPropagation()
        this._toggle(span)
        return
      }
      if (this._activeId && this.hasDetailTarget && !this.detailTarget.contains(e.target)) {
        this.close()
      }
    }
    this.element.addEventListener("click", this._onClick, true)
    document.addEventListener("click", this._onDocClick = (e) => {
      if (!this._activeId) return
      if (this.element.contains(e.target)) return
      if (this.hasDetailTarget && this.detailTarget.contains(e.target)) return
      this.close()
    })
  }

  disconnect() {
    this.element.removeEventListener("click", this._onClick, true)
    document.removeEventListener("click", this._onDocClick)
  }

  close() {
    if (this.hasDetailTarget) this.detailTarget.classList.add("hidden")
    this._clearActive()
    this._activeId = null
  }

  _toggle(span) {
    const id = span.dataset.noteId
    if (this._activeId === id) { this.close(); return }

    const concept = this._concepts[id]
    if (!concept || !this.hasDetailTarget) return

    this._clearActive()
    span.classList.add("concept-highlight--active")
    this._activeId = id

    this.detailTarget.innerHTML = this._render(concept, id)
    this.detailTarget.classList.remove("hidden")
    this._positionNear(span)
  }

  _positionNear(span) {
    const detail = this.detailTarget
    const r = span.getBoundingClientRect()
    const vw = window.innerWidth
    const vh = window.innerHeight
    const dw = detail.offsetWidth
    const dh = detail.offsetHeight

    let top = r.bottom + 8
    let left = r.left

    if (left + dw > vw - 16) left = vw - dw - 16
    if (left < 16) left = 16

    if (top + dh > vh - 16) top = r.top - dh - 8
    if (top < 16) top = 16

    detail.style.top = `${top}px`
    detail.style.left = `${left}px`
  }

  _clearActive() {
    this.element.querySelectorAll(".concept-highlight--active").forEach(el =>
      el.classList.remove("concept-highlight--active")
    )
  }

  _render(c, id) {
    const domain = c.domain
      ? `<span class="concept-detail-domain">${esc(c.domain.replace(/-/g, " "))}</span>`
      : ""
    const entityType = c.entityType
      ? `<span class="concept-detail-entity-type">${esc(c.entityType)}</span>`
      : ""

    const header = `<div class="concept-detail-header">
      <div class="concept-detail-title-row">
        <span class="concept-detail-title">${esc(c.title)}</span>${entityType}${domain}
      </div>
      <button type="button" class="concept-detail-close" data-action="concept-popup#close" aria-label="Close">&times;</button>
    </div>`

    const body = c.body
      ? `<p class="concept-detail-body">${esc(c.body)}</p>`
      : ""

    let linksHtml = ""
    if (c.note_links && c.note_links.length > 0) {
      const items = c.note_links.map(l => {
        const badge = l.type ? `<span class="concept-detail-link-type">${esc(l.type)}</span>` : ""
        return `<a href="/notes/${esc(l.id)}" data-turbo-frame="note-pane" class="concept-detail-link">${badge}<span class="concept-detail-link-name">${esc(l.title)}</span><span class="concept-detail-arrow">&rarr;</span></a>`
      }).join("")
      linksHtml = `<div class="concept-detail-section">
        <span class="concept-detail-section-label">Related notes</span>
        <div class="concept-detail-links">${items}</div>
      </div>`
    }

    let neighborsHtml = ""
    if (c.neighbors && c.neighbors.length > 0) {
      const items = c.neighbors.map(n => {
        const badge = n.entityType
          ? `<span class="concept-detail-nbr-type">${esc(n.entityType)}</span>`
          : n.type ? `<span class="concept-detail-nbr-type">${esc(n.type.replace(/-/g, " "))}</span>` : ""
        if (n.id) {
          return `<a href="/notes/${esc(n.id)}" data-turbo-frame="note-pane" class="concept-detail-nbr">${badge}<span>${esc(n.title)}</span></a>`
        }
        return `<span class="concept-detail-nbr">${badge}<span>${esc(n.title)}</span></span>`
      }).join("")
      neighborsHtml = `<div class="concept-detail-section">
        <span class="concept-detail-section-label">Related concepts</span>
        <div class="concept-detail-nbr-grid">${items}</div>
      </div>`
    }

    const viewLink = `<div class="concept-detail-section">
      <a href="/notes/${esc(id)}" data-turbo-frame="note-pane" class="concept-detail-view-link">Open note &rarr;</a>
    </div>`

    return `${header}${body}${linksHtml}${neighborsHtml}${viewLink}`
  }
}

function esc(str) {
  const el = document.createElement("span")
  el.textContent = str || ""
  return el.innerHTML
}
