import { UsbMessage } from "exs1_contract"
import { parseFdrWifiProvisioningBundle } from "fdr_wifi_provisioning"

/** @typedef {import("fdr_sync_protocol").UsbFdrClient} Client */

/** @param {Uint8Array} bytes */
function hex(bytes) {
  return Array.from(bytes, b => b.toString(16).padStart(2, "0")).join("")
}

/** @param {Client} client @param {number} type @param {Uint8Array} data */
async function write(client, type, data) {
  const { payload } = await client.request(type, data, [UsbMessage.OTA_REPLY], { timeoutMs: 30000 })
  if (payload.length !== 8 || payload[1] !== 0x40 || payload[0] !== 1) {
    throw new Error("The recorder declined the firmware transfer. Check maintenance power and reconnect.")
  }
  return new DataView(payload.buffer, payload.byteOffset, payload.byteLength)
}

/** @param {Client} client @param {string} url @param {string} deviceId */
async function configureWifi(client, url, deviceId) {
  const response = await fetch(url, { method: "POST", headers: {
    "Content-Type": "application/json", "X-CSRF-Token": document.querySelector("meta[name='csrf-token']")?.getAttribute("content") || ""
  }, body: JSON.stringify({ device_id: deviceId }) })
  if (!response.ok) return
  const bundle = parseFdrWifiProvisioningBundle(await response.json())
  const profiles = bundle.profiles
  if (!profiles.length || !bundle.sillage.heartbeat_url.startsWith("https://")) return
  const encode = (/** @type {string} */ value) => Array.from(new TextEncoder().encode(value))
  const endpoint = encode(bundle.sillage.heartbeat_url)
  const bytes = [profiles.length, endpoint.length, ...endpoint]
  for (const p of profiles) {
    const ssid = encode(p.ssid), password = encode(p.password)
    bytes.push(Number(p.enabled), p.security, ssid.length, password.length, ...ssid, ...password)
  }
  await write(client, UsbMessage.OTA_NETWORK, Uint8Array.from(bytes))
}

/** @param {Client} client @param {string} deviceId @param {string} heartbeatUrl */
async function checkIn(client, deviceId, heartbeatUrl) {
  const challenge = new Uint8Array(20)
  new DataView(challenge.buffer).setUint32(0, Math.floor(Date.now() / 1000), true)
  crypto.getRandomValues(challenge.subarray(4))
  const { payload } = await client.request(UsbMessage.OTA_REPORT, challenge, [UsbMessage.OTA_STATUS])
  const body = new TextDecoder().decode(payload.subarray(32))
  const report = JSON.parse(body)
  if (report.device_id !== deviceId || report.challenge !== hex(challenge.subarray(4))) throw new Error("Recorder identity changed.")
  const check = await fetch(heartbeatUrl, { method: "POST", credentials: "omit", headers: {
    "Content-Type": "application/json", "X-FDR-Signature": hex(payload.subarray(0, 32))
  }, body })
  if (check.status !== 202) throw new Error("Sillage could not authenticate the firmware status.")
  return { check, report }
}

/** @param {Client} client @param {string} deviceId @param {string} heartbeatUrl
 * @param {string | undefined} provisioningUrl @param {(message:string) => void} notice
 * @param {() => boolean} active */
export async function serviceFirmware(client, deviceId, heartbeatUrl, provisioningUrl, notice, active) {
  while (active()) {
    const { check, report } = await checkIn(client, deviceId, heartbeatUrl)
    if (provisioningUrl) {
      await configureWifi(client, provisioningUrl, deviceId)
      provisioningUrl = undefined
    }
    const begin = check.headers.get("X-FDR-OTA-Begin")
    const url = check.headers.get("X-FDR-OTA-Image")
    if (begin && url) {
      if (!/^[a-f0-9]{208}$/.test(begin) || new URL(url, location.href).origin !== location.origin) throw new Error("Invalid firmware offer.")
      const manifest = Uint8Array.from(begin.match(/../g) || [], s => parseInt(s, 16))
      const size = new DataView(manifest.buffer).getUint32(1, true)
      notice("Downloading signed firmware from Sillage")
      const download = await fetch(url)
      if (!download.ok) throw new Error("Firmware is no longer available.")
      const image = new Uint8Array(await download.arrayBuffer())
      if (image.length !== size || !size) throw new Error("Incomplete firmware image.")
      const started = await write(client, UsbMessage.OTA_CONTROL, manifest)
      let offset = started.getUint32(3, true)
      if (started.getUint8(2) !== 1 || offset > size) throw new Error("Invalid recorder resume offset.")
      await checkIn(client, deviceId, heartbeatUrl)
      let lastReport = Date.now()
      while (offset < size && active()) {
        const piece = image.subarray(offset, offset + 4096)
        const chunk = new Uint8Array(4 + piece.length)
        new DataView(chunk.buffer).setUint32(0, offset, true)
        chunk.set(piece, 4)
        await write(client, UsbMessage.OTA_CHUNK, chunk)
        offset += piece.length
        if (Date.now() - lastReport >= 5000) {
          await checkIn(client, deviceId, heartbeatUrl)
          lastReport = Date.now()
        }
        notice(`Installing firmware · ${Math.floor(100 * offset / size)}%`)
      }
      if (!active()) return false
      await write(client, UsbMessage.OTA_CONTROL, Uint8Array.of(0x52))
      notice("Waiting for the recorder to restart and confirm the new version")
      return true
    }
    const states = /** @type {Record<string,string>} */ ({
      ready: "No newer firmware published", power: "Waiting for maintenance power", pending: "Running firmware self-test",
      failed: "Firmware verification or transfer failed", rollback: "Previous firmware restored", confirmed: "Firmware update confirmed", receiving: "Firmware transfer in progress"
    })
    notice(states[report.ota.state] || "Waiting for firmware status")
    await new Promise(resolve => setTimeout(resolve, 4000))
  }
  return false
}
