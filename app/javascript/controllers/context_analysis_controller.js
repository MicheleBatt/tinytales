import { Controller } from "@hotwired/stimulus"

// «✦ Analizza il contesto con Claude» nella scheda di un'organizzazione: la finestra che avvia l'analisi,
// ne mostra l'avanzamento e alla fine ricarica la pagina con il profilo comunicativo nuovo.
// Chiudendo la finestra l'analisi continua (il bottone la riapre); lasciando la pagina si ferma.
export default class extends Controller {
  static targets = ["dialog", "intro", "work", "activity", "elapsed", "thought", "summary",
                    "introButtons", "runningButtons", "finalButtons", "spinner"]
  static values = { url: String }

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
    this.startedAt = Date.now()
    this.timer = setInterval(() => this.tick(), 1000)
    this.tick()
    this.abort = new AbortController()

    let finished = false
    try {
      const response = await fetch(this.urlValue, {
        method: "POST", signal: this.abort.signal,
        headers: { "X-CSRF-Token": document.querySelector("meta[name='csrf-token']")?.content, Accept: "application/x-ndjson" }
      })
      if (!response.ok) throw new Error((await response.json().catch(() => ({}))).error || `errore ${response.status}`)

      const reader = response.body.getReader()
      const decoder = new TextDecoder()
      let buffer = ""
      for (;;) {
        const { value, done } = await reader.read()
        if (done) break
        buffer += decoder.decode(value, { stream: true })
        const lines = buffer.split("\n")
        buffer = lines.pop()
        for (const line of lines) {
          if (!line.trim()) continue
          const event = JSON.parse(line)
          if (event.type === "done") {
            finished = true
            this.finish(event)
          } else if (event.type === "activity") {
            this.activityTarget.textContent = event.text
          } else if (event.type === "status") {
            this.thoughtTarget.hidden = false
            this.thoughtTarget.textContent = event.text.replace(/[*_`#]/g, "")
          }
        }
      }
      if (!finished) this.finish({ error: "Claude si è fermato prima di finire.", saved: false })
    } catch (error) {
      if (!finished) this.finish({ error: error.name === "AbortError" ? "Analisi interrotta: il profilo non è cambiato." : error.message, saved: false })
    }
  }

  stop() {
    this.abort?.abort()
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
