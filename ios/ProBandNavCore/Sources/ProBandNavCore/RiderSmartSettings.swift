import Foundation

/// Controls how ProBandNav renders navigation & Vietnamese traffic alerts on Xiaomi Smart Band 9 Pro / 10 Pro / 11 Pro.
public enum BandDisplayMode: String, Codable, Sendable, CaseIterable, Identifiable {
    /// Tries 60Hz True-Black Vela `.rpk` mini-map when open on wrist, and automatically drives Native Global HyperOS HUD cards whenever `.rpk` is closed or unsupported by Global firmware.
    case hybridAuto = "hybrid_auto"
    /// 100% Native Global HyperOS Notification/HUD cards (`Command{7,0}` + `Command{2,18}`), zero `.rpk` required, immune to Global firmware `.rpk` restrictions.
    case nativeGlobalHudOnly = "native_global_hud"
    /// Streams only to the 60Hz Vela `.rpk` mini-map over `@system.interconnect` (`Command{20,8}`).
    case rpkMiniMapOnly = "rpk_minimap_only"

    public var id: String { rawValue }

    public var titleVi: String {
        switch self {
        case .hybridAuto:
            return "Tự động Kép (Bản đồ RPK 60Hz + HUD Gốc Quốc Tế)"
        case .nativeGlobalHudOnly:
            return "HUD Gốc Quốc Tế (Không cần RPK • Tương thích 100%)"
        case .rpkMiniMapOnly:
            return "Chỉ Bản đồ RPK 60Hz (Khi mở ProBand Map trên tay)"
        }
    }

    public var shortBadgeVi: String {
        switch self {
        case .hybridAuto: return "Tự động Kép"
        case .nativeGlobalHudOnly: return "HUD Quốc Tế"
        case .rpkMiniMapOnly: return "Bản đồ RPK"
        }
    }
}

/// Shared Rider Preferences synced bidirectionally between iPhone and Xiaomi Band 9 Pro+.
public struct RiderSmartSettings: Codable, Sendable, Equatable {
    public var masterVibrate: Bool = true
    public var vibrateTurns: Bool = true
    public var vibrateCamera: Bool = true
    public var vibrateSpeed: Bool = true
    public var vibrateTrafficLight: Bool = true
    public var ecoDimmer: Bool = true
    public var ecoBrightness: Int = 95
    public var activeBrightness: Int = 220
    public var useBandGnssBackup: Bool = false
    public var speedToleranceKmh: Int = 3
    public var autoIntersectionZoom: Bool = true
    public var bandDisplayMode: BandDisplayMode = .hybridAuto

    public init() {}

    enum CodingKeys: String, CodingKey {
        case masterVibrate
        case vibrateTurns
        case vibrateCamera
        case vibrateSpeed
        case vibrateTrafficLight
        case ecoDimmer
        case ecoBrightness
        case activeBrightness
        case useBandGnssBackup
        case speedToleranceKmh
        case autoIntersectionZoom
        case bandDisplayMode
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.masterVibrate = try c.decodeIfPresent(Bool.self, forKey: .masterVibrate) ?? true
        self.vibrateTurns = try c.decodeIfPresent(Bool.self, forKey: .vibrateTurns) ?? true
        self.vibrateCamera = try c.decodeIfPresent(Bool.self, forKey: .vibrateCamera) ?? true
        self.vibrateSpeed = try c.decodeIfPresent(Bool.self, forKey: .vibrateSpeed) ?? true
        self.vibrateTrafficLight = try c.decodeIfPresent(Bool.self, forKey: .vibrateTrafficLight) ?? true
        self.ecoDimmer = try c.decodeIfPresent(Bool.self, forKey: .ecoDimmer) ?? true
        self.ecoBrightness = try c.decodeIfPresent(Int.self, forKey: .ecoBrightness) ?? 95
        self.activeBrightness = try c.decodeIfPresent(Int.self, forKey: .activeBrightness) ?? 220
        self.useBandGnssBackup = try c.decodeIfPresent(Bool.self, forKey: .useBandGnssBackup) ?? false
        self.speedToleranceKmh = try c.decodeIfPresent(Int.self, forKey: .speedToleranceKmh) ?? 3
        self.autoIntersectionZoom = try c.decodeIfPresent(Bool.self, forKey: .autoIntersectionZoom) ?? true
        self.bandDisplayMode = try c.decodeIfPresent(BandDisplayMode.self, forKey: .bandDisplayMode) ?? .hybridAuto
    }

    public func toWireDict() -> [String: Any] {
        [
            "masterVibrate": masterVibrate,
            "vibrateTurns": vibrateTurns,
            "vibrateCamera": vibrateCamera,
            "vibrateSpeed": vibrateSpeed,
            "vibrateTrafficLight": vibrateTrafficLight,
            "ecoDimmer": ecoDimmer,
            "ecoBrightness": ecoBrightness,
            "activeBrightness": activeBrightness,
            "useBandGnssBackup": false,
            "speedToleranceKmh": speedToleranceKmh
        ]
    }
}
