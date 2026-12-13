import { Controller } from "@hotwired/stimulus"

export default class extends Controller {
  connect() {
    this.refresh()
  }

  refresh() {
    const mode = /** @type {HTMLSelectElement | null} */ (this.element.querySelector("[name=mode]"))
    const source = /** @type {HTMLSelectElement | null} */ (this.element.querySelector("[name=source]"))
    if (!mode || !source) return
    source.disabled = mode.value !== "supervised"
    source.required = !source.disabled
    if (source.disabled) source.value = ""
  }
}
