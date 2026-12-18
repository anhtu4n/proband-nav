import Foundation
import Compression
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// Renders ultra-compact 480x480 True-Black (#000000) AMOLED 4-bit (16-color) Indexed-Palette PNGs
/// from 100% REAL OpenStreetMap road/waterway geometry + Safety Hazards (Phạt Nguội & Traffic Lights),
/// with optional Apple `MKMapSnapshotter` CGImage dark-palette quantization.
public enum DarkMiniMapEncoder {

    public static let sceneDimension = 480

    /// 16-color True-Black (#000000) AMOLED Palette (Index 0 = 0 mA physical pixel off!)
    public static let palette: [(UInt8, UInt8, UInt8)] = [
        (0, 0, 0),       // 0: Pure True-Black AMOLED Background (#000000 — 0 mA power!)
        (8, 15, 26),     // 1: Subtle Spatial Grid / Land Block (#080F1A)
        (12, 34, 59),    // 2: Real River / Canal Waterway (#0C223B)
        (22, 36, 56),    // 3: Real Alley / Service Street (#162438)
        (34, 54, 84),    // 4: Real Residential / Tertiary Street (#223654)
        (52, 82, 124),   // 5: Real Secondary / Primary Arterial Fill (#34527C)
        (78, 116, 166),  // 6: Major Arterial / Highway Casing (#4E74A6)
        (0, 88, 120),    // 7: Active Route Outer Halo (#005878)
        (0, 168, 214),   // 8: Active Route Mid Edge (#00A8D6)
        (0, 229, 255),   // 9: Active Route Core Neon Cyan (#00E5FF)
        (16, 245, 160),  // 10: Imminent Turn / Traffic Signal Green (#10F5A0)
        (78, 96, 120),   // 11: Traveled Route Trail (#4E6078)
        (255, 184, 48),  // 12: Phạt Nguội Camera / Traffic Amber (#FFB830)
        (255, 59, 92),   // 13: Destination Pin / Camera Lens / Red (#FF3B5C)
        (176, 198, 226), // 14: Soft White Intersection Accent (#B0C6E2)
        (255, 255, 255)  // 15: Pure Crisp White Chevrons (#FFFFFF)
    ]

    public struct GeoPoint: Codable, Sendable, Equatable {
        public let latitude: Double
        public let longitude: Double

        public init(latitude: Double, longitude: Double) {
            self.latitude = latitude
            self.longitude = longitude
        }
    }

    public struct RoadPolyline: Sendable {
        public let points: [GeoPoint]
        public let tier: Int // 1=alley, 2=residential, 3=secondary, 4=primary, 5=expressway

        public init(points: [GeoPoint], isMajor: Bool) {
            self.points = points
            self.tier = isMajor ? 4 : 2
        }

        public init(points: [GeoPoint], tier: Int) {
            self.points = points
            self.tier = max(1, min(5, tier))
        }
    }

    public struct MapHazardMarker: Sendable {
        public let coordinate: GeoPoint
        public let isSpeedCamera: Bool // true = Phạt Nguội camera, false = Traffic Signal

        public init(coordinate: GeoPoint, isSpeedCamera: Bool) {
            self.coordinate = coordinate
            self.isSpeedCamera = isSpeedCamera
        }
    }

    public struct RenderedScene: Sendable {
        public let sceneId: String
        public let center: GeoPoint
        public let metersPerPixel: Double
        public let pngData: Data
        public let fnv1aHash: String
    }

    public static func project(
        point: GeoPoint,
        center: GeoPoint,
        metersPerPixel: Double
    ) -> (x: Double, y: Double) {
        let latRad = center.latitude * .pi / 180.0
        let metersPerDegLat = 111_132.92
        let metersPerDegLon = 111_412.84 * cos(latRad)
        let eastMeters = (point.longitude - center.longitude) * metersPerDegLon
        let northMeters = (point.latitude - center.latitude) * metersPerDegLat
        let half = Double(sceneDimension) / 2.0
        return (
            x: half + eastMeters / metersPerPixel,
            y: half - northMeters / metersPerPixel
        )
    }

    /// Renders 100% REAL streets, waterways, active route, turn chevrons, traffic signals,
    /// and Phạt Nguội cameras into a True-Black AMOLED 4-bit PNG (~3–7 KB).
    public static func renderScene(
        sceneId: String,
        center: GeoPoint,
        metersPerPixel: Double = 0.85,
        roads: [RoadPolyline],
        waterways: [[GeoPoint]] = [],
        hazards: [MapHazardMarker] = [],
        routePoints: [GeoPoint],
        currentRouteIndex: Int = 0,
        destination: GeoPoint? = nil,
        baseIndicesOverride: [UInt8]? = nil
    ) -> RenderedScene {
        let w = sceneDimension
        let h = sceneDimension
        var indices = (baseIndicesOverride?.count == w * h)
            ? baseIndicesOverride!
            : [UInt8](repeating: 0, count: w * h)

        func setPx(_ x: Int, _ y: Int, _ colorIdx: UInt8) {
            if x >= 0 && x < w && y >= 0 && y < h {
                indices[y * w + x] = colorIdx
            }
        }

        func fillDisc(_ cx: Int, _ cy: Int, _ r: Int, _ colorIdx: UInt8) {
            let r2 = r * r
            let yMin = max(0, cy - r)
            let yMax = min(h - 1, cy + r)
            let xMin = max(0, cx - r)
            let xMax = min(w - 1, cx + r)
            if xMin > xMax || yMin > yMax { return }
            for y in yMin...yMax {
                let dy = y - cy
                for x in xMin...xMax {
                    let dx = x - cx
                    if dx * dx + dy * dy <= r2 {
                        indices[y * w + x] = colorIdx
                    }
                }
            }
        }

        func strokeLine(_ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double, radius: Int, colorIdx: UInt8) {
            let pad = Double(radius + 4)
            if (x0 < -pad && x1 < -pad) || (x0 > Double(w) + pad && x1 > Double(w) + pad) ||
               (y0 < -pad && y1 < -pad) || (y0 > Double(h) + pad && y1 > Double(h) + pad) {
                return
            }
            let dist = hypot(x1 - x0, y1 - y0)
            let steps = max(1, Int(ceil(dist * 1.2)))
            for s in 0...steps {
                let t = Double(s) / Double(steps)
                let px = Int((x0 + (x1 - x0) * t).rounded())
                let py = Int((y0 + (y1 - y0) * t).rounded())
                if radius <= 0 { setPx(px, py, colorIdx) }
                else { fillDisc(px, py, radius, colorIdx) }
            }
        }

        if baseIndicesOverride == nil {
            // 1. Minimal True-Black Eco Grid dots (sparse so >85% stays pure #000000)
            let gridStep = max(40, Int((90.0 / metersPerPixel).rounded()))
            for gy in stride(from: gridStep / 2, to: h, by: gridStep) {
                for gx in stride(from: 0, to: w, by: 8) { setPx(gx, gy, 1) }
            }
            for gx in stride(from: gridStep / 2, to: w, by: gridStep) {
                for gy in stride(from: 0, to: h, by: 8) { setPx(gx, gy, 1) }
            }

            // 2. Real Rivers & Canals
            for river in waterways where river.count >= 2 {
                let proj = river.map { project(point: $0, center: center, metersPerPixel: metersPerPixel) }
                for i in 0..<(proj.count - 1) {
                    strokeLine(proj[i].x, proj[i].y, proj[i + 1].x, proj[i + 1].y, radius: 7, colorIdx: 2)
                }
            }

            // 3. Real OpenStreetMap Street Hierarchy (sorted from smallest alleys up to major arterials)
            let sortedRoads = roads.sorted { $0.tier < $1.tier }
            for road in sortedRoads where road.points.count >= 2 {
                let proj = road.points.map { project(point: $0, center: center, metersPerPixel: metersPerPixel) }
                let (casingR, fillR, casingCol, fillCol): (Int, Int, UInt8, UInt8) = {
                    switch road.tier {
                    case 1: return (1, 0, 3, 3) // Hẻm / Alley
                    case 2: return (2, 1, 4, 3) // Đường nội bộ / Residential
                    case 3: return (4, 2, 5, 4) // Đường nhánh / Secondary-Tertiary
                    case 4: return (6, 4, 6, 5) // Trục chính / Primary Arterial
                    default: return (7, 5, 6, 5) // Quốc lộ / Expressway
                    }
                }()
                for i in 0..<(proj.count - 1) {
                    strokeLine(proj[i].x, proj[i].y, proj[i + 1].x, proj[i + 1].y, radius: casingR, colorIdx: casingCol)
                }
                if fillR > 0 {
                    for i in 0..<(proj.count - 1) {
                        strokeLine(proj[i].x, proj[i].y, proj[i + 1].x, proj[i + 1].y, radius: fillR, colorIdx: fillCol)
                    }
                }
            }
        }

        // 4. Active Route Polyline + Chevrons
        if routePoints.count >= 2 {
            let proj = routePoints.map { project(point: $0, center: center, metersPerPixel: metersPerPixel) }
            let split = max(0, min(proj.count - 1, currentRouteIndex))

            if split > 0 {
                for i in 0..<split {
                    strokeLine(proj[i].x, proj[i].y, proj[i + 1].x, proj[i + 1].y, radius: 3, colorIdx: 11)
                }
            }
            for i in split..<(proj.count - 1) {
                strokeLine(proj[i].x, proj[i].y, proj[i + 1].x, proj[i + 1].y, radius: 7, colorIdx: 7)
            }
            for i in split..<(proj.count - 1) {
                strokeLine(proj[i].x, proj[i].y, proj[i + 1].x, proj[i + 1].y, radius: 4, colorIdx: 9)
            }

            var accum = 0.0
            for i in split..<(proj.count - 1) {
                let p0 = proj[i]
                let p1 = proj[i + 1]
                let segLen = hypot(p1.x - p0.x, p1.y - p0.y)
                if segLen < 4 { continue }
                let ux = (p1.x - p0.x) / segLen
                let uy = (p1.y - p0.y) / segLen
                var d = 24.0 - accum
                while d < segLen {
                    if d >= 0 {
                        let cx = p0.x + ux * d
                        let cy = p0.y + uy * d
                        let px = -uy
                        let py = ux
                        strokeLine(cx - ux * 5 + px * 5, cy - uy * 5 + py * 5, cx + ux * 3, cy + uy * 3, radius: 1, colorIdx: 15)
                        strokeLine(cx - ux * 5 - px * 5, cy - uy * 5 - py * 5, cx + ux * 3, cy + uy * 3, radius: 1, colorIdx: 15)
                    }
                    d += 54.0
                }
                accum = (accum + segLen).truncatingRemainder(dividingBy: 54.0)
            }
        }

        // 5. Real Safety Hazards on Map (Traffic Signals & Phạt Nguội Cameras)
        for hz in hazards {
            let hp = project(point: hz.coordinate, center: center, metersPerPixel: metersPerPixel)
            let hx = Int(hp.x.rounded())
            let hy = Int(hp.y.rounded())
            guard hx >= -12 && hx <= w + 12 && hy >= -12 && hy <= h + 12 else { continue }

            if hz.isSpeedCamera {
                // High-contrast Phạt Nguội Camera Marker: White halo -> Amber body -> Red lens core
                fillDisc(hx, hy, 9, 15)
                fillDisc(hx, hy, 7, 12)
                fillDisc(hx, hy, 3, 13)
            } else {
                // Traffic Signal Marker: Dark housing -> Red + Amber + Green micro-lights
                fillDisc(hx, hy, 6, 3)
                fillDisc(hx, hy - 3, 2, 13)
                fillDisc(hx, hy, 2, 12)
                fillDisc(hx, hy + 3, 2, 10)
            }
        }

        // 6. Destination Pin
        if let dest = destination {
            let dp = project(point: dest, center: center, metersPerPixel: metersPerPixel)
            let dx = Int(dp.x.rounded())
            let dy = Int(dp.y.rounded())
            fillDisc(dx, dy, 9, 15)
            fillDisc(dx, dy, 6, 13)
            fillDisc(dx, dy, 2, 15)
        }

        let png = encode4BitIndexedPNG(width: w, height: h, indices: indices)
        return RenderedScene(
            sceneId: sceneId,
            center: center,
            metersPerPixel: metersPerPixel,
            pngData: png,
            fnv1aHash: XiaomiCrypto.fnv1aHex(png)
        )
    }

    #if canImport(CoreGraphics)
    /// Quantizes an Apple `MKMapSnapshotter` dark-mode CGImage (480x480) into our 16-color
    /// True-Black (#000000) AMOLED palette so near-black map background pixels turn completely OFF (0 mA).
    public static func quantizeDarkSnapshotCGImage(_ cgImage: CGImage) -> [UInt8]? {
        let w = sceneDimension
        let h = sceneDimension
        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &rgba,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))

        var out = [UInt8](repeating: 0, count: w * h)
        for i in 0..<(w * h) {
            let r = Int(rgba[i * 4])
            let g = Int(rgba[i * 4 + 1])
            let b = Int(rgba[i * 4 + 2])
            let luma = (r * 77 + g * 150 + b * 29) >> 8
            // Clamp dark background tones directly to Pure Black (Index 0) for AMOLED battery & thermal savings
            if luma < 24 {
                out[i] = 0
            } else if b > r + 18 && luma < 65 {
                out[i] = 2 // Water
            } else if luma < 44 {
                out[i] = 3 // Minor alley
            } else if luma < 68 {
                out[i] = 4 // Residential street
            } else if luma < 105 {
                out[i] = 5 // Primary arterial
            } else if luma < 155 {
                out[i] = 6 // Major highway / label halo
            } else {
                out[i] = 14 // Crisp street name text
            }
        }
        return out
    }
    #endif

    // MARK: - 4-Bit Indexed Palette PNG Encoder (Color Type 3, Bit Depth 4)

    public static func encode4BitIndexedPNG(
        width: Int,
        height: Int,
        indices: [UInt8]
    ) -> Data {
        precondition(width % 2 == 0 && indices.count == width * height)

        func makeChunk(type: String, body: Data) -> Data {
            let typeBytes = Data(type.utf8)
            var out = Data(capacity: 12 + body.count)
            var lenBE = UInt32(body.count).bigEndian
            withUnsafeBytes(of: &lenBE) { out.append(contentsOf: $0) }
            out.append(typeBytes)
            out.append(body)
            let crc = XiaomiCrypto.crc32(typeBytes + body)
            var crcBE = crc.bigEndian
            withUnsafeBytes(of: &crcBE) { out.append(contentsOf: $0) }
            return out
        }

        var ihdr = Data(capacity: 13)
        var wBE = UInt32(width).bigEndian
        var hBE = UInt32(height).bigEndian
        withUnsafeBytes(of: &wBE) { ihdr.append(contentsOf: $0) }
        withUnsafeBytes(of: &hBE) { ihdr.append(contentsOf: $0) }
        ihdr.append(contentsOf: [4, 3, 0, 0, 0])

        var plte = Data(capacity: 48)
        for (r, g, b) in palette {
            plte.append(contentsOf: [r, g, b])
        }

        let rowPackedBytes = width / 2
        var scanlines = Data(capacity: height * (1 + rowPackedBytes))
        for y in 0..<height {
            scanlines.append(0x00)
            let rowBase = y * width
            for x in stride(from: 0, to: width, by: 2) {
                let hi = indices[rowBase + x] & 0x0F
                let lo = indices[rowBase + x + 1] & 0x0F
                scanlines.append((hi << 4) | lo)
            }
        }

        let zlibPayload = zlibCompress(scanlines)

        var png = Data([137, 80, 78, 71, 13, 10, 26, 10])
        png.append(makeChunk(type: "IHDR", body: ihdr))
        png.append(makeChunk(type: "PLTE", body: plte))
        png.append(makeChunk(type: "IDAT", body: zlibPayload))
        png.append(makeChunk(type: "IEND", body: Data()))
        return png
    }

    private static func zlibCompress(_ raw: Data) -> Data {
        let dstCap = max(1024, raw.count + 256)
        var compressed = Data(count: dstCap)
        let written: Int = raw.withUnsafeBytes { srcPtr in
            compressed.withUnsafeMutableBytes { dstPtr in
                guard let sBase = srcPtr.baseAddress?.assumingMemoryBound(to: UInt8.self),
                      let dBase = dstPtr.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                    return 0
                }
                return compression_encode_buffer(
                    dBase,
                    dstCap,
                    sBase,
                    raw.count,
                    nil,
                    COMPRESSION_ZLIB
                )
            }
        }

        let adler = adler32(raw)
        var out = Data(capacity: 2 + written + 4)
        out.append(contentsOf: [0x78, 0x9C])
        out.append(compressed.prefix(written))
        var adlerBE = adler.bigEndian
        withUnsafeBytes(of: &adlerBE) { out.append(contentsOf: $0) }
        return out
    }

    private static func adler32(_ data: Data) -> UInt32 {
        var s1: UInt32 = 1
        var s2: UInt32 = 0
        for b in data {
            s1 = (s1 + UInt32(b)) % 65521
            s2 = (s2 + s1) % 65521
        }
        return (s2 << 16) | s1
    }
}
