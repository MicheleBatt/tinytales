import { Controller } from "@hotwired/stimulus"

// I video d'esempio dei linguaggi nella scheda dell'organizzazione: si vede la copertina, e passandoci sopra con il mouse
// il video parte dentro la scheda; uscendo si ferma e torna all'inizio. Il clic (o il tocco, sul telefono) lo apre
// a tutto schermo con l'anteprima dei post (lightbox_controller, attributi data-lightbox sul bottone).
export default class extends Controller {
  static targets = ["video"]

  play() {
    this.videoTarget.play().catch(() => {})
    this.element.classList.add("in-riproduzione")
  }

  pause() {
    this.videoTarget.pause()
    this.videoTarget.currentTime = 0
    this.element.classList.remove("in-riproduzione")
  }
}
