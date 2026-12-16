import { Controller } from "@hotwired/stimulus"
import { Turbo } from "@hotwired/turbo-rails"

const INTERVAL = 3000

/** @typedef {{ urlValue: string, revisionValue: number, dayValue: string, wingValue: string, weatherValue: string }} Values */

/**
 * Keeps an operation page in step with the phones. The page is refreshed in place when the
 * revision moves, never over something being typed.
 * @extends {Controller<HTMLElement>}
 */
export default class extends Controller {
  static values = { url: String, revision: Number, day: String, wing: String, weather: String }

  connect() {
    this.dirty = new Set()
    const abort = new AbortController()
    this.abort = abort
    const { signal } = abort
    this.element.addEventListener("input", (event) => this.markDirty(event), { signal })
    // A refresh must never cut short a signature on its way; its own answer brings the page up to date.
    this.element.addEventListener("turbo:submit-start", () => { this.submitting = true }, { signal })
    this.element.addEventListener("turbo:submit-end", () => {
      this.submitting = false
      this.dirty?.clear()
    }, { signal })
    // A section opened by hand stays open through a refresh.
    this.element.addEventListener("turbo:before-morph-attribute", (event) => {
      const { attributeName } = /** @type {CustomEvent} */ (event).detail
      if (attributeName !== "open") return
      if (event.target instanceof HTMLDetailsElement) event.preventDefault()
    }, { signal })
    document.addEventListener("visibilitychange", () => this.check(), { signal })
    this.timer = setInterval(() => this.check(), INTERVAL)
    this.revealHash()
  }

  disconnect() {
    this.abort?.abort()
    clearInterval(this.timer)
  }

  /** @param {MouseEvent} event */
  openDialog(event) {
    if (event.ctrlKey || event.metaKey || event.shiftKey || event.altKey) return
    const trigger = /** @type {HTMLElement} */ (event.currentTarget)
    const dialog = document.getElementById(trigger.getAttribute("aria-controls") || "")
    if (!(dialog instanceof HTMLDialogElement)) return
    event.preventDefault()
    if (dialog.id === "crew-editor") {
      const form = dialog.querySelector("form")
      const plan = this.element.querySelector("#prepare-flight[open]")
      if (form && plan) {
        const url = new URL(form.action)
        url.searchParams.set("return_to_plan", "1")
        const selected = plan.querySelector("input[type=radio]:checked")
        if (selected instanceof HTMLInputElement) url.searchParams.set("selected", selected.value)
        form.action = url.href
        dialog.addEventListener("close", () => {
          url.searchParams.delete("return_to_plan")
          url.searchParams.delete("selected")
          form.action = url.href
        }, { once: true })
      }
    }
    dialog.showModal()
  }

  /** @param {Event} event */
  closeDialog(event) {
    const button = /** @type {HTMLElement} */ (event.currentTarget)
    button.closest("dialog")?.close()
  }

  /** @param {Event} event */
  reveal(event) {
    const link = /** @type {HTMLAnchorElement} */ (event.currentTarget)
    const section = document.getElementById(link.hash.slice(1))
    if (!section) return
    event.preventDefault()
    const editor = section.querySelector("dialog")
    if (editor instanceof HTMLDialogElement) {
      editor.showModal()
      return
    }
    if (section instanceof HTMLDetailsElement) section.open = true
    const reduced = matchMedia("(prefers-reduced-motion: reduce)").matches
    section.scrollIntoView({ behavior: reduced ? "auto" : "smooth", block: "start" })
    const field = section.querySelector("li form button, input:not([type=hidden]):not(:disabled)")
    if (field instanceof HTMLElement) field.focus({ preventScroll: true })
  }

  revealHash() {
    const section = location.hash ? document.getElementById(location.hash.slice(1)) : null
    if (section instanceof HTMLDetailsElement) section.open = true
  }

  /** @param {Event} event */
  markDirty(event) {
    const field = event.target
    // An open dialog already pauses refresh. Closing it must resume live updates.
    if (field instanceof HTMLElement && field.closest("dialog")) return
    if (field instanceof HTMLInputElement || field instanceof HTMLTextAreaElement) this.dirty?.add(field)
  }

  isBusy() {
    return this.submitting || this.element.querySelector("dialog[open]") || [...(this.dirty ?? [])].some((field) => field.isConnected)
  }

  async check() {
    if (document.hidden || this.checking || this.isBusy()) return
    this.checking = true
    const page = /** @type {Values} */ (/** @type {unknown} */ (this))
    try {
      const response = await fetch(page.urlValue, { headers: { Accept: "application/json" } })
      if (!response.ok) return
      const { revision, day, wing, weather } = await response.json()
      if (revision === page.revisionValue && day === page.dayValue && wing === page.wingValue && weather === page.weatherValue) return
      // Typing may have started while the answer was on its way.
      if (!this.isBusy() && this.element.isConnected) Turbo.visit(location.href, { action: "replace" })
    } catch {
      // Offline: the next check catches up.
    } finally {
      this.checking = false
    }
  }
}
