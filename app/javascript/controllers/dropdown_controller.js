import { Controller } from "@hotwired/stimulus"

// Un menu a tendina fatto con <details>: si apre e si chiude con un clic (anche senza JavaScript);
// qui in più si chiude cliccando fuori o premendo Esc.
export default class extends Controller {
  connect() {
    this.outside = (event) => { if (!this.element.contains(event.target)) this.element.open = false }
    this.escape = (event) => {
      if (event.key === "Escape" && this.element.open) {
        this.element.open = false
        this.element.querySelector("summary")?.focus()
      }
    }
    document.addEventListener("click", this.outside)
    document.addEventListener("keydown", this.escape)
  }

  disconnect() {
    document.removeEventListener("click", this.outside)
    document.removeEventListener("keydown", this.escape)
  }
}
