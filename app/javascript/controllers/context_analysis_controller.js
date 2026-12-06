import { Controller } from "@hotwired/stimulus"
import { followEvents } from "claude_events"

// «✦ Analizza il contesto con Claude» nella scheda di un'organizzazione: la finestra che avvia l'analisi,
// ne mostra l'avanzamento e alla fine ricarica la pagina con il profilo comunicativo nuovo.
// Claude lavora sul server: chiudendo la finestra o lasciando la pagina l'analisi continua e il profilo si salva;
// riaprendo la scheda la finestra riprende a seguirla (running).
export default class extends Controller {
  static targets = ["dialog", "intro", "work", "activity", "elapsed", "thought", "summary",
                    "introButtons", "runningButtons", "finalButtons", "spinner"]
  static values = { url: String, running: Boolean }

  connect() {
    if (this.runningValue) this.follow()
  }

  disconnect() {
    this.abort?.abort()
    clearInterval(this.timer)
  }

  open() {
    if (!this.dialogTarget.open) this.dialogTarget.showModal()
  }

  close(event) {
    event?.preventDefault()
    this.dialogTarget.close()
  }

  async start() {
    this.setPhase("running")
    try {
      const response = await fetch(this.urlValue, {
        method: "POST", headers: { "X-CSRF-Token": this.csrf(), Accept: "application/json" }
      })
      if (!response.ok) throw new Error((await response.json().catch(() => ({}))).error || `errore ${response.status}`)
    } catch (error) {
      this.finish({ error: error.message, saved: false })
      return
    }
    this.follow()
  }

  // Segue l'analisi dal primo evento: appena avviata o ripresa.
  async follow() {
    this.setPhase("running")
    this.startedAt = Date.now()
    clearInterval(this.timer)
    this.timer = setInterval(() => this.tick(), 1000)
    this.tick()
    this.abort = new AbortController()

    let finished = false
    try {
      await followEvents(`${this.urlValue}/eventi`, (event) => {
        if (event.type === "done") {
          finished = true
          this.finish(event)
        } else if (event.type === "activity") {
          this.activityTarget.textContent = event.text
        } else if (event.type === "status") {
          this.thoughtTarget.hidden = false
          this.thoughtTarget.textContent = event.text.replace(/[*_`#]/g, "")
        }
      }, { signal: this.abort.signal, onBatch: (data) => { if (data.started_at) this.startedAt = Date.parse(data.started_at) } })
      if (!finished) this.finish({ error: "Claude si è fermato prima di finire.", saved: false })
    } catch (error) {
      if (error.name !== "AbortError" && !finished) this.finish({ error: error.message, saved: false })
    }
  }

  // Ferma Claude sul server: l'evento di fine arriva con il resto.
  async stop() {
    this.activityTarget.textContent = "Fermo Claude…"
    await fetch(`${this.urlValue}/ferma`, { method: "POST", headers: { "X-CSRF-Token": this.csrf() } }).catch(() => {})
  }

  csrf() {
    return document.querySelector("meta[name='csrf-token']")?.content
  }

  // Con il profilo salvato si ricarica la pagina, che lo mostra.
  reload() {
    window.location.reload()
  }

  finish({ summary, error, saved }) {
    this.abort = null
    clearInterval(this.timer)
    this.tick()
    this.setPhase("final")
    this.spinnerTarget.hidden = true
    this.activityTarget.textContent = saved ? "Profilo comunicativo salvato." : "Il profilo non è stato salvato."
    this.summaryTarget.textContent = [ (summary || "").replace(/[*_`#]/g, ""), error && `Attenzione: ${error}` ].filter(Boolean).join(" ")
    this.finalButtonsTarget.querySelector("[data-saved]").hidden = !saved
  }

  setPhase(phase) {
    this.introTarget.hidden = phase !== "intro"
    this.workTarget.hidden = phase === "intro"
    this.introButtonsTarget.hidden = phase !== "intro"
    this.runningButtonsTarget.hidden = phase !== "running"
    this.finalButtonsTarget.hidden = phase !== "final"
  }

  tick() {
    const seconds = Math.round((Date.now() - this.startedAt) / 1000)
    this.elapsedTarget.textContent = `${Math.floor(seconds / 60)}:${String(seconds % 60).padStart(2, "0")}`
  }
}
