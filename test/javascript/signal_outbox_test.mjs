import assert from "node:assert/strict"
import { readFile } from "node:fs/promises"

const mountURL = new URL("../../app/javascript/lib/imu_mount.js", import.meta.url).href
const connectionURL = new URL("../../app/javascript/lib/aircraft_connection.js", import.meta.url).href
const source = (await readFile(new URL("../../app/javascript/controllers/signal_workspace_controller.js", import.meta.url), "utf8"))
  .replace(/^import .*$/gm, "")
  .replace("extends Controller", "extends class {}")
  .replace(/const TypedController = .*$/m, "const TypedController = class {}")
const outboxURL = new URL("../../app/javascript/lib/signal_outbox.js", import.meta.url).href
const healthURL = new URL("../../app/javascript/lib/imu_health.js", import.meta.url).href
const telemetryURL = new URL("../../app/javascript/lib/signal_telemetry.js", import.meta.url).href
const { transactionRequest } = await import(outboxURL)
const { default: Workspace } = await import(`data:text/javascript;base64,${Buffer.from(`import {BELLY_MOUNT, NATIVE_MOUNT, interpretImu, mountName, mountZero, mountedReference} from "${mountURL}";\nimport {ImuHealth} from "${healthURL}";\nimport { SignalTelemetry } from "${telemetryURL}"\nimport { OUTBOX_STORE, META_STORE, transactionRequest, putOutbox, readOutbox, oldestOutbox, deleteOutbox, readMetadata, writeMetadata, writeOutbox } from "${outboxURL}"\nimport {observeRecorderConnection, forgetRecorderConnection} from "${connectionURL}";\n${source}`).toString("base64")}`)
globalThis.localStorage = { getItem: () => null }
globalThis.IDBKeyRange = { bound: () => ({}) }
const tick = () => new Promise((resolve) => setImmediate(resolve))

// Drive request success and transaction completion separately, including a late abort.
class Database {
  transactions = []
  values = { outbox: new Map(), metadata: new Map() }
  transaction(names) {
    const changes = []
    const transaction = {
      names,
      changes,
      objectStore: (name) => ({
        get: (key) => ({ result: this.values[name].get(key) }),
        put: (record) => {
          changes.push({ name, record })
          return { result: record.id || record.key }
        },
        index: () => ({
          getAll: () => ({ result: [...this.values[name].values()] }),
          get: () => ({ result: [...this.values[name].values()][0] })
        }),
        delete: (key) => { changes.push({ name, key }); return {} }
      }),
      commit: () => {
        for (const { name, record, key } of changes) {
          if (record) this.values[name].set(record.id || record.key, record)
          else this.values[name].delete(key)
        }
        transaction.oncomplete()
      },
      abort: () => transaction.onabort()
    }
    this.transactions.push(transaction)
    if (this.autoCommit) queueMicrotask(() => transaction.commit())
    return transaction
  }
}

const database = new Database()
let settled = false
const write = transactionRequest(database, "outbox", "readwrite", (store) => store.put({ id: "first" }))
write.then(() => { settled = true }, () => { settled = true })
await tick()
assert.equal(settled, false, "request success is not a durable write")
database.transactions[0].error = new Error("QuotaExceededError")
database.transactions[0].abort()
await assert.rejects(write, /QuotaExceededError/)
assert.equal(database.values.outbox.size, 0)

function workspace() {
  return Object.assign(new Workspace(), {
    db: new Database(), sessionValue: "session", batchUrlValue: "/batch", completeUrlValue: "/complete",
    pendingSamples: [], nextSequence: 0, ended: false, ending: false, telemetry: {},
    dataStatusTarget: {}, showWarning(message) { throw new Error(message) }, async flushOutbox() {}
  })
}

const capture = workspace()
const firstSample = { recorded_at: "2026-09-05T10:00:00Z" }
const lastSample = { recorded_at: "2026-09-05T10:00:01Z" }
capture.pendingSamples.push(firstSample)
const first = capture.queuePendingBatch()
const rejected = assert.rejects(first, /aborted/)
await tick()
capture.pendingSamples.push(lastSample)
const second = capture.queuePendingBatch()
assert.equal(capture.db.transactions.length, 1, "batch writes must serialize")
capture.db.transactions[0].abort()
await rejected
await tick()
assert.equal(capture.nextSequence, 0, "a failed transaction must not consume a sequence")
const retry = capture.db.transactions[1]
assert.deepEqual(retry.names, ["outbox", "metadata"])
retry.commit()
await second
assert.equal(capture.nextSequence, 1)
assert.deepEqual(capture.db.values.outbox.get("session:batch:0").body.samples, [firstSample, lastSample])
assert.equal(capture.db.values.metadata.get("session:next-sequence").value, 1)

globalThis.window = { dispatchEvent() {} }
const ending = workspace()
ending.stopSerial = async () => { await tick(); ending.pendingSamples.push(lastSample) }
const retained = []
globalThis.localStorage.setItem = key => retained.push(key)
const release = ending.releaseCapture(true)
await tick()
await tick()
ending.db.transactions[0].commit()
await release
assert.deepEqual(retained, ["signal-pending:session"])
assert.deepEqual(ending.db.values.outbox.get("session:batch:0").body.samples, [lastSample])
assert.equal(ending.db.values.outbox.size, 1, "leaving never queues a flight completion")

Object.defineProperty(globalThis, "navigator", { value: { onLine: true }, configurable: true })
globalThis.document = { querySelector: () => null }
const cloud = workspace()
delete cloud.flushOutbox
cloud.cloudStatusTarget = {dataset: {}}
cloud.db.autoCommit = true
cloud.db.values.outbox.set("bad", {
  id: "bad", session: "session", kind: "batch", sequence: 7, url: "/batch", method: "POST", body: {sequence:7,first_received_at:"2026-09-06T10:00:00Z",last_received_at:"2026-09-06T10:00:00Z",samples:[]}, queuedAt: Date.now()
})
globalThis.fetch = async () => ({ ok: false, status: 422, json: async () => ({ error: "samples[1].latitude must be a finite number" }) })
await cloud.flushOutbox()
assert.match(cloud.cloudStatusTarget.textContent, /Sync blocked: Batch 7: samples\[1\]\.latitude/)
assert.equal(cloud.db.values.outbox.size, 1, "a rejected batch must stay in the durable outbox")
globalThis.fetch = async () => ({ ok: true })
await cloud.flushOutbox()
assert.equal(cloud.db.values.outbox.size, 0)
assert.equal(cloud.cloudError, null)
assert.equal(cloud.cloudStatusTarget.textContent, "Live")
assert.equal(cloud.cloudStatusTarget.dataset.state, "nominal", "a synchronized cloud is the only green state")
const quality = workspace()
quality.db.autoCommit = true
quality.eventUrlValue = "/events"
quality.imuHealth.quality = {deviceId:"ECU-A172E0",bootId:42,imuEpoch:1,firmware:"fdr_integrated/56"}
await quality.recordQualityEvent("Magnetic disturbance", ["magnetic_disturbance"], 17)
assert.equal(quality.db.values.metadata.get("imu-check:17:invalidated").value, true)
assert.equal(quality.db.values.outbox.size, 1, "invalidation remains queued while cloud sync is unavailable")
const reloaded = workspace()
reloaded.db = quality.db
reloaded.imuHealth.quality = quality.imuHealth.quality
let checkId = 17
globalThis.fetch = async () => ({ok:true,json:async()=>({preflight:{id:checkId,outcome:"passed",boot_id:42,imu_epoch:1,firmware:"fdr_integrated/56"}})})
await reloaded.loadQualityContext("ECU-A172E0/42/1/fdr_integrated/56")
assert.equal(reloaded.preflightInvalidated, true, "a stale cloud response cannot revive an invalidated preflight after reload")
checkId = 18
await reloaded.loadQualityContext("ECU-A172E0/42/1/fdr_integrated/56")
assert.equal(reloaded.preflightInvalidated, false, "a new preflight can replace the invalidated check")
console.log("Signal outbox durability, preflight invalidation and shutdown tests passed")

const advisory = workspace()
advisory.db.autoCommit = true
advisory.eventUrlValue = "/events"
advisory.imuHealth.quality = quality.imuHealth.quality
await advisory.recordQualityEvent("Gyroscope manufacturer status 0/3", [], undefined, ["Gyroscope manufacturer status 0/3"])
const warning = [...advisory.db.values.outbox.values()][0]
assert.equal(warning.body.event_type,"warning")
assert.equal(warning.body.metadata.invalidate_preflight_id,null)
assert.equal(warning.body.metadata.warnings.length,1)
assert.equal(advisory.db.values.metadata.size,0,"an advisory does not persist a preflight invalidation")
