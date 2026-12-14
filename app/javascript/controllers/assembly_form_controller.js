import { Controller } from "@hotwired/stimulus"

/**
 * @typedef {Object} StimulusBindings
 * @property {boolean} hasMethodTarget
 * @property {boolean} hasMountingTarget
 * @property {boolean} hasConfigurationSelectTarget
 * @property {HTMLSelectElement} configurationSelectTarget
 * @property {HTMLFieldSetElement} mountingTarget
 * @property {HTMLInputElement[]} configurationTargets
 * @property {HTMLSelectElement} methodTarget
 * @property {HTMLSelectElement} componentTarget
 * @property {HTMLElement} previewTarget
 * @property {HTMLInputElement} submitTarget
 */
const TypedController = /** @type {new (context: import("@hotwired/stimulus").Context) => Controller<HTMLElement> & StimulusBindings} */ (/** @type {unknown} */ (Controller))

export default class extends TypedController {
  static targets = ["mounting", "method", "configuration", "configurationSelect", "component", "preview", "submit"]

  connect() {
    this.update()
  }

  update() {
    if (!this.hasMethodTarget) return
    const version = this.hasConfigurationSelectTarget
      ? this.configurationSelectTarget.selectedOptions[0]?.dataset.version
      : this.configurationTargets.find(input => input.checked)?.dataset.version
    const typed = Number(version?.slice(1)) >= 2
    const methodField = this.methodTarget.closest("label")
    const componentField = this.componentTarget.closest("label")
    if (methodField) methodField.hidden = typed
    if (componentField) componentField.hidden = !typed
    this.methodTarget.disabled = typed
    this.methodTarget.required = !typed
    this.componentTarget.disabled = !typed
    this.componentTarget.required = typed
    if (this.hasMountingTarget) {
      this.mountingTarget.hidden = typed && this.componentTarget.value === "SYSTEMS"
      this.mountingTarget.disabled = this.mountingTarget.hidden
    }
    const discriminator = typed ? this.componentTarget.value : this.methodTarget.value
    this.submitTarget.disabled = !(version && discriminator)
    const prefix = discriminator === "LITE" ? "EXOFDR-LITE-V1" : `EXOFDR-${version}-${discriminator}`
    this.previewTarget.textContent = version && discriminator
      ? `Name / serial number: ${prefix}-… The next number is assigned on creation.`
      : "The name and serial number are generated on creation."
  }
}
