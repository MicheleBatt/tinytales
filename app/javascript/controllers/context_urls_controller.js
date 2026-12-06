import { Controller } from "@hotwired/stimulus"

// L'elenco degli indirizzi di contesto nel form dell'organizzazione: quante righe si vuole (anche nessuna),
// ognuna un sito, una cartella o un file. «Aggiungi» copia il modello di riga, «×» la toglie.
export default class extends Controller {
  static targets = ["list", "template", "empty"]

  connect() {
    this.refresh()
  }

  add() {
    this.listTarget.insertAdjacentHTML("beforeend", this.templateTarget.innerHTML)
    this.refresh()
    this.listTarget.lastElementChild?.querySelector("input")?.focus()
  }

  remove(event) {
    event.currentTarget.closest("[data-context-urls-row]")?.remove()
    this.refresh()
  }

  refresh() {
    this.emptyTarget.hidden = this.listTarget.children.length > 0
  }
}
