import { Controller } from "@hotwired/stimulus"

// «⤒ Importa» nell'elenco dei post: il bottone apre la scelta del file e, scelto l'archivio zip, invia il form.
// La conferma (data-turbo-confirm) e il velo d'attesa (data-busy-message) arrivano dal form, come negli altri form dell'app.
export default class extends Controller {
  static targets = [ "input" ]

  choose() {
    this.inputTarget.value = ""
    this.inputTarget.click()
  }

  submit() {
    if (this.inputTarget.files.length) this.element.requestSubmit()
  }
}
