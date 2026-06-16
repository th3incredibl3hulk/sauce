// upload-dialog Stimulus controller
//
// Minimal open/close wrapper for the UploadNotesDialogComponent.
// Mounted at page level (sibling of the delete-project dialog) so the
// dialog element is never inside a display:none subtree when showModal()
// is called. Keeps the upload dialog's open/close independent of the
// page-level "dialog" controller (which owns the delete dialog), avoiding
// a Stimulus singular-target collision.
import { Controller } from "@hotwired/stimulus"

export default class extends Controller {
  get dialog() {
    return this.element.querySelector('dialog[data-controller~="upload-notes"]')
  }

  open() {
    if (this.dialog && !this.dialog.open) {
      this.dialog.showModal()
    }
  }

  close() {
    if (this.dialog && this.dialog.open) {
      this.dialog.close()
    }
  }

  submit(event) {
    event.preventDefault()
    if (this.submitting) return
    this.submitting = true

    const dialog = this.dialog
    if (!dialog) return

    const form = event.target

    // Use accumulated files from upload-notes controller if available
    const uploadNotesEl = dialog
    const uploadNotesCtrl = this.application.getControllerForElementAndIdentifier(uploadNotesEl, "upload-notes")
    const fileCount = uploadNotesCtrl ? uploadNotesCtrl.accumulated.length + uploadNotesCtrl.rejected.length : 0

    for (const child of dialog.children) {
      child.style.display = "none"
    }

    const loader = document.createElement("div")
    loader.className = "upload-loader"
    loader.innerHTML = `
      <div class="upload-spinner"></div>
      <p class="upload-loader-text">Uploading ${fileCount} file${fileCount === 1 ? "" : "s"}…</p>
      <div class="upload-progress-track">
        <div class="upload-progress-bar" data-upload-bar></div>
      </div>
      <p class="upload-progress-pct" data-upload-pct>0%</p>
    `
    dialog.appendChild(loader)

    const bar = loader.querySelector("[data-upload-bar]")
    const pct = loader.querySelector("[data-upload-pct]")
    const label = loader.querySelector(".upload-loader-text")
    const spinner = loader.querySelector(".upload-spinner")

    const formData = uploadNotesCtrl ? uploadNotesCtrl.buildFormData(form) : new FormData(form)
    const xhr = new XMLHttpRequest()

    xhr.upload.addEventListener("progress", (e) => {
      if (!e.lengthComputable) return
      const percent = Math.round((e.loaded / e.total) * 50)
      bar.style.width = `${percent}%`
      pct.textContent = `${percent}%`
    })

    xhr.addEventListener("load", () => {
      bar.style.width = "50%"
      pct.textContent = "50%"
      label.textContent = "Extracting & building knowledge graph…"

      let data
      try { data = JSON.parse(xhr.responseText) } catch (_) {}

      if (data && data.upload_batch_id && data.project_id) {
        this._pollStatus(data.project_id, data.upload_batch_id, data.redirect_url, bar, pct, label, spinner)
      } else {
        window.location.reload()
      }
    })

    xhr.addEventListener("error", () => {
      window.location.reload()
    })

    xhr.open(form.method || "POST", form.action)
    xhr.setRequestHeader("Accept", "application/json")
    xhr.send(formData)
  }

  _pollStatus(projectId, batchId, redirectUrl, bar, pct, label, spinner) {
    const url = `/projects/${projectId}/upload_status?batch=${batchId}`
    let lastFinished = -1
    let stalledPolls = 0

    const finish = () => {
      bar.style.width = "100%"
      pct.textContent = "100%"
      label.textContent = "Done!"
      spinner.style.display = "none"
      setTimeout(() => { window.location.href = redirectUrl }, 500)
    }

    const poll = () => {
      fetch(url)
        .then(r => r.json())
        .then(data => {
          const total = data.total || 1
          const finished = (data.completed || 0) + (data.failed || 0) + (data.skipped || 0)
          const percent = 50 + Math.round((finished / total) * 50)
          bar.style.width = `${percent}%`
          pct.textContent = `${percent}%`
          label.textContent = `Processing documents (${finished}/${total})…`

          if (data.done) { finish(); return }

          if (finished === lastFinished) {
            stalledPolls++
          } else {
            stalledPolls = 0
            lastFinished = finished
          }

          if (stalledPolls >= 3 && data.extracting === 0) {
            finish()
          } else {
            setTimeout(poll, 2000)
          }
        })
        .catch(() => { setTimeout(poll, 3000) })
    }
    setTimeout(poll, 1500)
  }
}
