#if os(iOS)
import Foundation
import CoreLocation
import MapKit
import UIKit
import UserNotifications
import ProBandNavCore

/// ProBandNav v2.5 iOS Navigation Orchestrator:
/// - $0 Free Motorbike-First Routing (`FreeOSRMRoutingService` avoiding car-only expressways + Apple `MKDirections` fallback)
/// - 100% Real OpenStreetMap road/waterway vector geometry + speed limits (`maxspeed`) + traffic lights + Phạt Nguội cameras
/// - Triple-Engine Band 9 Pro Global Delivery: 60Hz `.rpk` Dark Mini-Map + Vela `proto2` BLE V2 HUD + Apple Bluetooth ANCS Bridge
@MainActor
public final class NavigationViewModel: NSObject, ObservableObject {

    @Published public var selectedTab: Int = 0
    @Published public var searchQuery: String = ""
    @Published public var authKeyInput: String = ""
    @Published public var candidateHexKeys: [String] = []
    @Published public var discoveredKeys: [MiFitnessKeyExtractor.DiscoveredBandKey] = []
    @Published public var keyImportFeedback: String = ""
    @Published public var keyImportSucceeded: Bool? = nil
    @Published public var isImportingKeys: Bool = false
    @Published public private(set) var provisioningHealth: MiFitnessKeyExtractor.ProvisioningHealth
    @Published public private(set) var dropFolderItemCount: Int = 0
    @Published public private(set) var ancsNotificationsAuthorized: Bool = false
    @Published public var vehicleProfile: FreeOSRMRoutingService.VehicleProfile = .motorbike
    @Published public var riderSettings = RiderSmartSettings() {
        didSet {
            persistSettingsLocally()
            bandSession.syncRiderSettings(riderSettings)
        }
    }

    @Published public private(set) var isNavigating: Bool = false
    @Published public private(set) var isLoadingCorridor: Bool = false
    @Published public private(set) var destinationTitle: String = ""
    @Published public private(set) var nextRoadName: String = "Chưa có lộ trình"
    @Published public private(set) var nextManeuver: String = "straight"
    @Published public private(set) var distanceToNextTurn: Double = 0
    @Published public private(set) var remainingDistance: Double = 0
    @Published public private(set) var currentSpeedKmh: Double = 0
    @Published public private(set) var speedLimitKmh: Int = 50
    @Published public private(set) var upcomingCameraDistance: Double? = nil
    @Published public private(set) var upcomingTrafficLightDistance: Double? = nil
    @Published public private(set) var etaString: String = "--:--"
    @Published public private(set) var activeRouteCoordinates: [CLLocationCoordinate2D] = []
    @Published public private(set) var corridorHazards: [OSMCorridorSafetyEngine.SafetyHazardNode] = []
    @Published public private(set) var lastSceneBytes: Int = 0
    @Published public private(set) var zoomLevel: Int = 16
    @Published public private(set) var realRoadCountInTile: Int = 0
    @Published public private(set) var bannerNotice: String = ""

    public let bandSession = CoreBluetoothBandSession()
    public let safetyEngine = OSMCorridorSafetyEngine()

    private static let liveAncsNotificationId = "com.probandnav.live.hud"
    private let locationManager = CLLocationManager()
    private var osrmSteps: [FreeOSRMRoutingService.RouteStep] = []
    private var fallbackMkRoute: MKRoute?
    private var destinationGeo: DarkMiniMapEncoder.GeoPoint?
    private var routeGeoPoints: [DarkMiniMapEncoder.GeoPoint] = []
    private var activeScene: DarkMiniMapEncoder.RenderedScene?
    private var sceneGeneration: Int = 0
    private var lastSceneUploadTime: Date = .distantPast
    private var lastLocation: CLLocation?
    private var offRouteStrikeCount: Int = 0
    private var isRerouting: Bool = false

    private static let settingsDefaultsKey = "com.probandnav.ios.rider_settings_v2"

    public override init() {
        self.provisioningHealth = MiFitnessKeyExtractor.inspectSideloadProvisioning()
        super.init()
        UNUserNotificationCenter.current().delegate = self
        _ = MiFitnessKeyExtractor.ensureDropFolderVisibleInFilesApp()
        self.dropFolderItemCount = MiFitnessKeyExtractor.countUserItemsInDropFolder()

        let storedCandidates = MiFitnessKeyExtractor.loadCandidateKeysFromKeychain()
        self.candidateHexKeys = storedCandidates
        self.authKeyInput = storedCandidates.first ?? (MiFitnessKeyExtractor.loadKeyFromKeychain() ?? "")
        if let savedData = UserDefaults.standard.data(forKey: Self.settingsDefaultsKey),
           let decoded = try? JSONDecoder().decode(RiderSmartSettings.self, from: savedData) {
            self.riderSettings = decoded
        }
        bandSession.currentSettings = self.riderSettings

        locationManager.delegate = self
        locationManager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        locationManager.distanceFilter = 4
        if let modes = Bundle.main.object(forInfoDictionaryKey: "UIBackgroundModes") as? [String],
           modes.contains("location") {
            locationManager.allowsBackgroundLocationUpdates = true
        }
        locationManager.pausesLocationUpdatesAutomatically = false
        let locAuth = locationManager.authorizationStatus
        if locAuth == .authorizedAlways || locAuth == .authorizedWhenInUse {
            locationManager.startUpdatingLocation()
        }

        bandSession.onAuthenticatedKeyHex = { [weak self] winningHex in
            guard let self else { return }
            self.authKeyInput = winningHex
            var reordered = [winningHex] + self.candidateHexKeys.filter { $0 != winningHex }
            if reordered.isEmpty { reordered = [winningHex] }
            self.candidateHexKeys = reordered
            MiFitnessKeyExtractor.saveCandidateKeysToKeychain(reordered)
        }

        bandSession.onBandZoomCommand = { [weak self] newZoom in
            guard let self else { return }
            self.zoomLevel = max(13, min(18, newZoom))
            if let loc = self.lastLocation, self.isNavigating {
                Task { await self.refreshMapScene(around: loc, force: true) }
            }
        }

        bandSession.onBandPinCameraCommand = { [weak self] in
            guard let self else { return }
            Task { await self.pinCurrentLocationAsSpeedCamera() }
        }

        bandSession.onBandSettingsChanged = { [weak self] updated in
            guard let self else { return }
            self.riderSettings = updated
        }

        bandSession.onDeliverIosAncsHudCard = { [weak self] title, subtitle, body, playSound in
            guard let self else { return }
            Task { await self.postIosAncsNavigationBanner(title: title, subTitle: subtitle, body: body, playSound: playSound) }
        }

        bandSession.onDismissIosAncsHudCard = {
            let center = UNUserNotificationCenter.current()
            center.removeDeliveredNotifications(withIdentifiers: [Self.liveAncsNotificationId])
            center.removePendingNotificationRequests(withIdentifiers: [Self.liveAncsNotificationId])
        }

        Task {
            await self.refreshAncsAuthorizationStatus()
            self.corridorHazards = await safetyEngine.allUserAndSeededCameras()
        }
    }

    private func persistSettingsLocally() {
        if let data = try? JSONEncoder().encode(riderSettings) {
            UserDefaults.standard.set(data, forKey: Self.settingsDefaultsKey)
        }
    }

    public func effectiveMetersPerPixel(distanceToTurn: Double) -> Double {
        var effectiveZoom = zoomLevel
        // Smart Intersection Auto-Zoom: zoom in clearly when <= 130m from turn
        if riderSettings.autoIntersectionZoom {
            if distanceToTurn > 0 && distanceToTurn <= 130 {
                effectiveZoom = max(effectiveZoom, 17)
            } else if distanceToTurn > 260 {
                effectiveZoom = min(effectiveZoom, 16)
            }
        }
        return 0.85 * pow(2.0, Double(16 - effectiveZoom))
    }

    // MARK: - AuthKey & BLE Setup

    public func openAppleFilesApp() {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        let docsURL = MiFitnessKeyExtractor.ensureDropFolderVisibleInFilesApp()
        let targetURL: URL?
        if let docsPath = docsURL?.path,
           let encoded = docsPath.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
           let direct = URL(string: "shareddocuments://\(encoded)") {
            targetURL = direct
        } else {
            targetURL = URL(string: "shareddocuments://")
        }
        if let url = targetURL {
            UIApplication.shared.open(url) { ok in
                if !ok, let fallback = URL(string: "shareddocuments://") {
                    UIApplication.shared.open(fallback)
                }
            }
        }
    }

    /// Scans `Trên iPhone của tôi → ProBandNav` (app's own `Documents/` container).
    /// Because this folder lives inside ProBandNav's sandbox, it NEVER triggers iOS `fileproviderd`
    /// `Cocoa 257` bookmark failures regardless of sideload certificate or Bundle ID.
    public func scanProBandNavDropFolder(silentIfEmpty: Bool = false) {
        _ = MiFitnessKeyExtractor.ensureDropFolderVisibleInFilesApp()
        let itemCount = MiFitnessKeyExtractor.countUserItemsInDropFolder()
        self.dropFolderItemCount = itemCount

        if itemCount == 0 {
            if !silentIfEmpty {
                self.keyImportSucceeded = false
                self.keyImportFeedback = "Thư mục 'ProBandNav' đang trống. Hãy bấm 'Mở ứng dụng Tệp', vào Trên iPhone của tôi → Mi Fitness → Sao chép 'MHWCahe' rồi Dán vào thư mục 'ProBandNav', sau đó quay lại đây!"
                UINotificationFeedbackGenerator().notificationOccurred(.warning)
            }
            return
        }

        guard let docsURL = MiFitnessKeyExtractor.appDocumentsDirectory() else { return }
        if isImportingKeys { return }
        isImportingKeys = true
        keyImportFeedback = "Đang tự động đọc khóa từ thư mục ProBandNav..."

        Task {
            let report = await Task.detached(priority: .userInitiated) {
                let res = MiFitnessKeyExtractor.extractKeysWithReport(from: docsURL)
                if !res.keys.isEmpty {
                    MiFitnessKeyExtractor.cleanupImportedItemsInDropFolder()
                }
                return res
            }.value

            self.isImportingKeys = false
            self.dropFolderItemCount = MiFitnessKeyExtractor.countUserItemsInDropFolder()
            self.applyExtractionReport(report, cleanedDropFolder: !report.keys.isEmpty)
        }
    }

    public func importKeysFromPickedURLs(_ urls: [URL], isTemporaryCopy: Bool) {
        guard !urls.isEmpty else { return }
        isImportingKeys = true
        keyImportFeedback = "Đang đọc khóa bảo mật từ \(urls.count == 1 ? urls[0].lastPathComponent : "\(urls.count) tệp đã chọn")..."

        // For `asCopy: true` URLs, copy immediately before `didPickDocumentsAt` returns so iOS cannot purge Inbox temp copies.
        var stagedDirToClean: URL? = nil
        var workURLs = urls
        var heldScopes: [URL] = []

        if isTemporaryCopy {
            let fm = FileManager.default
            let stage = fm.temporaryDirectory.appendingPathComponent("pbn-stage-\(UUID().uuidString)", isDirectory: true)
            if (try? fm.createDirectory(at: stage, withIntermediateDirectories: true)) != nil {
                var copied: [URL] = []
                for u in urls {
                    let scoped = u.startAccessingSecurityScopedResource()
                    defer { if scoped { u.stopAccessingSecurityScopedResource() } }
                    let dst = stage.appendingPathComponent(u.lastPathComponent)
                    try? fm.removeItem(at: dst)
                    if (try? fm.copyItem(at: u, to: dst)) != nil {
                        copied.append(dst)
                    } else if let raw = try? Data(contentsOf: u), (try? raw.write(to: dst, options: .atomic)) != nil {
                        copied.append(dst)
                    }
                }
                if !copied.isEmpty {
                    workURLs = copied
                    stagedDirToClean = stage
                } else {
                    try? fm.removeItem(at: stage)
                }
            }
        } else {
            for u in urls where u.startAccessingSecurityScopedResource() {
                heldScopes.append(u)
            }
        }

        let finalStage = stagedDirToClean
        let finalURLs = workURLs
        let finalScopes = heldScopes

        Task {
            let report = await Task.detached(priority: .userInitiated) {
                defer {
                    for s in finalScopes { s.stopAccessingSecurityScopedResource() }
                    if let stage = finalStage {
                        try? FileManager.default.removeItem(at: stage)
                    }
                }
                return MiFitnessKeyExtractor.extractKeysWithReport(fromMultiple: finalURLs)
            }.value

            self.isImportingKeys = false
            self.applyExtractionReport(report, cleanedDropFolder: false)
        }
    }

    @discardableResult
    public func importKeysFromMiFitnessFolder(_ folderURL: URL) -> [MiFitnessKeyExtractor.DiscoveredBandKey] {
        importKeysFromPickedURLs([folderURL], isTemporaryCopy: false)
        return self.discoveredKeys
    }

    private func applyExtractionReport(_ report: MiFitnessKeyExtractor.KeyExtractionReport, cleanedDropFolder: Bool) {
        self.discoveredKeys = report.keys
        if cleanedDropFolder && !report.keys.isEmpty {
            self.keyImportFeedback = report.diagnosticMessage + " (Đã tự dọn bản sao tạm để tiết kiệm bộ nhớ.)"
        } else {
            self.keyImportFeedback = report.diagnosticMessage
        }
        self.keyImportSucceeded = !report.keys.isEmpty

        let feedbackGen = UINotificationFeedbackGenerator()
        if let best = report.keys.first {
            let allHex = report.keys.map(\.hexKey)
            self.authKeyInput = best.hexKey
            self.candidateHexKeys = allHex
            MiFitnessKeyExtractor.saveCandidateKeysToKeychain(allHex)
            feedbackGen.notificationOccurred(.success)
        } else {
            feedbackGen.notificationOccurred(.warning)
        }
    }

    public func handleFileImporterFailure(_ error: Error) {
        self.keyImportSucceeded = false
        self.keyImportFeedback = "Không thể mở mục đã chọn (\(error.localizedDescription)). Hãy dùng Cách 1 (Chép MHWCahe dán vào thư mục ProBandNav) hoặc Cách 2 (Chọn tệp .zip / manifest.sqlite)."
        UINotificationFeedbackGenerator().notificationOccurred(.error)
    }

    public func connectBand() {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        var candidates: [String] = []
        if let norm = MiFitnessKeyExtractor.normalizeHexKey(authKeyInput) {
            candidates.append(norm)
        }
        for k in candidateHexKeys where !candidates.contains(k) {
            candidates.append(k)
        }
        if !candidates.isEmpty {
            MiFitnessKeyExtractor.saveCandidateKeysToKeychain(candidates)
        }
        bandSession.currentSettings = riderSettings
        bandSession.connect(hexAuthKeys: candidates.isEmpty ? [authKeyInput] : candidates)
    }

    public func installBundledBandApp() {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        guard let rpkURL = Bundle.main.url(forResource: "com.probandnav.map", withExtension: "rpk"),
              let rpkData = try? Data(contentsOf: rpkURL) else {
            return
        }
        bandSession.installBundledRpk(rpkData, versionCode: 5)
    }

    public func testBandVibrationAndHud() {
        UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
        bandSession.currentSettings = riderSettings
        if riderSettings.mirrorToIosAncsWhenRpkClosed || riderSettings.bandDisplayMode == .iosAncsUniversal {
            Task {
                _ = await requestAncsAuthorizationIfNeeded()
                bandSession.sendHardwareTestPulse()
            }
        } else {
            bandSession.sendHardwareTestPulse()
        }
    }

    public func testIosAncsHudDirectly() {
        UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
        Task {
            let granted = await requestAncsAuthorizationIfNeeded()
            guard granted else {
                bannerNotice = "Vui lòng bật quyền Thông báo cho ProBandNav trong Cài đặt iPhone để phát qua ANCS."
                return
            }
            await postIosAncsNavigationBanner(
                title: "↱ 120m • Rẽ phải",
                subTitle: "44/50 km/h • Phạt nguội 300m",
                body: "Đ. Nguyễn Huệ (Test ANCS iOS → Band 9 Pro)",
                playSound: riderSettings.masterVibrate
            )
        }
    }

    public func refreshAncsAuthorizationStatus() async {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        self.ancsNotificationsAuthorized =
            settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional
    }

    @discardableResult
    public func requestAncsAuthorizationIfNeeded() async -> Bool {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        if settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional {
            self.ancsNotificationsAuthorized = true
            return true
        }
        if settings.authorizationStatus == .notDetermined {
            let ok = (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) ?? false
            self.ancsNotificationsAuthorized = ok
            return ok
        }
        self.ancsNotificationsAuthorized = false
        return false
    }

    private func postIosAncsNavigationBanner(
        title: String,
        subTitle: String,
        body: String,
        playSound: Bool
    ) async {
        let ok = await requestAncsAuthorizationIfNeeded()
        guard ok else { return }

        let content = UNMutableNotificationContent()
        content.title = title
        if !subTitle.isEmpty {
            content.subtitle = subTitle
        }
        content.body = body
        content.threadIdentifier = "com.probandnav.navigation"
        if playSound {
            content.sound = .default
        }
        content.interruptionLevel = .timeSensitive

        let req = UNNotificationRequest(
            identifier: Self.liveAncsNotificationId,
            content: content,
            trigger: nil
        )
        try? await UNUserNotificationCenter.current().add(req)
    }

    // MARK: - One-Tap Pin Phạt Nguội Camera

    public func pinCurrentLocationAsSpeedCamera() async {
        let coord: DarkMiniMapEncoder.GeoPoint
        if let loc = lastLocation {
            coord = .init(latitude: loc.coordinate.latitude, longitude: loc.coordinate.longitude)
        } else if let first = routeGeoPoints.first {
            coord = first
        } else {
            return
        }
        let node = await safetyEngine.pinUserCamera(at: coord, speedLimit: speedLimitKmh)
        corridorHazards.append(node)
        bannerNotice = "Đã ghim Camera Phạt Nguội (\(speedLimitKmh) km/h)!"
        if let loc = lastLocation, isNavigating {
            await refreshMapScene(around: loc, force: true)
        }
    }

    // MARK: - Quick Nearby POI Search (Gas Station, EV Charger, Parking, Pharmacy)

    public func quickSearchNearby(_ keyword: String) async {
        searchQuery = keyword
        await startRouteFromInput()
    }

    // MARK: - Route Search & Motorbike-Safe Calculation ($0 Free)

    public func startRouteFromInput() async {
        let trimmedQuery = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedQuery.isEmpty else {
            bannerNotice = "Hãy nhập điểm đến, dán link Google Maps hoặc chọn nhanh Cây xăng / Gửi xe ở trên"
            return
        }

        locationManager.requestAlwaysAuthorization()
        locationManager.startUpdatingLocation()
        locationManager.startUpdatingHeading()

        if riderSettings.mirrorToIosAncsWhenRpkClosed || riderSettings.bandDisplayMode == .iosAncsUniversal {
            _ = await requestAncsAuthorizationIfNeeded()
        }

        // Auto-connect BLE V2 in the background if user already extracted AuthKey but hasn't tapped Connect yet
        if !bandSession.isEncryptedSessionReady,
           MiFitnessKeyExtractor.normalizeHexKey(authKeyInput) != nil || !candidateHexKeys.isEmpty {
            connectBand()
        }

        // Wait up to 1.2s for real iPhone GPS fix if not yet acquired
        if lastLocation == nil {
            for _ in 0..<6 {
                if lastLocation != nil { break }
                try? await Task.sleep(nanoseconds: 200_000_000)
            }
        }

        guard let parsed = await GoogleMapsLinkParser.resolveAndParse(trimmedQuery) else {
            bannerNotice = "Không nhận diện được địa chỉ hoặc link Google Maps"
            return
        }

        let destCoord: DarkMiniMapEncoder.GeoPoint
        let title: String

        switch parsed {
        case let .coordinate(lat, lon, label):
            destCoord = .init(latitude: lat, longitude: lon)
            title = label ?? String(format: "%.4f, %.4f", lat, lon)

        case let .placeQuery(query):
            let req = MKLocalSearch.Request()
            req.naturalLanguageQuery = query
            if let loc = lastLocation {
                req.region = MKCoordinateRegion(center: loc.coordinate, latitudinalMeters: 30_000, longitudinalMeters: 30_000)
            }
            guard let res = try? await MKLocalSearch(request: req).start(),
                  let first = res.mapItems.first else {
                bannerNotice = "Không tìm thấy địa điểm \"\(query)\""
                return
            }
            destCoord = .init(
                latitude: first.placemark.coordinate.latitude,
                longitude: first.placemark.coordinate.longitude
            )
            title = first.name ?? query
        }

        // Give auto-triggered BLE V2 handshake up to 2.0s to finish encrypting before pushing the route
        if bandSession.phase == .searching || bandSession.phase == .handshaking {
            for _ in 0..<13 {
                if bandSession.isEncryptedSessionReady || bandSession.phase == .error { break }
                try? await Task.sleep(nanoseconds: 150_000_000)
            }
        }

        self.destinationGeo = destCoord
        self.destinationTitle = title
        await computeAndActivateRoute(to: destCoord, title: title)
    }

    private func computeAndActivateRoute(
        to destCoord: DarkMiniMapEncoder.GeoPoint,
        title: String
    ) async {
        isLoadingCorridor = true
        defer { isLoadingCorridor = false }

        let originCoord: DarkMiniMapEncoder.GeoPoint
        if let loc = lastLocation {
            originCoord = .init(latitude: loc.coordinate.latitude, longitude: loc.coordinate.longitude)
        } else {
            originCoord = .init(latitude: 10.7725, longitude: 106.6980)
        }

        // 1. Primary $0 Engine: OpenStreetMap OSRM with Motorbike `exclude=motorway`
        if let osrm = await FreeOSRMRoutingService.calculateRoute(
            from: originCoord,
            to: destCoord,
            profile: vehicleProfile
        ) {
            self.osrmSteps = osrm.steps
            self.fallbackMkRoute = nil
            self.remainingDistance = osrm.distanceMeters
            self.routeGeoPoints = osrm.coordinates
            self.activeRouteCoordinates = osrm.coordinates.map {
                CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude)
            }
        } else {
            // 2. Fallback $0 Engine: Apple MapKit with Motorbike Expressway Avoidance
            let dirReq = MKDirections.Request()
            dirReq.source = MKMapItem(placemark: MKPlacemark(coordinate: CLLocationCoordinate2D(latitude: originCoord.latitude, longitude: originCoord.longitude)))
            dirReq.destination = MKMapItem(placemark: MKPlacemark(coordinate: CLLocationCoordinate2D(latitude: destCoord.latitude, longitude: destCoord.longitude)))
            dirReq.transportType = .automobile
            dirReq.requestsAlternateRoutes = true

            guard let response = try? await MKDirections(request: dirReq).calculate(),
                  !response.routes.isEmpty else {
                bannerNotice = "Không thể tính tuyến đường tới \(title)"
                return
            }

            // In Motorbike mode, prefer routes whose advisory notices / step names do not contain "Cao tốc" / "CT"
            let chosen: MKRoute
            if vehicleProfile == .motorbike {
                chosen = response.routes.min(by: { lhs, rhs in
                    Self.expresswayPenalty(for: lhs) < Self.expresswayPenalty(for: rhs)
                }) ?? response.routes[0]
            } else {
                chosen = response.routes[0]
            }

            self.fallbackMkRoute = chosen
            self.osrmSteps = []
            self.remainingDistance = chosen.distance
            let count = chosen.polyline.pointCount
            var coords = [CLLocationCoordinate2D](repeating: kCLLocationCoordinate2DInvalid, count: count)
            chosen.polyline.getCoordinates(&coords, range: NSRange(location: 0, length: count))
            self.activeRouteCoordinates = coords
            self.routeGeoPoints = coords.map { .init(latitude: $0.latitude, longitude: $0.longitude) }
        }

        // 3. Pre-fetch & cache 100% REAL OpenStreetMap streets, alleys, rivers, speed limits, traffic lights & cameras!
        await safetyEngine.ensureCorridorLoaded(around: routeGeoPoints, maxCells: 6)
        let snap = await safetyEngine.snapshotFeatures(around: originCoord)
        self.corridorHazards = snap.hazards
        self.realRoadCountInTile = snap.roads.count

        let startLoc = lastLocation ?? CLLocation(latitude: originCoord.latitude, longitude: originCoord.longitude)
        updateCurrentStepMetrics(for: startLoc, geo: originCoord)

        let etaFormatter = DateFormatter()
        etaFormatter.locale = Locale(identifier: "en_US_POSIX")
        etaFormatter.dateFormat = "HH:mm"
        let avgSpeedMps = max(7.0, startLoc.speed > 2 ? startLoc.speed : 9.5)
        self.etaString = etaFormatter.string(from: Date().addingTimeInterval(remainingDistance / avgSpeedMps))

        self.isNavigating = true
        self.offRouteStrikeCount = 0
        bandSession.syncRiderSettings(riderSettings)
        bandSession.beginNavigationOnBand(
            destinationTitle: title,
            firstManeuver: nextManeuver,
            firstDistanceMeters: distanceToNextTurn,
            firstRoadName: nextRoadName,
            speedLimit: speedLimitKmh,
            eta: etaString,
            remainingMeters: remainingDistance
        )

        await refreshMapScene(around: startLoc, force: true)
        await pushLivePose(for: startLoc)

        if bandSession.isEncryptedSessionReady {
            bannerNotice = "Đã truyền lộ trình sang Band 9 Pro (\(bandSession.activeEngineBadge))! Hãy nhìn màn hình đồng hồ."
        } else {
            bannerNotice = "Đã tính xong lộ trình — Mở tab 'Band 9 Pro' bấm Kết nối để hiển thị lên cổ tay."
        }
    }

    private static func expresswayPenalty(for route: MKRoute) -> Int {
        var score = 0
        for step in route.steps {
            let lower = step.instructions.lowercased()
            if lower.contains("cao tốc") || lower.contains("expressway") || lower.contains("ct0") || lower.contains("ct.") {
                score += 1000
            }
        }
        return score
    }

    public func resendCurrentNavToBand() async {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        if !bandSession.isEncryptedSessionReady {
            connectBand()
            for _ in 0..<14 {
                if bandSession.isEncryptedSessionReady || bandSession.phase == .error { break }
                try? await Task.sleep(nanoseconds: 150_000_000)
            }
        }
        guard bandSession.isEncryptedSessionReady else {
            selectedTab = 1
            return
        }
        bandSession.beginNavigationOnBand(
            destinationTitle: destinationTitle.isEmpty ? "Điểm đến" : destinationTitle,
            firstManeuver: nextManeuver,
            firstDistanceMeters: distanceToNextTurn,
            firstRoadName: nextRoadName,
            speedLimit: speedLimitKmh,
            eta: etaString,
            remainingMeters: remainingDistance
        )
        if let loc = lastLocation {
            await refreshMapScene(around: loc, force: true)
            await pushLivePose(for: loc)
        }
        bannerNotice = "Đã phát lại lộ trình & báo rung lên Band 9 Pro (\(bandSession.activeEngineBadge))!"
    }

    public func stopNavigation() {
        isNavigating = false
        bandSession.sendStopNavigation()
        locationManager.stopUpdatingLocation()
    }

    // MARK: - Real OSM Map Tile Rendering & Thermal-Safe Throttling

    private func refreshMapScene(around location: CLLocation, force: Bool) async {
        let currentGeo = DarkMiniMapEncoder.GeoPoint(
            latitude: location.coordinate.latitude,
            longitude: location.coordinate.longitude
        )
        let targetMpp = effectiveMetersPerPixel(distanceToTurn: distanceToNextTurn)

        if !force, let existing = activeScene {
            // Thermal & Flash Protection: throttle scene rebuilds to at least 5s interval unless rider moved > 95px
            let sinceLast = Date().timeIntervalSince(lastSceneUploadTime)
            let offset = DarkMiniMapEncoder.project(
                point: currentGeo,
                center: existing.center,
                metersPerPixel: existing.metersPerPixel
            )
            let movedPx = hypot(offset.x - 240.0, offset.y - 240.0)
            let zoomChanged = abs(existing.metersPerPixel - targetMpp) > 0.12 && sinceLast > 6.0
            if movedPx < 100.0 && !zoomChanged {
                return
            }
        }

        // Ensure real OSM road network is cached ahead of current location
        await safetyEngine.ensureCorridorLoaded(around: [currentGeo], maxCells: 2)
        let realFeatures = await safetyEngine.snapshotFeatures(around: currentGeo)
        self.realRoadCountInTile = realFeatures.roads.count
        self.corridorHazards = realFeatures.hazards

        // Shift scene center 42m ahead along heading so rider sees plenty of road ahead
        let headingRad = max(0, location.course) * .pi / 180.0
        let lookaheadMeters = 42.0
        let dLat = (cos(headingRad) * lookaheadMeters) / 111_132.92
        let dLon = (sin(headingRad) * lookaheadMeters) / (111_412.84 * cos(currentGeo.latitude * .pi / 180.0))
        let sceneCenter = DarkMiniMapEncoder.GeoPoint(
            latitude: currentGeo.latitude + dLat,
            longitude: currentGeo.longitude + dLon
        )

        let roadPolylines = realFeatures.roads.map {
            DarkMiniMapEncoder.RoadPolyline(points: $0.coordinates, tier: $0.tier.rawValue)
        }
        let waterPolylines = realFeatures.waterways.map { $0.coordinates }
        let hazardMarkers = realFeatures.hazards.map {
            DarkMiniMapEncoder.MapHazardMarker(
                coordinate: $0.coordinate,
                isSpeedCamera: $0.kind == .speedCamera
            )
        }

        // Optional Foreground Apple MKMapSnapshotter base when app is active in foreground & OSM has 0 roads offline
        var baseOverride: [UInt8]? = nil
        if roadPolylines.isEmpty && UIApplication.shared.applicationState == .active {
            baseOverride = await captureAppleMapDarkBase(center: sceneCenter, metersPerPixel: targetMpp)
        }

        sceneGeneration += 1
        let sid = "s\(sceneGeneration)"
        let closestIdx = nearestRoutePointIndex(to: location)

        let rendered = DarkMiniMapEncoder.renderScene(
            sceneId: sid,
            center: sceneCenter,
            metersPerPixel: targetMpp,
            roads: roadPolylines,
            waterways: waterPolylines,
            hazards: hazardMarkers,
            routePoints: routeGeoPoints,
            currentRouteIndex: closestIdx,
            destination: routeGeoPoints.last,
            baseIndicesOverride: baseOverride
        )
        self.activeScene = rendered
        self.lastSceneBytes = rendered.pngData.count
        self.lastSceneUploadTime = Date()

        let initProj = DarkMiniMapEncoder.project(point: currentGeo, center: sceneCenter, metersPerPixel: targetMpp)
        bandSession.streamRenderedScene(
            rendered,
            initialDx: initProj.x - 240.0,
            initialDy: initProj.y - 240.0,
            initialHeading: max(0, location.course)
        )
    }

    private func captureAppleMapDarkBase(
        center: DarkMiniMapEncoder.GeoPoint,
        metersPerPixel: Double
    ) async -> [UInt8]? {
        let spanMeters = Double(DarkMiniMapEncoder.sceneDimension) * metersPerPixel
        let opts = MKMapSnapshotter.Options()
        opts.region = MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: center.latitude, longitude: center.longitude),
            latitudinalMeters: spanMeters,
            longitudinalMeters: spanMeters
        )
        opts.size = CGSize(width: 480, height: 480)
        opts.scale = 1.0
        opts.traitCollection = UITraitCollection(userInterfaceStyle: .dark)
        if #available(iOS 17.0, *) {
            let cfg = MKStandardMapConfiguration(elevationStyle: .flat, emphasisStyle: .muted)
            cfg.pointOfInterestFilter = .excludingAll
            cfg.showsTraffic = false
            opts.preferredConfiguration = cfg
        } else {
            opts.pointOfInterestFilter = .excludingAll
        }
        let snapshotter = MKMapSnapshotter(options: opts)
        guard let snap = try? await snapshotter.start(),
              let cg = snap.image.cgImage else {
            return nil
        }
        return DarkMiniMapEncoder.quantizeDarkSnapshotCGImage(cg)
    }

    // MARK: - Sub-100ms Live Pose, Hazard Scanner & Automatic Off-Route Rerouting

    private func pushLivePose(for location: CLLocation) async {
        guard isNavigating, let scene = activeScene else { return }
        let geo = DarkMiniMapEncoder.GeoPoint(
            latitude: location.coordinate.latitude,
            longitude: location.coordinate.longitude
        )

        // 1. Check for off-route deviation (> 55m away from route polyline twice in a row)
        let (lateralM, _) = OSMCorridorSafetyEngine.projectOntoPolyline(point: geo, polyline: routeGeoPoints)
        if lateralM > 55.0 && !isRerouting, let dest = destinationGeo {
            offRouteStrikeCount += 1
            if offRouteStrikeCount >= 2 {
                isRerouting = true
                offRouteStrikeCount = 0
                bandSession.sendRerouteAlert()
                await computeAndActivateRoute(to: dest, title: destinationTitle)
                isRerouting = false
                return
            }
        } else {
            offRouteStrikeCount = 0
        }

        let closestIdx = nearestRoutePointIndex(to: location)
        let hazardScan = await safetyEngine.scanUpcomingHazards(
            rider: geo,
            routePoints: routeGeoPoints,
            currentRouteIndex: closestIdx,
            isMotorbikeMode: vehicleProfile == .motorbike
        )
        self.speedLimitKmh = hazardScan.currentRoadSpeedLimit
        self.upcomingCameraDistance = hazardScan.nearestCameraDistanceMeters
        self.upcomingTrafficLightDistance = hazardScan.nearestTrafficLightDistanceMeters

        let proj = DarkMiniMapEncoder.project(
            point: geo,
            center: scene.center,
            metersPerPixel: scene.metersPerPixel
        )
        let dx = proj.x - 240.0
        let dy = proj.y - 240.0
        let speedKmh = max(0, location.speed * 3.6)
        self.currentSpeedKmh = speedKmh

        updateCurrentStepMetrics(for: location, geo: geo)

        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        let avgSpeedMps = max(7.0, location.speed > 2 ? location.speed : 9.5)
        let etaDate = Date().addingTimeInterval(remainingDistance / avgSpeedMps)
        self.etaString = formatter.string(from: etaDate)

        bandSession.sendPoseUpdate(
            sceneId: scene.sceneId,
            dx: dx,
            dy: dy,
            heading: max(0, location.course),
            speedKmh: speedKmh,
            speedLimit: speedLimitKmh,
            maneuver: nextManeuver,
            distanceMeters: distanceToNextTurn,
            roadName: nextRoadName,
            eta: etaString,
            remainingMeters: remainingDistance,
            metersPerPixel: scene.metersPerPixel,
            cameraId: hazardScan.nearestCameraId,
            cameraDistanceMeters: hazardScan.nearestCameraDistanceMeters,
            trafficLightId: hazardScan.nearestTrafficLightId,
            trafficLightDistanceMeters: hazardScan.nearestTrafficLightDistanceMeters
        )
    }

    private func updateCurrentStepMetrics(for location: CLLocation, geo: DarkMiniMapEncoder.GeoPoint) {
        if !osrmSteps.isEmpty {
            var bestStep: FreeOSRMRoutingService.RouteStep?
            var bestDist = Double.greatestFiniteMagnitude
            for step in osrmSteps {
                let d = OSMCorridorSafetyEngine.haversineMeters(geo, step.maneuverCoordinate)
                if d < bestDist && d > 8 {
                    bestDist = d
                    bestStep = step
                    break
                }
            }
            if let st = bestStep {
                self.distanceToNextTurn = bestDist
                self.nextRoadName = st.instruction
                self.nextManeuver = st.maneuverCode
            }
        } else if let route = fallbackMkRoute {
            for step in route.steps where !step.instructions.isEmpty {
                let count = step.polyline.pointCount
                guard count > 0 else { continue }
                var endCoord = kCLLocationCoordinate2DInvalid
                step.polyline.getCoordinates(&endCoord, range: NSRange(location: count - 1, length: 1))
                let d = location.distance(from: CLLocation(latitude: endCoord.latitude, longitude: endCoord.longitude))
                if d > 8 {
                    self.distanceToNextTurn = d
                    self.nextRoadName = step.instructions
                    self.nextManeuver = classifyManeuver(from: step.instructions)
                    break
                }
            }
        }

        if let dest = routeGeoPoints.last {
            self.remainingDistance = OSMCorridorSafetyEngine.haversineMeters(geo, dest)
            if self.remainingDistance < 25 {
                self.nextManeuver = "arrive"
                self.nextRoadName = "Đã đến \(destinationTitle)"
                self.distanceToNextTurn = self.remainingDistance
            }
        }
    }

    private func classifyManeuver(from instruction: String) -> String {
        let s = instruction.lowercased()
        if s.contains("quay đầu") || s.contains("u-turn") { return "uturn" }
        if s.contains("vòng xuyến") || s.contains("roundabout") { return "roundabout" }
        if s.contains("chếch sang trái") || s.contains("slight left") { return "slight_left" }
        if s.contains("chếch sang phải") || s.contains("slight right") { return "slight_right" }
        if s.contains("trái") || s.contains("left") { return "left" }
        if s.contains("phải") || s.contains("right") { return "right" }
        return "straight"
    }

    private func nearestRoutePointIndex(to location: CLLocation) -> Int {
        var bestIdx = 0
        var bestDist = Double.greatestFiniteMagnitude
        for (idx, pt) in routeGeoPoints.enumerated() {
            let d = hypot(pt.latitude - location.coordinate.latitude, pt.longitude - location.coordinate.longitude)
            if d < bestDist {
                bestDist = d
                bestIdx = idx
            }
        }
        return bestIdx
    }
}

extension NavigationViewModel: CLLocationManagerDelegate {
    nonisolated public func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let latest = locations.last, latest.horizontalAccuracy >= 0, latest.horizontalAccuracy <= 65 else { return }
        Task { @MainActor in
            self.lastLocation = latest
            if self.isNavigating {
                await self.refreshMapScene(around: latest, force: false)
                await self.pushLivePose(for: latest)
            }
        }
    }
}

extension NavigationViewModel: UNUserNotificationCenterDelegate {
    nonisolated public func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        if notification.request.content.sound != nil {
            return [.banner, .list, .sound]
        }
        return [.banner, .list]
    }
}
#endif
