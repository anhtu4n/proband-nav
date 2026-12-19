import assert from "node:assert/strict"
import fs from "node:fs"
import path from "node:path"
import { execFileSync } from "node:child_process"
import {
  SCENE_SIZE,
  PUCK_X,
  PUCK_Y,
  DEFAULT_RIDER_SETTINGS,
  decodeBase64Into,
  fnv1aHex,
  validateMapImageBytes,
  shortestAngleDelta,
  computeSceneTransform,
  createMotionState,
  planHapticPulses,
  computeTargetBrightness,
  formatDistanceText
} from "../src/common/protocol.js"

const distDir = path.resolve("dist")
const rpkPath = path.join(distDir, "com.probandnav.map.release.2.3.0.rpk")

console.log("1. Verifying compiled Vela RPK v2.3.0 (Global-Safe + getReadyState) binary & RSA signature block...")
assert.ok(fs.existsSync(rpkPath), `Missing compiled RPK at ${rpkPath}`)
const rpkBytes = fs.readFileSync(rpkPath)
assert.equal(rpkBytes[0], 0x50)
assert.equal(rpkBytes[1], 0x4b)
assert.ok(
  rpkBytes.includes(Buffer.from("RPK Sig Block 42", "ascii")),
  "RPK must contain Xiaomi Vela 'RPK Sig Block 42' cryptographic signature"
)

const inspectJson = execFileSync(
  "python3",
  [
    "-c",
    `
import json, zipfile, sys
with zipfile.ZipFile(sys.argv[1], "r") as z:
    names = z.namelist()
    manifest = json.loads(z.read("manifest.json").decode("utf-8"))
    page_js = z.read("pages/index/index.js").decode("utf-8")
    png_types = {}
    for n in names:
        if n.endswith(".png"):
            b = z.read(n)
            png_types[n] = {"bit_depth": b[24], "color_type": b[25]}
    print(json.dumps({
        "names": names,
        "manifest": manifest,
        "has_bad_brightness": ("getMode" in page_js or "setMode" in page_js),
        "has_keep_screen_on": ("setKeepScreenOn" in page_js),
        "has_data_uri": ("data:image/" in page_js),
        "has_geolocation_js": ("system.geolocation" in page_js),
        "has_get_ready_state": ("getReadyState" in page_js),
        "png_types": png_types
    }))
`,
    rpkPath
  ],
  { encoding: "utf-8" }
)

const info = JSON.parse(inspectJson)
assert.ok(info.names.includes("META-INF/CERT"), "RPK must include META-INF/CERT")
assert.equal(info.manifest.package, "com.probandnav.map")
assert.equal(info.manifest.versionName, "2.3.0")
assert.equal(info.manifest.versionCode, 5, "versionCode must be bumped to 5 for v2.3.0 RPK")
assert.equal(
  info.manifest.features.some((f) => f && f.name === "system.geolocation"),
  false,
  "Global Band 9 Pro RPK must NEVER declare system.geolocation (unsupported module crashes QuickJS)"
)
assert.equal(info.has_geolocation_js, false, "Compiled JS must NEVER import @system.geolocation")
assert.equal(info.has_get_ready_state, true, "Compiled JS MUST call getReadyState() to trigger Vela Command 20/6")
assert.equal(info.manifest.config.designWidth, 336, "designWidth must be 336 for Band 9 Pro+")
assert.equal(info.manifest.minAPILevel, 1)
assert.equal(info.has_bad_brightness, false, "Must NEVER call brightness.getMode/setMode (hangs Vela bands)")
assert.equal(info.has_keep_screen_on, true, "Must keep screen continuously ON via setKeepScreenOn")
assert.equal(info.has_data_uri, false, "Must NEVER render data:image/ URIs (freezes Vela bands)")

assert.ok(info.png_types["common/v2icons/logo_v21.png"], "Must include new official logo_v21.png")
assert.ok(info.png_types["common/v2icons/speed_camera.png"], "Must include speed_camera.png")
assert.ok(info.png_types["common/v2icons/traffic_light.png"], "Must include traffic_light.png")
for (const [pngName, meta] of Object.entries(info.png_types)) {
  assert.equal(meta.color_type, 6, `Bundled asset ${pngName} must be Truecolor RGBA (color_type=6)`)
  assert.equal(meta.bit_depth, 8)
}
console.log(`   OK: RPK v2.3.0 (${(rpkBytes.length / 1024).toFixed(1)} KB) signed & verified (${Object.keys(info.png_types).length} RGBA assets).`)

console.log("2. Verifying Base64 chunk assembly & FNV-1a checksum parity...")
assert.equal(fnv1aHex(Buffer.from("ProBandNav-Band9Pro", "utf-8")), "c2569932")
const samplePayload = cryptoRandomDeterministic(1750)
const rxBuf = new Uint8Array(samplePayload.length)
let off = 0
for (const part of [
  Buffer.from(samplePayload.subarray(0, 540)).toString("base64"),
  Buffer.from(samplePayload.subarray(540, 1080)).toString("base64"),
  Buffer.from(samplePayload.subarray(1080)).toString("base64")
]) {
  const n = decodeBase64Into(part, rxBuf, off)
  assert.ok(n > 0)
  off += n
}
assert.equal(fnv1aHex(rxBuf), fnv1aHex(samplePayload))
console.log("   OK: Windowed Base64 chunk assembly & FNV-1a hash match byte-for-byte.")

console.log("3. Verifying Rider Puck pinning invariant & Red-Light Thermal Idle Sleep...")
for (const heading of [0, 28, 45, 90, 135, 180, 242, 270, 359]) {
  for (const [dx, dy] of [[0, 0], [42, -68], [-85, 55]]) {
    const tf = computeSceneTransform(dx, dy, heading, false)
    const rad = (tf.rotateDeg * Math.PI) / 180
    const half = SCENE_SIZE / 2
    const screenX = tf.left + half + (dx * Math.cos(rad) - dy * Math.sin(rad))
    const screenY = tf.top + half + (dx * Math.sin(rad) + dy * Math.cos(rad))
    assert.ok(Math.abs(screenX - PUCK_X) <= 0.65, `Rider X drifted: ${screenX}`)
    assert.ok(Math.abs(screenY - PUCK_Y) <= 0.65, `Rider Y drifted: ${screenY}`)
  }
}

// Stopped at red light -> motion governor must enter zero-DOM settled sleep
const stoppedMotion = createMotionState()
stoppedMotion.applyPose(10, -20, 90, 0, 0.85, 1000)
const tickRes = stoppedMotion.tick(1050)
assert.equal(tickRes.settled, true, "Stationary rider at red light must enter zero-CPU settled sleep")
assert.equal(tickRes.changed, false)
console.log("   OK: Sub-pixel pinning & zero-CPU red-light thermal sleep verified.")

console.log("4. Verifying Smart Haptic Pulses & Eco-AMOLED Brightness Planner...")
assert.deepEqual(planHapticPulses("camera", DEFAULT_RIDER_SETTINGS), ["long", "short", "short"])
assert.deepEqual(planHapticPulses("overspeed", DEFAULT_RIDER_SETTINGS), ["long", "long"])
assert.deepEqual(planHapticPulses("traffic_light", DEFAULT_RIDER_SETTINGS), ["short"])
assert.deepEqual(planHapticPulses("camera", { ...DEFAULT_RIDER_SETTINGS, masterVibrate: false }), [])

// Straight cruise -> Eco 95/255; Phạt nguội 280m ahead -> Active 220/255
assert.equal(
  computeTargetBrightness({ recentTouch: false, isOverSpeed: false, turnDist: 450, camDist: 0, lightDist: 0 }, DEFAULT_RIDER_SETTINGS),
  95
)
assert.equal(
  computeTargetBrightness({ recentTouch: false, isOverSpeed: false, turnDist: 450, camDist: 280, lightDist: 0 }, DEFAULT_RIDER_SETTINGS),
  220
)
assert.equal(formatDistanceText(1450), "1.5 km")
console.log("   OK: 3-beat Phạt Nguội haptics & Eco-AMOLED dimmer verified.\nALL RPK v2.0 TESTS PASSED!")

function cryptoRandomDeterministic(len) {
  const out = new Uint8Array(len)
  let seed = 0x12345678
  for (let i = 0; i < len; i++) {
    seed = (Math.imul(seed, 1664525) + 1013904223) >>> 0
    out[i] = (seed >>> 16) & 0xff
  }
  return out
}
