// upload-notes Stimulus controller
//
// Accumulates files across multiple file-picker invocations so the user
// can select from different folders before uploading in one batch.
import { Controller } from "@hotwired/stimulus"

export default class extends Controller {
  static targets = ["file", "folder", "count", "submit", "hint", "paths", "clientBatchId", "browseLabel", "modeToggle", "fileList"]

  connect() {
    this.accumulated = []
    this.rejected = []
    const extSource = this.hasFileTarget ? this.fileTarget : this.hasFolderTarget ? this.folderTarget : null
    this.allowed = (extSource?.dataset.allowedExtensions || "").split(",").filter(Boolean)
    this.dialog = this.element.closest("dialog") || this.element.querySelector("dialog")
    if (this.dialog) {
      this.boundReset = this.reset.bind(this)
      this.dialog.addEventListener("close", this.boundReset)
    }
  }

  disconnect() {
    if (this.dialog && this.boundReset) {
      this.dialog.removeEventListener("close", this.boundReset)
    }
  }

  switchMode() {
    this._folderMode = !this._folderMode
    const isFolder = this._folderMode

    if (this.hasBrowseLabelTarget) {
      this.browseLabelTarget.setAttribute("for", isFolder ? "upload_notes_folder" : "upload_notes_files")
      this.browseLabelTarget.textContent = isFolder ? "Browse folder" : "Browse files"
    }
    if (this.hasModeToggleTarget) {
      this.modeToggleTarget.textContent = isFolder ? "or select individual files" : "or select a folder"
    }
  }

  reset() {
    this.accumulated = []
    this.rejected = []
    if (this.hasFileTarget) this.fileTarget.value = ""
    if (this.hasFolderTarget) this.folderTarget.value = ""
    this._updateUI()
  }

  filesSelected(event) {
    if (!event) return
    const newFiles = Array.from(event.target.files || [])
    for (const f of newFiles) {
      const path = f.webkitRelativePath || f.name
      if (this._isAllowed(f)) {
        if (!this.accumulated.some((a) => a.path === path && a.file.size === f.size)) {
          this.accumulated.push({ file: f, path })
        }
      } else {
        if (!this.rejected.some((a) => a.path === path && a.file.size === f.size)) {
          this.rejected.push({ file: f, path })
        }
      }
    }
    // Clear the input so the same folder can be re-picked
    event.target.value = ""
    this._updateUI()
  }

  removeFile(event) {
    event.preventDefault()
    event.stopPropagation()
    const idx = parseInt(event.currentTarget.dataset.index, 10)
    this.accumulated.splice(idx, 1)
    this._updateUI()
  }

  clearAll(event) {
    event.preventDefault()
    this.accumulated = []
    this.rejected = []
    this._updateUI()
  }

  _updateUI() {
    const count = this.accumulated.length
    const hasFiles = count > 0

    if (this.hasCountTarget) {
      this.countTarget.textContent = hasFiles
        ? `${count} file${count === 1 ? "" : "s"} selected`
        : "No files selected"
    }
    if (this.hasSubmitTarget) {
      this.submitTarget.disabled = !hasFiles
    }
    if (this.hasHintTarget) {
      this.hintTarget.classList.toggle("hidden", hasFiles)
    }
    if (this.hasPathsTarget) {
      const container = this.pathsTarget
      container.innerHTML = ""
      ;[...this.accumulated, ...this.rejected].forEach((item) => {
        const input = document.createElement("input")
        input.type = "hidden"
        input.name = "relative_paths[]"
        input.value = item.path
        container.appendChild(input)
      })
    }
    if (this.hasFileListTarget) {
      this._renderFileList()
    }
  }

  _renderFileList() {
    const el = this.fileListTarget
    el.innerHTML = ""
    if (this.accumulated.length === 0) return

    // Group by top-level folder
    const groups = {}
    let loose = []
    for (const item of this.accumulated) {
      const parts = item.path.split("/")
      if (parts.length > 1) {
        const folder = parts[0]
        ;(groups[folder] ||= []).push(item)
      } else {
        loose.push(item)
      }
    }

    const makeRow = (label, idx) => {
      const row = document.createElement("div")
      row.className = "flex items-center justify-between gap-2 py-0.5 text-xs text-foreground/70 group/file"
      row.innerHTML = `
        <span class="truncate">${this._escapeHtml(label)}</span>
        <button type="button" data-action="click->upload-notes#removeFile" data-index="${idx}"
          class="opacity-0 group-hover/file:opacity-100 text-foreground/30 hover:text-accent text-xs transition-opacity shrink-0" aria-label="Remove">✕</button>
      `
      return row
    }

    for (const [folder, items] of Object.entries(groups).sort()) {
      const header = document.createElement("div")
      header.className = "text-[10px] uppercase tracking-[0.12em] text-foreground/40 mt-1.5 first:mt-0"
      header.textContent = folder + "/"
      el.appendChild(header)
      for (const item of items) {
        const idx = this.accumulated.indexOf(item)
        const name = item.path.split("/").slice(1).join("/")
        el.appendChild(makeRow(name, idx))
      }
    }

    for (const item of loose) {
      const idx = this.accumulated.indexOf(item)
      el.appendChild(makeRow(item.path, idx))
    }

    if (this.accumulated.length > 1) {
      const clear = document.createElement("button")
      clear.type = "button"
      clear.className = "text-[10px] text-foreground/30 hover:text-foreground/60 underline underline-offset-2 mt-2 cursor-pointer"
      clear.textContent = "Clear all"
      clear.dataset.action = "click->upload-notes#clearAll"
      el.appendChild(clear)
    }
  }

  // Build FormData with all files — valid + rejected (called by upload-dialog controller).
  // The server applies its own skip logic for rejected files (extension, hidden, binary, etc.)
  // so both sets must be sent for proper skip-record tracking and banner display.
  // relative_paths[] come from the hidden inputs populated by _updateUI — this mirrors
  // the native form submission path on which the server-side zip logic depends.
  buildFormData(form) {
    const fd = new FormData()
    for (const input of form.querySelectorAll("input[type=hidden], select")) {
      if (input.name) fd.append(input.name, input.value)
    }
    const allItems = [...this.accumulated, ...this.rejected]
    for (const item of allItems) {
      fd.append("notes[]", item.file, item.path)
    }
    return fd
  }

  // Mint a fresh UUID into the hidden client_batch_id input just
  // before the form posts. Called via data-action="submit->upload-notes#mintBatchId"
  // declared BEFORE "submit->upload-dialog#submit" so Stimulus runs it first.
  // A new UUID per submit ensures page-reload → new batch (correct); double-submit
  // of the same form keeps the same UUID, which the controller's replay-detection
  // lookup short-circuits to the original batch.
  mintBatchId(_event) {
    if (!this.hasClientBatchIdTarget) return
    if (/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(this.clientBatchIdTarget.value)) return
    this.clientBatchIdTarget.value = this._uuid()
  }

  _uuid() {
    if (typeof crypto !== "undefined") {
      if (typeof crypto.randomUUID === "function") return crypto.randomUUID()
      if (typeof crypto.getRandomValues === "function") {
        const bytes = new Uint8Array(16)
        crypto.getRandomValues(bytes)
        bytes[6] = (bytes[6] & 0x0f) | 0x40
        bytes[8] = (bytes[8] & 0x3f) | 0x80
        const hex = Array.from(bytes, (b) => b.toString(16).padStart(2, "0")).join("")
        return `${hex.slice(0, 8)}-${hex.slice(8, 12)}-${hex.slice(12, 16)}-${hex.slice(16, 20)}-${hex.slice(20)}`
      }
    }
    return ""
  }

  _isAllowed(file) {
    const name = (file.webkitRelativePath || file.name || "").toLowerCase()
    const segments = name.split("/")
    if (segments.some((seg) => seg.length > 1 && seg.startsWith("."))) return false
    const dot = name.lastIndexOf(".")
    if (dot < 0) return false
    const ext = name.slice(dot)
    return this.allowed.includes(ext)
  }

  _escapeHtml(str) {
    const div = document.createElement("div")
    div.textContent = str
    return div.innerHTML
  }
}
