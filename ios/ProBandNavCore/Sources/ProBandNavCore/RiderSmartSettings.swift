import Foundation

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

    public init() {}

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
            "useBandGnssBackup": useBandGnssBackup,
            "speedToleranceKmh": speedToleranceKmh
        ]
    }
}
