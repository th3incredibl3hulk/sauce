import { Controller } from "@hotwired/stimulus"

export default class extends Controller {
  static targets = ["canvas", "detail", "detailName", "detailDef", "detailEdges"]
  static values  = { nodes: Array, edges: Array }

  connect() {
    this.selected = null
    this.dragging = null
    this.dragOffset = { x: 0, y: 0 }
    this.buildGraph()
    this.resizeObserver = new ResizeObserver(() => this.resize())
    this.resizeObserver.observe(this.canvasTarget)
  }

  disconnect() {
    this.resizeObserver?.disconnect()
    cancelAnimationFrame(this._raf)
  }

  buildGraph() {
    const canvas = this.canvasTarget
    const W = canvas.clientWidth  || 600
    const H = canvas.clientHeight || 480

    const svg = document.createElementNS("http://www.w3.org/2000/svg", "svg")
    svg.setAttribute("width", "100%")
    svg.setAttribute("height", "100%")
    svg.setAttribute("viewBox", `0 0 ${W} ${H}`)
    svg.style.cursor = "default"
    canvas.innerHTML = ""
    canvas.appendChild(svg)
    this.svg = svg
    this.W = W
    this.H = H

    const defs = document.createElementNS("http://www.w3.org/2000/svg", "defs")
    defs.innerHTML = `
      <marker id="arrow" viewBox="0 0 8 6" refX="8" refY="3" markerWidth="6" markerHeight="5" orient="auto-start-reverse">
        <path d="M0,0.5 L7,3 L0,5.5" fill="rgba(0,0,0,0.12)" />
      </marker>
      <marker id="arrow-hl" viewBox="0 0 8 6" refX="8" refY="3" markerWidth="6" markerHeight="5" orient="auto-start-reverse">
        <path d="M0,0.5 L7,3 L0,5.5" fill="rgba(0,0,0,0.45)" />
      </marker>
      <marker id="arrow-dim" viewBox="0 0 8 6" refX="8" refY="3" markerWidth="6" markerHeight="5" orient="auto-start-reverse">
        <path d="M0,0.5 L7,3 L0,5.5" fill="rgba(0,0,0,0.04)" />
      </marker>`
    svg.appendChild(defs)

    this.edgeGroup = document.createElementNS("http://www.w3.org/2000/svg", "g")
    this.nodeGroup = document.createElementNS("http://www.w3.org/2000/svg", "g")
    svg.appendChild(this.edgeGroup)
    svg.appendChild(this.nodeGroup)

    const entityTypes = this.nodesValue
    const edgeTypes   = this.edgesValue

    const cx = W / 2
    const cy = H / 2
    const radius = Math.min(W, H) * 0.42

    this.nodes = entityTypes.map((et, i) => {
      const angle = (2 * Math.PI * i) / entityTypes.length - Math.PI / 2
      return {
        id: et.name,
        def: et.definition || "",
        x: cx + radius * Math.cos(angle),
        y: cy + radius * Math.sin(angle),
        vx: 0, vy: 0,
      }
    })

    const nodeMap = new Map(this.nodes.map(n => [n.id, n]))
    const nodeCount = this.nodes.length
    const pairKey = (a, b) => [a, b].sort().join("|")
    const bundled = new Map()

    for (const et of edgeTypes) {
      const froms = et.from_types?.length ? et.from_types : entityTypes.map(e => e.name)
      const tos   = et.to_types?.length   ? et.to_types   : entityTypes.map(e => e.name)

      // skip catch-all edges that connect nearly every type
      const isCatchAll = froms.length >= nodeCount * 0.7 && tos.length >= nodeCount * 0.7
      if (isCatchAll) continue

      for (const f of froms) {
        for (const t of tos) {
          if (f === t) continue
          if (!nodeMap.has(f) || !nodeMap.has(t)) continue
          const key = pairKey(f, t)
          if (!bundled.has(key)) bundled.set(key, { from: f, to: t, labels: [] })
          const entry = bundled.get(key)
          if (!entry.labels.includes(et.name)) entry.labels.push(et.name)
        }
      }
    }
    this.links = [...bundled.values()]

    this.renderEdges()
    this.renderNodes()
    this.simulate()

    svg.addEventListener("mousedown", e => this.onMouseDown(e))
    svg.addEventListener("mousemove", e => this.onMouseMove(e))
    svg.addEventListener("mouseup",   () => this.onMouseUp())
    svg.addEventListener("mouseleave", () => this.onMouseUp())
    svg.addEventListener("click", e => {
      if (!e.target.closest("[data-node-id]")) this.deselect()
    })
  }

  simulate() {
    const nodes = this.nodes
    const links = this.links
    const nodeMap = new Map(nodes.map(n => [n.id, n]))
    const W = this.W, H = this.H
    const pad = 60
    let alpha = 1.0
    let iterations = 0

    const tick = () => {
      if (alpha < 0.002 || iterations > 400) {
        this.updatePositions()
        return
      }
      iterations++

      for (let i = 0; i < nodes.length; i++) {
        for (let j = i + 1; j < nodes.length; j++) {
          let dx = nodes[j].x - nodes[i].x
          let dy = nodes[j].y - nodes[i].y
          let dist = Math.sqrt(dx * dx + dy * dy) || 1
          let force = 15000 / (dist * dist)
          let fx = (dx / dist) * force * alpha
          let fy = (dy / dist) * force * alpha
          nodes[i].vx -= fx
          nodes[i].vy -= fy
          nodes[j].vx += fx
          nodes[j].vy += fy
        }
      }

      for (const link of links) {
        const a = nodeMap.get(link.from)
        const b = nodeMap.get(link.to)
        if (!a || !b) continue
        let dx = b.x - a.x
        let dy = b.y - a.y
        let dist = Math.sqrt(dx * dx + dy * dy) || 1
        const ideal = 160
        let force = (dist - ideal) * 0.003 * alpha
        let fx = (dx / dist) * force
        let fy = (dy / dist) * force
        a.vx += fx
        a.vy += fy
        b.vx -= fx
        b.vy -= fy
      }

      for (const n of nodes) {
        n.vx += (W / 2 - n.x) * 0.0008 * alpha
        n.vy += (H / 2 - n.y) * 0.0008 * alpha
      }

      for (const n of nodes) {
        if (n === this.dragging) { n.vx = 0; n.vy = 0; continue }
        n.vx *= 0.55
        n.vy *= 0.55
        n.x += n.vx
        n.y += n.vy
        n.x = Math.max(pad, Math.min(W - pad, n.x))
        n.y = Math.max(pad, Math.min(H - pad, n.y))
      }

      alpha *= 0.96
      this.updatePositions()
      this._raf = requestAnimationFrame(tick)
    }
    this._raf = requestAnimationFrame(tick)
  }

  renderNodes() {
    this.nodeGroup.innerHTML = ""
    this.nodeEls = new Map()

    for (const n of this.nodes) {
      const g = document.createElementNS("http://www.w3.org/2000/svg", "g")
      g.setAttribute("data-node-id", n.id)
      g.style.cursor = "pointer"

      const rect = document.createElementNS("http://www.w3.org/2000/svg", "rect")
      rect.setAttribute("rx", "5")
      rect.setAttribute("ry", "5")
      rect.setAttribute("fill", "rgba(255,255,255,0.9)")
      rect.setAttribute("stroke", "rgba(0,0,0,0.12)")
      rect.setAttribute("stroke-width", "1")

      const text = document.createElementNS("http://www.w3.org/2000/svg", "text")
      text.setAttribute("text-anchor", "middle")
      text.setAttribute("dominant-baseline", "central")
      text.setAttribute("font-size", "11")
      text.setAttribute("font-weight", "600")
      text.setAttribute("font-family", "ui-sans-serif, system-ui, sans-serif")
      text.setAttribute("fill", "rgba(0,0,0,0.75)")
      text.setAttribute("letter-spacing", "-0.01em")
      text.setAttribute("pointer-events", "none")
      text.textContent = n.id

      g.appendChild(rect)
      g.appendChild(text)
      this.nodeGroup.appendChild(g)
      this.nodeEls.set(n.id, { g, rect, text })

      g.addEventListener("click", (e) => {
        e.stopPropagation()
        this.selectNode(n.id)
      })
    }
  }

  renderEdges() {
    this.edgeGroup.innerHTML = ""
    this.edgeEls = []

    for (const link of this.links) {
      const path = document.createElementNS("http://www.w3.org/2000/svg", "path")
      path.setAttribute("fill", "none")
      path.setAttribute("stroke", "rgba(0,0,0,0.08)")
      path.setAttribute("stroke-width", "1")
      path.setAttribute("marker-end", "url(#arrow)")

      const label = document.createElementNS("http://www.w3.org/2000/svg", "text")
      label.setAttribute("text-anchor", "middle")
      label.setAttribute("dominant-baseline", "central")
      label.setAttribute("font-size", "8.5")
      label.setAttribute("font-weight", "500")
      label.setAttribute("font-family", "ui-sans-serif, system-ui, sans-serif")
      label.setAttribute("fill", "rgba(0,0,0,0.25)")
      label.setAttribute("pointer-events", "none")
      const displayLabel = link.labels.length <= 2
        ? link.labels.join(", ")
        : `${link.labels[0]} +${link.labels.length - 1}`
      label.textContent = displayLabel

      this.edgeGroup.appendChild(path)
      this.edgeGroup.appendChild(label)
      this.edgeEls.push({ path, label, link })
    }
  }

  updatePositions() {
    const nodeMap = new Map(this.nodes.map(n => [n.id, n]))

    for (const n of this.nodes) {
      const el = this.nodeEls.get(n.id)
      if (!el) continue
      const bbox = el.text.getBBox()
      const pw = bbox.width + 18
      const ph = bbox.height + 12
      el.rect.setAttribute("x", n.x - pw / 2)
      el.rect.setAttribute("y", n.y - ph / 2)
      el.rect.setAttribute("width", pw)
      el.rect.setAttribute("height", ph)
      el.text.setAttribute("x", n.x)
      el.text.setAttribute("y", n.y)
      el._hw = pw / 2
      el._hh = ph / 2
    }

    for (const { path, label, link } of this.edgeEls) {
      const a = nodeMap.get(link.from)
      const b = nodeMap.get(link.to)
      if (!a || !b) continue

      const elA = this.nodeEls.get(link.from)
      const elB = this.nodeEls.get(link.to)

      const dx = b.x - a.x
      const dy = b.y - a.y
      const dist = Math.sqrt(dx * dx + dy * dy) || 1
      const ux = dx / dist
      const uy = dy / dist

      // clip to rectangle edge
      const clipR = (hw, hh) => {
        if (Math.abs(ux) < 0.001) return hh
        if (Math.abs(uy) < 0.001) return hw
        return Math.min(hw / Math.abs(ux), hh / Math.abs(uy))
      }
      const rA = elA ? clipR(elA._hw + 4, elA._hh + 4) : 30
      const rB = elB ? clipR(elB._hw + 4, elB._hh + 4) : 30

      const x1 = a.x + ux * rA
      const y1 = a.y + uy * rA
      const x2 = b.x - ux * rB
      const y2 = b.y - uy * rB

      const edgeDist = Math.sqrt((x2 - x1) ** 2 + (y2 - y1) ** 2)
      const curvature = Math.min(edgeDist * 0.12, 20)
      const cmx = (x1 + x2) / 2 - uy * curvature
      const cmy = (y1 + y2) / 2 + ux * curvature

      path.setAttribute("d", `M${x1},${y1} Q${cmx},${cmy} ${x2},${y2}`)

      label.setAttribute("x", (x1 + x2) / 2 - uy * curvature * 0.7)
      label.setAttribute("y", (y1 + y2) / 2 + ux * curvature * 0.7)
    }
  }

  selectNode(id) {
    const node = this.nodes.find(n => n.id === id)
    if (!node) return

    this.selected = id
    const edges = this.edgesValue

    for (const [nid, el] of this.nodeEls) {
      const isSelected = nid === id
      const isConnected = this.links.some(l =>
        (l.from === id && l.to === nid) || (l.to === id && l.from === nid)
      )
      const active = isSelected || isConnected

      el.rect.setAttribute("stroke", isSelected ? "rgba(0,0,0,0.5)" : active ? "rgba(0,0,0,0.2)" : "rgba(0,0,0,0.04)")
      el.rect.setAttribute("stroke-width", isSelected ? "2" : "1")
      el.rect.setAttribute("fill", isSelected ? "rgba(0,0,0,0.04)" : "rgba(255,255,255,0.9)")
      el.text.setAttribute("fill", active ? "rgba(0,0,0,0.8)" : "rgba(0,0,0,0.15)")
    }

    for (const { path, label, link } of this.edgeEls) {
      const connected = link.from === id || link.to === id
      path.setAttribute("stroke", connected ? "rgba(0,0,0,0.25)" : "rgba(0,0,0,0.03)")
      path.setAttribute("stroke-width", connected ? "1.5" : "1")
      path.setAttribute("marker-end", connected ? "url(#arrow-hl)" : "url(#arrow-dim)")
      label.setAttribute("fill", connected ? "rgba(0,0,0,0.5)" : "rgba(0,0,0,0.08)")
    }

    if (this.hasDetailNameTarget) this.detailNameTarget.textContent = node.id
    if (this.hasDetailDefTarget)  this.detailDefTarget.textContent  = node.def

    if (this.hasDetailEdgesTarget) {
      const related = edges.filter(e => {
        const from = e.from_types || []
        const to   = e.to_types || []
        return from.length === 0 || to.length === 0 || from.includes(id) || to.includes(id)
      })
      this.detailEdgesTarget.innerHTML = related.map(e => {
        const from = (e.from_types || []).join(", ") || "*"
        const to   = (e.to_types || []).join(", ") || "*"
        return `<div class="flex items-center gap-2 py-1.5 text-xs">
          <span class="text-foreground/50">${from}</span>
          <span class="text-foreground/25">→</span>
          <span class="font-medium text-foreground/70">${e.name}</span>
          <span class="text-foreground/25">→</span>
          <span class="text-foreground/50">${to}</span>
        </div>`
      }).join("")
    }

    if (this.hasDetailTarget) this.detailTarget.classList.remove("hidden")
  }

  deselect() {
    this.selected = null
    for (const [, el] of this.nodeEls) {
      el.rect.setAttribute("stroke", "rgba(0,0,0,0.12)")
      el.rect.setAttribute("stroke-width", "1")
      el.rect.setAttribute("fill", "rgba(255,255,255,0.9)")
      el.text.setAttribute("fill", "rgba(0,0,0,0.75)")
    }
    for (const { path, label } of this.edgeEls) {
      path.setAttribute("stroke", "rgba(0,0,0,0.08)")
      path.setAttribute("stroke-width", "1")
      path.setAttribute("marker-end", "url(#arrow)")
      label.setAttribute("fill", "rgba(0,0,0,0.25)")
    }
    if (this.hasDetailTarget) this.detailTarget.classList.add("hidden")
  }

  onMouseDown(e) {
    const nodeG = e.target.closest("[data-node-id]")
    if (!nodeG) return
    const id = nodeG.dataset.nodeId
    const node = this.nodes.find(n => n.id === id)
    if (!node) return
    this.dragging = node
    const pt = this.svgPoint(e)
    this.dragOffset = { x: pt.x - node.x, y: pt.y - node.y }
    this.svg.style.cursor = "grabbing"
  }

  onMouseMove(e) {
    if (!this.dragging) return
    const pt = this.svgPoint(e)
    this.dragging.x = Math.max(50, Math.min(this.W - 50, pt.x - this.dragOffset.x))
    this.dragging.y = Math.max(50, Math.min(this.H - 50, pt.y - this.dragOffset.y))
    this.updatePositions()
  }

  onMouseUp() {
    this.dragging = null
    this.svg.style.cursor = "default"
  }

  svgPoint(e) {
    const rect = this.svg.getBoundingClientRect()
    const vb = this.svg.viewBox.baseVal
    return {
      x: (e.clientX - rect.left) / rect.width  * vb.width,
      y: (e.clientY - rect.top)  / rect.height * vb.height,
    }
  }

  resize() {
    const W = this.canvasTarget.clientWidth  || 600
    const H = this.canvasTarget.clientHeight || 480
    if (W === this.W && H === this.H) return
    this.W = W
    this.H = H
    this.svg.setAttribute("viewBox", `0 0 ${W} ${H}`)
    this.updatePositions()
  }
}
