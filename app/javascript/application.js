// Configure your import map in config/importmap.rb. Read more: https://github.com/rails/importmap-rails
import "@hotwired/turbo-rails"
import "controllers"
import "local_time"

// A morph drops the open attribute without closing the dialog, which stays modal and leaves the
// whole page inert. It may also move the dialog out of the page meanwhile, so close it beforehand.
document.addEventListener("turbo:before-render", () => {
  for (const dialog of document.querySelectorAll("dialog[open]")) {
    if (dialog instanceof HTMLDialogElement) dialog.close()
  }
})

// A backdrop click targets the dialog itself, just like a click on its padding.
/** @param {MouseEvent} event */
function backdropDialog(event) {
  const dialog = event.target
  if (!(dialog instanceof HTMLDialogElement) || !dialog.open) return null

  const { left, right, top, bottom } = dialog.getBoundingClientRect()
  return event.clientX < left || event.clientX >= right || event.clientY < top || event.clientY >= bottom ? dialog : null
}

// Require both ends of the gesture outside so dragging from the content never dismisses it.
/** @type {HTMLDialogElement | null} */
let pressedBackdrop = null
document.addEventListener("pointerdown", event => {
  pressedBackdrop = event.isPrimary && event.button === 0 ? backdropDialog(event) : null
}, true)
document.addEventListener("pointercancel", () => { pressedBackdrop = null }, true)
document.addEventListener("click", event => {
  const dialog = pressedBackdrop
  pressedBackdrop = null
  if (!dialog || event.detail === 0 || dialog !== backdropDialog(event)) return

  // Follow Escape, including any cancel handler that needs to keep the dialog open.
  if (typeof dialog.requestClose === "function") dialog.requestClose()
  else if (dialog.dispatchEvent(new Event("cancel", { cancelable: true }))) dialog.close()
}, true)
