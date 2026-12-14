import assert from "node:assert/strict"
import {readFile} from "node:fs/promises"
const url = (path) => new URL(`../../app/javascript/${path}`, import.meta.url).href
const read = async (path) => (await readFile(new URL(`../../app/javascript/${path}`, import.meta.url), "utf8"))
const strip = (source) => source.replace(/^import .*$/gm, "").replace(/const TypedController = .*$/m, "const TypedController = class {}")
const load = (source) => import(`data:text/javascript;base64,${Buffer.from(source).toString("base64")}`)
const tick = () => new Promise(resolve => setTimeout(resolve, 0))

// The transport module keeps one open link across a page change.
const contractURL = `data:text/javascript;base64,${Buffer.from(await read("lib/exs1_contract.js")).toString("base64")}`
const protocolURL = `data:text/javascript;base64,${Buffer.from((await read("lib/fdr_sync_protocol.js")).replaceAll('from "exs1_contract"', `from "${contractURL}"`)).toString("base64")}`
const transportSource = (await read("lib/signal_transport.js")).replace('from "fdr_sync_protocol"', `from "${protocolURL}"`)
const transportURL = `data:text/javascript;base64,${Buffer.from(transportSource).toString("base64")}`
const {PollingTelemetryPort, parkTelemetryLink, claimTelemetryLink, closeTelemetryLink} = await import(transportURL)

const makeLink = () => {
  const state = {closed: 0, released: 0}
  return {state, link: {port: {close: async () => { state.closed++ }}, kind: "ground-radio", release: () => { state.released++ }}}
}
assert.equal(claimTelemetryLink(), null, "nothing is parked at first")
const first = makeLink()
parkTelemetryLink(first.link)
assert.equal(claimTelemetryLink(), first.link, "the next screen takes the open link")
assert.equal(claimTelemetryLink(), null, "a link is claimed once")
assert.equal(first.state.closed, 0, "a claimed link stays open")
const second = makeLink(), third = makeLink()
parkTelemetryLink(second.link)
parkTelemetryLink(third.link)
await tick()
assert.deepEqual(second.state, {closed: 1, released: 1}, "a link replaced before being claimed is closed and its lock released")
assert.equal(claimTelemetryLink(), third.link)
const expiring = makeLink()
parkTelemetryLink(expiring.link, 5)
await new Promise(resolve => setTimeout(resolve, 25))
assert.deepEqual(expiring.state, {closed: 1, released: 1}, "a link nobody claims is closed")
assert.equal(claimTelemetryLink(), null)
const broken = {port: {close: async () => { throw new Error("gone") }}, kind: "ble", release: null}
await assert.doesNotReject(closeTelemetryLink(broken), "an unplugged port still releases quietly")

// A polling link (USB-C, Bluetooth, Wi-Fi) survives a cancelled reader like a serial port does.
let polls = 0, closes = 0
const packet = (generation) => { const bytes = new Uint8Array(12); new DataView(bytes.buffer).setUint32(0, generation, true); bytes.set([0xfd, 1, 2, 3], 8); return bytes }
const polling = new PollingTelemetryPort(async () => ({poll: async () => packet(++polls), close: async () => { closes++ }}))
await polling.open()
const standbyStream = polling.readable
const standbyReader = standbyStream.getReader()
assert.deepEqual(Array.from((await standbyReader.read()).value), [0xfd, 1, 2, 3])
await standbyReader.cancel()
assert.notEqual(polling.readable, standbyStream, "cancelling the standby reader leaves a fresh stream")
assert.equal(closes, 0, "and the link itself open")
const recordingReader = polling.readable.getReader()
assert.deepEqual(Array.from((await recordingReader.read()).value), [0xfd, 1, 2, 3], "the recording reads on from the same link")
await recordingReader.cancel()
await polling.close()
assert.equal(closes, 1)
assert.equal(polling.readable, null)
console.log("Signal link parking, expiry and re-readable polling link tests passed")

// Standby: telemetry is shown, nothing is stored, and the flight is determined by Ops.
const workspaceSource = strip(await read("controllers/signal_workspace_controller.js"))
const {default: Workspace} = await load(`import {NATIVE_MOUNT, BELLY_MOUNT, interpretImu, mountName, mountZero} from "${url("lib/imu_mount.js")}";
import {ImuHealth} from "${url("lib/imu_health.js")}";
import {SignalTelemetry, groundStationHeartbeat, seatModeCommand} from "${url("lib/signal_telemetry.js")}";
import {observeRecorderConnection} from "${url("lib/aircraft_connection.js")}";
import {parkTelemetryLink, claimTelemetryLink, closeTelemetryLink} from "${transportURL}";
const resolveRadioIdentity = (...args) => globalThis.signalIdentityLookup(...args);
const setAircraftConnection = () => {};
const closeWorkerCapture = async () => {};
${workspaceSource.replace(/^function closeWorkerCapture/m, "function unusedCloseWorkerCapture")}`)

const originalNow = Date.now
let now = 50_000
Date.now = () => now
const events = []
const originalWindow = globalThis.window
globalThis.window = Object.assign(new EventTarget(), {setTimeout: () => 0, clearInterval: () => {}, clearTimeout: () => {}})
window.addEventListener("sillage:signal-standby", event => events.push(event.detail))
Object.defineProperty(globalThis, "navigator", {value: {serial: {}}, configurable: true})
const text = () => ({textContent: "", dataset: {}})
const standbyView = () => {
  const view = new Workspace()
  Object.assign(view, {sessionValue: "", connectionGeneration: Symbol("standby"), db: {},
    aircraftStatusTarget: text(), standbyAircraftTarget: text(), startHintTarget: text(), startButtonTarget: {disabled: true},
    radioStatusTarget: text(), recorderStatusTarget: text(), parserStatusTarget: text(),
    modeButtonTargets: [{hidden: true, disabled: false}, {hidden: true, disabled: false}],
    startDeviceTarget: {value: ""}, startTransportTarget: {value: ""},
    startFlightTarget: {value: "", options: [{value: ""}], add(option) { this.options.push(option) }},
    startFormTarget: {submitted: 0, requestSubmit() { this.submitted++ }}})
  view.renderRadioControl = () => {}
  view.refreshTelemetry = () => {}
  return view
}
const frame = (decoded) => ({type: "frame", decoded, systemId: 1, componentId: 191, receivedAtUs: String(now * 1000), parser: {errors: 0, dropped: 0}})
const quality = {name: "imu_quality", deviceId: "ECU-441BF685BEC8", bootId: 1, imuEpoch: 1, firmware: "fdr_integrated/58", timeBootMs: 1}
let lookups = 0
globalThis.signalIdentityLookup = async (deviceId) => { lookups++; return {deviceId, recorderLabel: "EXOFDR-V1-PCB-01", aircraftLabel: "Freak 6 · WS-F6", registered: true, assemblyId: 42, canAcquire: true} }

const view = standbyView()
assert.equal(view.standby, true)
view.renderStandby(false, now)
assert.equal(view.aircraftStatusTarget.textContent, "Waiting for the link")
assert.match(view.startHintTarget.textContent, /Connect the telemetry/)
view.port = {}
view.renderStandby(false, now)
assert.equal(view.aircraftStatusTarget.textContent, "Listening")
assert.match(view.startHintTarget.textContent, /Waiting for telemetry/)
view.handleWorkerMessage({type: "capture-closed", bytes: 0})
assert.equal(view.recorderStatusTarget.textContent, "Local only", "standby has no capture to report")
view.handleWorkerMessage(frame({name: "gps", latitude: 46.2, longitude: 6.1, altitudeM: 400, fix: 3}))
view.handleWorkerMessage(frame(quality))
assert.equal(view.pendingSamples.length, 0, "standby telemetry is shown and never queued for upload")
assert.equal(view.mavlinkSystemId, "1")
assert.ok(view.telemetry.gps, "the live preview still feeds the dashboard")
view.renderStandby(true, now)
assert.equal(view.aircraftStatusTarget.textContent, "ECU-441BF685BEC8", "the ECU identity shows until Hangar names the aircraft")
assert.match(view.startHintTarget.textContent, /Local preview/)
await tick()
now += 200
view.renderStandby(true, now)
assert.equal(view.aircraftStatusTarget.textContent, "Freak 6 · WS-F6")
assert.equal(view.standbyAircraftTarget.textContent, "Freak 6 · WS-F6")
assert.match(view.startHintTarget.textContent, /Local preview/)
assert.equal(lookups, 1)
assert.deepEqual(events.at(-1), {connected: true, live: true, ready: true, deviceId: quality.deviceId, label: "Freak 6 · WS-F6", identified: true, registered: true, assemblyId: 42})
const count = events.length
now += 100
view.renderStandby(true, now)
assert.equal(events.length, count, "an unchanged state is not announced again at once")
now += 1_000
view.renderStandby(true, now)
assert.equal(events.length, count + 1, "it is repeated for listeners that load late")
view.renderStandby(false, now)
assert.equal(view.aircraftStatusTarget.textContent, "Telemetry stale")
assert.equal(view.aircraftStatusTarget.dataset.state, "caution", "interrupted telemetry is a caution first")
assert.equal(events.at(-1).ready, false)
view.refreshIdentity()
view.renderStandby(true, now)
await tick()
assert.equal(lookups, 2, "Hangar changes are read again on request")

assert.equal(typeof view.startFlight, "undefined")
assert.equal(typeof view.sendFlightCommand, "undefined")
assert.equal(typeof view.endSession, "undefined")
const calls = []
let context = {flight_id: null, session: null}
view.contextTarget = text()
view.flightIdValue = ""
view.jsonHeaders = () => ({})
view.releaseCapture = async park => calls.push(park)
view.flushOutbox = async () => {}
window.Turbo = {visit: url => calls.push(url)}
globalThis.localStorage = {setItem: key => calls.push(key)}
globalThis.fetch = async (url, opts) => {
  if (opts.method === "POST") {
    assert.equal(url, "/api/v1/signal_sessions")
    assert.equal(JSON.parse(opts.body).flight_id, 77)
    calls.push("attach")
    return {ok: true, json: async () => ({uuid: "stream"})}
  }
  return {ok: true, json: async () => ({...context})}
}
await view.followFlight()
assert.deepEqual(calls, [])
assert.match(view.contextTarget.textContent, /No active flight/)
context = {flight_id: 77, problem: "Wrong recorder"}
view.flightIdValue = "77"
await view.followFlight()
assert.deepEqual(calls, [])
assert.equal(view.contextTarget.textContent, "Wrong recorder")
context = {flight_id: 77}
await view.followFlight()
assert.deepEqual(calls, ["attach", "signal-gateway:stream", true, "/signal?device_id=" + quality.deviceId])
view.ending = false
view.sessionValue = "stream"
context = {}
await view.followFlight()
assert.equal(calls.filter(item => item === "attach").length, 1)
assert.equal(calls.filter(item => item === true).length, 2)
Date.now = originalNow
globalThis.window = originalWindow
console.log("Signal follows Ops without emitting flight commands")
