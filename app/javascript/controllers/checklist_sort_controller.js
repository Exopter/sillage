import { Controller } from "@hotwired/stimulus"

/** @extends {Controller<HTMLUListElement>} */
export default class extends Controller {
  /** @type {HTMLLIElement | null} */
  source = null
  /** @type {HTMLLIElement | null} */
  target = null
  busy = false
  frame = 0
  y = 0

  get rows() {
    return Array.from(this.element.querySelectorAll("li"))
  }

  /** @param {PointerEvent} event */
  start(event) {
    if (this.busy || this.source || !event.isPrimary || event.button !== 0 || !(event.currentTarget instanceof HTMLButtonElement)) return
    this.source = event.currentTarget.closest("li")
    if (!this.source) return
    event.preventDefault()
    this.source.classList.add("is-dragging")
    this.element.setPointerCapture(event.pointerId)
    this.element.addEventListener("pointermove", this.drag)
    this.element.addEventListener("pointerup", this.drop)
    this.element.addEventListener("lostpointercapture", this.cancel)
    window.addEventListener("keydown", this.escape)
    this.y = event.clientY
    this.frame = requestAnimationFrame(this.scroll)
  }

  /** @param {PointerEvent} event */
  drag = (event) => {
    this.y = event.clientY
    this.mark()
  }

  scroll = () => {
    if (!this.source) return
    const speed = this.y < 85 ? -12 : this.y > window.innerHeight - 55 ? 12 : 0
    if (speed) {
      window.scrollBy(0, speed)
      this.mark()
    }
    this.frame = requestAnimationFrame(this.scroll)
  }

  mark() {
    const rows = this.rows
    const next = rows.find(row => row.getBoundingClientRect().bottom > this.y) || rows[rows.length - 1]
    if (!this.source || next === this.target) return
    this.target?.removeAttribute("data-drop")
    this.target = next
    if (next !== this.source) next.dataset.drop = rows.indexOf(next) > rows.indexOf(this.source) ? "after" : "before"
  }

  /** @param {KeyboardEvent} event */
  escape = (event) => {
    if (event.key === "Escape") this.cancel()
  }

  disconnect() {
    this.cancel()
  }

  cancel = () => {
    cancelAnimationFrame(this.frame)
    this.source?.classList.remove("is-dragging")
    this.target?.removeAttribute("data-drop")
    this.target = this.source = null
    this.element.removeEventListener("pointermove", this.drag)
    this.element.removeEventListener("pointerup", this.drop)
    this.element.removeEventListener("lostpointercapture", this.cancel)
    window.removeEventListener("keydown", this.escape)
  }

  drop = () => {
    const { source, target } = this
    this.cancel()
    if (source && target && target !== source) this.save(source, target)
  }

  /** @param {KeyboardEvent} event */
  move(event) {
    if (!["ArrowUp", "ArrowDown"].includes(event.key) || !(event.currentTarget instanceof HTMLButtonElement)) return
    event.preventDefault()
    const source = event.currentTarget.closest("li")
    if (!source || this.busy || this.source) return
    const rows = this.rows
    const target = rows[rows.indexOf(source) + (event.key === "ArrowDown" ? 1 : -1)]
    if (target) this.save(source, target)
  }

  /** @param {HTMLLIElement} source @param {HTMLLIElement} target */
  async save(source, target) {
    const list = this.element
    const { phase, revision, url } = list.dataset
    const token = document.querySelector("meta[name=csrf-token]")?.getAttribute("content")
    const status = document.getElementById("sort-status")
    if (!url || !token || !status) return

    const all = this.rows
    const position = all.indexOf(target) + 1
    const next = all.filter(row => row !== source)
    next.splice(position - 1, 0, source)
    this.busy = true
    status.className = "sr-only"
    status.textContent = "Saving order"
    this.display(next, source)
    try {
      const response = await fetch(url, {
        method: "PATCH",
        headers: { "Content-Type": "application/json", Accept: "application/json", "X-CSRF-Token": token },
        body: JSON.stringify({ phase, revision, item: source.dataset.item, position, with_headings: !!list.querySelector("[data-section]") })
      })
      if (!response.ok) throw new Error()
      const data = await response.json()
      list.dataset.revision = String(data.revision)
      if (data.draft_url) {
        window.location.replace(data.draft_url)
        return
      }
      for (const field of document.querySelectorAll(".checklist-versions input[name=revision]")) {
        if (field instanceof HTMLInputElement) field.value = String(data.revision)
      }
      status.textContent = "Order saved. Position " + position
    } catch {
      this.display(all, source)
      status.className = "workspace-errors"
      status.textContent = "Order could not be saved. Reload the latest checklist before trying again."
    } finally {
      this.busy = false
    }
  }

  /** @param {HTMLLIElement[]} rows @param {HTMLLIElement} source */
  display(rows, source) {
    this.element.replaceChildren(...rows)
    let number = 0
    rows.forEach(row => {
      const count = row.querySelector(".flight-operation-count")
      if (count) count.textContent = String(++number)
    })
    source.querySelector("button")?.focus({ preventScroll: true })
    source.scrollIntoView({ block: "nearest" })
  }
}
