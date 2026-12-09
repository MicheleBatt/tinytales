import { Controller } from "@hotwired/stimulus"
import { followEvents } from "claude_events"

// «Proponi con Claude» (post e storie): la finestra che avvia Claude in background, ne mostra l'avanzamento
// e le proposte una alla volta. Ogni proposta si può creare subito come bozza o scartare (con i suoi file);
// alla fine quelle rimaste si creano o si scartano tutte insieme.
// Claude lavora sul server: chiudendo la finestra o lasciando la pagina il lavoro continua, e riaprendo
// l'elenco dei post la finestra riprende da dove era arrivata (resume: il token del giro da riprendere).
export default class extends Controller {
  static targets = ["dialog", "intro", "work", "status", "spinner", "activity", "elapsed", "thought", "list", "empty",
                    "rejected", "summary", "introButtons", "runningButtons", "finalButtons", "approve", "discardAll", "closeAll", "card", "opener"]
  static values = { url: String, resume: String }

  connect() {
    this.reset()
    if (this.resumeValue) this.follow(this.resumeValue)
  }

  // Lasciando la pagina si smette solo di seguire: Claude continua, e le proposte restano da approvare.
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
    if (this.phase === "intro" || this.closed) this.reset()
    this.refreshIfCreated()
  }

  async start() {
    const token = crypto.randomUUID()
    this.setPhase("running")
    try {
      const body = new FormData()
      body.append("token", token)
      const response = await this.request("POST", this.urlValue, { body })
      if (!response.ok) throw new Error((await response.json().catch(() => ({}))).error || `errore ${response.status}`)
    } catch (error) {
      this.token = token
      this.finish(`Errore: ${error.message}`)
      return
    }
    this.follow(token)
  }

  // Segue il giro di Claude con questo token dal primo evento: per un giro appena avviato e per uno ripreso.
  async follow(token) {
    this.token = token
    this.proposals = new Map()
    this.created = 0
    this.decided = false
    this.setPhase("running")
    this.startedAt = Date.now()
    clearInterval(this.timer)
    this.timer = setInterval(() => this.tick(), 1000)
    this.tick()
    this.abort = new AbortController()

    let finished = false
    try {
      await followEvents(`${this.sessionUrl()}/eventi`, (event) => {
        if (event.type === "done") {
          finished = true
          this.finish(event.error ? `Claude si è fermato: ${event.error}` : event.summary)
        } else {
          this.handle(event)
        }
      }, { signal: this.abort.signal, onBatch: (data) => { if (data.started_at) this.startedAt = Date.parse(data.started_at) } })
      if (!finished) this.finish("Claude si è fermato prima di finire.")
    } catch (error) {
      if (error.name !== "AbortError" && !finished) this.finish(`Errore: ${error.message}`)
    }
  }

  // Ferma Claude sul server: l'evento di fine arriva con il resto, e le proposte arrivate restano.
  async stop() {
    this.activityTarget.textContent = "Fermo Claude…"
    await this.request("POST", `${this.sessionUrl()}/ferma`).catch(() => {})
  }

  handle(event) {
    switch (event.type) {
      case "activity":
        this.activityTarget.textContent = event.text
        break
      case "status":
        this.thoughtTarget.hidden = false
        this.thoughtTarget.textContent = this.plain(event.text)
        break
      case "proposal":
        this.addCard(event.proposal)
        break
      case "rejected": {
        const item = document.createElement("li")
        item.textContent = event.text
        this.rejectedTarget.append(item)
        break
      }
    }
  }

  finish(summary) {
    this.abort = null
    clearInterval(this.timer)
    this.tick()
    this.setPhase("final")
    this.summaryTarget.textContent = this.plain(summary || "")
    this.activityTarget.textContent = this.proposals.size ? "Claude ha finito." : "Claude ha finito, senza proposte."
    this.updateCount()
    this.cleanUpIfDone()
  }

  addCard(proposal) {
    const card = this.cardTarget.content.firstElementChild.cloneNode(true)
    card.dataset.id = proposal.id
    const photo = card.querySelector(".proposta-post-foto")
    const first = proposal.files[0]
    if (first) {
      const media = document.createElement(first.video ? "video" : "img")
      media.src = first.url
      if (first.video) { media.muted = true; media.preload = "metadata" } else { media.alt = ""; media.loading = "lazy" }
      photo.append(media)
      proposal.files.forEach((file, index) => {
        const target = index === 0 ? media : document.createElement("span")
        Object.assign(target.dataset, { lightbox: file.url, lightboxGroup: `proposta-${proposal.id}`,
                                        lightboxCaption: file.name, lightboxType: file.video ? "video" : "image" })
        if (index > 0) { target.hidden = true; photo.append(target) }
      })
      if (proposal.files.length > 1) {
        const count = document.createElement("span")
        count.className = "proposta-post-conta"
        count.textContent = proposal.files.length
        photo.append(count)
      }
    } else {
      photo.classList.add("senza-foto")
      photo.textContent = "senza immagine"
    }
    card.querySelector(".proposta-post-data").textContent = [proposal.date, proposal.when].filter(Boolean).join(" · ")
    const story = proposal.kind === "story"
    const title = card.querySelector(".proposta-post-titolo")
    title.textContent = proposal.title
    // Post o storia, come nell'elenco dei post.
    const badge = document.createElement("span")
    badge.className = `tipo tipo-${story ? "story" : "post"}`
    badge.innerHTML = `<span class="tipo-icona" aria-hidden="true"></span>`
    badge.append(story ? "Storia" : "Post")
    title.prepend(badge)
    const firstLine = (proposal.body || "").split("\n").find((line) => line.trim())
    const parts = proposal.files.length
    card.querySelector(".proposta-post-estratto").textContent = story
      ? `Storia di ${parts} ${parts === 1 ? "parte" : "parti"}, in sequenza, senza testo`
      : firstLine || "Testo da scrivere"
    card.querySelector(".proposta-post-motivo").textContent = proposal.reason
    if (story) card.querySelector(".proposta-post-dettagli").hidden = true
    card.querySelector(".proposta-post-corpo").textContent = proposal.body || "(nessun testo)"
    card.querySelector(".proposta-post-note").textContent = proposal.notes || ""
    if (proposal.notes) card.classList.add("con-note")
    card.querySelector(".proposta-post-crea").addEventListener("click", () => this.approveOne(card))
    card.querySelector(".proposta-post-scarta").addEventListener("click", () => this.discardOne(card))

    this.proposals.set(String(proposal.id), proposal)
    this.listTarget.append(card)
    this.emptyTarget.hidden = true
    this.updateCount()
    card.scrollIntoView({ block: "nearest", behavior: "smooth" })
  }

  // Una proposta alla volta: la bozza si crea subito, e la scheda resta, segnata, con il link alla bozza.
  async approveOne(card) {
    const buttons = card.querySelectorAll(".proposta-post-azioni button")
    buttons.forEach((button) => { button.disabled = true })
    try {
      const response = await this.request("POST", `${this.sessionUrl()}/${card.dataset.id}/approva`)
      const data = await response.json().catch(() => ({}))
      if (!response.ok) throw new Error(data.error || "la proposta non c'è più")
      this.created += 1
      this.decided = true
      this.proposals.delete(card.dataset.id)
      card.classList.add("creata")
      const done = document.createElement("p")
      done.className = "proposta-post-fatta"
      const link = document.createElement("a")
      link.href = data.url
      link.textContent = "Apri"
      done.append("✓ Bozza creata · ", link)
      card.querySelector(".proposta-post-azioni").replaceWith(done)
      this.afterDecision()
    } catch (error) {
      buttons.forEach((button) => { button.disabled = false })
      this.summaryTarget.textContent = `Non ho creato la bozza: ${error.message}.`
    }
  }

  // Scartata, la proposta sparisce dal server con le grafiche e i file che usava solo lei.
  async discardOne(card) {
    const buttons = card.querySelectorAll(".proposta-post-azioni button")
    buttons.forEach((button) => { button.disabled = true })
    const response = await this.request("DELETE", `${this.sessionUrl()}/${card.dataset.id}`).catch(() => null)
    if (!response || !(response.ok || response.status === 404)) {
      buttons.forEach((button) => { button.disabled = false })
      this.summaryTarget.textContent = "Non sono riuscito a scartare la proposta: riprova."
      return
    }
    this.proposals.delete(card.dataset.id)
    this.decided = true
    card.remove()
    this.afterDecision()
  }

  afterDecision() {
    const handled = this.listTarget.children.length > 0
    this.emptyTarget.hidden = this.proposals.size > 0 || handled
    if (!this.proposals.size && !handled) {
      this.emptyTarget.textContent = this.phase === "final" ? "Nessuna proposta rimasta." : "Nessuna proposta da decidere, per ora."
    }
    this.updateCount()
    this.cleanUpIfDone()
  }

  // Claude ha finito e non resta niente da decidere: la sessione si chiude (cartella e file cancellati).
  cleanUpIfDone() {
    if (this.phase !== "final" || this.proposals.size || this.closed) return
    if (!this.decided) return
    this.closed = true
    this.request("DELETE", this.sessionUrl()).catch(() => {})
    this.summaryTarget.textContent = this.created
      ? (this.created === 1 ? "Fatto: 1 bozza creata." : `Fatto: ${this.created} bozze create.`)
      : "Fatto: nessuna proposta tenuta."
    this.emptyTarget.hidden = this.listTarget.children.length > 0
    this.emptyTarget.textContent = "Nessuna proposta rimasta."
    this.discardAllTarget.hidden = true
    this.approveTarget.hidden = true
    this.closeAllTarget.hidden = false
  }

  // Le bozze create una per una compaiono nell'elenco dei post quando la finestra si chiude.
  refreshIfCreated() {
    if (!this.created) return
    this.created = 0
    window.Turbo ? window.Turbo.visit(window.location.href, { action: "replace" }) : window.location.reload()
  }

  async approve() {
    this.approveTarget.disabled = true
    this.approveTarget.textContent = "Creo le bozze…"
    const body = new FormData()
    this.proposals.forEach((_, id) => body.append("ids[]", id))
    try {
      const response = await this.request("POST", `${this.sessionUrl()}/approva`, { body })
      const data = await response.json()
      if (!response.ok) throw new Error(data.error || `errore ${response.status}`)
      this.phase = "intro" // la cartella è già stata cancellata dal server
      this.dialogTarget.close()
      window.Turbo ? window.Turbo.visit(data.redirect, { action: "replace" }) : (window.location = data.redirect)
    } catch (error) {
      this.summaryTarget.textContent = error.message
      this.updateCount()
    }
  }

  async discard() {
    await this.request("DELETE", this.sessionUrl()).catch(() => {})
    this.dialogTarget.close()
    this.reset()
    this.refreshIfCreated()
  }

  // ---- stato della finestra ----

  reset() {
    this.token = null
    this.proposals = new Map()
    this.closed = false
    this.decided = false
    this.discardAllTarget.hidden = false
    this.approveTarget.hidden = false
    this.closeAllTarget.hidden = true
    this.listTarget.replaceChildren()
    this.rejectedTarget.replaceChildren()
    this.emptyTarget.hidden = false
    this.emptyTarget.textContent = "Ancora nessuna proposta: Claude sta studiando la situazione."
    this.thoughtTarget.hidden = true
    this.summaryTarget.textContent = ""
    this.activityTarget.textContent = "Avvio di Claude…"
    this.elapsedTarget.textContent = ""
    this.setPhase("intro")
  }

  setPhase(phase) {
    this.phase = phase
    this.introTarget.hidden = phase !== "intro"
    this.workTarget.hidden = phase === "intro"
    this.introButtonsTarget.hidden = phase !== "intro"
    this.runningButtonsTarget.hidden = phase !== "running"
    this.finalButtonsTarget.hidden = phase !== "final"
    this.spinnerTarget.hidden = phase !== "running"
    this.dialogTarget.classList.toggle("al-lavoro", phase === "running")
    this.openerTargets.forEach((button) => {
      button.classList.toggle("al-lavoro", phase === "running")
      button.querySelector(".etichetta").textContent =
        phase === "running" ? "Claude al lavoro…" : phase === "final" ? "Proposte di Claude pronte" : "Proponi con Claude"
    })
  }

  updateCount() {
    const count = this.proposals.size
    this.approveTarget.disabled = count === 0
    this.approveTarget.textContent = count === 1 ? "Crea 1 bozza" : count ? `Crea ${count} bozze` : "Crea le bozze"
  }

  tick() {
    const seconds = Math.round((Date.now() - this.startedAt) / 1000)
    this.elapsedTarget.textContent = `${Math.floor(seconds / 60)}:${String(seconds % 60).padStart(2, "0")}`
  }

  // ---- utilità ----

  sessionUrl() {
    return `${this.urlValue}/${this.token}`
  }

  request(method, url, options = {}) {
    return fetch(url, { method, headers: { "X-CSRF-Token": this.csrf(), Accept: "application/json" }, ...options })
  }

  csrf() {
    return document.querySelector("meta[name='csrf-token']")?.content
  }

  // Le frasi di Claude possono contenere un po' di Markdown: qui basta il testo.
  plain(text) {
    return String(text).replace(/\*\*|__|`/g, "").replace(/^#+\s*/, "")
  }
}
