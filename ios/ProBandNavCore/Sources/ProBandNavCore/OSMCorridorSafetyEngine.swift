import Foundation
import CoreLocation

/// $0-Cost Real-World Map Geometry & Rider Safety Intelligence Engine.
/// Fetches and caches real OpenStreetMap streets, alleys, rivers, speed limits (`maxspeed`),
/// traffic signals (`highway=traffic_signals`), and enforcement cameras (`phạt nguội`)
/// along the active route corridor, combined with Vietnam Phạt Nguội hotspots & user-pinned cameras.
public actor OSMCorridorSafetyEngine {

    public enum RoadTier: Int, Codable, Sendable {
        case alleyOrService = 1   // hẻm, service, living_street
        case residential = 2      // đường nội khu, unclassified
        case secondary = 3        // tertiary, secondary
        case primaryArterial = 4  // primary, trunk (quốc lộ, trục chính đô thị)
        case expressway = 5       // motorway (cao tốc ô tô)
    }

    public enum HazardKind: String, Codable, Sendable {
        case speedCamera = "camera"
        case trafficLight = "traffic_light"
    }

    public struct RealRoadWay: Codable, Sendable {
        public let id: Int64
        public let name: String?
        public let tier: RoadTier
        public let maxSpeedKmh: Int?
        public let isMotorwayRestrictedForBike: Bool
        public let coordinates: [DarkMiniMapEncoder.GeoPoint]
    }

    public struct WaterwayLine: Codable, Sendable {
        public let id: Int64
        public let coordinates: [DarkMiniMapEncoder.GeoPoint]
    }

    public struct SafetyHazardNode: Codable, Sendable, Identifiable {
        public let id: String
        public let kind: HazardKind
        public let coordinate: DarkMiniMapEncoder.GeoPoint
        public let speedLimitKmh: Int?
        public let label: String
        public let isUserPinned: Bool
    }

    public struct CorridorTileCache: Codable, Sendable {
        public let cellKey: String
        public let fetchedAtTimestamp: Double
        public let roads: [RealRoadWay]
        public let waterways: [WaterwayLine]
        public let hazards: [SafetyHazardNode]
    }

    public struct LiveHazardScan: Sendable {
        public let currentRoadSpeedLimit: Int
        public let nearestCameraId: String?
        public let nearestCameraDistanceMeters: Double?
        public let nearestTrafficLightId: String?
        public let nearestTrafficLightDistanceMeters: Double?
    }

    private let overpassMirrors: [URL] = [
        URL(string: "https://maps.mail.ru/osm/tools/overpass/api/interpreter")!,
        URL(string: "https://overpass.kumi.systems/api/interpreter")!,
        URL(string: "https://overpass-api.de/api/interpreter")!
    ]

    private var memoryTiles: [String: CorridorTileCache] = [:]
    private var userCameras: [SafetyHazardNode] = []
    private let cacheDirectory: URL
    private let userCamerasFile: URL

    public init() {
        let baseCache = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        self.cacheDirectory = baseCache.appendingPathComponent("ProBandNavOSM_v2", isDirectory: true)
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? baseCache
        self.userCamerasFile = docs.appendingPathComponent("probandnav_user_cameras_v2.json")

        try? FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
        if let raw = try? Data(contentsOf: userCamerasFile),
           let saved = try? JSONDecoder().decode([SafetyHazardNode].self, from: raw) {
            self.userCameras = saved
        }
    }

    // MARK: - User One-Tap "+CAM" Phạt Nguội Pinning

    public func pinUserCamera(at coord: DarkMiniMapEncoder.GeoPoint, speedLimit: Int? = nil) -> SafetyHazardNode {
        let node = SafetyHazardNode(
            id: "usr-cam-\(Int(Date().timeIntervalSince1970))",
            kind: .speedCamera,
            coordinate: coord,
            speedLimitKmh: speedLimit,
            label: "Camera Phạt Nguội (Đã ghim)",
            isUserPinned: true
        )
        userCameras.append(node)
        if let encoded = try? JSONEncoder().encode(userCameras) {
            try? encoded.write(to: userCamerasFile, options: .atomic)
        }
        return node
    }

    public func allUserAndSeededCameras() -> [SafetyHazardNode] {
        Self.vietnamSeededCameras + userCameras
    }

    // MARK: - Corridor Pre-Fetch & Local Disk Caching (0.025° ~ 2.7km cells)

    public static func cellKeyFor(latitude: Double, longitude: Double) -> String {
        let latIdx = Int(floor(latitude / 0.025))
        let lonIdx = Int(floor(longitude / 0.025))
        return "\(latIdx)_\(lonIdx)"
    }

    public static func bboxForCellKey(_ key: String) -> (south: Double, west: Double, north: Double, east: Double)? {
        let parts = key.split(separator: "_")
        guard parts.count == 2, let latIdx = Int(parts[0]), let lonIdx = Int(parts[1]) else { return nil }
        let south = Double(latIdx) * 0.025
        let west = Double(lonIdx) * 0.025
        return (south, west, south + 0.025, west + 0.025)
    }

    /// Ensures real OSM streets, waterways, traffic signals, and speed cameras are cached
    /// around the rider's current position and upcoming route corridor.
    public func ensureCorridorLoaded(around points: [DarkMiniMapEncoder.GeoPoint], maxCells: Int = 6) async {
        var neededKeys: [String] = []
        var seen = Set<String>()
        for pt in points {
            let k = Self.cellKeyFor(latitude: pt.latitude, longitude: pt.longitude)
            if seen.insert(k).inserted {
                neededKeys.append(k)
                if neededKeys.count >= maxCells { break }
            }
        }

        for key in neededKeys {
            if memoryTiles[key] != nil { continue }
            if let diskTile = loadTileFromDisk(cellKey: key) {
                memoryTiles[key] = diskTile
                continue
            }
            if let fetched = await fetchCellFromOverpass(cellKey: key) {
                memoryTiles[key] = fetched
                saveTileToDisk(fetched)
            }
        }
    }

    /// Collects all cached real roads, waterways, traffic lights, and cameras within ~600m of `center`.
    public func snapshotFeatures(around center: DarkMiniMapEncoder.GeoPoint) -> (
        roads: [RealRoadWay],
        waterways: [WaterwayLine],
        hazards: [SafetyHazardNode]
    ) {
        var keys = Set<String>()
        for dLat in [-0.012, 0.0, 0.012] {
            for dLon in [-0.012, 0.0, 0.012] {
                keys.insert(Self.cellKeyFor(latitude: center.latitude + dLat, longitude: center.longitude + dLon))
            }
        }

        var roads: [RealRoadWay] = []
        var seenRoadIds = Set<Int64>()
        var waterways: [WaterwayLine] = []
        var seenWaterIds = Set<Int64>()
        var hazards: [SafetyHazardNode] = []
        var seenHazardIds = Set<String>()

        for key in keys {
            if memoryTiles[key] == nil, let disk = loadTileFromDisk(cellKey: key) {
                memoryTiles[key] = disk
            }
            guard let tile = memoryTiles[key] else { continue }
            for r in tile.roads where seenRoadIds.insert(r.id).inserted {
                roads.append(r)
            }
            for w in tile.waterways where seenWaterIds.insert(w.id).inserted {
                waterways.append(w)
            }
            for h in tile.hazards where seenHazardIds.insert(h.id).inserted {
                hazards.append(h)
            }
        }

        for cam in allUserAndSeededCameras() where seenHazardIds.insert(cam.id).inserted {
            if abs(cam.coordinate.latitude - center.latitude) <= 0.025 &&
               abs(cam.coordinate.longitude - center.longitude) <= 0.025 {
                hazards.append(cam)
            }
        }

        return (roads, waterways, hazards)
    }

    // MARK: - Live Ahead-of-Rider Hazard & Speed Limit Scanner

    public func scanUpcomingHazards(
        rider: DarkMiniMapEncoder.GeoPoint,
        routePoints: [DarkMiniMapEncoder.GeoPoint],
        currentRouteIndex: Int,
        isMotorbikeMode: Bool
    ) -> LiveHazardScan {
        let local = snapshotFeatures(around: rider)

        // 1. Match current street speed limit from real OSM `maxspeed` or Vietnamese road class rules
        var detectedLimit = isMotorbikeMode ? 50 : 60
        var bestRoadDist = 28.0
        for road in local.roads {
            let d = Self.minDistanceMeters(from: rider, toPolyline: road.coordinates)
            if d < bestRoadDist {
                bestRoadDist = d
                if let tagged = road.maxSpeedKmh, tagged >= 20 && tagged <= 120 {
                    detectedLimit = tagged
                } else {
                    // Vietnam Circular 38/2024 urban road-tier defaults when untagged
                    switch road.tier {
                    case .alleyOrService: detectedLimit = 30
                    case .residential: detectedLimit = 40
                    case .secondary: detectedLimit = 50
                    case .primaryArterial: detectedLimit = isMotorbikeMode ? 60 : 60
                    case .expressway: detectedLimit = 80
                    }
                }
            }
        }

        // 2. Build forward 450m route corridor slice so only hazards AHEAD on OUR route trigger alerts
        guard !routePoints.isEmpty else {
            return LiveHazardScan(
                currentRoadSpeedLimit: detectedLimit,
                nearestCameraId: nil,
                nearestCameraDistanceMeters: nil,
                nearestTrafficLightId: nil,
                nearestTrafficLightDistanceMeters: nil
            )
        }

        let startIdx = max(0, min(routePoints.count - 1, currentRouteIndex))
        var forwardSlice: [DarkMiniMapEncoder.GeoPoint] = [rider]
        var accMeters = 0.0
        var prev = rider
        for i in startIdx..<routePoints.count {
            let pt = routePoints[i]
            let stepM = Self.haversineMeters(prev, pt)
            accMeters += stepM
            forwardSlice.append(pt)
            prev = pt
            if accMeters >= 450.0 { break }
        }

        var bestCamId: String?
        var bestCamDist: Double?
        var bestLightId: String?
        var bestLightDist: Double?

        for hazard in local.hazards {
            let (lateralM, alongRouteM) = Self.projectOntoPolyline(point: hazard.coordinate, polyline: forwardSlice)
            // Must lie within 24m of the active route corridor and strictly ahead (> 6m)
            guard lateralM <= 24.0 && alongRouteM >= 6.0 else { continue }

            switch hazard.kind {
            case .speedCamera:
                if alongRouteM <= 400.0 && (bestCamDist == nil || alongRouteM < bestCamDist!) {
                    bestCamDist = alongRouteM
                    bestCamId = hazard.id
                    if let camLim = hazard.speedLimitKmh {
                        detectedLimit = camLim
                    }
                }
            case .trafficLight:
                if alongRouteM <= 180.0 && (bestLightDist == nil || alongRouteM < bestLightDist!) {
                    bestLightDist = alongRouteM
                    bestLightId = hazard.id
                }
            }
        }

        return LiveHazardScan(
            currentRoadSpeedLimit: detectedLimit,
            nearestCameraId: bestCamId,
            nearestCameraDistanceMeters: bestCamDist,
            nearestTrafficLightId: bestLightId,
            nearestTrafficLightDistanceMeters: bestLightDist
        )
    }

    // MARK: - Overpass QL Fetcher & Parser

    private func fetchCellFromOverpass(cellKey: String) async -> CorridorTileCache? {
        guard let box = Self.bboxForCellKey(cellKey) else { return nil }
        let b = String(format: "%.5f,%.5f,%.5f,%.5f", box.south, box.west, box.north, box.east)

        let query = """
        [out:json][timeout:10];
        (
          way["highway"~"^(motorway|motorway_link|trunk|trunk_link|primary|primary_link|secondary|secondary_link|tertiary|residential|living_street|unclassified|service)$"](\(b));
          way["waterway"~"^(river|canal)$"](\(b));
          node["highway"="traffic_signals"](\(b));
          node["highway"="speed_camera"](\(b));
          node["man_made"="surveillance"]["surveillance:type"="camera"](\(b));
        );
        out geom qt;
        """

        for mirror in overpassMirrors {
            var req = URLRequest(url: mirror)
            req.httpMethod = "POST"
            req.timeoutInterval = 8
            req.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
            req.setValue("ProBandNav/2.0 (iOS Wearable Map Assistant)", forHTTPHeaderField: "User-Agent")
            let encodedBody = "data=" + (query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "")
            req.httpBody = Data(encodedBody.utf8)

            if let (data, resp) = try? await URLSession.shared.data(for: req),
               let http = resp as? HTTPURLResponse,
               http.statusCode == 200,
               let parsed = Self.parseOverpassJSON(data, cellKey: cellKey) {
                return parsed
            }
        }

        // Official OpenStreetMap Fastly CDN v0.6 JSON Fallback (`bbox=west,south,east,north`)
        let osmBbox = String(format: "%.5f,%.5f,%.5f,%.5f", box.west, box.south, box.east, box.north)
        if let officialURL = URL(string: "https://api.openstreetmap.org/api/0.6/map.json?bbox=\(osmBbox)") {
            var req = URLRequest(url: officialURL)
            req.timeoutInterval = 9
            req.setValue("ProBandNav/2.0 (iOS Wearable Map Assistant)", forHTTPHeaderField: "User-Agent")
            if let (data, resp) = try? await URLSession.shared.data(for: req),
               let http = resp as? HTTPURLResponse,
               http.statusCode == 200,
               let parsed = Self.parseOverpassJSON(data, cellKey: cellKey) {
                return parsed
            }
        }
        return nil
    }

    public static func parseOverpassJSON(_ data: Data, cellKey: String) -> CorridorTileCache? {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let elements = root["elements"] as? [[String: Any]] else {
            return nil
        }

        // First pass: index node coordinates so both Overpass `geometry` and official OSM v0.6 `nodes` work
        var nodeTable: [Int64: DarkMiniMapEncoder.GeoPoint] = [:]
        nodeTable.reserveCapacity(elements.count)
        for el in elements where (el["type"] as? String) == "node" {
            let id = (el["id"] as? Int64) ?? Int64((el["id"] as? Int) ?? 0)
            if let lat = el["lat"] as? Double, let lon = el["lon"] as? Double {
                nodeTable[id] = DarkMiniMapEncoder.GeoPoint(latitude: lat, longitude: lon)
            }
        }

        var roads: [RealRoadWay] = []
        var waterways: [WaterwayLine] = []
        var hazards: [SafetyHazardNode] = []

        for el in elements {
            guard let type = el["type"] as? String else { continue }
            let id = (el["id"] as? Int64) ?? Int64((el["id"] as? Int) ?? 0)
            let tags = (el["tags"] as? [String: String]) ?? [:]

            if type == "way" {
                let coords: [DarkMiniMapEncoder.GeoPoint]
                if let geom = el["geometry"] as? [[String: Any]] {
                    coords = geom.compactMap { pt in
                        guard let lat = pt["lat"] as? Double, let lon = pt["lon"] as? Double else { return nil }
                        return DarkMiniMapEncoder.GeoPoint(latitude: lat, longitude: lon)
                    }
                } else if let nodeRefs = el["nodes"] as? [Any] {
                    coords = nodeRefs.compactMap { ref in
                        let nid = (ref as? Int64) ?? Int64((ref as? Int) ?? 0)
                        return nodeTable[nid]
                    }
                } else {
                    continue
                }
                guard coords.count >= 2 else { continue }

                if let hw = tags["highway"],
                   ["motorway", "motorway_link", "trunk", "trunk_link", "primary", "primary_link", "secondary", "secondary_link", "tertiary", "residential", "living_street", "unclassified", "service"].contains(hw) {
                    let tier = classifyRoadTier(hw)
                    let maxSpd = parseMaxSpeedTag(tags["maxspeed"])
                    let bikeBanned = (hw == "motorway" || hw == "motorway_link" || tags["motorroad"] == "yes" || tags["motorcycle"] == "no")
                    roads.append(RealRoadWay(
                        id: id,
                        name: tags["name"],
                        tier: tier,
                        maxSpeedKmh: maxSpd,
                        isMotorwayRestrictedForBike: bikeBanned,
                        coordinates: coords
                    ))
                } else if let ww = tags["waterway"], (ww == "river" || ww == "canal") {
                    waterways.append(WaterwayLine(id: id, coordinates: coords))
                }
            } else if type == "node",
                      let lat = el["lat"] as? Double,
                      let lon = el["lon"] as? Double {
                let pt = DarkMiniMapEncoder.GeoPoint(latitude: lat, longitude: lon)
                if tags["highway"] == "traffic_signals" {
                    hazards.append(SafetyHazardNode(
                        id: "osm-tl-\(id)",
                        kind: .trafficLight,
                        coordinate: pt,
                        speedLimitKmh: nil,
                        label: "Cột đèn giao thông",
                        isUserPinned: false
                    ))
                } else if tags["highway"] == "speed_camera" || tags["man_made"] == "surveillance" {
                    hazards.append(SafetyHazardNode(
                        id: "osm-cam-\(id)",
                        kind: .speedCamera,
                        coordinate: pt,
                        speedLimitKmh: parseMaxSpeedTag(tags["maxspeed"]),
                        label: tags["name"] ?? "Camera giám sát / Phạt nguội",
                        isUserPinned: false
                    ))
                }
            }
        }

        return CorridorTileCache(
            cellKey: cellKey,
            fetchedAtTimestamp: Date().timeIntervalSince1970,
            roads: roads,
            waterways: waterways,
            hazards: hazards
        )
    }

    public static func parseMaxSpeedTag(_ raw: String?) -> Int? {
        guard let raw else { return nil }
        let digits = raw.prefix { $0.isNumber || $0 == " " }.trimmingCharacters(in: .whitespaces)
        guard let val = Int(digits), val >= 15 && val <= 130 else { return nil }
        if raw.lowercased().contains("mph") {
            return Int((Double(val) * 1.60934).rounded())
        }
        return val
    }

    private static func classifyRoadTier(_ highway: String) -> RoadTier {
        switch highway {
        case "motorway", "motorway_link": return .expressway
        case "trunk", "trunk_link", "primary", "primary_link": return .primaryArterial
        case "secondary", "secondary_link", "tertiary": return .secondary
        case "residential", "unclassified": return .residential
        default: return .alleyOrService
        }
    }

    private func loadTileFromDisk(cellKey: String) -> CorridorTileCache? {
        let file = cacheDirectory.appendingPathComponent("\(cellKey).json")
        guard let data = try? Data(contentsOf: file),
              let tile = try? JSONDecoder().decode(CorridorTileCache.self, from: data) else {
            return nil
        }
        // Expire disk cache after 14 days
        if Date().timeIntervalSince1970 - tile.fetchedAtTimestamp > 14 * 86_400 {
            return nil
        }
        return tile
    }

    private func saveTileToDisk(_ tile: CorridorTileCache) {
        let file = cacheDirectory.appendingPathComponent("\(tile.cellKey).json")
        if let data = try? JSONEncoder().encode(tile) {
            try? data.write(to: file, options: .atomic)
        }
    }

    // MARK: - Geodesic Helpers

    public static func haversineMeters(_ a: DarkMiniMapEncoder.GeoPoint, _ b: DarkMiniMapEncoder.GeoPoint) -> Double {
        let r = 6_371_000.0
        let dLat = (b.latitude - a.latitude) * .pi / 180.0
        let dLon = (b.longitude - a.longitude) * .pi / 180.0
        let lat1 = a.latitude * .pi / 180.0
        let lat2 = b.latitude * .pi / 180.0
        let s = sin(dLat / 2) * sin(dLat / 2) + cos(lat1) * cos(lat2) * sin(dLon / 2) * sin(dLon / 2)
        return 2 * r * atan2(sqrt(s), sqrt(max(0, 1 - s)))
    }

    public static func minDistanceMeters(
        from point: DarkMiniMapEncoder.GeoPoint,
        toPolyline poly: [DarkMiniMapEncoder.GeoPoint]
    ) -> Double {
        projectOntoPolyline(point: point, polyline: poly).lateralMeters
    }

    public static func projectOntoPolyline(
        point: DarkMiniMapEncoder.GeoPoint,
        polyline: [DarkMiniMapEncoder.GeoPoint]
    ) -> (lateralMeters: Double, alongMeters: Double) {
        guard polyline.count >= 2 else {
            let d = polyline.first.map { haversineMeters(point, $0) } ?? .greatestFiniteMagnitude
            return (d, 0)
        }
        let cosLat = cos(point.latitude * .pi / 180.0)
        let mLat = 111_132.92
        let mLon = 111_412.84 * cosLat

        var bestLatDist = Double.greatestFiniteMagnitude
        var bestAlong = 0.0
        var cumulative = 0.0

        for i in 0..<(polyline.count - 1) {
            let a = polyline[i]
            let b = polyline[i + 1]
            let ax = (a.longitude - point.longitude) * mLon
            let ay = (a.latitude - point.latitude) * mLat
            let bx = (b.longitude - point.longitude) * mLon
            let by = (b.latitude - point.latitude) * mLat
            let vx = bx - ax
            let vy = by - ay
            let segLenSq = vx * vx + vy * vy
            let segLen = sqrt(segLenSq)
            let t: Double
            if segLenSq < 1e-6 {
                t = 0
            } else {
                t = max(0.0, min(1.0, -(ax * vx + ay * vy) / segLenSq))
            }
            let cx = ax + t * vx
            let cy = ay + t * vy
            let dist = hypot(cx, cy)
            if dist < bestLatDist {
                bestLatDist = dist
                bestAlong = cumulative + t * segLen
            }
            cumulative += segLen
        }
        return (bestLatDist, bestAlong)
    }

    // MARK: - Built-in Vietnam Major Phạt Nguội Seed Locations

    public static let vietnamSeededCameras: [SafetyHazardNode] = [
        SafetyHazardNode(id: "vn-hcm-thuthiem-1", kind: .speedCamera, coordinate: .init(latitude: 10.7712, longitude: 106.7082), speedLimitKmh: 60, label: "Camera Hầm Thủ Thiêm - Võ Văn Kiệt", isUserPinned: false),
        SafetyHazardNode(id: "vn-hcm-vovankiet-2", kind: .speedCamera, coordinate: .init(latitude: 10.7538, longitude: 106.6789), speedLimitKmh: 60, label: "Camera Phạt Nguội Võ Văn Kiệt - Nguyễn Tri Phương", isUserPinned: false),
        SafetyHazardNode(id: "vn-hcm-maichitho-1", kind: .speedCamera, coordinate: .init(latitude: 10.7785, longitude: 106.7432), speedLimitKmh: 60, label: "Camera Mai Chí Thọ - Đồng Văn Cống", isUserPinned: false),
        SafetyHazardNode(id: "vn-hcm-phamvandong-1", kind: .speedCamera, coordinate: .init(latitude: 10.8226, longitude: 106.7023), speedLimitKmh: 60, label: "Camera Phạm Văn Đồng - Cầu Bình Lợi", isUserPinned: false),
        SafetyHazardNode(id: "vn-hcm-dienbienphu-1", kind: .speedCamera, coordinate: .init(latitude: 10.7992, longitude: 106.7176), speedLimitKmh: 60, label: "Camera Điện Biên Phủ - Cầu Sài Gòn", isUserPinned: false),
        SafetyHazardNode(id: "vn-hn-giaiphong-1", kind: .speedCamera, coordinate: .init(latitude: 20.9982, longitude: 105.8415), speedLimitKmh: 50, label: "Camera Phạt Nguội Giải Phóng - Đại Cồ Việt", isUserPinned: false),
        SafetyHazardNode(id: "vn-hn-vochicong-1", kind: .speedCamera, coordinate: .init(latitude: 21.0684, longitude: 105.8105), speedLimitKmh: 60, label: "Camera Võ Chí Công - Cầu Nhật Tân", isUserPinned: false),
        SafetyHazardNode(id: "vn-hn-phamhung-1", kind: .speedCamera, coordinate: .init(latitude: 21.0168, longitude: 105.7819), speedLimitKmh: 50, label: "Camera Phạm Hùng - Keangnam", isUserPinned: false),
        SafetyHazardNode(id: "vn-dn-vonguyengiap-1", kind: .speedCamera, coordinate: .init(latitude: 16.0598, longitude: 108.2458), speedLimitKmh: 60, label: "Camera Võ Nguyên Giáp - Mỹ Khê", isUserPinned: false),
        SafetyHazardNode(id: "vn-dn-nguyentatthanh-1", kind: .speedCamera, coordinate: .init(latitude: 16.0825, longitude: 108.1872), speedLimitKmh: 50, label: "Camera Nguyễn Tất Thành - Đà Nẵng", isUserPinned: false)
    ]
}
