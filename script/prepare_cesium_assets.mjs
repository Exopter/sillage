import { createHash } from "node:crypto"
import { cpSync, mkdirSync, readFileSync, rmSync, writeFileSync } from "node:fs"
import { resolve } from "node:path"

const root = resolve(import.meta.dirname, "..")
const { cesium: version, dompurify } = JSON.parse(readFileSync(`${root}/package.json`, "utf8")).dependencies
const source = `${root}/node_modules/cesium`
const installedVersion = JSON.parse(readFileSync(`${source}/package.json`, "utf8")).version
if (installedVersion !== version) throw new Error("Run npm ci to install the pinned Cesium version")

// Cesium 1.124 embeds DOMPurify 3.2.2 independently of the npm lock.
// Only replace the module in this exact upstream build. Recheck on Cesium upgrades.
const bundle = readFileSync(`${source}/Build/Cesium/Cesium.js`, "utf8")
const digest = createHash("sha256").update(bundle).digest("hex")
if (digest !== "7520b29545f5803c1f690650545d84d1bf5c25ce3c47ca65a43059604cdf1f58") {
  throw new Error("Review the embedded sanitizer before changing the Cesium build")
}
const sanitizer = readFileSync(`${root}/node_modules/dompurify/dist/purify.min.js`, "utf8")
if (!sanitizer.startsWith(`/*! @license DOMPurify ${dompurify} |`)) {
  throw new Error("Run npm ci to install the pinned DOMPurify version")
}
const start = bundle.indexOf("/*! @license DOMPurify")
const binding = "var zie=Hie();"
const end = bundle.indexOf(binding, start)
if (start < 0 || end < start) throw new Error("Missing Cesium sanitizer module")
const replacement = `var zie=(()=>{const module={exports:{}},exports=module.exports;\n${sanitizer}\nreturn module.exports;})();`
const destination = `${root}/public/vendor/cesium/${version}-${dompurify}`
rmSync(destination, { recursive: true, force: true })
mkdirSync(destination, { recursive: true })
writeFileSync(`${destination}/Cesium.js`, bundle.slice(0, start) + replacement + bundle.slice(end + binding.length))
for (const file of ["Assets", "Workers", "Widgets", "ThirdParty"]) {
  cpSync(`${source}/Build/Cesium/${file}`, `${destination}/${file}`, { recursive: true })
}
for (const file of ["LICENSE.md", "ThirdParty.json", "ThirdParty.extra.json"]) {
  cpSync(`${source}/${file}`, `${destination}/${file}`)
}
console.log(`Prepared Cesium ${version} with DOMPurify ${dompurify}`)

const captureVersion = JSON.parse(readFileSync(`${root}/package.json`, "utf8")).dependencies["html2canvas-pro"]
const captureSource = `${root}/node_modules/html2canvas-pro`
if (JSON.parse(readFileSync(`${captureSource}/package.json`, "utf8")).version !== captureVersion) {
  throw new Error("Run npm ci to install the pinned feedback capture dependency")
}
const captureDestination = `${root}/public/vendor/feedback/${captureVersion}`
mkdirSync(captureDestination, { recursive: true })
cpSync(`${captureSource}/dist/html2canvas-pro.esm.js`, `${captureDestination}/html2canvas-pro.esm.js`)
cpSync(`${captureSource}/LICENSE`, `${captureDestination}/LICENSE`)
console.log(`Prepared feedback capture ${captureVersion}`)
