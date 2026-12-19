import { Controller } from "@hotwired/stimulus"

// Vista a calendario: bozze e programmati si trascinano su un altro giorno, da oggi in poi (l'ora resta la stessa).
// Al rilascio parte un form vero (PostsController#reschedule): per un programmato, che va spostato anche sui social,
// il form ha data-busy-message e il velo di busy_overlay.js copre la pagina finché i social non hanno risposto.
// Le regole le ricontrolla il server; qui i giorni passati semplicemente non accettano il rilascio.
let scrollToRestore = null

export default class extends Controller {
  static targets = ["form", "day"]

  connect() {
    // Dopo lo spostamento la pagina si ricarica: si resta dove si era, senza tornare in cima.
    if (scrollToRestore === null || document.documentElement.hasAttribute("data-turbo-preview")) return

    const top = scrollToRestore
    scrollToRestore = null
    requestAnimationFrame(() => window.scrollTo({ top, behavior: "instant" }))
  }

  start(event) {
    if (this.submitting) return event.preventDefault()

    this.card = event.currentTarget
    event.dataTransfer.effectAllowed = "move"
    event.dataTransfer.setData("text/plain", this.card.title)
    this.card.classList.add("evento-trascinato")
    this.element.classList.add("calendario-in-trascinamento")
  }

  over(event) {
    if (!this.accepts(event.currentTarget)) return

    event.preventDefault() // senza, il browser non permette il rilascio
    event.dataTransfer.dropEffect = "move"
    this.highlight(event.currentTarget)
  }

  leave(event) {
    if (!event.currentTarget.contains(event.relatedTarget)) event.currentTarget.classList.remove("giorno-bersaglio")
  }

  drop(event) {
    const day = event.currentTarget
    if (!this.accepts(day)) return

    event.preventDefault()
    const card = this.card
    this.end()
    this.submit(card, day)
  }

  end() {
    this.card?.classList.remove("evento-trascinato")
    this.card = null
    this.highlight(null)
    this.element.classList.remove("calendario-in-trascinamento")
  }

  submit(card, day) {
    const form = this.formTarget
    form.action = card.dataset.moveUrl
    form.elements.giorno.value = day.dataset.giorno
    form.elements.return_to.value = window.location.pathname + window.location.search
    if (card.dataset.moveBusy) form.dataset.busyMessage = card.dataset.moveBusy
    else delete form.dataset.busyMessage

    this.submitting = true
    this.moving = card
    card.classList.add("evento-in-spostamento")
    scrollToRestore = window.scrollY
    form.requestSubmit()
  }

  // La richiesta non è andata a buon fine (rete, errore del server): la card torna com'era, il messaggio lo dà busy_overlay.
  finished(event) {
    this.submitting = false
    if (event.detail.success) return

    scrollToRestore = null
    this.moving?.classList.remove("evento-in-spostamento")
  }

  // Solo una card di questo calendario, su un giorno da oggi in poi diverso da quello in cui sta.
  accepts(day) {
    return Boolean(this.card) && day.hasAttribute("data-accetta") && !day.contains(this.card)
  }

  highlight(day) {
    this.dayTargets.forEach((target) => target.classList.toggle("giorno-bersaglio", target === day))
  }
}
