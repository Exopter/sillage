import { Controller } from "@hotwired/stimulus"

/** @typedef {{urlValue: string, startedValue: string, statusTarget: HTMLElement, clockTarget: HTMLElement,
 * valueTargets: HTMLElement[], flightLinkTarget: HTMLElement}} Bindings */
const TypedController = /** @type {new (context: import('@hotwired/stimulus').Context) => Controller<HTMLElement> & Bindings} */ (/** @type {unknown} */ (Controller))

// Follows a flight another computer is recording: its state, the latest
// position it uploaded, and the status of the gateway.
export default class extends TypedController {
  static values = { url: String, started: String }
  static targets = ["status", "clock", "value", "flightLink"]
  timer = 0
  clockTimer = 0
  ended = false

  connect() {
    this.ended = false
    if (!this.urlValue) {
      this.timer = window.setInterval(() => void this.waitForStream(), 3000)
      return
    }
    void this.refresh()
    this.timer = window.setInterval(() => { void this.refresh() }, 3000)
    this.clockTimer = window.setInterval(() => this.renderClock(), 500)
  }

  disconnect() { clearInterval(this.timer); clearInterval(this.clockTimer) }

  renderClock() {
    if (this.ended) return
    const seconds = Math.max(0, Math.floor((Date.now() - Date.parse(this.startedValue)) / 1000))
    this.clockTarget.textContent = `${String(Math.floor(seconds / 60)).padStart(2, "0")}:${String(seconds % 60).padStart(2, "0")}`
  }

  async waitForStream() {
    try {
      const response = await fetch("/signal", {headers: {Accept: "application/json"}, cache: "no-store"})
      if (!response.ok) return
      const state = await response.json()
      if (state.session) window.location.replace("/signal")
      else this.statusTarget.textContent = state.problem || (state.code ? state.code + " · Waiting for telemetry" : "No active flight · Waiting for Ops")
    } catch { this.statusTarget.textContent = "Sillage unavailable. Retrying…" }
  }

  async refresh() {
    try {
      const response = await fetch(this.urlValue, { headers: { Accept: "application/json" }, cache: "no-store" })
      if (!response.ok) throw new Error("unavailable")
      this.apply(await response.json())
    } catch {
      this.statusTarget.textContent = "Connection interrupted. Reconnecting…"
      for (const target of this.valueTargets) target.textContent = "---"
    }
  }

  /** @param {{status: string, gateway_connected: boolean, last_packet_at?: string, flight_url?: string, last_position?: Record<string, any>, last_quality?: Record<string, any>}} state */
  apply(state) {
    this.ended = state.status === "completed"
    if (state.flight_url && this.flightLinkTarget.dataset.url !== state.flight_url) {
      const link = document.createElement("a")
      link.href = state.flight_url
      link.textContent = "Open flight"
      link.className = "signal-tool-button exds-btn exds-btn--secondary"
      this.flightLinkTarget.replaceChildren(link)
      this.flightLinkTarget.dataset.url = state.flight_url
    }
    if (this.ended || !state.gateway_connected) {
      window.location.replace("/signal")
      return
    }
    const recent = (/** @type {string|undefined} */ time) => time && Date.now() - Date.parse(time) < 8000
    const quality = recent(state.last_quality?.recorded_at) ? state.last_quality : null
    const seat = ["REC unknown", "STBY", "Starting", "REC", "Saving late data", "Storage unavailable", "Paused · USB"][quality?.readings?.seatMode || 0]
    this.statusTarget.textContent = (recent(state.last_packet_at) ? "Telemetry live" : "Waiting for telemetry") + " · SEAT " + seat
    const gps = recent(state.last_position?.recorded_at) ? state.last_position : null
    const number = (/** @type {unknown} */ value, digits = 0, scale = 1) => typeof value === "number" && Number.isFinite(value) ? (value * scale).toFixed(digits) : "---"
    const age = gps?.recorded_at ? Math.max(0, Math.round((Date.now() - Date.parse(gps.recorded_at)) / 1000)) : null
    /** @type {Record<string, string>} */
    const readings = {
      altitude: number(gps?.altitude_m), speed: number(gps?.horizontal_speed_mps, 0, 3.6), heading: number(gps?.heading_deg),
      fix: gps ? `${gps.gps_fix >= 3 ? "3D fix" : gps.gps_fix === 2 ? "2D fix" : "No fix"} · ${number(gps.satellite_count)} sats` : "---",
      position: gps ? `${number(gps.latitude, 5)}, ${number(gps.longitude, 5)}` : "---",
      age: age == null ? "Waiting for telemetry" : age < 10 ? "Receiving telemetry" : `Last position ${age} s ago`
    }
    for (const target of this.valueTargets) target.textContent = readings[target.dataset.reading || ""] || "---"
  }

}
