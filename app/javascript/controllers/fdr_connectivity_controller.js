import { serviceFirmware } from "forge_firmware"
import { FdrImportQueue } from "fdr_import_queue"
import { objectPayload, provisionRecorderName, readResponse, registrationPayload, importReceipt, authenticationHex, authenticationKey, commandSequence, heartbeatPayloads } from "fdr_api"
import { normalizeSillageHeartbeatStatus, describeWifiUpload, normalizeSillageHeartbeatDiagnostics, sillageHeartbeatIdentity, formatSeenAt } from "fdr_heartbeat"
import { Controller } from "@hotwired/stimulus"
import { AircraftConnectionTransport, setAircraftConnection, observeRecorderConnection } from "aircraft_connection"
import { recorderLabel, recorderTechnicalLabel, recorderSystemLabel } from "recorder_identity"
import { PartialFdrFile } from "fdr_partial_file"
import {
  BleUuid,
  BleCapability,
  BleAuthenticationClient,
  BleWifiClient,
  BleRecordingClient,
  USB_CHUNK_SIZE,
  USB_CONNECTION_ATTEMPTS,
  USB_CONNECTION_RETRY_DELAY_MS,
  USB_FDR_PORT_FILTERS,
  UsbCapability,
  UsbErrorCode,
  UsbFdrClient,
  UsbWifiClient,
  UsbMessage,
  formatStorageCapacity,
  formatUsbErrorDetails,
  parseBleDeviceInfo,
  parseBleDiagnostics,
  protocolError,
  parseBleStatus
} from "fdr_sync_protocol"
import { setRecorderSession } from "recorder_session"

const USB_PORT_STORAGE_KEY = "sillage:fdr-usb-port"
const BLE_DEVICE_STORAGE_KEY = "sillage:fdr-ble-device"
const USB_TRANSFER_RECOVERY_ATTEMPTS = 3
// Sillage answers these lookups in well under a second; a stalled request must not freeze the connection.
const SILLAGE_REQUEST_TIMEOUT_MS = 10_000
const USB_TRANSFER_RECOVERY_DELAY_MS = 500
/** @type {Set<number>} */
const USB_TRANSFER_REQUEST_TYPES = new Set([
  UsbMessage.NEXT_FILE,
  UsbMessage.READ_CHUNK,
  UsbMessage.ACK_FILE
])
const WIFI_SYNCHRONIZATION_IN_PROGRESS = new Set([
  "preparing",
  "requesting",
  "uploading",
  "finalizing",
  "verifying"
])
const ConnectionStatus = Object.freeze({
  NOT_CONNECTED: ["Not connected", "disconnected"],
  CONNECTING: ["Connecting", "connecting"],
  CONNECTED: ["Connected", "ready"],
  ERROR: ["Error", "error"]
})


/**
 * Stimulus accessors are installed at runtime.
 * @typedef {Object} StimulusBindings
 * @property {HTMLButtonElement} usbButtonTarget
 * @property {HTMLButtonElement} stopSyncButtonTarget
 * @property {HTMLButtonElement} eraseSdButtonTarget
 * @property {HTMLElement} usbStatusTarget
 * @property {HTMLElement} usbDeviceTarget
 * @property {HTMLElement} usbIdentityDetailTarget
 * @property {HTMLElement} usbDetailTarget
 * @property {HTMLElement} usbTechnicalTarget
 * @property {HTMLElement} usbNoticeTarget
 * @property {HTMLElement} usbNoticeLabelTarget
 * @property {HTMLProgressElement} syncProgressTarget
 * @property {HTMLElement} syncNoticeTarget
 * @property {HTMLElement} syncNoticeLabelTarget
 * @property {HTMLElement} syncDetailTarget
 * @property {HTMLElement} syncTechnicalTarget
 * @property {HTMLButtonElement} bleButtonTarget
 * @property {HTMLElement} bleStatusTarget
 * @property {HTMLElement} bleDeviceTarget
 * @property {HTMLElement} bleIdentityDetailTarget
 * @property {HTMLElement} bleDetailTarget
 * @property {HTMLElement} bleNoticeTarget
 * @property {HTMLElement} bleNoticeLabelTarget
 * @property {HTMLElement} wifiStatusTarget
 * @property {HTMLElement} wifiDeviceTarget
 * @property {HTMLElement} wifiIdentityDetailTarget
 * @property {HTMLElement} wifiAutoLabelTarget
 * @property {HTMLElement} wifiDetailTarget
 * @property {HTMLElement} wifiNoticeTarget
 * @property {HTMLElement} wifiNoticeLabelTarget
 * @property {HTMLElement} recorderStatusTarget
 * @property {HTMLElement} recorderSourceTarget
 * @property {HTMLElement} recorderDeviceTarget
 * @property {boolean} hasRecorderSystemTarget
 * @property {HTMLElement} recorderSystemTarget
 * @property {HTMLElement} recorderEcuTarget
 * @property {HTMLElement} recorderFirmwareGroupTarget
 * @property {HTMLElement} recorderFirmwareTarget
 * @property {HTMLElement} healthTarget
 * @property {HTMLElement} storageTarget
 * @property {HTMLElement} lastSyncTarget
 * @property {HTMLElement} recordingControlTarget
 * @property {HTMLButtonElement} recordingButtonTarget
 * @property {HTMLElement} recordingButtonLabelTarget
 * @property {HTMLElement} recordingResultTarget
 * @property {HTMLButtonElement} debugButtonTarget
 * @property {HTMLElement} debugTarget
 * @property {HTMLElement} recorderToolsHintTarget
 * @property {HTMLElement} recorderAlertTarget
 * @property {HTMLElement} recorderAlertMessageTarget
 * @property {HTMLElement} recorderAlertTechnicalTarget
 * @property {HTMLElement} recorderOnboardingTarget
 * @property {HTMLElement} recorderOnboardingTitleTarget
 * @property {HTMLAnchorElement} wifiLinkTarget
 * @property {HTMLElement} wifiLinkLabelTarget
 * @property {HTMLButtonElement} wifiRegisterButtonTarget
 * @property {HTMLElement} wifiRegisterLabelTarget
 * @property {HTMLElement} wifiRegistrationStatusTarget
 * @property {string} uploadUrlValue
 * @property {string} expectedDeviceIdValue
 * @property {string} registrationUrlValue
 * @property {string} authenticationUrlValue
 * @property {string} recordingCommandUrlValue
 * @property {boolean} hasRecordingCommandUrlValue
 * @property {string} sillageHeartbeatUrlValue
 * @property {boolean} hasSillageHeartbeatUrlValue
 */
const TypedController = /** @type {new (context: import("@hotwired/stimulus").Context) => Controller & StimulusBindings} */ (/** @type {unknown} */ (Controller))

export default class extends TypedController {
  /** @type {UsbFdrClient|null} */
  usbClient = null
  /** @type {symbol|null} */
  usbSession = null
  /** @type {SerialPort|null} */
  usbPort = null
  /** @type {Awaited<ReturnType<UsbFdrClient["connect"]>>|null} */
  usbIdentity = null
  /** @type {ReturnType<typeof parseBleDeviceInfo>|null} */
  bleIdentity = null
  /** @type {ReturnType<typeof sillageHeartbeatIdentity>|null} */
  wifiIdentity = null
  /** @type {ReturnType<typeof sillageHeartbeatIdentity>[]} */
  wifiIdentities = []
  /** @type {import("../types/recorder").Identity|null} */
  registrationIdentity = null
  /** @type {string|null} */
  registrationLookupDeviceId = null
  registrationLookupStartedAt = 0
  registrationLookupPending = false
  connectionGeneration = 0
  /** @type {import("../types/recorder").Recorder|null} */
  registeredRecorder = null
  /** @type {import("../types/recorder").Aircraft|null} */
  registeredAircraft = null
  /** @type {number|undefined} */
  usbPollTimer = undefined
  /** @type {number|undefined} */
  wifiPollTimer = undefined
  /** @type {string|null} */
  usbSynchronization = null
  /** @type {import("../types/recorder").Issue|null} */
  usbRecorderError = null
  /** @type {AbortController|null} */
  usbUploadController = null
  /** @type {string|null} */
  recordingActionError = null
  /** @type {boolean|null} */
  recordingRequestedEnabled = null
  /** @type {boolean|null} */
  recordingEffectiveEnabled = null
  /** @type {number|null} */
  recordingPendingSequence = null
  /** @type {boolean|null} */
  recordingPendingEnabled = null
  /** @type {BluetoothDevice|null} */
  bleDevice = null
  /** @type {BluetoothRemoteGATTServer|null} */
  bleServer = null
  /** @type {Partial<Record<"debug"|"status"|"diagnostics"|"recording",BluetoothRemoteGATTCharacteristic|null>>} */
  bleCharacteristics = {}
  /** @type {{href:string,label:string}} */
  defaultWifiState = {href:"",label:""}
  /** @type {import("../types/recorder").Facts|null} */
  usbFacts = null
  /** @type {import("../types/recorder").Facts|null} */
  bleFacts = null
  /** @type {import("../types/recorder").Facts|null} */
  wifiFacts = null
  initialized = false
  usbBusy = false
  usbAuthenticated = false
  usbAuthenticationConfigured = false
  usbSyncActive = false
  usbSyncInterrupted = false
  usbEraseActive = false
  recordingBusy = false
  bleAuthenticated = false
  wifiRecordingControlSupported = false
  registrationSubmitting = false
  registrationState = "idle"
  registrationRequestToken = 0

  static values = {
    expectedDeviceId: String,
    uploadUrl: String,
    registrationUrl: String,
    authenticationUrl: String,
    recordingCommandUrl: String,
    sillageHeartbeatUrl: String
  }
  static targets = [
    "usbButton", "stopSyncButton", "eraseSdButton", "usbStatus", "usbDevice", "usbDetail", "usbTechnical",
    "usbNotice", "usbNoticeLabel", "syncProgress", "syncNotice", "syncNoticeLabel", "syncDetail", "syncTechnical",
    "bleButton", "bleStatus", "bleDevice", "bleDetail",
    "bleNotice", "bleNoticeLabel", "wifiStatus", "wifiDevice", "wifiAutoLabel", "wifiDetail",
    "wifiNotice", "wifiNoticeLabel", "recorderStatus",
    "recorderSource", "recorderDevice", "recorderSystem", "recorderEcu", "recorderFirmwareGroup", "recorderFirmware", "health", "storage",
    "usbIdentityDetail", "bleIdentityDetail", "wifiIdentityDetail",
    "lastSync", "recordingControl", "recordingButton", "recordingButtonLabel", "recordingResult",
    "debugButton", "debug", "recorderToolsHint", "recorderAlert",
    "recorderAlertMessage", "recorderAlertTechnical", "recorderOnboarding",
    "recorderOnboardingTitle", "wifiLink",
    "wifiLinkLabel", "wifiRegisterButton", "wifiRegisterLabel", "wifiRegistrationStatus"
  ]

  connect() {
    if (this.initialized) { this.updatePageContext(); return }

    this.initialized = true
    setRecorderSession(this)
    this.pageContextChanged = () => this.updatePageContext()
    document.addEventListener("turbo:load", this.pageContextChanged)
    this.updatePageContext()
    this.importQueue = new FdrImportQueue(/** @type {HTMLElement | null} */ (this.element.querySelector("[data-fdr-import-queue]")), () => this.usbUploadController?.abort())
    this.connectionGeneration += 1
    this.usbBusy = false
    this.usbClient = null
    this.usbSession = null
    this.usbAuthenticated = false
    this.usbAuthenticationConfigured = false
    this.usbPort = null
    this.usbPollTimer = undefined
    this.usbIdentity = null
    this.usbFacts = null
    this.usbSynchronization = null
    this.usbRecorderError = null
    this.usbSyncActive = false
    this.usbSyncInterrupted = false
    this.usbUploadController = null
    this.usbEraseActive = false
    this.recordingBusy = false
    this.recordingActionError = null
    this.recordingRequestedEnabled = null
    this.recordingEffectiveEnabled = null
    this.recordingPendingSequence = null
    this.recordingPendingEnabled = null
    this.bleDevice = null
    this.bleServer = null
    this.bleCharacteristics = {}
    this.bleIdentity = null
    this.bleFacts = null
    this.bleAuthenticated = false
    this.wifiIdentity = null
    this.importQueue?.wifi("", null)
    this.wifiIdentities = []
    this.wifiFacts = null
    this.wifiPollTimer = undefined
    this.wifiRecordingControlSupported = false
    this.registrationIdentity = null
    this.registrationLookupDeviceId = null
    this.registrationRequestToken += 1
    this.registrationLookupPending = false
    this.registrationState = "idle"
    this.registrationSubmitting = false
    this.registeredRecorder = null
    this.registeredAircraft = null
    this.defaultWifiState = {
      href: this.wifiLinkTarget.href,
      label: this.wifiLinkLabelTarget.textContent || ""
    }
    this.handleSerialConnect = this.handleSerialConnect.bind(this)
    this.handleSerialDisconnect = this.handleSerialDisconnect.bind(this)
    this.handleBleDisconnect = this.handleBleDisconnect.bind(this)
    navigator.serial?.addEventListener("connect", this.handleSerialConnect)
    navigator.serial?.addEventListener("disconnect", this.handleSerialDisconnect)
    this.autoReconnectUsb()
    this.autoReconnectBle()
    this.startWifiPolling()
    window.dispatchEvent(new Event("recorder:connection-changed"))
  }

  disconnect() {
    // Turbo temporarily detaches permanent elements while replacing the page.
    setTimeout(() => {
      if (this.element.isConnected) return
      this.importQueue?.destroy()
      if (this.pageContextChanged) document.removeEventListener("turbo:load", this.pageContextChanged)
      setRecorderSession(null)
      void this.teardown()
    }, 0)
  }

  updatePageContext() {
    const host = this.element?.closest?.("[data-recorder-session-host]")
    if (!host || !(host instanceof HTMLElement)) return
    this.expectedDeviceIdValue = host.dataset.recorderPageDeviceId || ""
    const connections = this.element.querySelector("[data-forge-connections]")
    if (!this.expectedDeviceIdValue && connections instanceof HTMLDetailsElement) connections.open = true
    const identity = this.usbIdentity || this.bleIdentity
    const mismatch = !!(identity && this.expectedDeviceIdValue && identity.deviceId !== this.expectedDeviceIdValue)
    host.hidden = host.dataset.recorderSessionVisible !== "true"
    this.element.toggleAttribute("hidden", mismatch)
    const notice = host.querySelector("[data-recorder-session-mismatch]")
    if (notice instanceof HTMLElement) notice.hidden = !mismatch
  }

  async teardown() {
    if (!this.initialized) return

    this.initialized = false
    this.connectionGeneration += 1
    this.registrationRequestToken += 1
    setAircraftConnection(AircraftConnectionTransport.USB_C, false)
    setAircraftConnection(AircraftConnectionTransport.BLE, false)
    setAircraftConnection(AircraftConnectionTransport.WIFI, false)
    navigator.serial?.removeEventListener("connect", this.handleSerialConnect)
    navigator.serial?.removeEventListener("disconnect", this.handleSerialDisconnect)
    window.clearInterval(this.usbPollTimer)
    window.clearInterval(this.wifiPollTimer)
    await this.disconnectUsb()
    this.bleDevice?.removeEventListener("gattserverdisconnected", this.handleBleDisconnect)
    this.bleServer?.disconnect()
  }

  async wifiSession() {
    if (this.usbClient && this.usbIdentity) {
      return { client: new UsbWifiClient(this.usbClient), identity: this.usbIdentity, authenticated: this.usbAuthenticated, transport: /** @type {const} */ ("USB-C"), status: await this.usbClient.status() }
    }
    if (this.bleServer?.connected && this.bleIdentity) {
      const service = await this.bleServer.getPrimaryService(BleUuid.service)
      const characteristic = await service.getCharacteristic(BleUuid.wifi)
      const status = await service.getCharacteristic(BleUuid.status)
      return { client: new BleWifiClient(characteristic), identity: this.bleIdentity, authenticated: this.bleAuthenticated, transport: /** @type {const} */ ("BLE"), status: parseBleStatus(await status.readValue()) }
    }
    return null
  }

  async connectUsb() {
    // While a recorder is being identified the button cancels the attempt.
    if (this.usbClient || this.usbBusy) return this.disconnectUsb()
    if (!navigator.serial) return this.showUsbConnectionError("Web Serial is not available in this browser.")
    try {
      const port = await navigator.serial.requestPort({ filters: [...USB_FDR_PORT_FILTERS] })
      this.rememberUsbPort(port)
      await this.synchronizeUsb(port, { chosenByOperator: true })
    } catch (caught) {
      const error = protocolError(caught)
      if (error.name !== "NotFoundError") this.showUsbConnectionError(error)
    }
  }

  async connectBle() {
    if (this.bleServer?.connected) { this.bleServer.disconnect(); return }
    if (!navigator.bluetooth) return this.showBleConnectionError("Web Bluetooth is not available in this browser.")
    try {
      const device = await navigator.bluetooth.requestDevice({
        filters: [{ services: [BleUuid.service] }]
      })
      window.localStorage.setItem(BLE_DEVICE_STORAGE_KEY, device.id)
      await this.openBleDevice(device)
    } catch (caught) {
      const error = protocolError(caught)
      if (error.name !== "NotFoundError") this.showBleConnectionError(error.message)
    }
  }

  async refreshDebug() {
    const characteristic = this.bleCharacteristics.debug
    if (!this.usbClient && !characteristic) return this.showDiagnosticsError("Connect the recorder first.")
    try {
      this.debugTarget.textContent = this.usbClient
        ? await this.usbClient.debug()
        : characteristic ? new TextDecoder().decode(await characteristic.readValue()) : ""
    } catch (caught) {
      const error = protocolError(caught)
      this.showDiagnosticsError(error.message)
    }
  }

  async autoReconnectUsb() {
    if (!navigator.serial || this.usbBusy) return
    try {
      const saved = JSON.parse(window.localStorage.getItem(USB_PORT_STORAGE_KEY) || "null")
      if (!saved) return
      const ports = await navigator.serial.getPorts()
      const port = ports.find((candidate) => samePort(candidate.getInfo(), saved))
      if (port) await this.synchronizeUsb(port)
    } catch (caught) {
      const error = protocolError(caught)
      this.showUsbConnectionError(error)
    }
  }

  /** Where a recorder lives in Forge: its own page once registered, the setup page otherwise.
   * @param {string} deviceId @returns {Promise<string|null>} */
  async recorderPage(deviceId) {
    try {
      const response = await fetch(`${this.registrationUrlValue}?device_id=${encodeURIComponent(deviceId)}`, { credentials: "same-origin", cache: "no-store", headers: { Accept: "application/json" }, signal: AbortSignal.timeout(5000) })
      if (!response.ok) return null
      const payload = await response.json()
      const serial = payload?.registered === true ? payload.recorder?.serial_number : null
      return typeof serial === "string" && serial ? `/forge/fdrs/${encodeURIComponent(serial)}/files` : "/forge?connect=1"
    } catch { return null }
  }

  /** @param {Event & {port?:SerialPort}} event */
  async handleSerialConnect(event) {
    const saved = JSON.parse(window.localStorage.getItem(USB_PORT_STORAGE_KEY) || "null")
    const port = event.port || event.target
    if (saved && port && "getInfo" in port && typeof port.getInfo === "function" && samePort(port.getInfo(), saved)) await this.synchronizeUsb(/** @type {SerialPort} */ (port))
  }

  /** @param {Event & {port?:SerialPort}} event */
  handleSerialDisconnect(event) {
    const port = event.port || event.target
    if (port === this.usbPort) void this.disconnectUsb()
  }

  /** @param {SerialPort} port @param {{skipFileSynchronization?:boolean,transferRecoveryAttempt?:number,chosenByOperator?:boolean}} [options] */
  async synchronizeUsb(port, {
    skipFileSynchronization = false,
    transferRecoveryAttempt = 0,
    chosenByOperator = false
  } = {}) {
    if (this.usbBusy || this.usbClient) return
    const session = Symbol("usb-session")
    let client = new UsbFdrClient(port)
    let recoverTransfer = false
    let nextTransferRecoveryAttempt = transferRecoveryAttempt
    this.usbBusy = true
    this.usbSession = session
    this.usbClient = client
    this.usbPort = port
    this.usbAuthenticated = false
    this.usbAuthenticationConfigured = false
    this.usbIdentity = null
    this.usbFacts = null
    this.usbSynchronization = null
    this.usbRecorderError = null
    this.usbSyncActive = false
    this.usbSyncInterrupted = false
    this.usbEraseActive = false
    this.usbDeviceTarget.textContent = "Opening the USB-C port"
    this.usbButtonTarget.textContent = "Cancel"
    this.syncProgressTarget.hidden = true
    this.syncProgressTarget.value = 0
    this.syncProgressTarget.max = 1
    this.hideUsbConnectionNotice()
    // Nothing is synchronized before the recorder is identified and authenticated.
    if (skipFileSynchronization) this.showSynchronizationNotice("Restoring the authenticated USB-C control session without restarting synchronization")
    else this.hideSynchronizationNotice()
    this.renderRecorderInformation()
    this.setConnectionStatus(this.usbStatusTarget, ConnectionStatus.CONNECTING)
    try {
      const device = await this.connectUsbClient(port, session, client)
      if (!device) return
      if (this.expectedDeviceIdValue && device.deviceId !== this.expectedDeviceIdValue) {
        // The operator plugged in and chose another recorder: take them to its page, where it reconnects by itself.
        const page = chosenByOperator ? await this.recorderPage(device.deviceId) : null
        if (!page) throw new Error("This recorder belongs to another FDR. Open its page in Forge.")
        this.usbClient = null
        this.usbPort = null
        await client.close()
        this.showUsbConnectionNotice("This is another recorder. Opening its page…", { label: "Recorder recognised" })
        window.location.assign(page)
        return
      }
      if (!this.usbClient) return
      client = this.usbClient
      if (!this.usbSessionActive(session, client)) return
      /** @type {{message:string,state:string,label:string}|null} */
      let authenticationNotice = null
      this.usbDeviceTarget.textContent = "Authenticating with Sillage"
      const challenge = await client.usbAuthenticationChallenge()
      this.usbAuthenticationConfigured = challenge.configured
      if (!challenge.configured) {
        authenticationNotice = {
          message: "This recorder is ready to be added and initialized in Sillage.",
          state: "caution",
          label: "Secure onboarding required"
        }
      } else {
        try {
          const proof = await this.requestAuthenticationProof(device.deviceId, challenge.nonce, "usb")
          await client.authenticateUsbSession(proof)
          this.usbAuthenticated = true
        } catch (caught) {
          const error = protocolError(caught)
          authenticationNotice = {
            message: error.message,
            state: "error",
            label: "Sillage authentication"
          }
        }
      }
      this.usbIdentity = device
      this.usbDeviceTarget.textContent = "Checking this recorder in Forge"
      await this.refreshRecorderRegistration()
      if (this.usbAuthenticated && (device.capabilities & UsbCapability.CANONICAL_NAME) && this.registeredRecorder?.identity_provisioning) {
        try {
          await provisionRecorderName(new UsbWifiClient(client), this.registeredRecorder.identity_provisioning, device.deviceId, this.registrationUrlValue)
        } catch (error) {
          if (!this.usbSessionActive(session, client)) return
          this.showUsbConnectionNotice(error instanceof Error ? error.message : String(error), { state: "error", label: "Recorder name" })
        }
      }
      setAircraftConnection(AircraftConnectionTransport.USB_C, true, { deviceId: device.deviceId })
      this.setConnectionStatus(this.usbStatusTarget, ConnectionStatus.CONNECTED)
      this.usbDeviceTarget.textContent = recorderLabel(this.resolvedIdentity(device))
      this.usbButtonTarget.textContent = "Disconnect USB-C"
      if (device.maintenanceOta) {
        if (!this.usbAuthenticated) {
          if (authenticationNotice) this.showUsbConnectionNotice(authenticationNotice.message, authenticationNotice)
          return
        }
        const reboot = await serviceFirmware(client, device.deviceId, this.element.getAttribute("data-ota-heartbeat") || "",
          this.registeredRecorder?.wifi_provisioning_url, message => {
            if (this.usbSynchronization === message) return
            this.usbSynchronization = message
            this.showSynchronizationNotice(message)
            window.dispatchEvent(new Event("forge:firmware-progress"))
          },
          () => this.usbSessionActive(session, client))
        if (reboot && this.usbSessionActive(session, client)) {
          await client.close()
          this.usbClient = null
          window.setTimeout(() => { if (this.initialized && !this.usbClient) void this.autoReconnectUsb() }, 2000)
        }
        return
      }
      await this.refreshUsbControlData()
      if (!this.usbSessionActive(session, client)) return
      this.updateToolsAvailability()
      this.renderRecorderInformation()
      if (this.usbAuthenticated && skipFileSynchronization) {
        this.usbSynchronization = "Interrupted by operator"
        this.updateUsbSynchronization(this.usbSynchronization)
        this.showSynchronizationNotice("Transfer interrupted. The recordings and partial transfer are preserved.", {
          state: "caution",
          label: "Synchronization stopped"
        })
      } else if (this.usbAuthenticated) {
        this.usbSyncActive = true
        this.usbSyncInterrupted = false
        this.updateUsbActions()
        this.showSynchronizationNotice(this.importQueue && (device.capabilities & UsbCapability.IMPORT_QUEUE)
          ? "Reading the recording catalog from the recorder…"
          : "Checking the next sealed recording on the recorder…")
        try {
          const synchronization = await this.synchronizeUsbFiles(client, device)
          if (!this.usbSessionActive(session, client)) return
          this.showSynchronizationNotice(synchronization)
          this.usbSynchronization = synchronization
          this.updateUsbSynchronization(synchronization)
        } catch (caught) {
          const error = protocolError(caught)
          if (!this.usbSessionActive(session, client) || error?.usbConnectionLost) throw error
          if (error?.usbSyncInterrupted) {
            this.usbSynchronization = "Interrupted by operator"
            this.updateUsbSynchronization(this.usbSynchronization)
            this.showSynchronizationNotice("Transfer interrupted. The recordings and partial transfer are preserved.", {
              state: "caution",
              label: "Synchronization stopped"
            })
          } else {
            this.showUsbSyncError(error)
          }
        } finally {
          this.usbSyncActive = false
          this.usbUploadController = null
          this.updateUsbActions()
        }
      } else {
        this.hideSynchronizationNotice()
        if (authenticationNotice) this.showUsbConnectionNotice(authenticationNotice.message, authenticationNotice)
      }
      this.syncProgressTarget.hidden = true
      this.setConnectionStatus(this.usbStatusTarget, ConnectionStatus.CONNECTED)
      this.startUsbPolling()
      this.renderRecorderInformation()
    } catch (caught) {
      const error = protocolError(caught)
      if (!this.usbSessionActive(session, client)) return
      nextTransferRecoveryAttempt = transferRecoveryAttempt + 1
      recoverTransfer = this.initialized
        && !this.usbSyncInterrupted
        && error.usbRequestTimedOut === true
        && error.usbRequestType !== undefined && USB_TRANSFER_REQUEST_TYPES.has(error.usbRequestType)
        && nextTransferRecoveryAttempt <= USB_TRANSFER_RECOVERY_ATTEMPTS
      this.usbClient = null
      this.usbAuthenticated = false
      this.usbPort = null
      await client.close()
      if (recoverTransfer) {
        setAircraftConnection(AircraftConnectionTransport.USB_C, false)
        this.setConnectionStatus(this.usbStatusTarget, ConnectionStatus.NOT_CONNECTED)
        this.showSynchronizationNotice(
          `The USB-C stream paused. Reconnecting automatically and resuming the partial transfer (${nextTransferRecoveryAttempt}/${USB_TRANSFER_RECOVERY_ATTEMPTS})…`,
          { state: "caution", label: "Recovering synchronization" }
        )
      } else {
        this.showUsbConnectionError(error)
      }
    } finally {
      if (this.usbSession === session) {
        this.usbSession = null
        this.usbBusy = false
        this.usbButtonTarget.disabled = false
        this.updateUsbActions()
      }
    }
    if (recoverTransfer) {
      await new Promise((resolve) => window.setTimeout(resolve, USB_TRANSFER_RECOVERY_DELAY_MS))
      if (this.initialized && !this.usbBusy && !this.usbClient) {
        await this.synchronizeUsb(port, {
          transferRecoveryAttempt: nextTransferRecoveryAttempt
        })
      }
    }
  }

  /** @param {string} message */
  updateUsbSynchronization(message) {
    if (this.usbFacts) this.usbFacts.synchronization = message
  }

  /** @param {symbol} session @param {UsbFdrClient} client */
  usbSessionActive(session, client) {
    return this.usbSession === session && this.usbClient === client
  }

  /** @param {SerialPort} port @param {symbol} session @param {UsbFdrClient} initialClient */
  async connectUsbClient(port, session, initialClient) {
    let client = initialClient
    for (let attempt = 1; attempt <= USB_CONNECTION_ATTEMPTS; attempt += 1) {
      try {
        return await client.connect({ attempt, attempts: USB_CONNECTION_ATTEMPTS, onStage: (stage) => {
          if (!this.usbSessionActive(session, client)) return
          this.usbDeviceTarget.textContent = stage === "opening" ? "Opening the USB-C port"
            : attempt > 1 ? `Waiting for the recorder to answer (attempt ${attempt} of ${USB_CONNECTION_ATTEMPTS})` : "Waiting for the recorder to answer"
        } })
      } catch (caught) {
        const error = protocolError(caught)
        const retryable = error?.usbConnectionTimedOut
          && error.usbConnectionStage === "handshake"
          && attempt < USB_CONNECTION_ATTEMPTS
        if (!retryable) throw error

        await client.close()
        if (!this.usbSessionActive(session, client)) return null
        await new Promise((resolve) => window.setTimeout(resolve, USB_CONNECTION_RETRY_DELAY_MS))
        if (!this.usbSessionActive(session, client)) return null
        client = new UsbFdrClient(port)
        this.usbClient = client
      }
    }
    return null
  }

  /** @param {UsbFdrClient} client @param {Awaited<ReturnType<UsbFdrClient["hello"]>>} device */
  async synchronizeUsbFiles(client, device) {
    if (this.importQueue && device.capabilities & UsbCapability.IMPORT_QUEUE) {
      this.importQueue.attach(client, device)
      return this.importQueue.run(client, device, {
        active: () => this.usbClient === client && !this.usbSyncInterrupted,
        upload: (manifest, blob, signal) => this.uploadFile(device, manifest, blob, { signal, priority: manifest.priority }),
        progress: (manifest, offset) => {
          this.syncProgressTarget.hidden = false
          this.syncProgressTarget.max = manifest.sizeBytes || 1
          if (manifest.state === 1) {
            this.syncProgressTarget.removeAttribute("value")
            const detail = `Preparing ${manifest.filename} on the recorder · ${formatBytes(manifest.sizeBytes)}`
            if (this.syncNoticeTarget.hidden || this.syncDetailTarget.textContent !== detail) this.showSynchronizationNotice(detail)
            return
          }
          this.syncProgressTarget.value = offset
          const detail = `${manifest.filename} · ${formatBytes(offset)} / ${formatBytes(manifest.sizeBytes)}`
          if (this.syncNoticeTarget.hidden) this.showSynchronizationNotice(detail)
          else this.syncDetailTarget.textContent = detail
        }
      })
    }
    let synchronizedFiles = 0
    while (true) {
      this.ensureUsbSyncContinues()
      const manifest = await client.nextFile()
      this.ensureUsbSyncContinues()
      if (!manifest) break
      const partial = await PartialFdrFile.open(device.deviceId, manifest)
      try {
        let offset = partial.size
        this.syncProgressTarget.value = offset
        this.syncProgressTarget.max = manifest.sizeBytes
        this.syncProgressTarget.hidden = false
        this.syncDetailTarget.textContent = `${manifest.filename} · ${formatBytes(manifest.sizeBytes)}`
        while (offset < manifest.sizeBytes) {
          this.ensureUsbSyncContinues()
          const chunk = await client.readChunk(
            manifest.fileIndex,
            offset,
            Math.min(USB_CHUNK_SIZE, manifest.sizeBytes - offset)
          )
          this.ensureUsbSyncContinues()
          if (!chunk.length) throw new Error("The recorder returned an empty chunk before end of file.")
          if (this.usbIdentity) observeRecorderConnection("usb-c", this.usbIdentity)
          await partial.append(offset, chunk)
          offset += chunk.length
          this.syncProgressTarget.value = offset
          this.syncProgressTarget.max = manifest.sizeBytes
          this.syncDetailTarget.textContent = `${manifest.filename} · ${formatBytes(offset)} / ${formatBytes(manifest.sizeBytes)}`
        }
        this.ensureUsbSyncContinues()
        const blob = await partial.blob()
        this.ensureUsbSyncContinues()
        const uploadController = new AbortController()
        this.usbUploadController = uploadController
        await this.uploadFile(device, manifest, blob, { signal: uploadController.signal })
        this.usbUploadController = null
        this.ensureUsbSyncContinues()
        await client.acknowledge(manifest.fileIndex, manifest.sha256)
        // Chrome can keep an OPFS removal pending while the uploaded File is
        // still referenced. The verified upload and recorder acknowledgement
        // are already complete, so cleanup must not block the synchronization
        // queue or the live USB-C control session.
        void partial.remove().catch((error) => {
          console.warn(`Could not remove the partial transfer for ${manifest.filename}.`, error)
        })
        synchronizedFiles += 1
      } catch (caught) {
        const error = protocolError(caught)
        this.usbUploadController = null
        await partial.close()
        if (this.usbSyncInterrupted) throw usbSyncInterruptedError()
        throw error
      }
    }
    return synchronizedFiles
      ? `${synchronizedFiles} file${synchronizedFiles === 1 ? "" : "s"} synchronized`
      : "No sealed file waiting"
  }

  async interruptUsbSync() {
    if (this.usbIdentity?.capabilities & UsbCapability.IMPORT_QUEUE) return this.importQueue?.action("pause")
    if (!this.usbSyncActive || this.usbSyncInterrupted) return

    const port = this.usbPort
    this.usbSyncInterrupted = true
    this.usbUploadController?.abort()
    this.stopSyncButtonTarget.disabled = true
    this.stopSyncButtonTarget.textContent = "Stopping…"
    this.showSynchronizationNotice("Closing the transfer and preserving the partial file…", {
      state: "caution",
      label: "Stopping synchronization"
    })
    await this.disconnectUsb()
    if (port) await this.synchronizeUsb(port, { skipFileSynchronization: true })
  }

  ensureUsbSyncContinues() {
    if (this.usbSyncInterrupted) throw usbSyncInterruptedError()
  }

  async eraseSdRecordings() {
    const client = this.usbClient
    if (!client || !this.usbAuthenticated) {
      return this.showSynchronizationNotice("Connect and authenticate the recorder over USB-C first.", {
        state: "error",
        label: "Erase unavailable"
      })
    }
    if (this.usbSyncActive) {
      return this.showSynchronizationNotice("Stop the transfer before erasing recordings.", {
        state: "caution",
        label: "Erase unavailable"
      })
    }
    if (((this.usbIdentity?.capabilities || 0) & UsbCapability.ERASE_RECORDINGS) === 0) {
      return this.showSynchronizationNotice("Update the recorder firmware before erasing recordings from Sillage.", {
        state: "caution",
        label: "Erase unavailable"
      })
    }
    if (!window.confirm("Erase all FDR recordings from this recorder's microSD card? This cannot be undone. Files already synchronized to Sillage and non-FDR files on the card will be preserved.")) return

    window.clearInterval(this.usbPollTimer)
    this.usbPollTimer = undefined
    this.usbEraseActive = true
    this.updateUsbActions()
    this.setConnectionStatus(this.usbStatusTarget, ConnectionStatus.CONNECTED)
    this.showSynchronizationNotice("Closing the active recording and erasing FDR files…", {
      state: "caution",
      label: "Erasing microSD recordings"
    })
    try {
      const result = await client.eraseRecordings()
      if (client !== this.usbClient) return
      this.usbSynchronization = "Recordings erased"
      this.updateUsbSynchronization(this.usbSynchronization)
      await this.refreshUsbControlData()
      this.showSynchronizationNotice(`${result.deletedFiles} recording${result.deletedFiles === 1 ? "" : "s"} erased · ${formatBytes(result.deletedBytes)} freed. Recording resumed in a new file.`, {
        label: "microSD recordings erased"
      })
    } catch (caught) {
      const error = protocolError(caught)
      if (error?.usbConnectionLost) {
        await this.disconnectUsb()
        this.showUsbConnectionError(error)
      } else {
        this.showSynchronizationNotice(error.message, { state: "error", label: "Erase failed" })
      }
    } finally {
      this.usbEraseActive = false
      if (client === this.usbClient) {
        this.setConnectionStatus(this.usbStatusTarget, ConnectionStatus.CONNECTED)
        this.startUsbPolling()
      }
      this.updateUsbActions()
      this.renderRecorderInformation()
    }
  }

  async toggleRecording() {
    const usbAvailable = Boolean(this.usbClient)
      && this.usbAuthenticated
      && ((this.usbIdentity?.capabilities || 0) & UsbCapability.RECORDING_CONTROL) !== 0
    const bleAvailable = Boolean(this.bleCharacteristics.recording)
      && this.bleAuthenticated
      && ((this.bleIdentity?.capabilities || 0) & BleCapability.RECORDING_CONTROL) !== 0
    const wifiAvailable = Boolean(this.wifiIdentity)
      && this.wifiRecordingControlSupported
      && this.hasRecordingCommandUrlValue
    if (!usbAvailable && !bleAvailable && !wifiAvailable) {
      this.recordingResultTarget.textContent = "Recording control unavailable."
      this.recordingResultTarget.hidden = false
      return
    }
    if (!this.recordingIdentitiesMatch()) {
      this.recordingResultTarget.textContent = "Connected transports identify different recorders. Disconnect the unrelated recorder before changing recording mode."
      return
    }
    if (this.recordingRequestedEnabled === null
        || this.usbEraseActive
        || this.recordingBusy
        || this.recordingPendingSequence !== null) return

    this.recordingBusy = true
    this.recordingActionError = null
    this.renderRecordingControl()
    const requestedEnabled = !this.recordingRequestedEnabled
    try {
      if (usbAvailable && this.usbClient) {
        const client = this.usbClient
        const recording = await client.setRecording(requestedEnabled)
        if (client !== this.usbClient) return
        this.applyRecordingState(recording)
        if (this.usbFacts) this.usbFacts.recording = recording.effectiveEnabled
      } else if (bleAvailable && this.bleCharacteristics.recording) {
        const characteristic = this.bleCharacteristics.recording
        const recording = await new BleRecordingClient(characteristic).set(requestedEnabled)
        if (characteristic !== this.bleCharacteristics.recording) return
        this.applyRecordingState(recording)
        if (this.bleFacts) this.bleFacts.recording = recording.effectiveEnabled
      } else {
        const response = await fetch(this.recordingCommandUrlValue, {
          method: "POST",
          cache: "no-store",
          credentials: "same-origin",
          headers: {
            "Accept": "application/json",
            "Content-Type": "application/json",
            "X-CSRF-Token": document.querySelector("meta[name='csrf-token']")?.getAttribute("content") || ""
          },
          body: JSON.stringify({
            device_id: this.wifiIdentity?.deviceId,
            enabled: requestedEnabled
          })
        })
        const payload = await readResponse(response, "Sillage could not send the recording command.")
        this.recordingPendingSequence = commandSequence(payload.sequence)
        this.recordingPendingEnabled = requestedEnabled
      }
    } catch (caught) {
      const error = protocolError(caught)
      this.recordingActionError = error.message
    } finally {
      this.recordingBusy = false
      this.renderRecordingControl()
      this.renderRecorderInformation()
    }
  }

  /** @param {{requestedEnabled:boolean,effectiveEnabled:boolean}} recording */
  applyRecordingState(recording) {
    this.recordingRequestedEnabled = recording.requestedEnabled
    this.recordingEffectiveEnabled = recording.effectiveEnabled
  }

  recordingIdentitiesMatch() {
    const identities = [this.usbIdentity, this.bleIdentity, ...this.wifiIdentities].filter((value) => value != null)
    return new Set(identities.map(({ deviceId }) => deviceId)).size <= 1
  }

  async refreshUsbControlData(client = this.usbClient) {
    if (!client) return
    const status = await client.status()
    const diagnostics = await client.diagnostics()
    const recording = ((this.usbIdentity?.capabilities || 0) & UsbCapability.RECORDING_CONTROL) !== 0
      ? await client.recording()
      : null
    this.renderStatus(status, "usb")
    this.renderDiagnostics(diagnostics, "usb")
    if (recording) {
      this.applyRecordingState(recording)
      if (this.usbFacts) this.usbFacts.recording = recording.effectiveEnabled
    }
    this.renderRecordingControl()
  }

  startUsbPolling() {
    window.clearInterval(this.usbPollTimer)
    const client = this.usbClient
    if (!client) return
    let pollInFlight = false
    this.usbPollTimer = window.setInterval(async () => {
      if (pollInFlight || this.recordingBusy || client !== this.usbClient) return
      pollInFlight = true
      try {
        await this.refreshUsbControlData(client)
        if (!this.usbBusy && !this.usbSyncActive && this.usbAuthenticated && (this.usbIdentity?.capabilities & UsbCapability.IMPORT_QUEUE)) {
          this.usbSyncActive = true
          this.usbSyncInterrupted = false
          try { this.updateUsbSynchronization(await this.synchronizeUsbFiles(client, this.usbIdentity)) }
          finally { this.usbSyncActive = false; this.syncProgressTarget.hidden = true }
        }
      } catch (caught) {
        const error = protocolError(caught)
        if (client !== this.usbClient) return
        await this.disconnectUsb()
        this.showUsbConnectionError(error)
      } finally {
        pollInFlight = false
      }
    }, 2000)
  }

  async disconnectUsb() {
    this.importQueue?.detach()
    window.clearInterval(this.usbPollTimer)
    this.usbPollTimer = undefined
    const client = this.usbClient
    this.usbSyncInterrupted = true
    this.usbUploadController?.abort()
    this.usbClient = null
    this.usbSession = null
    this.registrationSubmitting = false
    this.usbBusy = false
    this.usbAuthenticated = false
    this.usbAuthenticationConfigured = false
    this.usbPort = null
    this.usbIdentity = null
    this.usbFacts = null
    this.usbSynchronization = null
    this.usbRecorderError = null
    this.usbSyncActive = false
    this.usbUploadController = null
    this.usbEraseActive = false
    this.recordingBusy = false
    this.recordingActionError = null
    if (!this.bleIdentity && !this.wifiIdentity) {
      this.recordingRequestedEnabled = null
      this.recordingEffectiveEnabled = null
    }
    this.syncProgressTarget.hidden = true
    this.syncProgressTarget.value = 0
    this.syncProgressTarget.max = 1
    setAircraftConnection(AircraftConnectionTransport.USB_C, false)
    this.usbButtonTarget.textContent = "Connect USB-C"
    this.usbButtonTarget.disabled = false
    this.usbDeviceTarget.textContent = "No recorder selected"
    this.hideUsbConnectionNotice()
    this.hideSynchronizationNotice()
    this.setConnectionStatus(this.usbStatusTarget, ConnectionStatus.NOT_CONNECTED)
    this.refreshRecorderRegistration()
    this.updateToolsAvailability()
    this.renderRecorderInformation()
    await client?.close()
  }

  /** @param {{deviceId: string}} device @param {NonNullable<Awaited<ReturnType<UsbFdrClient["nextFile"]>>>} manifest @param {Blob} blob @param {{signal?: AbortSignal, priority?: boolean}} options */
  async uploadFile(device, manifest, blob, { signal, priority = false } = {}) {
    // The distributed Seat releases its USB session after 60 seconds without
    // an EXS1 request, including time spent uploading and decoding on the server.
    const client = this.usbClient
    const connection = new AbortController()
    const active = signal ? AbortSignal.any([signal, connection.signal]) : connection.signal
    let checking = false
    const keepalive = setInterval(async () => {
      if (!client || checking || active.aborted) return
      checking = true
      try {
        await client.status()
      } catch (error) {
        connection.abort(error)
      } finally {
        checking = false
      }
    }, 10_000)
    try {
      return await this.uploadAndValidateFile(device, manifest, blob, active, priority)
    } finally {
      clearInterval(keepalive)
    }
  }

  /** @param {{deviceId:string}} device @param {NonNullable<Awaited<ReturnType<UsbFdrClient["nextFile"]>>>} manifest
   * @param {Blob} blob @param {AbortSignal} signal @param {boolean} priority */
  async uploadAndValidateFile(device, manifest, blob, signal, priority) {
    const form = new FormData()
    form.append("source_file", blob, manifest.filename)
    form.append("device_id", device.deviceId)
    form.append("filename", manifest.filename)
    form.append("file_index", String(manifest.fileIndex))
    form.append("boot_id", String(manifest.bootId))
    form.append("format_version", String(manifest.formatVersion))
    form.append("size_bytes", String(manifest.sizeBytes))
    form.append("sha256", manifest.sha256)
    form.append("priority", String(priority))
    const response = await fetch(this.uploadUrlValue, {
      method: "POST",
      headers: { "X-CSRF-Token": document.querySelector("meta[name='csrf-token']")?.getAttribute("content") || "" },
      body: form,
      signal
    })
    let payload = importReceipt(await readResponse(response, `Sillage rejected ${manifest.filename}.`))
    while (true) {
      signal.throwIfAborted()
      if (payload.sha256 !== manifest.sha256) throw new Error("Sillage acknowledged a different SHA-256.")
      if (payload.import_status === "imported") return
      if (payload.import_status === "failed") throw new Error(payload.error || "Sillage could not validate this recording.")
      if (!payload.status_url) throw new Error("Sillage did not provide a recording validation URL.")
      const statusUrl = new URL(payload.status_url, window.location.href)
      if (statusUrl.origin !== window.location.origin) throw new Error("Invalid recording validation URL.")
      await new Promise((resolve, reject) => {
        const abort = () => { clearTimeout(timer); reject(new DOMException("Aborted", "AbortError")) }
        const timer = setTimeout(() => { signal?.removeEventListener("abort", abort); resolve(undefined) }, 1000)
        signal?.addEventListener("abort", abort, { once: true })
        if (signal?.aborted) abort()
      })
      const timeout = AbortSignal.timeout(15_000)
      const statusResponse = await fetch(statusUrl, { signal: AbortSignal.any([signal, timeout]) })
      payload = importReceipt(await readResponse(statusResponse, "Recording validation could not be checked."))
    }
  }

  /** @param {SerialPort} port */
  rememberUsbPort(port) {
    const info = port.getInfo()
    window.localStorage.setItem(USB_PORT_STORAGE_KEY, JSON.stringify({
      usbVendorId: info.usbVendorId,
      usbProductId: info.usbProductId
    }))
  }

  async autoReconnectBle() {
    if (!navigator.bluetooth?.getDevices) return
    try {
      const savedId = window.localStorage.getItem(BLE_DEVICE_STORAGE_KEY)
      if (!savedId) return
      const devices = await navigator.bluetooth.getDevices()
      const device = devices.find((candidate) => candidate.id === savedId)
      if (device) await this.openBleDevice(device)
    } catch (caught) {
      const error = protocolError(caught)
      this.showBleConnectionError(error.message)
    }
  }

  /** @param {BluetoothDevice} device */
  async openBleDevice(device) {
    this.bleIdentity = null
    this.bleFacts = null
    this.bleDeviceTarget.textContent = "Identifying recorder"
    this.hideBleNotice()
    this.renderRecorderInformation()
    this.setConnectionStatus(this.bleStatusTarget, ConnectionStatus.NOT_CONNECTED)
    this.bleButtonTarget.disabled = true
    this.bleDevice = device
    device.addEventListener("gattserverdisconnected", this.handleBleDisconnect)
    if (!device.gatt) throw new Error("The recorder has no Bluetooth GATT server")
    this.bleServer = await device.gatt.connect()
    const service = await this.bleServer.getPrimaryService(BleUuid.service)
    const [status, diagnostics, debug, deviceInformation, authenticationCharacteristic, recording] = await Promise.all([
      service.getCharacteristic(BleUuid.status),
      service.getCharacteristic(BleUuid.diagnostics),
      service.getCharacteristic(BleUuid.debug),
      service.getCharacteristic(BleUuid.device),
      service.getCharacteristic(BleUuid.authentication),
      service.getCharacteristic(BleUuid.recording).catch(() => null)
    ])
    this.bleCharacteristics = { status, diagnostics, debug, recording }
    await status.startNotifications()
    status.addEventListener("characteristicvaluechanged", () => this.renderStatus(parseBleStatus(status.value), "ble"))
    const [statusValue, diagnosticsValue, deviceValue] = await Promise.all([
      status.readValue(), diagnostics.readValue(), deviceInformation.readValue()
    ])
    this.bleIdentity = parseBleDeviceInfo(deviceValue)
    if (this.expectedDeviceIdValue && this.bleIdentity.deviceId !== this.expectedDeviceIdValue) throw new Error("This recorder belongs to another FDR. Open its page in Forge.")
    this.bleAuthenticated = false
    try {
      const authentication = new BleAuthenticationClient(authenticationCharacteristic)
      const challenge = await authentication.challenge()
      if (!challenge.configured) {
        this.showBleNotice("Connect this recorder over USB-C once to establish its Sillage authentication key.", {
          state: "caution",
          label: "Sillage registration required"
        })
      } else {
        const proof = await this.requestAuthenticationProof(this.bleIdentity.deviceId, challenge.nonce, "ble")
        await authentication.authenticate(proof)
        this.bleAuthenticated = true
      }
    } catch (caught) {
      const error = protocolError(caught)
      this.showBleNotice(error.message, { state: "error", label: "Sillage authentication" })
    }
    await this.refreshRecorderRegistration()
    if (this.bleAuthenticated && (this.bleIdentity.capabilities & BleCapability.CANONICAL_NAME) && this.registeredRecorder?.identity_provisioning) {
      await provisionRecorderName(new BleWifiClient(await service.getCharacteristic(BleUuid.wifi)), this.registeredRecorder.identity_provisioning, this.bleIdentity.deviceId, this.registrationUrlValue)
    }
    setAircraftConnection(AircraftConnectionTransport.BLE, true, { deviceId: this.bleIdentity.deviceId })
    this.setConnectionStatus(this.bleStatusTarget, ConnectionStatus.CONNECTED)
    this.bleDeviceTarget.textContent = recorderLabel(this.resolvedIdentity(this.bleIdentity))
    if (this.bleAuthenticated) this.hideBleNotice()
    this.setConnectionStatus(this.bleStatusTarget, ConnectionStatus.CONNECTED)
    this.renderStatus(parseBleStatus(statusValue), "ble")
    this.renderDiagnostics(parseBleDiagnostics(diagnosticsValue), "ble")
    if (this.bleAuthenticated
        && recording
        && (this.bleIdentity.capabilities & BleCapability.RECORDING_CONTROL) !== 0) {
      this.applyRecordingState(await new BleRecordingClient(recording).read())
    }
    this.updateToolsAvailability()
    this.renderRecorderInformation()
  }

  handleBleDisconnect() {
    setAircraftConnection(AircraftConnectionTransport.BLE, false)
    this.setConnectionStatus(this.bleStatusTarget, ConnectionStatus.NOT_CONNECTED)
    this.bleDeviceTarget.textContent = "No recorder selected"
    this.showBleNotice("Connection closed. Recorder information is no longer live over BLE.")
    this.bleCharacteristics = {}
    this.bleIdentity = null
    this.bleFacts = null
    this.bleAuthenticated = false
    this.bleDevice = null
    this.bleServer = null
    this.refreshRecorderRegistration()
    this.bleButtonTarget.disabled = false
    this.updateToolsAvailability()
    this.renderRecorderInformation()
  }

  startWifiPolling() {
    window.clearInterval(this.wifiPollTimer)
    void this.refreshSillageHeartbeat()
    this.wifiPollTimer = window.setInterval(() => void this.refreshSillageHeartbeat(), 5000)
  }

  async refreshSillageHeartbeat() {
    if (!this.initialized) return
    const connectionGeneration = this.connectionGeneration
    if (!this.hasSillageHeartbeatUrlValue) {
      this.disconnectSillageHeartbeat("Sillage heartbeat endpoint unavailable")
      return
    }

    try {
      const url = new URL(this.sillageHeartbeatUrlValue, window.location.origin)
      const response = await fetch(url, {
        cache: "no-store",
        credentials: "same-origin",
        headers: { "Accept": "application/json" }
      })
      const payload = await readResponse(response, "Sillage could not read recorder heartbeats.")
      if (!this.initialized || connectionGeneration !== this.connectionGeneration) return

      const heartbeats = heartbeatPayloads(payload).filter(heartbeat => !this.expectedDeviceIdValue || heartbeat.recorder.device_id === this.expectedDeviceIdValue)
      if (heartbeats.length === 0) return this.disconnectSillageHeartbeat("Waiting for signed Sillage heartbeat")
      if (heartbeats.length > 1) return this.renderMultipleSillageHeartbeats(heartbeats)

      this.renderSillageHeartbeat(heartbeats[0])
    } catch (caught) {
      if (!this.initialized || connectionGeneration !== this.connectionGeneration) return
      const error = protocolError(caught)
      this.disconnectSillageHeartbeat("Sillage heartbeat status unavailable", { error: error.message })
    }
  }

  /** @param {import("../types/recorder").Heartbeat} heartbeat */
  renderSillageHeartbeat(heartbeat) {
    const status = normalizeSillageHeartbeatStatus(heartbeat.status)
    this.importQueue?.wifi(heartbeat.recorder.device_id, heartbeat.status?.import_queue)
    this.wifiIdentity = sillageHeartbeatIdentity(heartbeat)
    this.wifiIdentities = [this.wifiIdentity]
    if (this.registeredRecorder?.device_id === this.wifiIdentity.deviceId && this.wifiIdentity.assembly !== undefined) {
      this.registeredRecorder.assembly = this.wifiIdentity.assembly
      this.registeredAircraft = heartbeat.aircraft || null
    }
    this.wifiDeviceTarget.textContent = recorderLabel(this.resolvedIdentity(this.wifiIdentity))
    this.wifiDeviceTarget.removeAttribute("title")
    this.setConnectionStatus(this.wifiStatusTarget, ConnectionStatus.CONNECTED)
    this.setWifiAutomaticDetail(
      `${describeWifiUpload("wifiUpload" in status ? status.wifiUpload : {})} · signed heartbeat ${formatSeenAt(heartbeat.seen_at)}`
    )
    this.hideWifiNotice()
    setAircraftConnection(AircraftConnectionTransport.WIFI, true, {
      deviceId: this.wifiIdentity.deviceId,
      aircraftRegistration: heartbeat.aircraft?.registration
    })
    this.renderStatus(status, "wifi")
    this.wifiRecordingControlSupported = Boolean(status.recordingControl)
    if (status.recordingControl) {
      this.applyRecordingState(status.recordingControl)
      if (this.wifiFacts) this.wifiFacts.recording = status.recordingControl.effectiveEnabled
    }
    const command = heartbeat.recording_command
    if (this.recordingPendingSequence !== null
        && Number(command?.sequence) === this.recordingPendingSequence
        && command && ["acknowledged", "failed", "superseded"].includes(command.status)) {
      if (command.status !== "acknowledged") {
        this.recordingActionError = "The recorder could not apply the persistent recording choice. Try again."
      }
      this.recordingPendingSequence = null
      this.recordingPendingEnabled = null
    }
    this.renderDiagnostics(normalizeSillageHeartbeatDiagnostics(heartbeat.status?.diagnostics), "wifi")
    this.refreshRecorderRegistration()
    this.updateToolsAvailability()
    this.renderRecorderInformation()
  }

  /** @param {import("../types/recorder").Heartbeat[]} heartbeats */
  renderMultipleSillageHeartbeats(heartbeats) {
    this.wifiIdentities = heartbeats.map(sillageHeartbeatIdentity)
    this.wifiIdentity = null
    this.importQueue?.wifi("", null)
    this.wifiFacts = null
    this.wifiRecordingControlSupported = false
    this.renderWifiSynchronizationProgress()
    const deviceIds = this.wifiIdentities.map(({ deviceId }) => deviceId)
    const deviceList = deviceIds.map(deviceId => recorderTechnicalLabel({deviceId})).join(" · ")
    this.wifiDeviceTarget.textContent = deviceList
    this.wifiDeviceTarget.title = deviceList
    this.setConnectionStatus(this.wifiStatusTarget, ConnectionStatus.CONNECTED)
    this.setWifiAutomaticDetail(`${deviceIds.length} signed Sillage heartbeats: ${deviceIds.join(", ")}`)
    this.hideWifiNotice()
    setAircraftConnection(AircraftConnectionTransport.WIFI, true, { deviceIds })
    this.refreshRecorderRegistration()
    this.updateToolsAvailability()
    this.renderRecorderInformation()
  }

  /** @param {string} detail @param {{error?:string|null}} [options] */
  disconnectSillageHeartbeat(detail, { error = null } = {}) {
    setAircraftConnection(AircraftConnectionTransport.WIFI, false)
    this.wifiIdentity = null
    this.importQueue?.wifi("", null)
    this.wifiIdentities = []
    this.wifiFacts = null
    this.wifiRecordingControlSupported = false
    this.renderWifiSynchronizationProgress()
    this.wifiDeviceTarget.textContent = "No recorder detected"
    this.wifiDeviceTarget.removeAttribute("title")
    this.setConnectionStatus(
      this.wifiStatusTarget,
      error ? ConnectionStatus.ERROR : ConnectionStatus.NOT_CONNECTED
    )
    this.setWifiAutomaticDetail(error || detail)
    if (error) {
      this.showWifiNotice(error, { state: "error", label: "Connection status" })
    } else {
      this.hideWifiNotice()
    }
    this.refreshRecorderRegistration()
    this.updateToolsAvailability()
    this.renderRecorderInformation()
  }

  /** @param {ReturnType<typeof normalizeSillageHeartbeatStatus>|ReturnType<typeof parseBleStatus>} status @param {"usb"|"ble"|"wifi"} transport */
  renderStatus(status, transport) {
    const observedIdentity = transport === "usb" ? this.usbIdentity : transport === "ble" ? this.bleIdentity : null
    if (observedIdentity) observeRecorderConnection(transport === "usb" ? "usb-c" : "ble", observedIdentity)
    const storageReady = (status.stateFlags & 0x02) !== 0
    const facts = {
      recording: (status.stateFlags & 0x01) !== 0,
      health: describeAlerts(status.alertFlags),
      storage: storageReady
        ? formatStorageCapacity(status.storageFreeMiB, status.storageTotalMiB)
        : "microSD unavailable",
      synchronization: status.lastSyncedFileIndex
        ? `Last file FDR${String(status.lastSyncedFileIndex).padStart(6, "0")}.BIN`
        : "No synchronized file",
      issue: storageReady ? null : {
        message: "The recorder microSD is unavailable. Check that the card and reader are connected, then try again.",
        technical: ""
      }
    }
    if (transport === "usb") {
      if (this.usbSynchronization) facts.synchronization = this.usbSynchronization
      this.usbFacts = facts
      if (!this.usbBusy) {
        this.setConnectionStatus(this.usbStatusTarget, ConnectionStatus.CONNECTED)
      }
    } else if (transport === "ble") {
      this.bleFacts = facts
      this.setConnectionStatus(this.bleStatusTarget, ConnectionStatus.CONNECTED)
    } else {
      facts.synchronization = describeWifiUpload("wifiUpload" in status ? status.wifiUpload : {})
      this.wifiFacts = facts
      this.renderWifiSynchronizationProgress("wifiUpload" in status ? status.wifiUpload : {})
      this.setConnectionStatus(this.wifiStatusTarget, ConnectionStatus.CONNECTED)
    }
    this.renderRecorderInformation()
  }

  /** @param {Partial<ReturnType<typeof normalizeSillageHeartbeatStatus>["wifiUpload"]>} [upload] */
  renderWifiSynchronizationProgress(upload = {}) {
    if (this.usbSyncActive) return

    const state = String(upload.state || "")
    if (!WIFI_SYNCHRONIZATION_IN_PROGRESS.has(state)) {
      this.syncProgressTarget.hidden = true
      this.syncProgressTarget.value = 0
      this.syncProgressTarget.max = 1
      return
    }

    const size = Math.max(0, Number(upload.sizeBytes) || 0)
    const offset = Math.max(0, Number(upload.offset) || 0)
    this.syncProgressTarget.hidden = false
    this.syncProgressTarget.max = size || 1
    if (state === "uploading" && size > 0) {
      this.syncProgressTarget.value = Math.min(offset, size)
    } else {
      this.syncProgressTarget.removeAttribute("value")
    }
  }

  /** @param {Record<string,number>} diagnostics @param {"usb"|"ble"|"wifi"} transport */
  renderDiagnostics(diagnostics, transport) {
    const facts = transport === "usb" ? this.usbFacts : transport === "ble" ? this.bleFacts : this.wifiFacts
    const total = Object.values(diagnostics).reduce((sum, value) => sum + value, 0)
    if (total > 0 && facts?.health === "Nominal") {
      facts.health = `${total} recorded diagnostic event${total === 1 ? "" : "s"}`
      this.renderRecorderInformation()
    }
  }

  renderRecordingControl() {
    const usbSupported = ((this.usbIdentity?.capabilities || 0) & UsbCapability.RECORDING_CONTROL) !== 0
    const usbAvailable = Boolean(this.usbClient) && this.usbAuthenticated && usbSupported
    const bleSupported = ((this.bleIdentity?.capabilities || 0) & BleCapability.RECORDING_CONTROL) !== 0
    const bleAvailable = Boolean(this.bleCharacteristics.recording) && this.bleAuthenticated && bleSupported
    const wifiAvailable = Boolean(this.wifiIdentity)
      && this.wifiRecordingControlSupported
      && this.hasRecordingCommandUrlValue
    const available = usbAvailable || bleAvailable || wifiAvailable
    const identitiesMatch = this.recordingIdentitiesMatch()
    const disabled = !available
      || !identitiesMatch
      || this.usbEraseActive
      || this.recordingBusy
      || this.recordingPendingSequence !== null
      || this.recordingRequestedEnabled === null
    const requestedOn = this.recordingRequestedEnabled === true
    this.recordingButtonTarget.disabled = disabled
    this.recordingButtonTarget.setAttribute("aria-checked", requestedOn ? "true" : "false")
    this.recordingButtonLabelTarget.textContent = this.recordingBusy
      ? "Saving…"
      : this.recordingPendingSequence !== null
        ? "Pending…"
        : this.recordingRequestedEnabled === null
          ? "Unavailable"
          : requestedOn ? "On" : "Off"
    const actionLabel = this.recordingBusy
      ? "Saving recording mode"
      : this.recordingPendingSequence !== null
        ? "Waiting for the recorder to confirm recording mode"
        : this.recordingRequestedEnabled === null
          ? "Recording mode unavailable"
          : requestedOn ? "Turn recording off" : "Turn recording on"
    this.recordingButtonTarget.setAttribute("aria-label", actionLabel)
    this.recordingButtonTarget.title = actionLabel
    this.recordingControlTarget.dataset.state = this.recordingActionError || !identitiesMatch
      ? "error"
      : this.recordingBusy || this.recordingPendingSequence !== null
        ? "pending"
        : this.recordingRequestedEnabled === null || !available
          ? "unavailable"
          : requestedOn && this.recordingEffectiveEnabled === false
            ? "paused"
            : requestedOn ? "on" : "off"

    let result = ""
    let resultState = "status"
    if (this.recordingActionError) {
      result = this.recordingActionError
      resultState = "error"
    } else if (!identitiesMatch) {
      result = "Different recorders are connected."
      resultState = "error"
    } else if (this.recordingPendingSequence !== null) {
      result = "Waiting for recorder confirmation…"
    } else if (requestedOn && this.recordingEffectiveEnabled === false) {
      result = "Paused while USB-C is connected."
    }
    this.recordingResultTarget.textContent = result
    this.recordingResultTarget.dataset.state = resultState
    this.recordingResultTarget.hidden = !result
  }

  /** @param {import("fdr_sync_protocol").FdrProtocolError} error */
  showUsbSyncError(error) {
    const storageUnavailable = error?.recorderCode === UsbErrorCode.STORAGE_ERROR
    const technicalDetails = formatUsbErrorDetails(error instanceof Error ? error : new Error(String(error)))
    const recorderError = Number.isInteger(error?.recorderCode)
    const message = error instanceof Error ? error.message : String(error)
    this.syncProgressTarget.hidden = true
    if (recorderError) {
      this.usbRecorderError = { message, technical: technicalDetails }
      this.hideSynchronizationNotice()
    } else {
      this.showSynchronizationNotice(message, {
        state: "error",
        label: "Synchronization error",
        technical: technicalDetails
      })
    }
    if (this.usbIdentity && this.usbFacts) {
      this.usbFacts.health = "Attention required"
      if (storageUnavailable) this.usbFacts.storage = "microSD unavailable"
      this.usbSynchronization = "Interrupted"
      this.updateUsbSynchronization(this.usbSynchronization)
    }
    this.renderRecorderInformation()
  }

  /** @param {unknown} error */
  showUsbConnectionError(error) {
    setAircraftConnection(AircraftConnectionTransport.USB_C, false)
    this.usbRecorderError = null
    this.setConnectionStatus(this.usbStatusTarget, ConnectionStatus.ERROR)
    this.syncProgressTarget.hidden = true
    this.hideSynchronizationNotice()
    const technicalDetails = formatUsbErrorDetails(error instanceof Error ? error : new Error(String(error)))
    this.showUsbConnectionNotice(error instanceof Error ? error.message : String(error), {
      state: "error",
      label: "Connection error",
      technical: technicalDetails
    })
    this.usbIdentity = null
    this.usbFacts = null
    this.refreshRecorderRegistration()
    this.usbDeviceTarget.textContent = "No recorder selected"
    this.usbButtonTarget.textContent = "Connect USB-C"
    this.updateToolsAvailability()
    this.renderRecorderInformation()
  }

  /** @param {string} message */
  showBleConnectionError(message) {
    setAircraftConnection(AircraftConnectionTransport.BLE, false)
    this.setConnectionStatus(this.bleStatusTarget, ConnectionStatus.ERROR)
    this.showBleNotice(message, { state: "error", label: "Connection error" })
    this.bleDeviceTarget.textContent = "No recorder selected"
    this.bleIdentity = null
    this.bleFacts = null
    this.refreshRecorderRegistration()
    this.bleButtonTarget.disabled = false
    this.updateToolsAvailability()
    this.renderRecorderInformation()
  }

  /** @param {string} message */
  showDiagnosticsError(message) {
    this.debugTarget.textContent = `Unable to load the engineering log: ${message}`
  }

  /** @param {string} message @param {{state?:string,label?:string,technical?:string}} [options] */
  showUsbConnectionNotice(message, { state = "status", label = "Connection status", technical = "" } = {}) {
    this.usbNoticeTarget.dataset.state = state
    this.usbNoticeTarget.setAttribute("role", state === "error" ? "alert" : "status")
    this.usbNoticeLabelTarget.textContent = label
    this.usbDetailTarget.textContent = message
    this.usbDetailTarget.hidden = !message
    this.usbTechnicalTarget.textContent = technical
    this.usbTechnicalTarget.hidden = !technical
    this.usbNoticeTarget.hidden = !message && !technical
  }

  hideUsbConnectionNotice() {
    this.showUsbConnectionNotice("")
  }

  /** @param {string} message @param {{state?:string,label?:string,technical?:string}} [options] */
  showSynchronizationNotice(message, { state = "status", label = "Synchronization", technical = "" } = {}) {
    this.syncNoticeTarget.dataset.state = state
    this.syncNoticeTarget.setAttribute("role", state === "error" ? "alert" : "status")
    this.syncNoticeLabelTarget.textContent = label
    this.syncDetailTarget.textContent = message
    this.syncDetailTarget.hidden = !message
    this.syncTechnicalTarget.textContent = technical
    this.syncTechnicalTarget.hidden = !technical
    this.syncNoticeTarget.hidden = !message && !technical
  }

  hideSynchronizationNotice() {
    this.showSynchronizationNotice("")
  }

  /** @param {string} message @param {{state?:string,label?:string}} [options] */
  showBleNotice(message, { state = "status", label = "Connection status" } = {}) {
    this.bleNoticeTarget.dataset.state = state
    this.bleNoticeTarget.setAttribute("role", state === "error" ? "alert" : "status")
    this.bleNoticeLabelTarget.textContent = label
    this.bleDetailTarget.textContent = message
    this.bleDetailTarget.hidden = !message
    this.bleNoticeTarget.hidden = !message
  }

  hideBleNotice() {
    this.showBleNotice("")
  }

  /** @param {string} message @param {{state?:string,label?:string}} [options] */
  showWifiNotice(message, { state = "status", label = "Automatic connection" } = {}) {
    this.wifiNoticeTarget.dataset.state = state
    this.wifiNoticeTarget.setAttribute("role", state === "error" ? "alert" : "status")
    this.wifiNoticeLabelTarget.textContent = label
    this.wifiDetailTarget.textContent = message
    this.wifiDetailTarget.hidden = !message
    this.wifiNoticeTarget.hidden = !message
  }

  hideWifiNotice() {
    this.showWifiNotice("")
  }

  /** @param {string} detail */
  setWifiAutomaticDetail(detail) {
    this.wifiAutoLabelTarget.title = detail
    this.wifiAutoLabelTarget.setAttribute("aria-label", `Automatic Wi-Fi connection: ${detail}`)
  }

  updateToolsAvailability() {
    const usb = Boolean(this.usbClient) && this.usbAuthenticated
    const ble = Boolean(this.bleCharacteristics.debug) && this.bleAuthenticated
    const localToolsAvailable = usb || ble
    this.debugButtonTarget.disabled = !localToolsAvailable
    this.recorderToolsHintTarget.textContent = localToolsAvailable
      ? `Available over ${usb ? "USB-C" : "Bluetooth"}`
      : "USB-C or Bluetooth required"
    this.renderRecordingControl()
    this.updateUsbActions()
  }

  updateUsbActions() {
    const authenticated = Boolean(this.usbClient) && this.usbAuthenticated
    const canErase = authenticated
      && ((this.usbIdentity?.capabilities || 0) & UsbCapability.ERASE_RECORDINGS) !== 0
    this.stopSyncButtonTarget.hidden = !this.usbSyncActive
    this.stopSyncButtonTarget.disabled = !this.usbSyncActive || this.usbSyncInterrupted
    this.stopSyncButtonTarget.textContent = this.usbSyncInterrupted ? "Stopping…" : "Stop transfer"
    this.eraseSdButtonTarget.hidden = !canErase || this.usbSyncActive
    this.eraseSdButtonTarget.disabled = !canErase || this.usbEraseActive
    this.eraseSdButtonTarget.textContent = this.usbEraseActive ? "Erasing…" : "Erase recordings"
    this.renderRecordingControl()
  }

  /** @param {string} deviceId @param {string} nonce @param {"usb"|"ble"} transport */
  async requestAuthenticationProof(deviceId, nonce, transport) {
    const response = await fetch(this.authenticationUrlValue, {
      method: "POST",
      cache: "no-store",
      credentials: "same-origin",
      headers: {
        "Accept": "application/json",
        "Content-Type": "application/json",
        "X-CSRF-Token": document.querySelector("meta[name='csrf-token']")?.getAttribute("content") || ""
      },
      body: JSON.stringify({ device_id: deviceId, nonce, transport }),
      signal: AbortSignal.timeout(SILLAGE_REQUEST_TIMEOUT_MS)
    })
    const payload = await readResponse(response, `Sillage could not authenticate this ${transport.toUpperCase()} session.`)
    return authenticationHex(payload.proof)
  }

  /** @param {HTMLElement} target @param {string} label @param {string} state */
  setTransportStatus(target, label, state) {
    target.textContent = label
    target.dataset.state = state
  }

  /** @param {HTMLElement} target @param {string[]} status */
  setConnectionStatus(target, [label, state]) {
    this.setTransportStatus(target, label, state)
  }

  async refreshRecorderRegistration() {
    if (!this.initialized || this.registrationSubmitting) return
    const usb = this.usbIdentity
    const ble = this.bleIdentity
    const identities = [usb, ble, ...this.wifiIdentities].filter((value) => value != null)
    if (new Set(identities.map((identity) => identity.deviceId)).size > 1) {
      this.registrationRequestToken += 1
      this.registrationLookupDeviceId = null
      this.registrationLookupPending = false
      this.registrationIdentity = null
      this.registeredRecorder = null
      this.registeredAircraft = null
      this.registrationState = "mismatch"
      this.wifiLinkTarget.hidden = true
      this.recorderOnboardingTarget.hidden = true
      this.setWifiRegistrationStatus("Multiple recorders detected", "error")
      return
    }

    const identity = usb || ble || this.wifiIdentity
    if (!identity) return this.resetWifiRegistration()

    const sameDevice = this.registrationIdentity?.deviceId === identity.deviceId
    this.registrationIdentity = {
      ...(sameDevice ? this.registrationIdentity : {}),
      ...identity,
      model: identity.model || (sameDevice ? this.registrationIdentity?.model : undefined)
    }
    if (this.registrationLookupDeviceId === identity.deviceId &&
        (this.registrationLookupPending || Date.now() - this.registrationLookupStartedAt < 5000)) return

    if (this.registeredRecorder?.device_id !== identity.deviceId) {
      this.registeredRecorder = null
      this.registeredAircraft = null
      this.registrationState = "idle"
    }

    this.registrationLookupDeviceId = identity.deviceId
    this.registrationLookupStartedAt = Date.now()
    this.registrationLookupPending = true
    const requestToken = ++this.registrationRequestToken
    if (!sameDevice) {
      this.wifiLinkTarget.hidden = true
      this.recorderOnboardingTarget.hidden = true
      this.setWifiRegistrationStatus("")
    }

    try {
      const url = new URL(this.registrationUrlValue, window.location.origin)
      url.searchParams.set("device_id", identity.deviceId)
      const response = await fetch(url, {
        cache: "no-store",
        credentials: "same-origin",
        headers: { "Accept": "application/json" },
        signal: AbortSignal.timeout(SILLAGE_REQUEST_TIMEOUT_MS)
      })
      const payload = registrationPayload(await readResponse(response, "Sillage could not check this recorder in Forge."))
      if (requestToken !== this.registrationRequestToken) return

      if (payload.recorder) {
        if (payload.recorder.device_id !== identity.deviceId) throw new Error("Sillage returned a different recorder identity.")
        if (this.usbAuthenticated && !payload.recorder.initialization_confirmed) {
          try {
            await this.confirmRecorderInitialization(payload.recorder, identity)
            payload.recorder.initialization_confirmed = true
          } catch (_) {}
        }
        if (requestToken !== this.registrationRequestToken) return
        this.renderRegisteredRecorder(payload.recorder, payload.aircraft)
      } else {
        this.renderUnregisteredRecorder(identity)
      }
    } catch (caught) {
      const error = protocolError(caught)
      if (requestToken !== this.registrationRequestToken) return
      this.wifiLinkTarget.hidden = true
      this.recorderOnboardingTarget.hidden = true
      this.registrationState = "error"
      this.setWifiRegistrationStatus(error.message, "error")
      this.renderRecorderInformation()
    } finally {
      if (requestToken === this.registrationRequestToken) this.registrationLookupPending = false
    }
  }

  async onboardRecorder() {
    const identity = this.registrationIdentity
    if (!identity || this.registrationSubmitting) return
    if (!this.canOnboardRecorder(identity)) {
      this.setWifiRegistrationStatus(this.onboardingBlockedMessage(identity), "error")
      return
    }

    const restoreAccess = Boolean(this.registeredRecorder?.initialization_confirmed) && !this.usbAuthenticationConfigured
    if (restoreAccess && this.registeredRecorder && !window.confirm(
      `Restore access to ${recorderLabel(this.registeredRecorder)} (${identity.deviceId})? Keep this recorder connected over USB-C. Its existing key will be reinstalled. Its assembly assignment, flights and recordings will be preserved.`
    )) return

    const client = this.usbClient
    const session = this.usbSession
    this.registrationSubmitting = true
    this.wifiRegisterButtonTarget.disabled = true
    window.clearInterval(this.usbPollTimer)
    this.usbPollTimer = undefined
    let recorder = this.registeredRecorder
    let aircraft = this.registeredAircraft
    try {
      if (!recorder) {
        this.wifiRegisterLabelTarget.textContent = "Adding to Forge…"
        this.setWifiRegistrationStatus("Registering the FDR in Forge…")
        const registration = await this.createRecorderRegistration(identity)
        recorder = registration.recorder
        aircraft = registration.aircraft
        this.registeredRecorder = recorder
        this.registeredAircraft = aircraft
      }

      this.assertRecorderUsbSession(client, session, identity.deviceId)
      this.wifiRegisterLabelTarget.textContent = restoreAccess ? "Restoring access…" : (this.usbAuthenticationConfigured ? "Authenticating…" : "Installing key…")
      this.setWifiRegistrationStatus(
        restoreAccess
          ? "Restoring this recorder's existing Sillage key over USB-C…"
          : this.usbAuthenticationConfigured
          ? "Verifying this recorder with its Sillage key…"
          : "Installing the recorder-specific Sillage key over USB-C…"
      )
      const restorationToken = await this.establishRecorderAuthentication(recorder, identity, restoreAccess)
      this.assertRecorderUsbSession(client, session, identity.deviceId)
      this.usbAuthenticated = true
      await this.confirmRecorderInitialization(recorder, identity, restorationToken)
      this.assertRecorderUsbSession(client, session, identity.deviceId)
      recorder.initialization_confirmed = true
      this.renderRegisteredRecorder(recorder, aircraft)
      if (client?.maintenanceOta && this.usbPort) {
        const port = this.usbPort
        await this.disconnectUsb()
        await this.synchronizeUsb(port)
        return
      }
      if (restoreAccess) {
        this.updateToolsAvailability()
        this.startUsbPolling()
        this.showSynchronizationNotice(restorationToken ? "The existing key was restored and USB-C authentication succeeded." : "USB-C authentication succeeded with the recorder's existing key.", {
          state: "status", label: restorationToken ? "Recorder access restored" : "Recorder authenticated"
        })
        return
      }
      await this.disconnectUsb()
      window.location.assign(recorder.connectivity_url)
    } catch (caught) {
      if (client !== this.usbClient || session !== this.usbSession) return
      const error = protocolError(caught)
      this.registrationSubmitting = false
      if (recorder) this.renderRecorderInitializationRequired(recorder, aircraft, error.message)
      else this.renderUnregisteredRecorder(identity, error.message)
      if (this.usbClient && !this.usbClient.maintenanceOta) this.startUsbPolling()
    }
  }

  /** @param {import("../types/recorder").Identity} identity */
  async createRecorderRegistration(identity) {
    const response = await fetch(this.registrationUrlValue, {
      method: "POST",
      cache: "no-store",
      credentials: "same-origin",
      headers: {
        "Accept": "application/json",
        "Content-Type": "application/json",
        "X-CSRF-Token": document.querySelector("meta[name='csrf-token']")?.getAttribute("content") || ""
      },
      body: JSON.stringify({
        device_id: identity.deviceId,
        model: identity.model,
        firmware: identity.firmware,
        mavlink_system_id: identity.mavlinkSystemId,
        mavlink_component_id: identity.mavlinkComponentId
      })
    })
    const payload = registrationPayload(await readResponse(response, "Sillage could not add this recorder to Forge."))
    if (!payload.recorder) throw new Error("Sillage did not register the recorder.")
    return {recorder: payload.recorder, aircraft: payload.aircraft}
  }

  /** @param {UsbFdrClient|null} client @param {symbol|null} session @param {string} deviceId */
  assertRecorderUsbSession(client, session, deviceId) {
    if (!client || client !== this.usbClient || session !== this.usbSession || this.usbIdentity?.deviceId !== deviceId) {
      throw new Error("The USB-C connection changed. Reconnect the recorder and try again.")
    }
    if (!this.recordingIdentitiesMatch()) throw new Error("Disconnect the unrelated recorder before restoring access.")
  }

  /** @param {import("../types/recorder").Recorder} recorder @param {import("../types/recorder").Identity} identity @param {boolean} [restoreAccess] */
  async establishRecorderAuthentication(recorder, identity, restoreAccess = false) {
    const client = this.usbClient
    const session = this.usbSession
    this.assertRecorderUsbSession(client, session, identity.deviceId)
    if (!client) throw new Error("Connect this recorder over USB-C first.")
    let restorationToken = null
    let challenge = await client.usbAuthenticationChallenge()
    this.assertRecorderUsbSession(client, session, identity.deviceId)
    this.usbAuthenticationConfigured = challenge.configured

    if (!challenge.configured) {
      if (recorder.initialization_confirmed && !restoreAccess) {
        throw new Error("This recorder has lost its key. Confirm Restore recorder access to continue.")
      }
      const url = restoreAccess ? recorder.access_restoration_url : recorder.initialization_url
      if (!url) throw new Error("Reload Sillage to enable recorder access restoration.")
      const response = await fetch(url, {
        method: "POST",
        cache: "no-store",
        credentials: "same-origin",
        headers: {
          "Accept": "application/json",
          "Content-Type": "application/json",
          "X-CSRF-Token": document.querySelector("meta[name='csrf-token']")?.getAttribute("content") || ""
        },
        body: JSON.stringify({ device_id: identity.deviceId,
          ...(restoreAccess ? { confirmed: true, transport: "usb", key_configured: false } : {}) })
      })
      const payload = await readResponse(response, "Sillage could not prepare this recorder's authentication key.")
      this.assertRecorderUsbSession(client, session, identity.deviceId)
      if (restoreAccess) {
        if (payload.device_id !== identity.deviceId || typeof payload.restoration_token !== "string" || !payload.restoration_token) {
          throw new Error("Sillage returned an invalid access restoration response.")
        }
        restorationToken = payload.restoration_token
      }
      await client.installAuthenticationKey(authenticationKey(objectPayload(payload.authentication).key))
      this.assertRecorderUsbSession(client, session, identity.deviceId)
      this.usbAuthenticationConfigured = true
      challenge = await client.usbAuthenticationChallenge()
      this.assertRecorderUsbSession(client, session, identity.deviceId)
      this.usbAuthenticationConfigured = challenge.configured
    }

    if (!challenge.configured) throw new Error("The recorder did not retain its Sillage authentication key.")
    const proof = await this.requestAuthenticationProof(identity.deviceId, challenge.nonce, "usb")
    this.assertRecorderUsbSession(client, session, identity.deviceId)
    await client.authenticateUsbSession(proof)
    this.assertRecorderUsbSession(client, session, identity.deviceId)
    return restorationToken
  }

  /** @param {import("../types/recorder").Recorder} recorder @param {import("../types/recorder").Identity} identity @param {string|null} [restorationToken] */
  async confirmRecorderInitialization(recorder, identity, restorationToken = null) {
    const url = restorationToken ? recorder.access_restoration_url : recorder.initialization_url
    if (!url) throw new Error("Sillage could not confirm recorder access restoration.")
    const response = await fetch(url, {
      method: "PATCH",
      cache: "no-store",
      credentials: "same-origin",
      headers: {
        "Accept": "application/json",
        "Content-Type": "application/json",
        "X-CSRF-Token": document.querySelector("meta[name='csrf-token']")?.getAttribute("content") || ""
      },
      body: JSON.stringify({ device_id: identity.deviceId,
        ...(restorationToken ? { restoration_token: restorationToken } : {}) })
    })
    const payload = await readResponse(response, "Sillage could not confirm recorder initialization.")
  }

  canOnboardRecorder(identity = this.registrationIdentity) {
    const usbConnected = Boolean(this.usbClient) && this.usbIdentity?.deviceId === identity?.deviceId
    if (!usbConnected || !this.recordingIdentitiesMatch()) return false
    return this.registrationState !== "unregistered" || !this.usbAuthenticationConfigured
  }

  onboardingBlockedMessage(identity = this.registrationIdentity) {
    if (!this.usbClient || this.usbIdentity?.deviceId !== identity?.deviceId) {
      return "Connect this recorder over USB-C to initialize it securely."
    }
    if (!this.recordingIdentitiesMatch()) {
      return "Disconnect the unrelated recorder before restoring access."
    }
    if (this.registrationState === "unregistered" && this.usbAuthenticationConfigured) {
      return "This recorder already contains another Sillage key. Factory-reset it before adding it here."
    }
    return "Recorder initialization is not available."
  }

  /** @param {import("../types/recorder").Recorder} recorder @param {import("../types/recorder").Aircraft|null} [aircraft] */
  renderRegisteredRecorder(recorder, aircraft = null) {
    this.registeredRecorder = recorder
    this.registeredAircraft = aircraft
    if (this.usbIdentity?.deviceId === recorder.device_id && !this.usbAuthenticated) {
      this.renderRecorderInitializationRequired(recorder, aircraft)
      return
    }

    this.registrationState = "registered"
    this.registrationSubmitting = false
    this.updateResolvedConnections(recorder.device_id, aircraft)
    this.wifiLinkTarget.href = recorder.connectivity_url
    this.setWifiLinkLabel(`Open ${recorderLabel(recorder)}`)
    this.wifiLinkTarget.hidden = false
    this.recorderOnboardingTarget.hidden = true
    this.wifiRegisterButtonTarget.disabled = false
    this.wifiRegisterLabelTarget.textContent = "Add and initialize recorder"
    this.setWifiRegistrationStatus("")
    this.renderRecorderInformation()
  }

  /** @param {import("../types/recorder").Recorder} recorder @param {import("../types/recorder").Aircraft|null} [aircraft] @param {string|null} [error] */
  renderRecorderInitializationRequired(recorder, aircraft = null, error = null) {
    this.registeredRecorder = recorder
    this.registeredAircraft = aircraft
    const restoreAccess = recorder.initialization_confirmed && !this.usbAuthenticationConfigured
    this.registrationState = this.usbAuthenticationConfigured ? "authentication_error" : (restoreAccess ? "restoration_required" : "initialization_required")
    this.registrationSubmitting = false
    this.updateResolvedConnections(recorder.device_id, aircraft)
    this.wifiLinkTarget.hidden = true
    this.recorderOnboardingTitleTarget.textContent = this.usbAuthenticationConfigured
      ? "Recorder authentication needs attention"
      : (restoreAccess ? "Restore access to this recorder" : "Finish secure recorder initialization")
    this.recorderOnboardingTarget.hidden = false
    this.wifiRegisterButtonTarget.disabled = !this.canOnboardRecorder()
    this.wifiRegisterLabelTarget.textContent = this.usbAuthenticationConfigured ? "Retry authentication" : (restoreAccess ? "Restore recorder access" : "Initialize recorder")
    this.setWifiRegistrationStatus(
      error || (restoreAccess
        ? "Sillage knows this recorder, but it reports no usable key. Restore its existing key over USB-C."
        : this.usbAuthenticationConfigured
        ? "Sillage could not authenticate this recorder. Retry while keeping USB-C connected."
        : "Install and verify this recorder's unique Sillage key over USB-C."),
      error ? "error" : "status"
    )
    this.renderRecorderInformation()
  }

  /** @param {import("../types/recorder").Identity} identity @param {string|null} [error] */
  renderUnregisteredRecorder(identity, error = null) {
    this.registeredRecorder = null
    this.registeredAircraft = null
    this.registrationState = "unregistered"
    this.registrationSubmitting = false
    this.updateResolvedConnections(identity.deviceId, null)
    this.wifiLinkTarget.hidden = true
    this.recorderOnboardingTitleTarget.textContent = "New recorder detected"
    this.recorderOnboardingTarget.hidden = false
    const canOnboard = this.canOnboardRecorder(identity)
    this.wifiRegisterButtonTarget.disabled = !canOnboard
    this.wifiRegisterLabelTarget.textContent = "Add and initialize recorder"
    this.setWifiRegistrationStatus(error || (canOnboard
      ? "Create the Forge record and install its unique Sillage key without disconnecting USB-C."
      : this.onboardingBlockedMessage(identity)), error || (this.usbAuthenticationConfigured && !canOnboard) ? "error" : "status")
    this.renderRecorderInformation()
  }

  /** @param {string} deviceId @param {import("../types/recorder").Aircraft|null} aircraft */
  updateResolvedConnections(deviceId, aircraft) {
    const identity = {
      deviceId: deviceId,
      recorderLabel: recorderLabel(this.resolvedIdentity({deviceId})),
      aircraftRegistration: aircraft?.registration
    }
    if (this.usbIdentity?.deviceId === deviceId) {
      setAircraftConnection(AircraftConnectionTransport.USB_C, true, identity)
    }
    if (this.bleIdentity?.deviceId === deviceId) {
      setAircraftConnection(AircraftConnectionTransport.BLE, true, identity)
    }
    if (this.wifiIdentity?.deviceId === deviceId) {
      setAircraftConnection(AircraftConnectionTransport.WIFI, true, identity)
    }
  }

  resetWifiRegistration() {
    this.registrationRequestToken += 1
    this.registrationIdentity = null
    this.registrationLookupDeviceId = null
    this.registrationLookupPending = false
    this.registrationState = "idle"
    this.registrationSubmitting = false
    this.registeredRecorder = null
    this.registeredAircraft = null
    this.wifiLinkTarget.href = this.defaultWifiState.href
    this.setWifiLinkLabel(this.defaultWifiState.label)
    this.wifiLinkTarget.hidden = false
    this.recorderOnboardingTarget.hidden = true
    this.wifiRegisterButtonTarget.disabled = false
    this.wifiRegisterLabelTarget.textContent = "Add and initialize recorder"
    this.setWifiRegistrationStatus("")
  }

  /** @param {string} label */
  setWifiLinkLabel(label) {
    this.wifiLinkLabelTarget.textContent = label
    this.wifiLinkTarget.setAttribute("aria-label", label)
    this.wifiLinkTarget.title = label
  }

  /** @param {string} message */
  setWifiRegistrationStatus(message, state = "status") {
    this.wifiRegistrationStatusTarget.textContent = message
    this.wifiRegistrationStatusTarget.dataset.state = state
    this.wifiRegistrationStatusTarget.hidden = !message
  }

  toggleConnections() {
    const details = this.element.querySelector("[data-forge-connections]")
    if (details instanceof HTMLDetailsElement) { details.open = !details.open; if (details.open) details.scrollIntoView({ block: "nearest", behavior: "smooth" }) }
  }

  async pauseImports() {
    try { await this.importQueue?.action("pause") } catch (error) { this.importQueue?.notice(/** @type {Error} */ (error).message) }
  }

  renderWorkspaceContext() {
    const connection = this.element?.querySelector("[data-forge-connection]")
    if (!connection) return
    const transports = [this.usbIdentity && "USB-C", this.bleIdentity && "Bluetooth", this.wifiIdentity && "Wi-Fi"].filter(Boolean)
    connection.textContent = !this.recorderStatusTarget.hidden ? this.recorderStatusTarget.textContent : transports.length ? `Connected via ${transports.join(" + ")}` : "Not connected"
    // One click to connect from the page itself; the full options stay behind Connections.
    const quick = this.element.querySelector("[data-forge-quick-connect]")
    if (quick instanceof HTMLButtonElement) { quick.hidden = Boolean(this.usbIdentity) || !navigator.serial; quick.disabled = Boolean(this.usbBusy) }
    const storage = this.element.querySelector("[data-forge-storage]")
    if (storage) storage.textContent = transports.length ? this.storageTarget.textContent : ""
    if (!this.importQueue?.client && !this.importQueue?.wifiReady) {
      const status = this.element.querySelector("[data-forge-import-status]")
      const detail = this.element.querySelector("[data-forge-import-detail]")
      const pause = this.element.querySelector("[data-forge-pause]")
      if (status) status.textContent = "Recordings unavailable"
      if (detail) detail.textContent = transports.length ? "Connect via USB-C or Wi-Fi to load recordings." : "Connect to view recordings."
      if (pause instanceof HTMLElement) pause.hidden = true
    }
  }

  renderRecorderInformation() {
    this.updatePageContext()
    window.dispatchEvent(new Event("recorder:connection-changed"))
    this.renderConnectionIdentities()
    const usb = this.usbIdentity
    const ble = this.bleIdentity
    const identity = usb || ble || this.wifiIdentity
    const multipleWifiRecorders = this.wifiIdentities.length > 1
    if (this.hasRecorderSystemTarget) {
      const connected = [usb, ble, ...this.wifiIdentities].filter(value => value != null)
      const singleDevice = new Set(connected.map(value => value.deviceId)).size === 1
      const system = singleDevice && identity ? recorderSystemLabel(this.resolvedIdentity(identity)) : ""
      this.recorderSystemTarget.textContent = system ? `System: ${system}` : ""
      this.recorderSystemTarget.hidden = !system
    }

    if (!identity) {
      if (multipleWifiRecorders) {
        this.setTransportStatus(this.recorderStatusTarget, "Multiple recorders detected", "connecting")
        this.recorderStatusTarget.hidden = false
        this.recorderSourceTarget.textContent = `Wi-Fi · ${this.wifiIdentities.length} recorders`
        this.recorderSourceTarget.dataset.state = "error"
        this.recorderSourceTarget.hidden = false
        this.recorderDeviceTarget.textContent = this.wifiIdentities.map((identity) => recorderLabel(this.resolvedIdentity(identity))).join(" / ")
      } else {
        this.recorderStatusTarget.textContent = ""
        this.recorderStatusTarget.hidden = true
        this.recorderSourceTarget.textContent = ""
        this.recorderSourceTarget.dataset.state = "disconnected"
        this.recorderSourceTarget.hidden = true
        this.recorderDeviceTarget.textContent = "—"
      }
      this.recorderEcuTarget.textContent = multipleWifiRecorders ? this.wifiIdentities.map(identity => recorderTechnicalLabel(identity)).join(" · ") : "—"
      this.recorderFirmwareTarget.textContent = "—"
      this.recorderFirmwareGroupTarget.hidden = true
      this.healthTarget.textContent = "—"
      this.storageTarget.textContent = "—"
      this.lastSyncTarget.textContent = "—"
      this.renderRecorderAlert(null)
      this.renderWorkspaceContext()
      return
    }

    const identities = [usb, ble, ...this.wifiIdentities].filter((value) => value != null)
    const mismatch = new Set(identities.map(({ deviceId }) => deviceId)).size > 1 ||
      new Set(identities.map(({ firmware }) => firmware).filter((value) => value != null)).size > 1
    this.recorderDeviceTarget.textContent = mismatch ? "Multiple recorder identities" : recorderLabel(this.resolvedIdentity(identity))
    this.recorderEcuTarget.textContent = [...new Set(identities.map(({deviceId}) => deviceId))].map(deviceId => recorderTechnicalLabel({deviceId})).join(" · ")
    this.recorderFirmwareTarget.textContent = identity.firmware || "—"
    this.recorderFirmwareGroupTarget.hidden = !identity.firmware

    if (mismatch) {
      this.setTransportStatus(this.recorderStatusTarget, "Recorder mismatch", "error")
      this.recorderStatusTarget.hidden = false
      this.recorderSourceTarget.textContent = "Connected transports differ"
      this.recorderSourceTarget.dataset.state = "error"
      this.recorderSourceTarget.hidden = false
    } else {
      if (this.registrationState === "unregistered") {
        this.setTransportStatus(this.recorderStatusTarget, "Not registered in Forge", "connecting")
        this.recorderStatusTarget.hidden = false
      } else if (this.registrationState === "initialization_required") {
        this.setTransportStatus(this.recorderStatusTarget, "Initialization required", "connecting")
        this.recorderStatusTarget.hidden = false
      } else if (this.registrationState === "restoration_required") {
        this.setTransportStatus(this.recorderStatusTarget, "Access restoration required", "connecting")
        this.recorderStatusTarget.hidden = false
      } else if (this.registrationState === "authentication_error") {
        this.setTransportStatus(this.recorderStatusTarget, "Authentication failed", "error")
        this.recorderStatusTarget.hidden = false
      } else if (this.registrationState === "error") {
        this.setTransportStatus(this.recorderStatusTarget, "Forge lookup unavailable", "error")
        this.recorderStatusTarget.hidden = false
      } else {
        this.recorderStatusTarget.textContent = ""
        this.recorderStatusTarget.hidden = true
      }
      this.recorderSourceTarget.textContent = ""
      this.recorderSourceTarget.dataset.state = "ready"
      this.recorderSourceTarget.hidden = true
    }

    const health = this.usbFacts?.health || this.bleFacts?.health || this.wifiFacts?.health || "Waiting for status"
    const storage = this.usbFacts?.storage || this.bleFacts?.storage || this.wifiFacts?.storage || "Not reported"
    const synchronization = this.usbFacts?.synchronization || this.bleFacts?.synchronization || this.wifiFacts?.synchronization || "Not reported"
    this.healthTarget.textContent = health
    this.storageTarget.textContent = storage
    this.lastSyncTarget.textContent = synchronization
    this.renderWorkspaceContext()
    this.renderRecorderAlert(this.usbRecorderError || this.usbFacts?.issue || this.bleFacts?.issue || this.wifiFacts?.issue)
  }

  /** @param {import("../types/recorder").Identity} identity @returns {import("../types/recorder").Identity} */
  resolvedIdentity(identity) {
    const heartbeat = this.wifiIdentities.find(({deviceId}) => deviceId === identity.deviceId)
    const registered = this.registeredRecorder?.device_id === identity.deviceId ? this.registeredRecorder : null
    const assembly = heartbeat?.assembly !== undefined ? heartbeat.assembly
      : registered ? registered.assembly
        : this.registrationState === "unregistered" && this.registrationIdentity?.deviceId === identity.deviceId ? null : identity.assembly
    return {...identity, assembly}
  }

  renderConnectionIdentities() {
    if (!this.initialized) return
    /** @type {[import("aircraft_connection").AircraftConnectionTransportValue, import("../types/recorder").Identity[], HTMLElement, HTMLElement][]} */
    const transports = [
      [AircraftConnectionTransport.USB_C, this.usbIdentity ? [this.usbIdentity] : [], this.usbDeviceTarget, this.usbIdentityDetailTarget],
      [AircraftConnectionTransport.BLE, this.bleIdentity ? [this.bleIdentity] : [], this.bleDeviceTarget, this.bleIdentityDetailTarget],
      [AircraftConnectionTransport.WIFI, this.wifiIdentities, this.wifiDeviceTarget, this.wifiIdentityDetailTarget]
    ]
    for (const [transport, identities, target, detail] of transports) {
      const resolved = identities.map((identity) => this.resolvedIdentity(identity))
      detail.textContent = ""
      detail.hidden = !resolved.length
      target.title = detail.textContent
      if (!resolved.length) continue
      target.textContent = resolved.map(recorderLabel).join(" / ")
      setAircraftConnection(transport, true, {
        deviceIds: resolved.map(({deviceId}) => deviceId),
        recorderLabel: resolved.length === 1 ? recorderLabel(resolved[0]) : null,
        aircraftRegistration: resolved.length === 1 && this.registeredRecorder?.device_id === resolved[0]?.deviceId
          ? this.registeredAircraft?.registration : null
      })
    }
  }

  /** @param {import("../types/recorder").Issue|null|undefined} issue */
  renderRecorderAlert(issue) {
    if (!issue) {
      this.recorderAlertTarget.hidden = true
      this.recorderAlertMessageTarget.textContent = ""
      this.recorderAlertTechnicalTarget.textContent = ""
      this.recorderAlertTechnicalTarget.hidden = true
      return
    }

    this.recorderAlertMessageTarget.textContent = issue.message
    this.recorderAlertTechnicalTarget.textContent = issue.technical
    this.recorderAlertTechnicalTarget.hidden = !issue.technical
    this.recorderAlertTarget.hidden = false
  }
}

function usbSyncInterruptedError() {
  return Object.assign(new Error("Synchronization interrupted by operator."), { usbSyncInterrupted: true })
}

/** @param {SerialPortInfo} info @param {unknown} saved */
function samePort(info, saved) {
  if (!saved || typeof saved !== "object" || !("usbVendorId" in saved) || !("usbProductId" in saved) || (saved.usbVendorId == null && saved.usbProductId == null)) return false
  return info.usbVendorId === saved.usbVendorId && info.usbProductId === saved.usbProductId
}

/** @param {number} value */
function formatBytes(value) {
  return value < 1024 * 1024
    ? `${Math.round(value / 1024)} KB`
    : `${(value / 1024 / 1024).toFixed(1)} MB`
}

/** @param {number} flags */
function describeAlerts(flags) {
  if (flags === 0) return "Nominal"
  /** @type {[number, string][]} */
  const conditions = [
    [0x01, "GPS"],
    [0x02, "IMU"],
    [0x04, "Airspeed"],
    [0x08, "Storage"],
    [0x10, "Recording queue"]
  ]
  const alerts = conditions.filter(([flag]) => (flags & flag) !== 0).map(([, label]) => label)
  return alerts.length ? `${alerts.join(", ")} attention` : "Recorder attention"
}
