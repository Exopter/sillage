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
    if (event.target instanceof HTMLInputElement && event.target.name === "flight[flown_at]") this.requireDate()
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

  requireDate() {
    const date = /** @type {HTMLInputElement} */ (this.element.querySelector("[name='flight[flown_on]']"))
    const time = /** @type {HTMLInputElement} */ (this.element.querySelector("[name='flight[flown_at]']"))
    if (date.dataset.optional !== "true") return
    date.required = Boolean(date.min)
    const label = this.element.querySelector("[data-date-label]")
    if (label) label.textContent = date.required ? "Date *" : "Date (optional)"
  }

  /** @param {boolean} changed */
  refresh(changed) {
    if (!this.operation) return this.requireDate()
    const option = this.operation.selectedOptions[0]
    const plan = option?.value ? option.dataset : null
    const date = /** @type {HTMLInputElement} */ (this.element.querySelector("[name='flight[flown_on]']"))
    const location = /** @type {HTMLInputElement} */ (this.element.querySelector("[name='flight[location]']"))
    const pilot = /** @type {HTMLSelectElement} */ (this.element.querySelector("[name='flight[pilot_id]']"))
    const access = this.element.querySelector("[data-personal-access]")
    if (access instanceof HTMLElement) {
      access.hidden = Boolean(plan)
      access.querySelectorAll("select").forEach((select) => { select.disabled = Boolean(plan) })
    }
    date.min = plan?.first || ""
    date.max = plan?.last || ""
    const summary = this.element.querySelector("[data-operation-summary]")
    if (summary) summary.textContent = plan ? [plan.mothership, plan.first, plan.last, plan.zone].filter(Boolean).join(" · ") : ""
    const help = this.element.querySelector("#flight-location-help")
    if (help) help.textContent = plan ? "Set by the campaign." : "Select an existing location or enter a new one."
    const label = /** @type {HTMLElement | null} */ (this.element.querySelector("[data-location-label]"))
    if (label) {
      label.dataset.original ??= label.textContent || ""
      label.textContent = plan ? "Location" : label.dataset.original
    }
    location.disabled = !!plan
    this.aircraft.disabled = !!plan
    const time = /** @type {HTMLInputElement} */ (this.element.querySelector("[name='flight[flown_at]']"))
    const timeLabel = this.element.querySelector("[data-time-label]")
    time.required = !!plan
    if (timeLabel) timeLabel.textContent = plan ? `Time · ${plan.zone} *` : "Time (optional)"
    const ids = /** @type {number[]} */ (JSON.parse(plan?.pilots || "[]"))
    const selected = pilot.value
    const keep = this.operation.disabled && !changed
    for (const item of pilot.options) {
      item.hidden = item.disabled = !!plan && !!item.value && !ids.includes(Number(item.value)) && !(keep && item.value === selected)
      if (!item.value) item.text = plan && !ids.length ? "Assign a pilot in Ops first" : "Select a pilot"
    }
    if (plan && !keep) {
      pilot.value = ids.length === 1 ? String(ids[0]) : !changed && ids.includes(Number(selected)) ? selected : ""
    }
    if (plan) {
      this.aircraft.value = plan.aircraft || ""
      location.value = plan.location || ""
      if (changed) {
        time.value = ""
        const mode = this.element.querySelector("[name='flight[environment]']")
        if (mode instanceof HTMLSelectElement) mode.value = plan.environment || "sky"
      }
      const empty = !date.value && !this.element.querySelector(".workspace-errors")
      if (empty || changed) date.value = plan.defaultDate || date.min
    } else if (changed) {
      this.aircraft.value = ""
      location.value = ""
    }
    this.requireDate()
    this.aircraft.dispatchEvent(new Event("change", { bubbles: true }))
    this.requireOperation()
  }
}
