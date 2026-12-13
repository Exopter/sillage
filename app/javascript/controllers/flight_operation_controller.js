import { Controller } from "@hotwired/stimulus"

// The same form is used to prepare a flight, log it or edit a recording.
export default class extends Controller {
  connect() {
    this.element.addEventListener("change", this.changed)
    this.refresh(false)
  }

  disconnect() {
    this.element.removeEventListener("change", this.changed)
  }

  /** @param {Event} event */
  changed = (event) => {
    if (event.target === this.operation) this.refresh(true)
    if (event.target === this.aircraft) this.requireOperation()
  }

  get operation() {
    return /** @type {HTMLSelectElement | null} */ (this.element.querySelector("[name='flight[flight_operation_id]']"))
  }

  get aircraft() {
    return /** @type {HTMLSelectElement} */ (this.element.querySelector("[name='flight[aircraft_id]']"))
  }

  requireOperation() {
    const wings = JSON.parse(this.element.getAttribute("data-flight-operation-wings-value") || "[]")
    if (this.operation) this.operation.required = wings.includes(Number(this.aircraft.value))
  }

  /** @param {boolean} changed */
  refresh(changed) {
    if (!this.operation) return
    const option = this.operation.selectedOptions[0]
    const plan = option?.value ? option.dataset : null
    const date = /** @type {HTMLInputElement} */ (this.element.querySelector("[name='flight[flown_on]']"))
    const location = /** @type {HTMLInputElement} */ (this.element.querySelector("[name='flight[location]']"))
    const pilot = /** @type {HTMLSelectElement} */ (this.element.querySelector("[name='flight[pilot_id]']"))
    const folder = /** @type {HTMLSelectElement | null} */ (this.element.querySelector("[name='flight[folder_id]']"))
    if (changed && folder && this.operation.dataset.defaultFolder === "true") {
      folder.value = plan?.folder || ""
      folder.dispatchEvent(new Event("change", { bubbles: true }))
    }
    date.min = plan?.first || ""
    date.max = plan?.last || ""
    const summary = this.element.querySelector("[data-operation-summary]")
    if (summary) summary.textContent = plan ? [plan.mothership, plan.first, plan.last].filter(Boolean).join(" · ") : ""
    const help = this.element.querySelector("#flight-location-help")
    if (help) help.textContent = plan ? "Set by the campaign." : "Select an existing location or enter a new one."
    location.readOnly = !!plan
    this.aircraft.disabled = !!plan
    pilot.disabled = !!plan?.pilot
    if (plan) {
      this.aircraft.value = plan.aircraft || ""
      location.value = plan.location || ""
      if (plan.pilot) pilot.value = plan.pilot
      if (changed && (!date.value || date.value < date.min || date.value > date.max)) date.value = date.min
    } else if (changed) {
      this.aircraft.value = ""
      location.value = ""
    }
    this.aircraft.dispatchEvent(new Event("change", { bubbles: true }))
    this.requireOperation()
  }
}
