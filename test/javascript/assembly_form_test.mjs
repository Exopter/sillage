import assert from "node:assert/strict"
import {readFile} from "node:fs/promises"

const source = (await readFile(new URL("../../app/javascript/controllers/assembly_form_controller.js", import.meta.url), "utf8"))
  .replace('from "@hotwired/stimulus"', 'from "data:text/javascript,export class Controller {}"')
const {default: AssemblyForm} = await import(`data:text/javascript;base64,${Buffer.from(source).toString("base64")}`)
const form = new AssemblyForm()
Object.assign(form, {
  hasMountingTarget: true, mountingTarget: {}, hasMethodTarget: true, hasConfigurationSelectTarget: false,
  configurationTargets: [{checked: false, dataset: {version: "V1"}}],
  methodTarget: {value: "", closest: () => ({})}, componentTarget: {value: "", closest: () => ({})}, previewTarget: {}, submitTarget: {}
})
form.connect()
assert.equal(form.mountingTarget.hidden, false)
assert.equal(form.mountingTarget.disabled, false)
assert.equal(form.submitTarget.disabled, true)
form.configurationTargets[0].checked = true
form.methodTarget.value = "PERF"
form.update()
assert.equal(form.submitTarget.disabled, false)
assert.match(form.previewTarget.textContent, /EXOFDR-V1-PERF-…/)
form.methodTarget.value = "PCB"
form.update()
assert.match(form.previewTarget.textContent, /EXOFDR-V1-PCB-…/)
form.configurationTargets[0].dataset.version = "V2"
form.update()
assert.equal(form.submitTarget.disabled, true)
assert.equal(form.methodTarget.disabled, true)
assert.equal(form.componentTarget.required, true)
for (const type of ["SYSTEMS", "SEAT", "CENTRAL", "AIRSPEED", "DISPLAY"]) {
  form.componentTarget.value = type
  form.update()
  assert.equal(form.submitTarget.disabled, false)
  assert.ok(form.previewTarget.textContent.includes(`EXOFDR-V2-${type}-…`))
}
form.configurationTargets[0].dataset.version = "V0"
form.update()
assert.equal(form.methodTarget.disabled, false)
assert.equal(form.componentTarget.disabled, true)
assert.match(form.previewTarget.textContent, /EXOFDR-V0-PCB-…/)
form.hasConfigurationSelectTarget = true
form.configurationSelectTarget = {selectedOptions: [{dataset: {version: "V3"}}]}
form.componentTarget.value = "LITE"
form.update()
assert.equal(form.submitTarget.disabled, false)
assert.match(form.previewTarget.textContent, /EXOFDR-LITE-V1-…/)
console.log("Assembly form selection and preview tests passed")
