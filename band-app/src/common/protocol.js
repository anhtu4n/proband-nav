/**
 * ProBandNav v2.0 Shared Protocol, Adaptive 60Hz Motion Governor,
 * Smart Haptic Sequencer & Eco-AMOLED Thermal Protection Engine
 * Engineered for Xiaomi Smart Band 9 Pro / 10 Pro / 11 Pro (336x480 60Hz AMOLED).
 */

const BASE64_LUT = (function () {
  const chars = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
  const table = new Int16Array(128)
  for (let i = 0; i < 128; i++) table[i] = -1
  for (let i = 0; i < chars.length; i++) table[chars.charCodeAt(i)] = i
  return table
})()

export const SCENE_SIZE = 480
export const VIEWPORT_W = 336
export const VIEWPORT_H = 324
export const PUCK_X = 168
export const PUCK_Y = 196
export const MAX_SCENE_BYTES = 20480

export const DEFAULT_RIDER_SETTINGS = {
  masterVibrate: true,
  vibrateTurns: true,
  vibrateCamera: true,
  vibrateSpeed: true,
  vibrateTrafficLight: true,
  ecoDimmer: true,
  ecoBrightness: 95,
  activeBrightness: 220,
  useBandGnssBackup: false,
  speedToleranceKmh: 3
}

/**
 * Decodes Base64 chunk into target Uint8Array at byteOffset without intermediate strings.
 */
export function decodeBase64Into(b64, target, byteOffset) {
  if (typeof b64 !== "string" || !target) return -1
  const cleanLen = b64.length
  if (cleanLen === 0 || cleanLen % 4 !== 0) return -1

  let padding = 0
  if (b64.charCodeAt(cleanLen - 1) === 61) padding++
  if (cleanLen >= 2 && b64.charCodeAt(cleanLen - 2) === 61) padding++

  const outLen = (cleanLen / 4) * 3 - padding
  if (byteOffset < 0 || byteOffset + outLen > target.length) return -1

  let outIdx = byteOffset
  for (let i = 0; i < cleanLen; i += 4) {
    const c0 = b64.charCodeAt(i)
    const c1 = b64.charCodeAt(i + 1)
    const c2 = b64.charCodeAt(i + 2)
    const c3 = b64.charCodeAt(i + 3)

    if (c0 > 127 || c1 > 127 || c2 > 127 || c3 > 127) return -1
    const v0 = BASE64_LUT[c0]
    const v1 = BASE64_LUT[c1]
    const v2 = c2 === 61 ? 0 : BASE64_LUT[c2]
    const v3 = c3 === 61 ? 0 : BASE64_LUT[c3]
    if (v0 < 0 || v1 < 0 || v2 < 0 || v3 < 0) return -1

    const triple = (v0 << 18) | (v1 << 12) | (v2 << 6) | v3
    target[outIdx++] = (triple >> 16) & 0xff
    if (c2 !== 61) target[outIdx++] = (triple >> 8) & 0xff
    if (c3 !== 61) target[outIdx++] = triple & 0xff
  }
  return outLen
}

/**
 * Computes unsigned 32-bit FNV-1a checksum as 8-char lowercase hex string.
 */
export function fnv1aHex(bytes, length) {
  const len = length !== undefined ? length : bytes.length
  let hash = 0x811c9dc5
  for (let i = 0; i < len; i++) {
    hash ^= bytes[i]
    hash = Math.imul(hash, 0x01000193) >>> 0
  }
  return ("00000000" + hash.toString(16)).slice(-8)
}

/**
 * Validates PNG (indexed 4/8-bit or RGB/RGBA 8-bit, dimensions 64..512) or JPEG header
 * before writing to internal://files/ so Vela native image decoder never crashes.
 */
export function validateMapImageBytes(bytes, expectedFormat) {
  if (!bytes || bytes.length < 33 || bytes.length > MAX_SCENE_BYTES) return false
  if (expectedFormat === "jpg" || expectedFormat === "jpeg") {
    return (
      bytes[0] === 0xff &&
      bytes[1] === 0xd8 &&
      bytes[bytes.length - 2] === 0xff &&
      bytes[bytes.length - 1] === 0xd9
    )
  }
  const sig = [137, 80, 78, 71, 13, 10, 26, 10, 0, 0, 0, 13, 73, 72, 68, 82]
  for (let i = 0; i < sig.length; i++) {
    if (bytes[i] !== sig[i]) return false
  }
  const width =
    ((bytes[16] << 24) | (bytes[17] << 16) | (bytes[18] << 8) | bytes[19]) >>> 0
  const height =
    ((bytes[20] << 24) | (bytes[21] << 16) | (bytes[22] << 8) | bytes[23]) >>> 0
  if (width < 64 || width > 512 || height < 64 || height > 512) return false
  const bitDepth = bytes[24]
  const colorType = bytes[25]
  const validDepth =
    (colorType === 3 && (bitDepth === 4 || bitDepth === 8)) ||
    ((colorType === 2 || colorType === 6) && bitDepth === 8)
  return validDepth && bytes[26] === 0 && bytes[27] === 0 && bytes[28] === 0
}

export function shortestAngleDelta(fromDeg, toDeg) {
  return ((toDeg - fromDeg) % 360 + 540) % 360 - 180
}

/**
 * Computes exact CSS left, top, and rotation degrees to pin point (240 + dx, 240 + dy)
 * of a North-Up 480x480 map image directly under the Rider Puck (168, 196)
 * using default center transform-origin (50% 50%).
 */
export function computeSceneTransform(dx, dy, headingDeg, northUpMode) {
  const half = SCENE_SIZE / 2
  const rotDeg = northUpMode ? 0 : -headingDeg
  const rad = (rotDeg * Math.PI) / 180
  const cosA = Math.cos(rad)
  const sinA = Math.sin(rad)
  const rx = dx * cosA - dy * sinA
  const ry = dx * sinA + dy * cosA
  // Quantize to 0.5px / 0.5deg to suppress sub-pixel DOM churn and keep Band 9 Pro CPU cool
  return {
    left: Math.round((PUCK_X - half - rx) * 2) / 2,
    top: Math.round((PUCK_Y - half - ry) * 2) / 2,
    rotateDeg: Math.round(rotDeg * 2) / 2,
    puckRotateDeg: northUpMode ? Math.round(headingDeg * 2) / 2 : 0
  }
}

/**
 * Adaptive Dead-Reckoning & Thermal-Aware Motion State Machine.
 * Automatically enters zero-CPU idle sleep when stopped at red lights.
 */
export function createMotionState() {
  return {
    targetDx: 0,
    targetDy: 0,
    renderDx: 0,
    renderDy: 0,
    targetHeading: 0,
    renderHeading: 0,
    speedMps: 0,
    metersPerPx: 0.85,
    lastPoseAt: 0,
    lastTickAt: 0,
    initialized: false,
    isSettled: true,

    applyPose(dx, dy, headingDeg, speedKmh, metersPerPx, nowMs) {
      const mpp = metersPerPx > 0.05 ? metersPerPx : this.metersPerPx
      this.metersPerPx = mpp
      this.speedMps = Math.max(0, (speedKmh || 0) / 3.6)
      this.targetDx = dx || 0
      this.targetDy = dy || 0
      this.targetHeading = ((headingDeg || 0) % 360 + 360) % 360
      this.lastPoseAt = nowMs
      this.isSettled = false

      if (!this.initialized) {
        this.renderDx = this.targetDx
        this.renderDy = this.targetDy
        this.renderHeading = this.targetHeading
        this.lastTickAt = nowMs
        this.initialized = true
      }
    },

    resetForNewScene(dx, dy, headingDeg, nowMs) {
      this.targetDx = dx || 0
      this.targetDy = dy || 0
      this.renderDx = this.targetDx
      this.renderDy = this.targetDy
      if (typeof headingDeg === "number") {
        this.targetHeading = ((headingDeg % 360) + 360) % 360
        this.renderHeading = this.targetHeading
      }
      this.lastPoseAt = nowMs
      this.lastTickAt = nowMs
      this.initialized = true
      this.isSettled = false
    },

    tick(nowMs) {
      if (!this.initialized) return { changed: false, settled: true }
      const dt = Math.max(0, Math.min(0.15, (nowMs - this.lastTickAt) / 1000))
      this.lastTickAt = nowMs

      const ageSec = (nowMs - this.lastPoseAt) / 1000
      let projectedDx = this.targetDx
      let projectedDy = this.targetDy
      if (ageSec >= 0 && ageSec <= 1.2 && this.speedMps > 0.7 && this.metersPerPx > 0.05) {
        const pxTravel = (this.speedMps * ageSec) / this.metersPerPx
        const hRad = (this.targetHeading * Math.PI) / 180
        projectedDx += Math.sin(hRad) * pxTravel
        projectedDy -= Math.cos(hRad) * pxTravel
      }

      projectedDx = Math.max(-160, Math.min(160, projectedDx))
      projectedDy = Math.max(-160, Math.min(160, projectedDy))

      const errDist = Math.hypot(projectedDx - this.renderDx, projectedDy - this.renderDy)
      const dAngle = shortestAngleDelta(this.renderHeading, this.targetHeading)

      // Red-light / Stationary CPU Sleep Gate: zero DOM updates when settled
      if (this.speedMps <= 0.55 && errDist < 0.35 && Math.abs(dAngle) < 0.4) {
        this.renderDx = projectedDx
        this.renderDy = projectedDy
        this.renderHeading = this.targetHeading
        this.isSettled = true
        return { changed: false, settled: true }
      }

      const posAlpha = 1 - Math.exp(-10 * dt)
      const rotAlpha = 1 - Math.exp(-12 * dt)

      this.renderDx += (projectedDx - this.renderDx) * posAlpha
      this.renderDy += (projectedDy - this.renderDy) * posAlpha
      this.renderHeading = ((this.renderHeading + dAngle * rotAlpha) % 360 + 360) % 360
      this.isSettled = false
      return { changed: true, settled: false }
    }
  }
}

/**
 * Returns distinct vibration pulse sequences ('short' / 'long') for each road hazard
 * so riders recognize Phạt Nguội vs Turn vs Over-Speed by wrist feel alone.
 */
export function planHapticPulses(kind, settings) {
  const cfg = settings || DEFAULT_RIDER_SETTINGS
  if (!cfg.masterVibrate) return []

  switch (kind) {
    case "turn_prepare":
      return cfg.vibrateTurns ? ["short"] : []
    case "turn_imminent":
      return cfg.vibrateTurns ? ["short", "short"] : []
    case "camera":
      // Distinct 3-beat Phạt Nguội signature: LONG - short - short
      return cfg.vibrateCamera ? ["long", "short", "short"] : []
    case "overspeed":
      return cfg.vibrateSpeed ? ["long", "long"] : []
    case "traffic_light":
      return cfg.vibrateTrafficLight ? ["short"] : []
    case "reroute":
      return cfg.vibrateTurns ? ["short", "long"] : []
    case "pin_saved":
      return ["short"]
    default:
      return []
  }
}

/**
 * Computes optimal AMOLED brightness (45..255) while keeping screen 100% continuously ON.
 * Dims gently during long straight cruises to prevent wrist heat and save battery,
 * and boosts immediately before turns, speed cameras, traffic signals, or touches.
 */
export function computeTargetBrightness(context, settings) {
  const cfg = settings || DEFAULT_RIDER_SETTINGS
  const activeVal = Math.max(120, Math.min(255, cfg.activeBrightness || 220))
  if (!cfg.ecoDimmer) return activeVal

  const ecoVal = Math.max(55, Math.min(160, cfg.ecoBrightness || 95))
  const needsHighBrightness =
    context.recentTouch ||
    context.isOverSpeed ||
    (typeof context.turnDist === "number" && context.turnDist <= 180) ||
    (typeof context.camDist === "number" && context.camDist > 0 && context.camDist <= 350) ||
    (typeof context.lightDist === "number" && context.lightDist > 0 && context.lightDist <= 140)

  return needsHighBrightness ? activeVal : ecoVal
}

export function maneuverIconPath(maneuver) {
  switch (maneuver) {
    case "left":
      return "/common/v2icons/turn_left.png"
    case "right":
      return "/common/v2icons/turn_right.png"
    case "slight_left":
      return "/common/v2icons/turn_slight_left.png"
    case "slight_right":
      return "/common/v2icons/turn_slight_right.png"
    case "uturn":
      return "/common/v2icons/turn_uturn.png"
    case "roundabout":
      return "/common/v2icons/turn_roundabout.png"
    case "arrive":
      return "/common/v2icons/turn_arrive.png"
    default:
      return "/common/v2icons/turn_straight.png"
  }
}

export function formatDistanceText(meters) {
  if (typeof meters !== "number" || !isFinite(meters) || meters < 0) return "-- m"
  if (meters >= 1000) {
    const kmTenths = Math.round(meters / 100) / 10
    return (kmTenths >= 10 ? Math.round(kmTenths).toString() : kmTenths.toFixed(1)) + " km"
  }
  if (meters >= 100) {
    return (Math.round(meters / 10) * 10).toString() + " m"
  }
  return Math.max(0, Math.round(meters)).toString() + " m"
}
