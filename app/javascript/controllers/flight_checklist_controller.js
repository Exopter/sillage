import { Controller } from "@hotwired/stimulus"

export default class extends Controller {
  /** @param {MouseEvent} event */
  open(event) {
    if (event.ctrlKey || event.metaKey || event.shiftKey || event.altKey || event.button !== 0) return
    const link = /** @type {HTMLAnchorElement} */ (event.currentTarget)
    const dialog = this.element.querySelector("#flight-checklist-dialog")
    const code = dialog?.querySelector("[data-flight-checklist-code]")
    const frame = dialog?.querySelector("turbo-frame")
    if (!(dialog instanceof HTMLDialogElement) || !code || !frame) return

    // Turbo follows the link into this frame. Never show the previous flight while loading.
    code.textContent = link.dataset.code || ""
    frame.textContent = "Loading checklist…"
    this.opening = true
    dialog.showModal()
    dialog.scrollTop = 0
  }

  resume() {
    if (!this.opening) return
    this.opening = false
    const dialog = this.element.querySelector("#flight-checklist-dialog[open]")
    const pending = dialog?.querySelector("details[open] [data-pending-check]")
    if (!dialog || !pending) return
    const bounds = dialog.getBoundingClientRect()
    const offset = pending.getBoundingClientRect().top - bounds.top
    if (offset > bounds.height / 2) dialog.scrollTop += offset - bounds.height / 3
  }

  /** @param {CustomEvent<{newFrame: HTMLElement}>} event */
  keepPhases(event) {
    // Signing or withdrawing a check reloads the frame, not the campaign.
    for (const phase of this.element.querySelectorAll("#flight-checklist details[id]")) {
      const replacement = event.detail.newFrame.querySelector("#" + CSS.escape(phase.id))
      if (replacement) replacement.toggleAttribute("open", phase.hasAttribute("open"))
    }
  }

  /** @param {CustomEvent} event */
  missing(event) {
    event.preventDefault()
    const frame = this.element.querySelector("#flight-checklist")
    if (frame) frame.textContent = "Checklist unavailable. Close this window and refresh the campaign."
  }
}
