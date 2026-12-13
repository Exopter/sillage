import assert from "node:assert/strict"
import { readFile } from "node:fs/promises"

const source = (await readFile(new URL("../../app/javascript/controllers/place_search_controller.js", import.meta.url), "utf8"))
  .replace('from "@hotwired/stimulus"', 'from "data:text/javascript,export class Controller {}"')
const { default: PlaceSearch } = await import(`data:text/javascript;base64,${Buffer.from(source).toString("base64")}`)

globalThis.Node = class {}
const marnaz = { name: "Marnaz", area: "France", airfield: false, place_name: "Marnaz, France", latitude: 46.05, longitude: 6.52 }
const attributes = new Map()
const controller = Object.assign(new PlaceSearch(), {
  urlValue: "/operations/places",
  inputTarget: { value: "", setAttribute: (key, value) => attributes.set(key, value), removeAttribute: (key) => attributes.delete(key) },
  resultsTarget: { hidden: true, children: [], replaceChildren() {} },
  statusTarget: {}, placeTarget: {}, linkedTarget: { hidden: true }, hintTarget: { hidden: false },
  fieldTargets: ["place_name", "latitude", "longitude"].map((field) => ({ dataset: { field }, value: "old" }))
})
controller.render = () => { controller.resultsTarget.hidden = !controller.places.length }
const values = () => controller.fieldTargets.map((field) => field.value)
const key = (name) => ({ key: name, preventDefault() {}, stopPropagation() {} })
const settle = () => new Promise((resolve) => setTimeout(resolve, 280))
const asked = []
let answer = async () => ({ ok: true, json: async () => ({ places: [marnaz] }) })
globalThis.fetch = (url) => { asked.push(url); return answer() }

controller.inputTarget.value = "ma"
controller.search()
assert.deepEqual(values(), ["", "", ""], "typing drops the link to the previous place")
controller.inputTarget.value = "marn"
controller.search()
await settle()
assert.deepEqual(asked, ["/operations/places?q=marn"], "only the last query is sent")
controller.navigate(key("ArrowDown"))
controller.navigate(key("Enter"))
assert.equal(controller.inputTarget.value, "Marnaz")
assert.deepEqual(values(), ["Marnaz, France", "46.05", "6.52"])
assert.equal(controller.linkedTarget.hidden, false)
assert.equal(controller.hintTarget.hidden, true)
assert.equal(controller.resultsTarget.hidden, true)

answer = async () => ({ ok: false })
controller.inputTarget.value = "Drop zone"
controller.search()
await settle()
assert.equal(controller.inputTarget.value, "Drop zone", "free text survives an unavailable service")
assert.match(controller.hintTarget.textContent, /unavailable/)
assert.deepEqual(values(), ["", "", ""])

let release
answer = () => new Promise((resolve) => { release = () => resolve({ ok: true, json: async () => ({ places: [marnaz] }) }) })
controller.inputTarget.value = "marna"
controller.search()
await settle()
controller.leave({ relatedTarget: null })
release()
await settle()
assert.equal(controller.resultsTarget.hidden, true, "a late answer does not reopen the list")
controller.disconnect()
console.log("Place suggestions, link, free text and late answers passed")
