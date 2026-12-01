import assert from "node:assert/strict"
import { readFile } from "node:fs/promises"

const source = name => readFile(new URL(`../../app/javascript/lib/${name}.js`, import.meta.url), "utf8")
const inline = text => "data:text/javascript;base64," + Buffer.from(text).toString("base64")
const contract = inline(await source("exs1_contract"))
const { UsbMessage } = await import(contract)
const { serviceFirmware } = await import(inline((await source("forge_firmware"))
  .replace('"exs1_contract"', JSON.stringify(contract))
  .replace('"fdr_wifi_provisioning"', JSON.stringify(inline(await source("fdr_wifi_provisioning"))))))

globalThis.location = new URL("https://forge.test/")
const deviceId = "ECU-AABB00112233"
const image = Uint8Array.from({ length: 32785 }, (_, i) => i % 251)
const begin = Buffer.alloc(104)
begin[0] = 0x50
begin.writeUInt32LE(image.length, 1)
const received = Buffer.alloc(image.length)
let written = 0, interrupted = false, committed = false, downloading = false
const offsets = []
const client = {
  async request(type, bytes) {
    const payload = Buffer.alloc(8)
    payload[0] = 1
    payload[1] = 0x40
    if (type === UsbMessage.OTA_REPORT) {
      const body = JSON.stringify({ device_id: deviceId, challenge: Buffer.from(bytes.slice(4)).toString("hex"),
        ota: { state: downloading ? "receiving" : "ready" } })
      return { payload: Buffer.concat([Buffer.alloc(32), Buffer.from(body)]) }
    }
    if (type === UsbMessage.OTA_CONTROL && bytes[0] === 0x50) {
      downloading = true
      written -= written % 16384
      offsets.push(written)
      payload[2] = 1
      payload.writeUInt32LE(written, 3)
    } else if (type === UsbMessage.OTA_CHUNK) {
      const offset = new DataView(bytes.buffer).getUint32(0, true)
      assert.equal(offset, written)
      if (!interrupted && offset === 20480) {
        interrupted = true
        downloading = false
        throw new Error("disconnected")
      }
      received.set(bytes.slice(4), written)
      written += bytes.length - 4
    } else if (type === UsbMessage.OTA_CONTROL && bytes[0] === 0x52) {
      assert.deepEqual(received, Buffer.from(image))
      committed = true
    } else assert.fail("Unexpected maintenance frame")
    return { payload }
  }
}
globalThis.fetch = async (url, options) => {
  if (url === "/heartbeat") {
    const { ota } = JSON.parse(options.body)
    return new Response(null, { status: 202, headers: ota.state === "ready" ? {
      "X-FDR-OTA-Begin": begin.toString("hex"), "X-FDR-OTA-Image": "/image"
    } : {} })
  }
  assert.equal(url, "/image")
  return new Response(image)
}
const run = () => serviceFirmware(client, deviceId, "/heartbeat", undefined, () => {}, () => true)
await assert.rejects(run(), /disconnected/)
assert.equal(committed, false)
assert.equal(await run(), true)
assert.deepEqual(offsets, [0, 16384])
assert.equal(committed, true)
console.log("Forge USB update resumes from the recorder checkpoint and waits for a reboot.")
