import { Controller } from "@hotwired/stimulus"

export default class extends Controller {
  static targets = ["canvas", "store"]

  connect() {
    const raw = JSON.parse(this.storeTarget.textContent)
    this.nodes = raw.nodes || []
    this.edges = raw.edges || []
    if (this.nodes.length === 0) return

    this.svg = this.canvasTarget
    this.width = this.svg.clientWidth || 800
    this.height = this.svg.clientHeight || 500

    // Center nodes initially
    this.nodes.forEach((n) => {
      n.x = this.width / 2 + (Math.random() - 0.5) * 200
      n.y = this.height / 2 + (Math.random() - 0.5) * 200
      n.vx = 0
      n.vy = 0
    })

    this.slugIndex = Object.fromEntries(this.nodes.map((n, i) => [n.id, i]))
    this.dragging = null
    this.offsetX = 0
    this.offsetY = 0

    this._onMouseMove = this.onMouseMove.bind(this)
    this._onMouseUp = this.onMouseUp.bind(this)
    document.addEventListener("mousemove", this._onMouseMove)
    document.addEventListener("mouseup", this._onMouseUp)

    this.simulate()
  }

  disconnect() {
    cancelAnimationFrame(this._raf)
    document.removeEventListener("mousemove", this._onMouseMove)
    document.removeEventListener("mouseup", this._onMouseUp)
  }

  simulate() {
    const iterations = 300
    const decay = 0.97
    let alpha = 1.0

    const tick = () => {
      alpha *= decay
      if (alpha < 0.005 && !this.dragging) {
        this.render()
        return
      }

      this.applyForces(alpha)
      this.render()
      this._raf = requestAnimationFrame(tick)
    }
    this._raf = requestAnimationFrame(tick)
  }

  applyForces(alpha) {
    const nodes = this.nodes
    const cx = this.width / 2
    const cy = this.height / 2

    // Repulsion between all nodes
    for (let i = 0; i < nodes.length; i++) {
      for (let j = i + 1; j < nodes.length; j++) {
        let dx = nodes[j].x - nodes[i].x
        let dy = nodes[j].y - nodes[i].y
        let dist = Math.sqrt(dx * dx + dy * dy) || 1
        let force = (800 / (dist * dist)) * alpha
        let fx = (dx / dist) * force
        let fy = (dy / dist) * force
        nodes[i].vx -= fx
        nodes[i].vy -= fy
        nodes[j].vx += fx
        nodes[j].vy += fy
      }
    }

    // Attraction along edges
    for (const edge of this.edges) {
      const si = this.slugIndex[edge.from]
      const ti = this.slugIndex[edge.to]
      if (si === undefined || ti === undefined) continue
      const s = nodes[si]
      const t = nodes[ti]
      let dx = t.x - s.x
      let dy = t.y - s.y
      let dist = Math.sqrt(dx * dx + dy * dy) || 1
      let force = ((dist - 160) * 0.02) * alpha
      let fx = (dx / dist) * force
      let fy = (dy / dist) * force
      s.vx += fx
      s.vy += fy
      t.vx -= fx
      t.vy -= fy
    }

    // Gravity toward center
    for (const n of nodes) {
      n.vx += (cx - n.x) * 0.005 * alpha
      n.vy += (cy - n.y) * 0.005 * alpha
    }

    // Apply velocity with damping
    for (const n of nodes) {
      if (this.dragging === n) continue
      n.vx *= 0.6
      n.vy *= 0.6
      n.x += n.vx
      n.y += n.vy
      // Clamp to bounds
      const pad = 60
      n.x = Math.max(pad, Math.min(this.width - pad, n.x))
      n.y = Math.max(pad, Math.min(this.height - pad, n.y))
    }
  }

  render() {
    const svg = this.svg
    // Clear
    while (svg.firstChild) svg.removeChild(svg.firstChild)

    const ns = "http://www.w3.org/2000/svg"

    // Defs for arrowhead
    const defs = document.createElementNS(ns, "defs")
    const marker = document.createElementNS(ns, "marker")
    marker.setAttribute("id", "arrow")
    marker.setAttribute("viewBox", "0 0 10 6")
    marker.setAttribute("refX", "10")
    marker.setAttribute("refY", "3")
    marker.setAttribute("markerWidth", "8")
    marker.setAttribute("markerHeight", "6")
    marker.setAttribute("orient", "auto-start-reverse")
    const path = document.createElementNS(ns, "path")
    path.setAttribute("d", "M0,0 L10,3 L0,6")
    path.setAttribute("fill", "rgba(0,0,0,0.2)")
    marker.appendChild(path)
    defs.appendChild(marker)
    svg.appendChild(defs)

    // Draw edges
    for (const edge of this.edges) {
      const si = this.slugIndex[edge.from]
      const ti = this.slugIndex[edge.to]
      if (si === undefined || ti === undefined) continue
      const s = this.nodes[si]
      const t = this.nodes[ti]

      // Shorten line to stop at node radius
      const dx = t.x - s.x
      const dy = t.y - s.y
      const dist = Math.sqrt(dx * dx + dy * dy) || 1
      const sr = this.nodeRadius(s)
      const tr = this.nodeRadius(t)
      const x1 = s.x + (dx / dist) * (sr + 4)
      const y1 = s.y + (dy / dist) * (sr + 4)
      const x2 = t.x - (dx / dist) * (tr + 8)
      const y2 = t.y - (dy / dist) * (tr + 8)

      const line = document.createElementNS(ns, "line")
      line.setAttribute("x1", x1)
      line.setAttribute("y1", y1)
      line.setAttribute("x2", x2)
      line.setAttribute("y2", y2)
      line.setAttribute("stroke", "rgba(0,0,0,0.15)")
      line.setAttribute("stroke-width", "1.5")
      line.setAttribute("marker-end", "url(#arrow)")
      svg.appendChild(line)

      // Edge label at midpoint
      const mx = (s.x + t.x) / 2
      const my = (s.y + t.y) / 2
      if (edge.label) {
        const text = document.createElementNS(ns, "text")
        text.setAttribute("x", mx)
        text.setAttribute("y", my - 6)
        text.setAttribute("text-anchor", "middle")
        text.setAttribute("fill", "rgba(0,0,0,0.3)")
        text.setAttribute("font-size", "9")
        text.setAttribute("font-family", "system-ui, sans-serif")
        text.setAttribute("letter-spacing", "0.05em")
        text.textContent = edge.label
        svg.appendChild(text)
      }
    }

    // Draw nodes
    for (const n of this.nodes) {
      const r = this.nodeRadius(n)
      const g = document.createElementNS(ns, "g")
      g.style.cursor = "grab"
      g.dataset.nodeId = n.id

      const circle = document.createElementNS(ns, "circle")
      circle.setAttribute("cx", n.x)
      circle.setAttribute("cy", n.y)
      circle.setAttribute("r", r)
      circle.setAttribute("fill", n.color || "rgba(0,0,0,0.06)")
      circle.setAttribute("stroke", n.stroke || "rgba(0,0,0,0.2)")
      circle.setAttribute("stroke-width", "1.5")
      g.appendChild(circle)

      const text = document.createElementNS(ns, "text")
      text.setAttribute("x", n.x)
      text.setAttribute("y", n.y + 0.5)
      text.setAttribute("text-anchor", "middle")
      text.setAttribute("dominant-baseline", "central")
      text.setAttribute("fill", "rgba(0,0,0,0.7)")
      text.setAttribute("font-size", n.fontSize || "11")
      text.setAttribute("font-family", "system-ui, sans-serif")
      text.setAttribute("font-weight", "500")
      text.setAttribute("pointer-events", "none")
      text.textContent = n.label
      g.appendChild(text)

      if (n.sublabel) {
        const sub = document.createElementNS(ns, "text")
        sub.setAttribute("x", n.x)
        sub.setAttribute("y", n.y + 14)
        sub.setAttribute("text-anchor", "middle")
        sub.setAttribute("fill", "rgba(0,0,0,0.35)")
        sub.setAttribute("font-size", "9")
        sub.setAttribute("font-family", "system-ui, sans-serif")
        sub.setAttribute("pointer-events", "none")
        sub.textContent = n.sublabel
        g.appendChild(sub)
      }

      g.addEventListener("mousedown", (e) => this.onMouseDown(e, n))
      svg.appendChild(g)
    }
  }

  nodeRadius(n) {
    return n.radius || 30
  }

  onMouseDown(e, node) {
    e.preventDefault()
    this.dragging = node
    const rect = this.svg.getBoundingClientRect()
    this.offsetX = e.clientX - rect.left - node.x
    this.offsetY = e.clientY - rect.top - node.y
    this.svg.style.cursor = "grabbing"
  }

  onMouseMove(e) {
    if (!this.dragging) return
    const rect = this.svg.getBoundingClientRect()
    this.dragging.x = e.clientX - rect.left - this.offsetX
    this.dragging.y = e.clientY - rect.top - this.offsetY
    this.dragging.vx = 0
    this.dragging.vy = 0
    this.render()
  }

  onMouseUp() {
    if (!this.dragging) return
    this.dragging = null
    this.svg.style.cursor = ""
    // Restart simulation briefly to settle
    this.simulate()
  }
}
