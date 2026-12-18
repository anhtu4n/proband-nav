import Foundation
import CoreLocation

/// $0-Cost Free Motorbike & Car Routing Service using OpenStreetMap OSRM
/// with automatic expressive motorbike highway-avoidance (`exclude=motorway`).
public enum FreeOSRMRoutingService {

    public enum VehicleProfile: String, CaseIterable, Identifiable, Sendable {
        case motorbike = "Xe máy (Né cao tốc)"
        case car = "Ô tô"
        case bicycle = "Xe đạp"

        public var id: String { rawValue }
    }

    public struct RouteStep: Sendable {
        public let instruction: String
        public let roadName: String
        public let maneuverCode: String
        public let distanceMeters: Double
        public let maneuverCoordinate: DarkMiniMapEncoder.GeoPoint
    }

    public struct ComputedRoute: Sendable {
        public let distanceMeters: Double
        public let durationSeconds: Double
        public let coordinates: [DarkMiniMapEncoder.GeoPoint]
        public let steps: [RouteStep]
    }

    /// Computes a real turn-by-turn route for $0 using public OpenStreetMap OSRM servers.
    /// In `.motorbike` mode, explicitly requests `exclude=motorway` so riders are never routed onto car-only expressways.
    public static func calculateRoute(
        from origin: DarkMiniMapEncoder.GeoPoint,
        to destination: DarkMiniMapEncoder.GeoPoint,
        profile: VehicleProfile
    ) async -> ComputedRoute? {
        let coordPair = String(
            format: "%.6f,%.6f;%.6f,%.6f",
            origin.longitude, origin.latitude,
            destination.longitude, destination.latitude
        )

        var urls: [URL] = []
        switch profile {
        case .motorbike:
            if let u1 = URL(string: "https://routing.openstreetmap.de/routed-car/route/v1/driving/\(coordPair)?overview=full&geometries=geojson&steps=true&exclude=motorway") {
                urls.append(u1)
            }
            if let u2 = URL(string: "https://router.project-osrm.org/route/v1/driving/\(coordPair)?overview=full&geometries=geojson&steps=true&exclude=motorway") {
                urls.append(u2)
            }
        case .car:
            if let u1 = URL(string: "https://routing.openstreetmap.de/routed-car/route/v1/driving/\(coordPair)?overview=full&geometries=geojson&steps=true") {
                urls.append(u1)
            }
            if let u2 = URL(string: "https://router.project-osrm.org/route/v1/driving/\(coordPair)?overview=full&geometries=geojson&steps=true") {
                urls.append(u2)
            }
        case .bicycle:
            if let u1 = URL(string: "https://routing.openstreetmap.de/routed-bike/route/v1/driving/\(coordPair)?overview=full&geometries=geojson&steps=true") {
                urls.append(u1)
            }
        }

        for url in urls {
            var req = URLRequest(url: url)
            req.timeoutInterval = 8
            req.setValue("ProBandNav/2.0 (iOS Wearable Navigation)", forHTTPHeaderField: "User-Agent")
            if let (data, resp) = try? await URLSession.shared.data(for: req),
               let http = resp as? HTTPURLResponse,
               http.statusCode == 200,
               let parsed = parseOSRMResponse(data) {
                return parsed
            }
        }
        return nil
    }

    public static func parseOSRMResponse(_ data: Data) -> ComputedRoute? {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              (root["code"] as? String) == "Ok",
              let routes = root["routes"] as? [[String: Any]],
              let first = routes.first,
              let dist = first["distance"] as? Double,
              let dur = first["duration"] as? Double,
              let geom = first["geometry"] as? [String: Any],
              let rawCoords = geom["coordinates"] as? [[Double]] else {
            return nil
        }

        let coords: [DarkMiniMapEncoder.GeoPoint] = rawCoords.compactMap { pair in
            guard pair.count >= 2 else { return nil }
            return DarkMiniMapEncoder.GeoPoint(latitude: pair[1], longitude: pair[0])
        }
        guard coords.count >= 2 else { return nil }

        var parsedSteps: [RouteStep] = []
        if let legs = first["legs"] as? [[String: Any]] {
            for leg in legs {
                guard let steps = leg["steps"] as? [[String: Any]] else { continue }
                for st in steps {
                    let name = ((st["name"] as? String) ?? "").trimmingCharacters(in: .whitespaces)
                    let stepDist = (st["distance"] as? Double) ?? 0
                    guard let man = st["maneuver"] as? [String: Any],
                          let loc = man["location"] as? [Double],
                          loc.count >= 2 else { continue }
                    let mType = (man["type"] as? String) ?? "turn"
                    let modifier = (man["modifier"] as? String) ?? "straight"
                    let exitNum = man["exit"] as? Int

                    let code = mapOSRMManeuver(type: mType, modifier: modifier)
                    let vnInstruction = buildVietnameseInstruction(
                        type: mType,
                        code: code,
                        roadName: name,
                        roundaboutExit: exitNum
                    )
                    parsedSteps.append(RouteStep(
                        instruction: vnInstruction,
                        roadName: name.isEmpty ? vnInstruction : name,
                        maneuverCode: code,
                        distanceMeters: stepDist,
                        maneuverCoordinate: .init(latitude: loc[1], longitude: loc[0])
                    ))
                }
            }
        }

        return ComputedRoute(
            distanceMeters: dist,
            durationSeconds: dur,
            coordinates: coords,
            steps: parsedSteps
        )
    }

    public static func mapOSRMManeuver(type: String, modifier: String) -> String {
        if type == "arrive" { return "arrive" }
        if type == "roundabout" || type == "rotary" { return "roundabout" }
        if modifier.contains("uturn") { return "uturn" }
        if modifier == "slight left" { return "slight_left" }
        if modifier == "slight right" { return "slight_right" }
        if modifier.contains("left") { return "left" }
        if modifier.contains("right") { return "right" }
        return "straight"
    }

    public static func buildVietnameseInstruction(
        type: String,
        code: String,
        roadName: String,
        roundaboutExit: Int?
    ) -> String {
        let target = roadName.isEmpty ? "đường phía trước" : roadName
        if type == "arrive" { return "Đến nơi: \(target)" }
        if code == "roundabout" {
            if let ex = roundaboutExit {
                return "Vòng xuyến lối ra \(ex) → \(target)"
            }
            return "Vào vòng xuyến → \(target)"
        }
        switch code {
        case "left": return "Rẽ trái vào \(target)"
        case "right": return "Rẽ phải vào \(target)"
        case "slight_left": return "Chếch trái vào \(target)"
        case "slight_right": return "Chếch phải vào \(target)"
        case "uturn": return "Quay đầu vào \(target)"
        default: return "Đi thẳng \(target)"
        }
    }
}
