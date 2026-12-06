import { Controller } from "@hotwired/stimulus"

// Il riquadro per caricare file (helper file_drop): si clicca o ci si trascinano sopra i file.
// Mostra i nomi dei file scelti e, per una sola immagine, la sua anteprima. Il campo <input type="file"> vero
// resta dentro il riquadro, nascosto alla vista: è lui che manda i file con il form, e chi ascolta il suo «change»
// (per esempio la galleria dei post) li riceve anche quando arrivano trascinati.
export default class extends Controller {
  static targets = ["input", "name", "preview"]

  connect() {
    this.hint = this.nameTarget.textContent
  }

  disconnect() {
    this.revoke()
  }

  over(event) {
    if (!this.carriesFiles(event)) return
    event.preventDefault()
    this.element.classList.add("zona-file-sopra")
  }

  leave(event) {
    if (event.relatedTarget && this.element.contains(event.relatedTarget)) return
    this.element.classList.remove("zona-file-sopra")
  }

  drop(event) {
    if (!this.carriesFiles(event)) return
    event.preventDefault()
    this.element.classList.remove("zona-file-sopra")
    const files = Array.from(event.dataTransfer.files)
    const chosen = this.inputTarget.multiple ? files : files.slice(0, 1)
    if (chosen.length === 0) return

    const transfer = new DataTransfer()
    chosen.forEach((file) => transfer.items.add(file))
    this.inputTarget.files = transfer.files
    this.inputTarget.dispatchEvent(new Event("change", { bubbles: true }))
  }

  show() {
    const files = Array.from(this.inputTarget.files)
    this.revoke()
    // Un campo che svuota da sé il suo valore dopo averlo usato (la galleria dei post) torna all'invito.
    if (files.length === 0) {
      this.nameTarget.textContent = this.hint
      this.element.classList.remove("zona-file-scelta")
      this.previewTarget.hidden = true
      return
    }

    this.nameTarget.textContent = files.length === 1 ? `${files[0].name} · ${this.size(files[0].size)}` : `${files.length} file scelti`
    this.element.classList.add("zona-file-scelta")
    if (files.length === 1 && files[0].type.startsWith("image/")) {
      this.objectUrl = URL.createObjectURL(files[0])
      this.previewTarget.src = this.objectUrl
      this.previewTarget.hidden = false
    } else {
      this.previewTarget.hidden = true
    }
  }

  carriesFiles(event) {
    return Array.from(event.dataTransfer?.types || []).includes("Files")
  }

  revoke() {
    if (this.objectUrl) URL.revokeObjectURL(this.objectUrl)
    this.objectUrl = null
  }

  size(bytes) {
    if (bytes < 1024 * 1024) return `${Math.max(1, Math.round(bytes / 1024))} KB`
    return `${(bytes / 1024 / 1024).toFixed(1).replace(".", ",")} MB`
  }
}
