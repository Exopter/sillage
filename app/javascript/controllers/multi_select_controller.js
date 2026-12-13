import { Controller } from "@hotwired/stimulus"

/** @extends {Controller<HTMLDetailsElement>} */
export default class extends Controller {
  refresh() {
    const labels = Array.from(this.element.querySelectorAll("input:checked + span"), span => span.textContent)
    const summary = this.element.querySelector("summary span")
    if (summary) summary.textContent = labels.join(", ") || "None"
  }

  /** @param {MouseEvent} event */
  outside(event) {
    if (!event.composedPath().includes(this.element)) this.element.open = false
  }

  /** @param {FocusEvent} event */
  leave(event) {
    if (event.relatedTarget instanceof Node && !this.element.contains(event.relatedTarget)) this.element.open = false
  }

  close() {
    this.element.open = false
    this.element.querySelector("summary")?.focus()
  }
}
