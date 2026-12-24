#!/usr/bin/env node
// Copies the curated WebRef IDL set (the `@webref/idl` package) into a directory
// that koko-idl accepts as one compilation: a few declarations that break Web
// IDL rules are patched, and idl/webref-prelude.idl is added.
//
//   node scripts/prepare-webref.mjs <@webref/idl directory> <output directory>
import { copyFileSync, mkdirSync, readFileSync, readdirSync, writeFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const [input, output] = process.argv.slice(2);
if (!input || !output) {
  console.error("usage: prepare-webref.mjs <input directory> <output directory>");
  process.exit(2);
}

// An interface without [SecureContext] must not inherit from one that has it.
const secureContext = {
  "body-tracking.idl": ["XRBodySpace"],
  "css-animation-worklet.idl": ["AnimationWorkletGlobalScope"],
  "css-layout-api.idl": ["LayoutWorkletGlobalScope"],
  "css-paint-api.idl": ["PaintWorkletGlobalScope"],
  "webaudio.idl": ["AudioWorkletGlobalScope"],
  "webxr-depth-sensing.idl": ["XRCPUDepthInformation", "XRWebGLDepthInformation", "XRGPUDepthInformation"],
  "webxr-hand-input.idl": ["XRJointSpace", "XRJointPose"],
  "webxrlayers.idl": ["XRCompositionLayer", "XRProjectionLayer", "XRQuadLayer", "XRCylinderLayer",
    "XREquirectLayer", "XRCubeLayer", "XRFisheyeLayer"],
};

function replaceOnce(source, pattern, replacement, what) {
  const matches = source.match(new RegExp(pattern.source, pattern.flags + "g"));
  if (matches?.length !== 1) throw new Error(`patch no longer applies: ${what}`);
  return source.replace(pattern, replacement);
}

function addSecureContext(source, name, file) {
  // The extended attribute list, if any, directly before `interface Name`.
  const pattern = new RegExp(String.raw`(\[(?:[^\[\]]|\[[^\]]*\])*\]\s*)?(\binterface ${name}(?=\s*:))`);
  return replaceOnce(source, pattern, (_, attributes, declaration) => attributes
    ? attributes.replace("[", "[SecureContext, ") + declaration
    : `[SecureContext] ${declaration}`, `${file}: ${name}`);
}

mkdirSync(output, { recursive: true });
const files = readdirSync(input).filter((file) => file.endsWith(".idl")).sort();
for (const file of Object.keys(secureContext).concat("mediacapture-surface-control.idl")) {
  if (!files.includes(file)) throw new Error(`patch no longer applies: ${file} is missing`);
}
for (const file of files) {
  let source = readFileSync(join(input, file), "utf8");
  for (const name of secureContext[file] ?? []) source = addSecureContext(source, name, file);
  // screen-capture.idl already declares this constructor.
  if (file === "mediacapture-surface-control.idl") {
    source = replaceOnce(source, /(partial interface CaptureController \{\s*?\n)[ \t]*constructor\(\);\r?\n/,
      "$1", `${file}: duplicate constructor`);
  }
  // The partial interface is already [SecureContext]; members must not repeat it.
  if (file === "managed-configuration.idl") {
    source = replaceOnce(source, /\[SecureContext, SameObject\](?=\s*readonly attribute NavigatorManagedData managed;)/, "[SameObject]", `${file}: repeated [SecureContext]`);
  }
  // A partial interface must not be exposed more widely than its primary one,
  // so these fall back to the primary declaration's [Exposed].
  if (file === "mediacapture-extensions.idl") {
    for (const name of ["MediaStream", "MediaStreamTrackEvent"]) {
      source = replaceOnce(source, new RegExp(String.raw`\[Exposed=\(Window,DedicatedWorker\)\](?=\s*partial interface ${name}\b)`), "",
        `${file}: ${name} exposure`);
    }
  }
  if (file === "webrtc-extensions.idl") {
    source = replaceOnce(source, /\[Exposed=\(Window,Worker\), Transferable\](?=\s*partial interface RTCDataChannel\b)/,
      "[Transferable]", `${file}: RTCDataChannel exposure`);
  }
  // [SameObject] has no meaning on a boolean.
  if (source.includes("interface mixin NetworkInformationSaveData")) {
    source = replaceOnce(source, /\[SameObject\] (?=readonly attribute boolean saveData;)/, "", `${file}: saveData`);
  }
  // A dictionary member that is not nullable cannot default to null.
  if (file === "css-layout-api.idl") {
    source = replaceOnce(source, /(BreakTokenOptions breakToken) = null;/, "$1;", `${file}: breakToken default`);
  }
  // Dictionary members cannot be nullable dictionaries.
  if (source.includes("dictionary IntersectionObserverEntryInit")) {
    source = replaceOnce(source, /DOMRectInit\? rootBounds;/, "object? rootBounds;", `${file}: rootBounds`);
  }
  if (file === "webxr-dom-overlays.idl") {
    source = replaceOnce(source, /XRDOMOverlayInit\? domOverlay;/, "object? domOverlay;", `${file}: domOverlay`);
  }
  // Two enumerations cannot be told apart in a union either.
  if (file === "digital-credentials.idl") {
    source = replaceOnce(source, /typedef \(DigitalCredentialPresentationProtocol or DigitalCredentialIssuanceProtocol\) DigitalCredentialProtocol;/,
      "typedef DOMString DigitalCredentialProtocol;", `${file}: protocol union`);
  }
  if (source.includes("dictionary Report {")) {
    source = replaceOnce(source, /ReportBody\? body;/, "object? body;", `${file}: Report.body`);
  }
  // Two dictionaries cannot be told apart in a union.
  if (source.includes("dictionary CollectedClientPaymentData")) {
    source = replaceOnce(source, /\(CollectedClientAdditionalPaymentData or CollectedClientAdditionalPaymentRegistrationData\) payment;/,
      "object payment;", `${file}: payment union`);
  }
  // A dictionary cannot contain itself directly, even optionally.
  if (source.includes("dictionary RouterCondition")) {
    source = replaceOnce(source, /\bRouterCondition _?not;/, "object not;", `${file}: RouterCondition.not`);
  }
  writeFileSync(join(output, file), source);
}
const prelude = "webref-prelude.idl";
copyFileSync(join(dirname(fileURLToPath(import.meta.url)), "..", "idl", prelude), join(output, prelude));
console.log(`prepared ${files.length + 1} IDL files in ${output}`);
