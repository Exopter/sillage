import { describeWifiUpload, normalizeSillageHeartbeatStatus } from "../../app/javascript/lib/fdr_heartbeat.js"
import assert from "node:assert/strict"
import { readFile } from "node:fs/promises"

const contractSource = await readFile(
  new URL("../../app/javascript/lib/exs1_contract.js", import.meta.url),
  "utf8"
)
const contractUrl = `data:text/javascript;base64,${Buffer.from(contractSource).toString("base64")}`
const protocolSource = (await readFile(
  new URL("../../app/javascript/lib/fdr_sync_protocol.js", import.meta.url),
  "utf8"
)).replaceAll('from "exs1_contract"', `from "${contractUrl}"`)
const protocol = await import(`data:text/javascript;base64,${Buffer.from(protocolSource).toString("base64")}`)
const contract = await import(contractUrl)
const connectivitySource = await readFile(
  new URL("../../app/javascript/controllers/fdr_connectivity_controller.js", import.meta.url),
  "utf8"
)
const connectivityViewSource = (await readFile(
  new URL("../../app/views/forge/fdrs/_connection_manager.html.erb", import.meta.url),
  "utf8"
)) + await readFile(new URL("../../app/views/forge/fdrs/_recording_control.html.erb", import.meta.url), "utf8")
const wifiConnectivitySource = await readFile(
  new URL("../../app/javascript/controllers/fdr_wifi_configuration_controller.js", import.meta.url),
  "utf8"
)
const signalWorkspaceSource = await readFile(
  new URL("../../app/javascript/controllers/signal_workspace_controller.js", import.meta.url),
  "utf8"
)

const synchronizeUsbStart = connectivitySource.indexOf("  async synchronizeUsb(port")
assert.ok(synchronizeUsbStart >= 0)
const synchronizeUsbSource = connectivitySource.slice(synchronizeUsbStart)
  .split("\n  usbSessionActive(", 1)[0]
assert.ok(synchronizeUsbSource.indexOf("await this.synchronizeUsbFiles(client, device)") >= 0)
assert.ok(
  synchronizeUsbSource.indexOf("this.startUsbPolling()")
    > synchronizeUsbSource.indexOf("await this.synchronizeUsbFiles(client, device)")
)
assert.doesNotMatch(synchronizeUsbSource, /this\.usbButtonTarget\.disabled = true/)
assert.doesNotMatch(synchronizeUsbSource, /this\.syncProgressTarget\.hidden = false/)
const synchronizeUsbFilesSource = connectivitySource.split("  async synchronizeUsbFiles(client, device) {", 2)[1]
  .split("\n  ensureUsbSyncContinues(", 1)[0]
assert.match(synchronizeUsbFilesSource, /this\.syncProgressTarget\.hidden = false/)
const serialDisconnectSource = connectivitySource.split("  handleSerialDisconnect(event) {", 2)[1]
  .split("\n  }", 1)[0]
assert.match(serialDisconnectSource, /void this\.disconnectUsb\(\)/)
const disconnectUsbSource = connectivitySource.split("  async disconnectUsb() {", 2)[1]
  .split("\n  }", 1)[0]
assert.match(disconnectUsbSource, /await client\?\.close\(\)/)
assert.match(disconnectUsbSource, /this\.syncProgressTarget\.hidden = true/)
assert.match(connectivitySource, /interruptUsbSync\(\)/)
assert.match(connectivitySource, /usbSyncInterruptedError\(\)/)
assert.match(connectivitySource, /skipFileSynchronization: true/)
assert.match(connectivitySource, /await this\.disconnectUsb\(\)/)
assert.match(connectivitySource, /window\.confirm\("Erase all FDR recordings/)
assert.match(connectivitySource, /Stop the transfer before erasing recordings\./)
assert.match(connectivitySource, /renderWifiSynchronizationProgress\(/)
assert.match(connectivitySource, /WIFI_SYNCHRONIZATION_IN_PROGRESS\.has\(state\)/)
assert.match(connectivitySource, /syncProgressTarget\.value = Math\.min\(offset, size\)/)
assert.match(connectivitySource, /syncProgressTarget\.removeAttribute\("value"\)/)
assert.equal(describeWifiUpload({ state: "uploading", fileIndex: 1, sizeBytes: 100, offset: 25 }), "Uploading FDR000001.BIN · 25%")
assert.equal(describeWifiUpload({ state: "complete" }), "All sealed recordings synchronized")
assert.equal(describeWifiUpload(normalizeSillageHeartbeatStatus({wifi_upload:{state:"complete"}, import_queue:{version:1, paused:false}}).wifiUpload), "All eligible recordings synchronized")
assert.equal(normalizeSillageHeartbeatStatus({wifi_upload:{state:"preparing"}, import_queue:{version:1, paused:true}}).wifiUpload.state, "paused")
assert.match(connectivityViewSource, /Automatic resumable recording upload/)
assert.match(connectivityViewSource, /fdr-connectivity#interruptUsbSync/)
assert.match(connectivityViewSource, /fdr-connectivity#eraseSdRecordings/)
assert.match(connectivityViewSource, /fdr-connectivity#toggleRecording/)
assert.match(connectivityViewSource, />Recording</)
assert.match(connectivityViewSource, /role="switch"/)
assert.match(connectivityViewSource, /signal-fdr-wifi-settings-link/)
assert.match(connectivityViewSource, /Advanced diagnostics/)
assert.doesNotMatch(connectivityViewSource, /Persistent control/)
assert.doesNotMatch(connectivityViewSource, /Status update interval/)
assert.doesNotMatch(connectivitySource, /client\.config\(\)/)
assert.doesNotMatch(connectivitySource, /BleUuid\.config/)
assert.match(connectivitySource, /Paused while USB-C is connected\./)
assert.match(connectivitySource, /Waiting for recorder confirmation…/)
assert.doesNotMatch(connectivitySource, /Saved choice:/)
assert.match(connectivitySource, /this\.recordingActionError = error\.message/)
assert.match(connectivitySource, /if \(this\.recordingActionError\)/)
const recordingControlSource = connectivitySource.split("  renderRecordingControl() {", 2)[1]
  .split("\n  showUsbSyncError(", 1)[0]
assert.doesNotMatch(recordingControlSource, /this\.usbBusy/)
assert.doesNotMatch(recordingControlSource, /this\.usbSyncActive/)
const toolsAvailabilitySource = connectivitySource.split("  updateToolsAvailability() {", 2)[1]
  .split("\n  updateUsbActions() {", 1)[0]
assert.doesNotMatch(toolsAvailabilitySource, /recorderToolsTarget\.open\s*=/)
assert.match(connectivitySource, /new BleRecordingClient\(characteristic\)\.set/)
assert.match(connectivitySource, /this\.recordingCommandUrlValue/)
assert.match(connectivityViewSource, /class="signal-fdr-synchronization"/)
assert.match(connectivityViewSource, /data-fdr-connectivity-target="syncProgress"/)
assert.match(connectivityViewSource, /data-fdr-connectivity-target="syncNotice"/)
assert.match(connectivityViewSource, /data-turbo-permanent/)
assert.match(connectivitySource, /NOT_CONNECTED: \["Not connected", "disconnected"\]/)
assert.match(connectivitySource, /CONNECTED: \["Connected", "ready"\]/)
assert.match(connectivitySource, /ERROR: \["Error", "error"\]/)
assert.doesNotMatch(connectivitySource, /setTransportStatus\(this\.(?:usb|ble|wifi)StatusTarget/)
assert.doesNotMatch(connectivitySource, /registerUsbPageRelease/)
assert.match(connectivitySource, /connectUsbClient\(port, session, client\)/)
assert.match(connectivitySource, /error\?\.usbConnectionTimedOut/)
assert.match(connectivitySource, /client !== this\.usbClient/)
assert.match(connectivitySource, /pollInFlight/)
assert.match(connectivitySource, /USB_TRANSFER_RECOVERY_ATTEMPTS = 3/)
assert.match(connectivitySource, /UsbMessage\.NEXT_FILE/)
assert.match(connectivitySource, /UsbMessage\.READ_CHUNK/)
assert.match(connectivitySource, /UsbMessage\.ACK_FILE/)
assert.match(connectivitySource, /USB_TRANSFER_REQUEST_TYPES\.has\(error\.usbRequestType\)/)
assert.match(connectivitySource, /transferRecoveryAttempt: nextTransferRecoveryAttempt/)
assert.match(connectivitySource, /void partial\.remove\(\)\.catch/)
assert.match(wifiConnectivitySource, /registerUsbPageRelease\(\(\) => this\.disconnectUsb\(\)\)/)
assert.match(signalWorkspaceSource, /registerUsbPageRelease\(\(\) => this\.releaseCapture\(\)\)/)

const payload = new TextEncoder().encode("abc")
assert.equal(protocol.crc32(payload), 0x352441c2)
assert.equal(
  Buffer.from(protocol.encodeFrame(protocol.UsbMessage.HELLO, 0x10203040, Uint8Array.from([0, 1, 2, 3]))).toString("hex"),
  contract.EXS1_GOLDEN_FRAME_HEX
)
assert.equal(protocol.UsbMessage.STATUS, 12)
assert.equal(protocol.UsbMessage.DIAGNOSTICS, 14)
assert.equal(protocol.UsbMessage.CONFIG, 16)
assert.equal(protocol.UsbMessage.SET_CONFIG, 18)
assert.equal(protocol.UsbMessage.DEBUG, 19)
assert.equal(protocol.UsbMessage.WIFI, 21)
assert.equal(protocol.UsbMessage.SECURITY, 23)
assert.equal(protocol.UsbMessage.ERASE_RECORDINGS, 31)
assert.equal(protocol.UsbMessage.ERASE_RECORDINGS_DATA, 32)
assert.equal(protocol.UsbMessage.RECORDING, 33)
assert.equal(protocol.UsbMessage.RECORDING_DATA, 34)
assert.equal(protocol.UsbMessage.SET_RECORDING, 35)
assert.equal(protocol.UsbCapability.ERASE_RECORDINGS, 1 << 10)
assert.equal(protocol.UsbCapability.RECORDING_CONTROL, 1 << 11)
assert.equal(protocol.BleCapability.RECORDING_CONTROL, 1 << 3)
assert.equal(protocol.BleUuid.recording, "4f58a109-7b6d-4d0c-9f2a-5f4452440001")
assert.equal(protocol.USB_CHUNK_SIZE, 4096)
assert.equal(protocol.USB_CONNECTION_TIMEOUT_MS, 10_000)
assert.equal(protocol.USB_CONNECTION_ATTEMPTS, 2)
assert.equal(protocol.USB_CONNECTION_RETRY_DELAY_MS, 250)
assert.equal(protocol.USB_SERIAL_BUFFER_SIZE, 64 * 1024)
assert.equal(protocol.USB_REQUEST_TIMEOUT_MS, 30_000)
assert.equal(protocol.USB_FILE_PREPARATION_TIMEOUT_MS, 120_000)
assert.equal(protocol.USB_ERASE_RECORDINGS_TIMEOUT_MS, 120_000)
assert.equal(protocol.USB_PORT_RELEASE_TIMEOUT_MS, 2_000)

const releasedPort = { readable: { locked: true }, writable: { locked: true } }
setTimeout(() => {
  releasedPort.readable.locked = false
  releasedPort.writable.locked = false
}, 5)
await protocol.waitForUsbPortAvailability(releasedPort, { timeoutMs: 100 })

let openedSerialOptions
const bufferedReader = { async cancel() {}, releaseLock() {} }
const bufferedWriter = { releaseLock() {} }
const bufferedPort = {
  readable: null,
  writable: null,
  async open(options) {
    openedSerialOptions = options
    this.readable = { getReader: () => bufferedReader }
    this.writable = { getWriter: () => bufferedWriter }
  },
  async close() {}
}
const bufferedClient = new protocol.UsbFdrClient(bufferedPort)
await bufferedClient.open()
assert.deepEqual(openedSerialOptions, { baudRate: 115200, bufferSize: 64 * 1024 })
await bufferedClient.close()

await assert.rejects(
  protocol.waitForUsbPortAvailability(
    { readable: { locked: true }, writable: { locked: false } },
    { timeoutMs: 5 }
  ),
  { message: "USB-C is still in use by another Sillage page. Wait a moment, then try again." }
)

let releaseUsbOpen
let latePortCloseCount = 0
const lateReader = {
  async cancel() {},
  releaseLock() {}
}
const lateWriter = { releaseLock() {} }
const latePort = {
  readable: null,
  writable: null,
  async open() {
    await new Promise((resolve) => { releaseUsbOpen = resolve })
    this.readable = { getReader: () => lateReader }
    this.writable = { getWriter: () => lateWriter }
  },
  async close() { latePortCloseCount += 1 }
}
const lateClient = new protocol.UsbFdrClient(latePort)
await assert.rejects(
  lateClient.connect({ timeoutMs: 5 }),
  (error) => error.message === "Chrome could not open the USB-C port within 1 second. Close other Sillage pages, then reconnect the recorder and try again."
    && error.timeoutMs === 5
    && error.usbConnectionAttempt === 1
    && error.usbConnectionAttempts === 1
    && error.usbConnectionStage === "opening"
    && error.usbConnectionTimedOut === true
)
releaseUsbOpen()
await new Promise((resolve) => setTimeout(resolve, 0))
assert.equal(latePortCloseCount, 2)

let stalledHelloCloseCount = 0
let finishStalledHelloClose
const stalledHelloClient = new protocol.UsbFdrClient({})
stalledHelloClient.open = async () => {}
stalledHelloClient.hello = async () => new Promise(() => {})
stalledHelloClient.performClose = async () => {
  stalledHelloCloseCount += 1
  await new Promise((resolve) => { finishStalledHelloClose = resolve })
}
await assert.rejects(
  stalledHelloClient.connect({ timeoutMs: 5 }),
  (error) => error.message === "The recorder did not answer over USB-C within 1 second. Keep it connected and try again."
    && error.usbConnectionStage === "handshake"
    && error.usbConnectionTimedOut === true
)
const repeatedClose = stalledHelloClient.close()
assert.equal(stalledHelloCloseCount, 1)
finishStalledHelloClose()
await repeatedClose

assert.equal(
  protocol.formatUsbErrorDetails(Object.assign(new Error(), {
    usbConnectionAttempt: 2,
    usbConnectionAttempts: 2,
    usbConnectionStage: "handshake",
    usbConnectionTimedOut: true
  })),
  "Web Serial · handshake · attempt 2/2"
)

let unopenedPortCloseCount = 0
const unopenedPortClient = new protocol.UsbFdrClient({
  readable: null,
  writable: null,
  async close() { unopenedPortCloseCount += 1 }
})
await unopenedPortClient.close()
assert.equal(unopenedPortCloseCount, 1)

const closedClient = new protocol.UsbFdrClient({ readable: null, writable: null })
await assert.rejects(
  closedClient.request(protocol.UsbMessage.STATUS, new Uint8Array(), [protocol.UsbMessage.STATUS_DATA]),
  (error) => error.message === "The recorder disconnected during synchronization. The source recording and any partial transfer are preserved; reconnect it to resume."
    && error.usbConnectionLost === true
)

let timedOutRequestCloseCount = 0
const timedOutRequestClient = new protocol.UsbFdrClient({ readable: null, writable: null })
timedOutRequestClient.writer = { async write() {}, releaseLock() {} }
timedOutRequestClient.frameReader = { async read() { return new Promise(() => {}) } }
timedOutRequestClient.performClose = async function () {
  timedOutRequestCloseCount += 1
  this.writer = null
  this.frameReader = null
}
await assert.rejects(
  timedOutRequestClient.request(
    protocol.UsbMessage.READ_CHUNK,
    new Uint8Array(),
    [protocol.UsbMessage.FILE_CHUNK],
    { timeoutMs: 5 }
  ),
  (error) => error.message === "The recorder stopped responding while transferring the recording (1s timeout). The partial transfer is saved; reconnect it to resume."
    && error.usbConnectionLost === true
    && error.usbRequestTimedOut === true
    && error.usbRequestType === protocol.UsbMessage.READ_CHUNK
    && error.timeoutMs === 5
)
await new Promise((resolve) => setTimeout(resolve, 0))
assert.equal(timedOutRequestCloseCount, 1)

const manifestTimeoutClient = new protocol.UsbFdrClient({})
manifestTimeoutClient.request = async (_type, _payload, _expectedTypes, options) => {
  assert.deepEqual(options, { timeoutMs: protocol.USB_FILE_PREPARATION_TIMEOUT_MS })
  return { type: protocol.UsbMessage.NO_FILE, payload: new Uint8Array() }
}
assert.equal(await manifestTimeoutClient.nextFile(), null)
await assert.rejects(() => manifestTimeoutClient.nextFile(257), /does not support/)
manifestTimeoutClient.capabilities = protocol.UsbCapability.FILE_CURSOR
manifestTimeoutClient.request = async (type, payload) => {
  assert.equal(type, protocol.UsbMessage.NEXT_FILE)
  assert.equal(new DataView(payload.buffer).getUint32(0, true), 257)
  return { type: protocol.UsbMessage.NO_FILE, payload: new Uint8Array() }
}
assert.equal(await manifestTimeoutClient.nextFile(257), null)
for (const index of [-1, 0x100000000, 1.5]) {
  await assert.rejects(() => manifestTimeoutClient.nextFile(index), RangeError)
}


const eraseResultPayload = new Uint8Array(16)
const eraseResultView = new DataView(eraseResultPayload.buffer)
eraseResultView.setUint8(0, 1)
eraseResultView.setUint8(1, protocol.EraseRecordingsResult.OK)
eraseResultView.setUint32(4, 12, true)
eraseResultView.setBigUint64(8, 3_636_527n, true)
assert.deepEqual(protocol.parseEraseRecordingsResult(eraseResultPayload), {
  version: 1,
  result: protocol.EraseRecordingsResult.OK,
  deletedFiles: 12,
  deletedBytes: 3_636_527
})
const eraseClient = new protocol.UsbFdrClient({})
eraseClient.request = async (type, requestPayload, expectedTypes, options) => {
  assert.equal(type, protocol.UsbMessage.ERASE_RECORDINGS)
  assert.equal(requestPayload.length, 0)
  assert.deepEqual(expectedTypes, [protocol.UsbMessage.ERASE_RECORDINGS_DATA])
  assert.deepEqual(options, { timeoutMs: protocol.USB_ERASE_RECORDINGS_TIMEOUT_MS })
  return { payload: eraseResultPayload }
}
assert.equal((await eraseClient.eraseRecordings()).deletedFiles, 12)

const failedErasePayload = eraseResultPayload.slice()
failedErasePayload[1] = protocol.EraseRecordingsResult.STORAGE_ERROR
assert.throws(
  () => protocol.parseEraseRecordingsResult(failedErasePayload),
  { message: "The recorder could not erase all recordings or restart logging. Check storage diagnostics before trying again." }
)

const recordingPayload = Uint8Array.from([1, 1, 0, protocol.RecordingControlResult.OK])
assert.deepEqual(protocol.parseRecordingControl(recordingPayload), {
  version: 1,
  requestedEnabled: true,
  effectiveEnabled: false,
  result: protocol.RecordingControlResult.OK
})
const recordingRequests = []
const recordingClient = new protocol.UsbFdrClient({})
recordingClient.request = async (type, requestPayload, expectedTypes) => {
  recordingRequests.push({ type, requestPayload: [...requestPayload], expectedTypes })
  return { payload: type === protocol.UsbMessage.SET_RECORDING ? Uint8Array.from([1, 0, 0, 0]) : recordingPayload }
}
assert.equal((await recordingClient.recording()).requestedEnabled, true)
assert.deepEqual(await recordingClient.setRecording(false), {
  version: 1,
  requestedEnabled: false,
  effectiveEnabled: false,
  result: protocol.RecordingControlResult.OK
})
assert.deepEqual(recordingRequests, [
  {
    type: protocol.UsbMessage.RECORDING,
    requestPayload: [],
    expectedTypes: [protocol.UsbMessage.RECORDING_DATA]
  },
  {
    type: protocol.UsbMessage.SET_RECORDING,
    requestPayload: [1, 0, 0, 0],
    expectedTypes: [protocol.UsbMessage.RECORDING_DATA]
  }
])

let bleRecordingValue = recordingPayload
const bleRecordingWrites = []
const bleRecordingClient = new protocol.BleRecordingClient({
  async readValue() { return new DataView(bleRecordingValue.buffer) },
  async writeValueWithResponse(value) {
    bleRecordingWrites.push([...new Uint8Array(value)])
    bleRecordingValue = Uint8Array.from([1, value[1], value[1], 0])
  }
})
assert.equal((await bleRecordingClient.read()).requestedEnabled, true)
assert.deepEqual(await bleRecordingClient.set(false), {
  version: 1,
  requestedEnabled: false,
  effectiveEnabled: false,
  result: protocol.RecordingControlResult.OK
})
assert.deepEqual(bleRecordingWrites, [[1, 0, 0, 0]])
const failedRecordingPayload = Uint8Array.from([1, 1, 0, protocol.RecordingControlResult.STORAGE_ERROR])
assert.throws(
  () => protocol.parseRecordingControl(failedRecordingPayload),
  { message: "The recorder could not save the persistent recording mode. The previous choice remains active." }
)

const frame = protocol.encodeFrame(protocol.UsbMessage.HELLO, 42, payload)
const chunks = [frame.slice(0, 3), frame.slice(3, 17), frame.slice(17)]
const reader = new protocol.FrameReader({
  async read() {
    const value = chunks.shift()
    return value ? { value, done: false } : { done: true }
  }
})
const decoded = await reader.read()
assert.equal(decoded.type, protocol.UsbMessage.HELLO)
assert.equal(decoded.sequence, 42)
assert.deepEqual([...decoded.payload], [...payload])

// A malformed header and a complete valid reply can arrive in the same read.
// The recorder then waits for the next request, so another stream read hangs.
const malformedHeader = protocol.encodeFrame(protocol.UsbMessage.HELLO, 41)
malformedHeader[4] = 0xff
let recoveryReads = 0
const recoveryReader = new protocol.FrameReader({
  async read() {
    recoveryReads += 1
    assert.equal(recoveryReads, 1, "A buffered valid reply must not trigger a second read")
    return { value: Uint8Array.from([...malformedHeader, ...frame]), done: false }
  }
})
assert.equal((await recoveryReader.read()).sequence, 42)

const usbErrorMessages = new Map([
  [protocol.UsbErrorCode.BAD_FRAME, "The recorder rejected a corrupted USB command. Disconnect and reconnect it, then try again."],
  [protocol.UsbErrorCode.BAD_SEQUENCE, "The recorder USB session is no longer active. Disconnect and reconnect it, then try again."],
  [protocol.UsbErrorCode.NOT_READY, "The recorder is not ready yet. Wait a few seconds, then try again."],
  [protocol.UsbErrorCode.BAD_REQUEST, "Sillage and the recorder firmware do not support the same USB command. Update them to compatible versions."],
  [protocol.UsbErrorCode.STORAGE_ERROR, "The recorder microSD is unavailable. Check that the card and reader are connected, then try again."],
  [protocol.UsbErrorCode.HASH_MISMATCH, "The recorder rejected the synchronization acknowledgement because the file checksum did not match. The file remains on the recorder; reconnect and try again."],
  [protocol.UsbErrorCode.AUTHENTICATION_REQUIRED, "Sillage must authenticate this USB-C session before the recorder accepts synchronization or configuration commands."]
])
for (const [code, message] of usbErrorMessages) {
  const usbErrorPayload = new Uint8Array(8)
  const usbErrorView = new DataView(usbErrorPayload.buffer)
  usbErrorView.setUint16(0, code, true)
  usbErrorView.setUint8(2, protocol.UsbMessage.NEXT_FILE)
  const error = protocol.parseUsbDeviceError(usbErrorPayload)
  assert.equal(error.message, message)
  assert.equal(error.recorderCode, code)
  assert.equal(error.recorderRequestType, protocol.UsbMessage.NEXT_FILE)
  assert.equal(error.usbConnectionLost, code === protocol.UsbErrorCode.BAD_SEQUENCE ? true : undefined)
  assert.equal(
    protocol.formatUsbErrorDetails(error),
    `EXS1 · error ${Object.entries(protocol.UsbErrorCode).find(([, value]) => value === code)[0]} (${code}) · request NEXT_FILE (3)`
  )
}

const unknownUsbErrorPayload = new Uint8Array(8)
new DataView(unknownUsbErrorPayload.buffer).setUint16(0, 99, true)
assert.equal(
  protocol.parseUsbDeviceError(unknownUsbErrorPayload).message,
  "The recorder reported an unknown USB error. Disconnect and reconnect it, then try again."
)
assert.equal(
  protocol.formatUsbErrorDetails(protocol.parseUsbDeviceError(unknownUsbErrorPayload)),
  "EXS1 · error UNKNOWN_ERROR (99) · request UNKNOWN_REQUEST (0)"
)
assert.equal(protocol.formatUsbErrorDetails(new Error("Browser error")), "")

const status = new Uint8Array(20)
const statusView = new DataView(status.buffer)
statusView.setUint8(0, 1)
statusView.setUint8(1, 0x43)
statusView.setUint16(2, 0x7f, true)
statusView.setUint16(4, 0x08, true)
statusView.setUint16(6, 1200, true)
statusView.setUint16(8, 32000, true)
statusView.setUint8(10, 1)
statusView.setUint8(11, 1)
statusView.setUint32(12, 18, true)
statusView.setUint32(16, 17, true)
assert.deepEqual(protocol.parseBleStatus(status), {
  version: 1,
  stateFlags: 0x43,
  sensorValidity: 0x7f,
  alertFlags: 0x08,
  storageFreeMiB: 1200,
  storageTotalMiB: 32000,
  lastSyncResult: 1,
  securityState: 1,
  activeFileIndex: 18,
  lastSyncedFileIndex: 17
})
assert.equal(protocol.formatStorageCapacity(29906, 30429), "29.2 GiB free of 29.7 GiB")
assert.equal(protocol.formatStorageCapacity(512, 768), "512 MiB free of 768 MiB")

assert.deepEqual([...protocol.encodeBleConfig(10)], [1, 10, 1, 0, 0, 0, 0, 0])

const deviceInfo = new Uint8Array(64)
deviceInfo[0] = 1
deviceInfo[1] = 3
deviceInfo[2] = 5
deviceInfo.set(new TextEncoder().encode("ECU-ABC123"), 4)
deviceInfo.set(new TextEncoder().encode("fdr_integrated/8"), 28)
deviceInfo.set(new TextEncoder().encode("XIAO ESP32S3"), 52)
assert.deepEqual(protocol.parseBleDeviceInfo(deviceInfo), {
  version: 1,
  capabilities: 3,
  maxWifiProfiles: 5,
  deviceId: "ECU-ABC123",
  firmware: "fdr_integrated/8",
  model: "XIAO ESP32S3"
})

const staged = protocol.encodeWifiStageProfile({
  position: 1,
  ssid: "EXOPTER-LAB",
  security: 6,
  enabled: true,
  password: "hangar-secret"
})
assert.deepEqual([...staged.slice(0, 7)], [1, protocol.WifiCommand.STAGE_PROFILE, 1, 1, 6, 11, 13])
assert.equal(new TextDecoder().decode(staged.slice(7, 18)), "EXOPTER-LAB")
assert.equal(new TextDecoder().decode(staged.slice(18)), "hangar-secret")

const wifiStatus = new Uint8Array(20)
const wifiStatusView = new DataView(wifiStatus.buffer)
wifiStatus.set([1, protocol.WifiResponse.STATUS, 0, 2, protocol.WifiScanState.COMPLETE, 3, 1])
wifiStatusView.setUint32(8, 7, true)
wifiStatusView.setUint32(12, 4, true)
wifiStatusView.setInt16(16, -48, true)
wifiStatusView.setUint16(18, 1, true)
assert.deepEqual(protocol.parseWifiResponse(wifiStatus), {
  type: protocol.WifiResponse.STATUS,
  profileCount: 2,
  scanState: protocol.WifiScanState.COMPLETE,
  scanCount: 3,
  activeProfileIndex: 1,
  revision: 7,
  scanGeneration: 4,
  rssi: -48,
  connected: true
})

const usbWifiRequests = []
const usbWifiClient = new protocol.UsbWifiClient({
  async wifi(request) {
    usbWifiRequests.push(request)
    return wifiStatus
  }
})
assert.deepEqual(await usbWifiClient.status(), protocol.parseWifiResponse(wifiStatus))
assert.deepEqual([...usbWifiRequests[0]], [1, protocol.WifiCommand.GET_STATUS])

const sillageHeartbeatUrl = "https://sillage.exopter.com/api/v1/fdr-sillage-heartbeat"
const encodedSillage = protocol.encodeWifiSillage({ heartbeatUrl: sillageHeartbeatUrl })
assert.deepEqual([...encodedSillage.slice(0, 3)], [
  1,
  protocol.WifiCommand.SET_SILLAGE,
  new TextEncoder().encode(sillageHeartbeatUrl).length
])
assert.equal(
  new TextDecoder().decode(encodedSillage.slice(3)),
  sillageHeartbeatUrl
)

const sillageClient = new protocol.BleWifiClient(null)
sillageClient.request = async (payload, expectedType) => {
  assert.deepEqual(payload, encodedSillage)
  assert.equal(expectedType, protocol.WifiResponse.ACK)
  return { type: protocol.WifiResponse.ACK }
}
await sillageClient.configureSillage(sillageHeartbeatUrl)

const sillageResponse = new Uint8Array(5 + sillageHeartbeatUrl.length)
sillageResponse.set([1, protocol.WifiResponse.SILLAGE, 0, 1, sillageHeartbeatUrl.length])
sillageResponse.set(new TextEncoder().encode(sillageHeartbeatUrl), 5)
assert.deepEqual(protocol.parseWifiResponse(sillageResponse), {
  type: protocol.WifiResponse.SILLAGE,
  configured: true,
  url: sillageHeartbeatUrl
})

const authStatus = new Uint8Array(20)
authStatus.set([1, 0, 1, 0])
authStatus.set(Uint8Array.from({ length: 16 }, (_, index) => index), 4)
assert.deepEqual(protocol.parseBleAuthenticationStatus(authStatus), {
  version: 1,
  result: protocol.FdrAuthResult.OK,
  configured: true,
  authenticated: false,
  nonce: "000102030405060708090a0b0c0d0e0f"
})

const rawAuthKey = Uint8Array.from({ length: 32 }, (_, index) => index + 1)
const encodedAuthKey = Buffer.from(rawAuthKey).toString("base64url")
const usbNonce = Uint8Array.from({ length: 16 }, (_, index) => 15 - index)
const usbProof = Uint8Array.from({ length: 32 }, (_, index) => 255 - index)
const usbSecurityClient = new protocol.UsbFdrClient({})
usbSecurityClient.request = async (type, requestPayload, expectedTypes) => {
  assert.equal(type, protocol.UsbMessage.SECURITY)
  assert.deepEqual(expectedTypes, [protocol.UsbMessage.SECURITY_DATA])
  const command = requestPayload[1]
  const response = new Uint8Array(20)
  response.set([1, protocol.FdrAuthResult.OK, 1, command === protocol.UsbSecurityCommand.AUTHENTICATE ? 1 : 0])
  if (command === protocol.UsbSecurityCommand.GET_CHALLENGE) {
    assert.deepEqual([...requestPayload], [1, protocol.UsbSecurityCommand.GET_CHALLENGE])
    response.set(usbNonce, 4)
  } else if (command === protocol.UsbSecurityCommand.INSTALL_KEY) {
    assert.deepEqual([...requestPayload.slice(2)], [...rawAuthKey])
  } else if (command === protocol.UsbSecurityCommand.AUTHENTICATE) {
    assert.deepEqual([...requestPayload.slice(2)], [...usbProof])
  } else {
    assert.fail(`Unexpected USB security command ${command}`)
  }
  return { payload: response }
}
assert.deepEqual(await usbSecurityClient.usbAuthenticationChallenge(), {
  version: 1,
  result: protocol.FdrAuthResult.OK,
  configured: true,
  authenticated: false,
  nonce: Buffer.from(usbNonce).toString("hex")
})
assert.equal((await usbSecurityClient.authenticateUsbSession(Buffer.from(usbProof).toString("hex"))).authenticated, true)
assert.deepEqual(await usbSecurityClient.installAuthenticationKey(encodedAuthKey), {
  version: 1,
  result: protocol.FdrAuthResult.OK,
  configured: true,
  authenticated: false,
  nonce: "00000000000000000000000000000000"
})

const missingChallengeClient = new protocol.UsbFdrClient({})
missingChallengeClient.request = async () => ({ payload: Uint8Array.from([1, 0, 1, 0, ...new Uint8Array(16)]) })
await assert.rejects(
  () => missingChallengeClient.usbAuthenticationChallenge(),
  { message: "The recorder did not provide a fresh authentication challenge. Disconnect and reconnect it, then try again." }
)

const wifiErrorMessages = new Map([
  [protocol.WifiResult.INVALID_COMMAND, "The recorder does not support this Wi-Fi command. Check that Sillage and the recorder firmware are compatible."],
  [protocol.WifiResult.INVALID_INDEX, "The selected Wi-Fi profile no longer exists. Refresh the page and try again."],
  [protocol.WifiResult.INVALID_DATA, "The recorder rejected the Wi-Fi settings. Check the network name, security type, and password."],
  [protocol.WifiResult.STORAGE_ERROR, "The recorder could not save the Wi-Fi settings. Restart it and try again."],
  [protocol.WifiResult.BUSY, "The recorder is busy with another Wi-Fi operation. Wait a few seconds and try again."],
  [protocol.WifiResult.NOT_READY, "The recorder is not ready for this Wi-Fi operation. Wait for the current scan or update to finish."],
  [protocol.WifiResult.UNAUTHORIZED, "Sillage has not authenticated this BLE session. Reconnect the recorder and try again."]
])
for (const [result, message] of wifiErrorMessages) {
  const wifiError = Uint8Array.from([1, protocol.WifiResponse.ERROR, result, protocol.WifiCommand.START_SCAN, 0, 0, 0, 0])
  assert.throws(
    () => protocol.parseWifiResponse(wifiError),
    (error) => error.message === message
      && error.recorderWifiResult === result
      && error.recorderWifiCommand === protocol.WifiCommand.START_SCAN
  )
}

const unknownWifiError = Uint8Array.from([1, protocol.WifiResponse.ERROR, 99, 0, 0, 0, 0, 0])
assert.throws(
  () => protocol.parseWifiResponse(unknownWifiError),
  { message: "The recorder reported an unknown Wi-Fi error. Reconnect it and try again." }
)

// The new catalogue has no digest; preparation carries the unchanged manifest
// after its eight-byte scheduler prefix. Keep offsets interoperable with C++.
const importClient = new protocol.UsbFdrClient({})
const catalogue = new Uint8Array(32)
const catalogueView = new DataView(catalogue.buffer)
catalogueView.setUint32(0, 277, true); catalogueView.setUint32(4, 42, true)
catalogueView.setBigUint64(8, 123456789n, true); catalogueView.setUint8(16, 4)
catalogueView.setUint32(20, 12, true)
catalogueView.setUint8(17, 1); catalogueView.setBigUint64(24, 29520000n, true)
importClient.request = async (type, payload) => {
  assert.equal(type, protocol.UsbMessage.IMPORT_CATALOG)
  assert.equal(new DataView(payload.buffer).getUint32(0, true), 278)
  return {payload:catalogue}
}
assert.deepEqual(await importClient.importCatalog(278), {fileIndex:277, bootId:42, sizeBytes:123456789, flags:4, revision:12, durationMs:29520000, startedAtUnixMs:null})
assert.equal(protocol.parseImportCatalog(catalogue.slice(0, 24)).durationMs, null, "older catalogues remain readable")
catalogueView.setUint8(17, 0)
assert.equal(protocol.parseImportCatalog(catalogue).durationMs, null, "unknown duration never becomes zero")
assert.throws(() => protocol.parseImportCatalog(catalogue.slice(0, 23)), /Invalid import catalog/)
const preparation = new Uint8Array(80)
const prepView = new DataView(preparation.buffer)
prepView.setUint8(0, 2); prepView.setUint8(1, 1); prepView.setUint32(4, 12, true)
prepView.setUint32(8, 277, true); prepView.setUint32(12, 42, true)
prepView.setBigUint64(16, 123456789n, true); prepView.setUint16(24, 3, true)
preparation.set(new TextEncoder().encode("FDR000277.BIN"), 28); preparation.fill(0xab, 48)
importClient.request = async () => ({payload:preparation})
assert.deepEqual(await importClient.nextImport(), {state:2, priority:true, revision:12, fileIndex:277, bootId:42,
  sizeBytes:123456789, formatVersion:3, filename:"FDR000277.BIN", sha256:"ab".repeat(32)})
importClient.request = async (type, payload) => {
  assert.equal(type, protocol.UsbMessage.IMPORT_CONTROL)
  assert.deepEqual([...payload], [1,0,0,0,21,1,0,0,42,0,0,0])
  return {payload:Uint8Array.from([1,0,0,0,13,0,0,0])}
}
assert.deepEqual(await importClient.controlImport(1, 277, 42), {paused:false, revision:13})
importClient.request = async () => ({payload:Uint8Array.from([1,1,0,0,13,0,0,0])})
await assert.rejects(importClient.controlImport(1, 277, 42), /rejected this selection/)

// A recorder that is still starting misses the first greeting: the greeting is
// repeated on the open port, the answer to any copy is accepted, and repeats stop.
{
  const greeting = new protocol.UsbFdrClient({})
  const writes = []
  greeting.writer = { write: async bytes => { writes.push(Buffer.from(bytes).toString("hex")) } }
  greeting.frameReader = { read: async () => {
    while (writes.length < 3) await new Promise(resolve => setTimeout(resolve, 2))
    return { sequence: 0, type: protocol.UsbMessage.DEVICE_INFO, payload: new Uint8Array() }
  } }
  const answer = await greeting.request(protocol.UsbMessage.HELLO, new Uint8Array(), [protocol.UsbMessage.DEVICE_INFO], { resendMs: 5 })
  assert.equal(answer.type, protocol.UsbMessage.DEVICE_INFO)
  assert.ok(writes.length >= 3)
  assert.equal(new Set(writes).size, 1, "every repeat is the same frame with the same sequence")
  const sent = writes.length
  await new Promise(resolve => setTimeout(resolve, 30))
  assert.equal(writes.length, sent, "repeats stop once the recorder has answered")
  // An ordinary request is written once.
  const single = new protocol.UsbFdrClient({})
  let count = 0
  single.writer = { write: async () => { count += 1 } }
  single.frameReader = { read: async () => { await new Promise(resolve => setTimeout(resolve, 20)); return { sequence: 0, type: protocol.UsbMessage.DEVICE_INFO, payload: new Uint8Array() } } }
  await single.request(protocol.UsbMessage.HELLO, new Uint8Array(), [protocol.UsbMessage.DEVICE_INFO])
  assert.equal(count, 1)
  assert.deepEqual(protocol.USB_FDR_PORT_FILTERS.map(filter => filter.usbVendorId), [0x303a, 0x2886])

  // A silent recorder receives a bounded number of greetings, so its receive buffer never fills.
  const silent = new protocol.UsbFdrClient({ close: async () => {} })
  let greetings = 0
  silent.writer = { write: async () => { greetings += 1 }, abort: async () => {}, releaseLock() {} }
  silent.frameReader = { read: () => new Promise(() => {}) }
  const unanswered = silent.request(protocol.UsbMessage.HELLO, new Uint8Array(), [protocol.UsbMessage.DEVICE_INFO], { resendMs: 2, timeoutMs: 60 })
  await assert.rejects(unanswered, /stopped responding/)
  assert.equal(greetings, 1 + protocol.USB_HELLO_RESENDS)

  // A port whose close() never settles does not hold the caller: the error can still be shown.
  const stuck = new protocol.UsbFdrClient({ close: () => new Promise(() => {}) })
  stuck.writer = { abort: async () => {}, releaseLock() {} }
  const started = Date.now()
  await stuck.close()
  assert.ok(Date.now() - started < protocol.USB_PORT_RELEASE_TIMEOUT_MS + 1000)
}

// Console text gives context at the handshake deadline, including on an EXS1-capable Seat.
{
  const consoleText = "SD logger: committed batch bytes=4020 records=47 durable=41902\nDIST channel=6 send_error=ESP_OK\nDIST delivered=2458 delivery_failed=53\nDIST group_connected=1 group_time_us=152991251\nLED state=1 mode=4 local_us=260001487 group_us=260001474\n"
  let open = true
  const readable = new ReadableStream({ async pull(controller) {
    await new Promise(resolve => setTimeout(resolve, 50))
    if (open) controller.enqueue(new TextEncoder().encode(consoleText))
  }, cancel() { open = false } })
  const tunnel = new protocol.UsbFdrClient({ readable, writable: new WritableStream(), open: async () => {}, close: async () => {} })
  const began = Date.now()
  const failure = await tunnel.connect({ timeoutMs: 600 }).then(() => null, error => error)
  assert.match(failure.message, /sent diagnostics/)
  assert.equal(failure.usbConnectionTimedOut, true)
  assert.ok(Date.now() - began >= 600)
  assert.match(protocol.formatUsbErrorDetails(failure), /no EXS1 answer · .*DIST/)
}
// A Display in normal use ignores the greeting and answers text: name it at once instead of timing out.
{
  const status = "v2-display/0.2.0 DISPLAY barometer=1 paired=1 frame=1 " + "field=1 ".repeat(120) + "\n"
  let output
  const sent = []
  const readable = new ReadableStream({ start(controller) { output = controller } })
  const writable = new WritableStream({ write(bytes) {
    const text = new TextDecoder().decode(bytes)
    if (!text.endsWith("\nSTATUS\n")) return
    sent.push(text)
    output.enqueue(new TextEncoder().encode(status))
  } })
  const display = new protocol.UsbFdrClient({ readable, writable, open: async () => {}, close: async () => {} })
  const began = Date.now()
  const failure = await display.connect().then(() => null, error => error)
  assert.equal(failure.message, protocol.USB_DISPLAY_MESSAGE)
  assert.equal(failure.usbConnectionTimedOut, undefined, "a recognized Display is not retried")
  assert.equal(sent.length, 1)
  assert.ok(Date.now() - began < protocol.USB_CONNECTION_TIMEOUT_MS / 2)
}
// The USB identity readback contains the exact signed command body, including the installation revision.
{
  const stored = Uint8Array.from({ length: 41 }, (_, index) => index)
  const client = new protocol.UsbWifiClient({
    async wifi(request) {
      assert.deepEqual([...request], [1, 12])
      return Uint8Array.of(1, 0x86, 0, ...stored)
    }
  })
  assert.equal((await client.readIdentity()).commandHex, Buffer.from(stored).toString("hex"))
}
console.log("FDR synchronization protocol tests passed")

const datedCatalogue = new Uint8Array(40)
datedCatalogue.set(catalogue)
new DataView(datedCatalogue.buffer).setBigUint64(32, 1792324797500n, true)
assert.equal(protocol.parseImportCatalog(datedCatalogue).startedAtUnixMs, 1792324797500)
assert.equal(protocol.parseImportCatalog(catalogue).startedAtUnixMs, null)
