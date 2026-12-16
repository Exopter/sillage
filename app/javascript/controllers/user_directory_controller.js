import { Controller } from "@hotwired/stimulus"

/** @param {string} text */
const normalize = text => text.normalize("NFD").replace(/\p{M}/gu, "").toLowerCase()
const collator = new Intl.Collator("en", { numeric: true, sensitivity: "base" })

/** @extends {Controller<HTMLElement>} */
export default class extends Controller {
  /** @type {HTMLTableRowElement | null} */
  selected = null
  /** @type {HTMLElement | null} */
  trigger = null

  get table() { return /** @type {HTMLTableElement} */ (this.element.querySelector("table")) }
  get body() { return this.table.tBodies[0] }
  get panel() { return /** @type {HTMLElement} */ (this.element.querySelector("aside")) }
  get search() { return /** @type {HTMLInputElement} */ (this.element.querySelector("input[type=search]")) }
  get filters() { return this.element.querySelectorAll("select") }

  connect() {
    this.sortBy(this.table.rows[0].cells[0], "ascending")
    this.filter()
  }

  reset() {
    this.search.value = ""
    this.filters.forEach(select => select.value = "")
    this.close()
    this.filter()
  }

  filter() {
    const query = normalize(this.search.value.trim())
    const [role, state, security] = Array.from(this.filters, select => select.value)
    let visible = 0
    for (const row of this.body.rows) {
      row.hidden = !normalize(row.dataset.search || "").includes(query) ||
        Boolean(role && row.cells[1].dataset.value !== role ||
                state && row.cells[5].dataset.value !== state ||
                security && row.cells[4].dataset.value !== security)
      if (!row.hidden) visible++
    }
    if (this.selected?.hidden) this.clearSelection()
    this.element.querySelector("[data-empty]")?.toggleAttribute("hidden", visible > 0)
  }

  /** @param {MouseEvent} event */
  sort(event) {
    if (!(event.currentTarget instanceof HTMLElement)) return
    const header = event.currentTarget.closest("th")
    if (header) this.sortBy(header, header.ariaSort === "ascending" ? "descending" : "ascending")
  }

  /** @param {HTMLTableCellElement} header @param {string} direction */
  sortBy(header, direction) {
    this.table.querySelector("[aria-sort]")?.removeAttribute("aria-sort")
    header.setAttribute("aria-sort", direction)
    /** @param {HTMLTableRowElement} row */
    const value = row => row.cells[header.cellIndex].dataset.value || ""
    const sign = direction === "ascending" ? 1 : -1
    const rows = Array.from(this.body.rows)
    rows.sort((a, b) => sign * collator.compare(value(a), value(b)))
    this.body.append(...rows)
  }

  /** @param {MouseEvent} event */
  inspect(event) {
    if (!(event.target instanceof Element) || !(event.currentTarget instanceof HTMLTableRowElement)) return
    if (event.target.closest("a") || window.getSelection()?.type === "Range") return
    const row = event.currentTarget
    const actions = event.target.closest("button[data-actions]")
    const template = row.querySelector("template")
    if (!template) return
    if (row === this.selected && !actions) return this.close()

    this.clearSelection()
    this.selected = row
    this.trigger = actions instanceof HTMLElement ? actions : row.querySelector(".core-user-identity")
    row.setAttribute("aria-selected", "true")
    row.querySelector(".core-user-identity")?.setAttribute("aria-expanded", "true")
    this.panel.replaceChildren(template.content.cloneNode(true))
    this.panel.hidden = false
    const menu = this.panel.querySelector("details")
    if (actions && menu) menu.open = true
    this.panel.scrollTop = 0
    const focus = actions && menu ? menu.querySelector("summary") : this.panel.querySelector("h2")
    focus?.focus({ preventScroll: true })
    if (this.panel.getBoundingClientRect().top < parseFloat(getComputedStyle(this.panel).scrollMarginTop)) this.panel.scrollIntoView({ block: "start" })
  }

  escape() {
    const menu = this.panel.querySelector("details")
    if (!menu?.open) return this.close()
    menu.open = false
    menu.querySelector("summary")?.focus()
  }

  close() {
    const trigger = this.trigger
    this.clearSelection()
    trigger?.focus()
  }

  clearSelection() {
    if (!this.selected) return
    this.selected.removeAttribute("aria-selected")
    this.selected.querySelector(".core-user-identity")?.setAttribute("aria-expanded", "false")
    this.panel.hidden = true
    this.panel.replaceChildren()
    this.selected = this.trigger = null
  }
}
