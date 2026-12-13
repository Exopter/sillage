import { Controller } from "@hotwired/stimulus"

/** @typedef {{name: string, area: string, airfield: boolean, place_name: string, latitude: number, longitude: number}} Place */
/** @typedef {{inputTarget: HTMLInputElement, resultsTarget: HTMLElement, statusTarget: HTMLElement, fieldTargets: HTMLInputElement[], linkedTarget: HTMLElement, placeTarget: HTMLElement, hintTarget: HTMLElement, templateTarget: HTMLTemplateElement, urlValue: string}} Bindings */
const TypedController = /** @type {new (context: import('@hotwired/stimulus').Context) => Controller<HTMLElement> & Bindings} */ (/** @type {unknown} */ (Controller))

const HINT = "Pick a suggestion to link the weather."

/** Suggests places for a location and keeps the coordinates of the one picked. Free text stays allowed, without a link. */
export default class extends TypedController {
  static targets = ["input", "results", "status", "field", "linked", "place", "hint", "template"]
  static values = { url: String }
  /** @type {Place[]} */
  places = []
  activeIndex = -1
  revision = 0
  /** @type {ReturnType<typeof setTimeout> | undefined} */
  timer
  /** @type {AbortController | undefined} */
  request

  disconnect() { this.cancel() }

  cancel() {
    clearTimeout(this.timer)
    this.request?.abort()
    this.revision++
  }

  search() {
    this.cancel()
    this.close()
    this.link(null)
    const query = this.inputTarget.value.trim()
    if (query.length < 2) return
    const revision = this.revision
    this.timer = setTimeout(() => this.lookup(query, revision), 250)
  }

  /** @param {string} query @param {number} revision */
  async lookup(query, revision) {
    const request = new AbortController()
    this.request = request
    try {
      const response = await fetch(`${this.urlValue}?${new URLSearchParams({ q: query })}`, { signal: request.signal, headers: { Accept: "application/json" } })
      if (!response.ok) throw new Error("Search failed")
      const { places } = await response.json()
      if (revision !== this.revision) return
      this.places = places
      this.render()
      this.announce(places.length ? "" : "No place found. The name is kept as typed.", `${places.length} places. Use arrow keys to choose.`)
    } catch {
      if (revision !== this.revision || request.signal.aborted) return
      this.announce("Suggestions are unavailable. The name is kept as typed.")
    }
  }

  /** @param {string} hint @param {string} status */
  announce(hint, status = hint) {
    this.hintTarget.textContent = hint || HINT
    this.statusTarget.textContent = hint || status
  }

  render() {
    this.resultsTarget.replaceChildren(...this.places.map((place, index) => {
      const fragment = /** @type {DocumentFragment} */ (this.templateTarget.content.cloneNode(true))
      const option = /** @type {HTMLElement} */ (fragment.querySelector("[role=option]"))
      option.id = `campaign-location-option-${index}`
      option.querySelector(`[data-kind=${place.airfield ? "town" : "airfield"}]`)?.remove()
      option.querySelector("strong")?.append(place.name)
      option.querySelector("small")?.append(place.area)
      // Keep focus in the field so that a click cannot dismiss the list first.
      option.addEventListener("mousedown", (event) => event.preventDefault())
      option.addEventListener("click", () => this.choose(index))
      return option
    }))
    this.resultsTarget.hidden = !this.places.length
    this.inputTarget.setAttribute("aria-expanded", String(this.places.length > 0))
  }

  /** @param {KeyboardEvent} event */
  navigate(event) {
    if (event.isComposing || this.resultsTarget.hidden) return
    if (event.key === "Escape") {
      event.preventDefault()
      event.stopPropagation()
      this.cancel()
      this.close()
    } else if (event.key === "ArrowDown" || event.key === "ArrowUp") {
      event.preventDefault()
      const step = event.key === "ArrowDown" ? 1 : -1
      const count = this.places.length
      this.activeIndex = this.activeIndex < 0 ? (step > 0 ? 0 : count - 1) : (this.activeIndex + step + count) % count
      Array.from(this.resultsTarget.children).forEach((option, index) => {
        option.setAttribute("aria-selected", String(index === this.activeIndex))
        if (index !== this.activeIndex) return
        this.inputTarget.setAttribute("aria-activedescendant", option.id)
        option.scrollIntoView({ block: "nearest" })
      })
    } else if (event.key === "Enter" && this.activeIndex >= 0) {
      event.preventDefault()
      this.choose(this.activeIndex)
    }
  }

  /** @param {number} index */
  choose(index) {
    const place = this.places[index]
    if (!place) return
    this.cancel()
    this.inputTarget.value = place.name
    this.link(place)
    this.close()
    this.statusTarget.textContent = `Weather linked to ${place.place_name}.`
  }

  /** @param {Place | null} place */
  link(place) {
    for (const field of this.fieldTargets) {
      const key = /** @type {"place_name" | "latitude" | "longitude"} */ (field.dataset.field)
      field.value = place ? String(place[key]) : ""
    }
    this.placeTarget.textContent = place?.place_name ?? ""
    this.linkedTarget.hidden = !place
    this.hintTarget.hidden = !!place
    this.hintTarget.textContent = HINT
  }

  /** @param {FocusEvent} event */
  leave(event) {
    if (event.relatedTarget instanceof Node && this.element.contains(event.relatedTarget)) return
    this.cancel()
    this.close()
  }

  close() {
    this.places = []
    this.activeIndex = -1
    this.resultsTarget.hidden = true
    this.resultsTarget.replaceChildren()
    this.inputTarget.setAttribute("aria-expanded", "false")
    this.inputTarget.removeAttribute("aria-activedescendant")
  }
}
