import { Controller } from "@hotwired/stimulus"

// Il pulsante con l'occhio accanto a un campo password: mostra in chiaro quello che si è scritto, o lo nasconde.
// Inviando il modulo il campo torna nascosto, così il browser non lo ricorda come testo.
export default class extends Controller {
  static targets = ["input", "button"]

  connect() {
    this.element.closest("form")?.addEventListener("submit", this.hide)
  }

  disconnect() {
    this.element.closest("form")?.removeEventListener("submit", this.hide)
  }

  toggle() {
    this.show(this.inputTarget.type === "password")
    this.inputTarget.focus()
  }

  hide = () => this.show(false)

  show(visible) {
    this.inputTarget.type = visible ? "text" : "password"
    this.buttonTarget.setAttribute("aria-pressed", visible)
    this.buttonTarget.setAttribute("aria-label", visible ? "Nascondi la password" : "Mostra la password")
    this.buttonTarget.title = visible ? "Nascondi la password" : "Mostra la password"
    this.element.classList.toggle("password-visibile", visible)
  }
}
