#if canImport(CoreBluetooth)
import Foundation
import CoreBluetooth

/// Manages the direct iPhone CoreBluetooth BLE V2 (`FE95` -> `005E` RX / `005F` TX) connection
/// to Xiaomi Smart Band 9 Pro / 10 Pro / 11 Pro (both Global and CN firmwares), including:
/// 1. Zero-re-pairing pickup via `retrieveConnectedPeripherals(withServices: [FE95])`
/// 2. `miwear-auth` encrypted session handshake (`device_type = iOS`) + self-healing recovery if Mi Fitness wakes in background
/// 3. Global-safe over-the-air installation (`<= 2048B` slices, `chunkSize - 6`, 244B ATT MTU cap) & `hap://` launch of `com.probandnav.map.rpk`
/// 4. Triple-Engine Navigation Delivery:
///    - Engine A: 60Hz `480x480` True-Black rotating OSM Dark Mini-Map over `@system.interconnect` (`20/6` `getReadyState` <-> `20/7` <-> `20/8`)
///    - Engine B: Vela `proto2`-compliant Native BLE V2 HUD Cards (`Command{7,0}` `notification(9).data(1)` + `Command{7,7}` screen wake)
///    - Engine C: Optional/Automatic iOS System Bluetooth ANCS Local Notification mirror (`UNUserNotificationCenter`)
@MainActor
public final class CoreBluetoothBandSession: NSObject, ObservableObject {

    public enum ConnectionPhase: String, Sendable {
        case disconnected = "Chưa kết nối"
        case searching = "Đang tìm Xiaomi Band Pro..."
        case handshaking = "Đang xác thực khóa bảo mật..."
        case ready = "Đã kết nối Band Pro"
        case installingRpk = "Đang cài ProBand Map lên vòng đeo..."
        case streamingMap = "Đang dẫn đường trên Band Pro"
        case error = "Lỗi kết nối"
    }

    @Published public private(set) var phase: ConnectionPhase = .disconnected
    @Published public private(set) var statusMessage: String = "Đóng Mi Fitness ở đa nhiệm trước khi bấm Kết nối"
    @Published public private(set) var connectedBandName: String = ""
    @Published public private(set) var deviceModelCode: String = ""
    @Published public private(set) var firmwareVersion: String = ""
    @Published public private(set) var batteryPercent: Int? = nil
    @Published public private(set) var isRpkInstalled: Bool = false
    @Published public private(set) var installedRpkVersion: UInt32 = 0
    @Published public private(set) var rpkInstallProgress: Double = 0.0
    @Published public private(set) var bandAppReady: Bool = false
    @Published public private(set) var rpkGlobalFallbackActive: Bool = false
    @Published public private(set) var miFitnessBackgroundWarning: Bool = false
    @Published public private(set) var activeEngineBadge: String = "Tự động Kép"
    @Published public private(set) var diagnosticLog: [String] = []

    public var isEncryptedSessionReady: Bool {
        sessionKeys != nil
    }

    public var diagnosticExportText: String {
        diagnosticLog.joined(separator: "\n")
    }

    public var currentSettings = RiderSmartSettings()
    public var onBandZoomCommand: ((Int) -> Void)?
    public var onBandPinCameraCommand: (() -> Void)?
    public var onBandSettingsChanged: ((RiderSmartSettings) -> Void)?
    public var onSceneConfirmed: ((String) -> Void)?
    /// Invoked whenever an iOS kernel Bluetooth ANCS local notification should mirror or deliver a navigation HUD card.
    public var onDeliverIosAncsHudCard: ((_ title: String, _ subtitle: String, _ body: String, _ playSound: Bool) -> Void)?
    public var onDismissIosAncsHudCard: (() -> Void)?

    private var central: CBCentralManager!
    private var peripheral: CBPeripheral?
    private var rxNotifyChar: CBCharacteristic?
    private var txWriteChar: CBCharacteristic?

    private var authKeyData: Data?
    private var candidateAuthKeys: [(hex: String, data: Data)] = []
    public var onAuthenticatedKeyHex: ((String) -> Void)?
    private var phoneNonce = Data()
    private var sessionKeys: XiaomiCrypto.SessionKeys?
    private var txSeq: UInt8 = 0
    private var lastAckedSeq: UInt8 = 0
    private let reassembler = XiaomiWireProtocol.FrameReassembler()

    // Mi Fitness background collision & stale-key recovery state
    private var corruptedDecryptStreak: Int = 0
    private var collisionTimestamps: [Date] = []
    private var autoReauthTask: Task<Void, Never>?

    // Outbound BLE write queue (capped at 244 bytes per ATT write & respects canSendWriteWithoutResponse)
    private var writeSlices: [Data] = []
    private var recentOutboundDataFrames: [(seq: UInt8, frame: XiaomiWireProtocol.V2Frame)] = []
    private var rpkFingerprint = Data()

    // Pending RPK upload state
    private var pendingRpkData: Data?
    private var pendingRpkMd5: Data?
    private var negotiatedSliceLength: Int = 2048
    private var uploadParts: [Data] = []
    private var rpkUploadTask: Task<Void, Never>?
    private var rpkHandshakeWatchdogTask: Task<Void, Never>?
    private var awaitingPostInstallLaunch: Bool = false

    // Cold-launch replay cache & active navigation tracking
    private var isActivelyNavigating: Bool = false
    private var cachedSceneForReplay: (
        scene: DarkMiniMapEncoder.RenderedScene,
        dx: Double,
        dy: Double,
        heading: Double
    )?
    private var cachedPoseForReplay: [String: Any]?
    private var cachedHudForReplay: (title: String, subTitle: String, body: String)?
    private var hybridFallbackTask: Task<Void, Never>?

    // Smart Event-Driven Native Global HUD deduplication state
    private var lastNativeHudSentAt: Date = .distantPast
    private var lastHudStepKey: String = ""
    private var lastPrepHudStepKey: String = ""
    private var lastImmHudStepKey: String = ""
    private var lastHudDistanceMeters: Double = -9999
    private var lastHudCamId: String = ""
    private var lastHudLightId: String = ""
    private var lastHudOverspeedAt: Date = .distantPast
    private var didSendArriveHud: Bool = false

    // Map scene chunk queue (yields priority to real-time pose packets)
    private var pendingSceneEnvelopes: [[String: Any]] = []
    private var msgCounter: Int = 1

    public override init() {
        super.init()
        self.central = CBCentralManager(delegate: nil, queue: .main)
        self.central.delegate = self
    }

    public func clearDiagnosticLog() {
        diagnosticLog.removeAll()
    }

    private func appendDiag(_ text: String) {
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.dateFormat = "HH:mm:ss"
        let line = "[\(fmt.string(from: Date()))] \(text)"
        diagnosticLog.append(line)
        if diagnosticLog.count > 48 {
            diagnosticLog.removeFirst(diagnosticLog.count - 48)
        }
    }

    // MARK: - Public Lifecycle

    public func connect(hexAuthKey: String) {
        connect(hexAuthKeys: [hexAuthKey])
    }

    public func connect(hexAuthKeys: [String]) {
        var parsed: [(hex: String, data: Data)] = []
        for raw in hexAuthKeys {
            if let norm = MiFitnessKeyExtractor.normalizeHexKey(raw),
               let d = XiaomiCrypto.dataFromHex(norm),
               !parsed.contains(where: { $0.hex == norm }) {
                parsed.append((norm, d))
            }
        }
        guard let first = parsed.first else {
            phase = .error
            statusMessage = "Chưa có AuthKey hợp lệ (cần 32 ký tự hex từ thư mục Mi Fitness)"
            appendDiag("✕ Chưa có AuthKey 32 ký tự hex hợp lệ")
            return
        }
        autoReauthTask?.cancel()
        self.authKeyData = first.data
        self.candidateAuthKeys = parsed
        self.sessionKeys = nil
        self.txSeq = 0
        self.corruptedDecryptStreak = 0
        self.miFitnessBackgroundWarning = false
        self.bandAppReady = false
        self.recentOutboundDataFrames.removeAll()
        self.phase = .searching
        self.statusMessage = "Đang lấy kết nối BLE FE95 từ hệ thống iOS..."
        appendDiag("→ Bắt đầu kết nối BLE V2 (\(parsed.count) khóa ứng viên)")

        if central.state == .poweredOn {
            acquireBondedBandPro()
        }
    }

    /// Cleanly releases `005E` subscription and BLE link so official Mi Fitness can sync immediately.
    public func disconnectCleanly() {
        rpkUploadTask?.cancel()
        rpkHandshakeWatchdogTask?.cancel()
        hybridFallbackTask?.cancel()
        autoReauthTask?.cancel()

        if sessionKeys != nil {
            sendStopNavigation()
            if !rpkFingerprint.isEmpty {
                let bye = XiaomiWireProtocol.buildPhoneAppStatus(
                    packageName: XiaomiWireProtocol.targetRpkPackage,
                    fingerprint: rpkFingerprint,
                    connected: false
                )
                sendEncryptedCommand(bye)
            }
        }
        if let p = peripheral, let rx = rxNotifyChar {
            p.setNotifyValue(false, for: rx)
        }
        if let p = peripheral {
            central.cancelPeripheralConnection(p)
        }
        appendDiag("→ Đã ngắt kết nối BLE sạch, nhả kênh cho Mi Fitness")
        resetSessionState(message: "Đã ngắt kết nối sạch — Mi Fitness có thể đồng bộ lại bình thường")
    }

    // MARK: - 1-Tap Hardware Verification (Pure Proto2 7/0 Card + Optional ANCS, NO 2/18 Circle-Dot Screen!)

    public func sendHardwareTestPulse() {
        let testTitle = "↱ 120m • Rẽ phải"
        let testSub = "44/50 km/h • Phạt nguội 300m"
        let testBody = "Đ. Nguyễn Huệ (Test ProBandNav 2.5)\nKết nối Band 9 Pro hoàn tất!"

        if currentSettings.bandDisplayMode == .iosAncsUniversal {
            onDeliverIosAncsHudCard?(testTitle, testSub, testBody, currentSettings.masterVibrate)
            appendDiag("→ TEST ANCS: Đã phát thông báo dẫn đường qua Apple Bluetooth ANCS")
            statusMessage = "Đã phát Thẻ dẫn đường Tiếng Việt qua ANCS iOS — hãy nhìn lên màn hình đồng hồ!"
            return
        }

        guard sessionKeys != nil else {
            if currentSettings.mirrorToIosAncsWhenRpkClosed {
                onDeliverIosAncsHudCard?(testTitle, testSub, testBody, currentSettings.masterVibrate)
                appendDiag("→ BLE chưa nối • Đã phát thử qua Thông báo ANCS iOS")
                statusMessage = "BLE chưa kết nối nên đã phát thử qua Thông báo ANCS iOS (hoặc bấm Kết nối ở Bước 2)"
            } else {
                statusMessage = "Hãy bấm 'Kết nối Band 9 Pro' ở Bước 2 trước khi bấm Test"
            }
            return
        }

        appendDiag("→ TEST 7/0: Gửi NotifyData proto2 chuẩn Vela (không gọi 2/18 chấm tròn)")
        sendEncryptedCommand(XiaomiWireProtocol.buildSetNotificationWakeScreen(enabled: true))
        let testNotif = XiaomiWireProtocol.buildLiveNavigationNotification(
            title: testTitle,
            body: "\(testSub)\n\(testBody)",
            subTitle: testSub,
            appName: "ProBandNav"
        )
        sendEncryptedCommand(testNotif)

        if currentSettings.mirrorToIosAncsWhenRpkClosed && !bandAppReady {
            onDeliverIosAncsHudCard?(testTitle, testSub, testBody, false)
        }

        if !rpkFingerprint.isEmpty {
            sendEncryptedCommand(
                XiaomiWireProtocol.buildPhoneAppStatus(
                    packageName: XiaomiWireProtocol.targetRpkPackage,
                    fingerprint: rpkFingerprint,
                    connected: true
                )
            )
            sendInterconnectJSON(["t": "test.ping"])
        }

        statusMessage = "Đã gửi Thẻ dẫn đường Tiếng Việt sang Band 9 Pro (không bị nháy tắt chấm tròn) — hãy nhìn màn hình đồng hồ!"
    }

    // MARK: - One-Tap RPK Installation over BLE V2 (2048B Safe Pacing)

    public func installBundledRpk(_ rpkData: Data, versionCode: UInt32 = 5) {
        guard sessionKeys != nil else {
            statusMessage = "Cần kết nối vòng đeo ở Bước 2 trước khi cài đặt ứng dụng"
            return
        }
        rpkUploadTask?.cancel()
        rpkHandshakeWatchdogTask?.cancel()

        self.pendingRpkData = rpkData
        self.pendingRpkMd5 = XiaomiCrypto.md5(rpkData)
        self.negotiatedSliceLength = 2048
        self.awaitingPostInstallLaunch = true
        self.rpkGlobalFallbackActive = false
        self.rpkInstallProgress = 0.03
        self.phase = .installingRpk
        self.statusMessage = "Đang yêu cầu Band 9 Pro cấp phát bộ nhớ cho ProBand Map 2.5..."
        appendDiag("→ 20/1 Yêu cầu cài RPK v\(versionCode) (\(rpkData.count) bytes)")

        let prep = XiaomiWireProtocol.buildRpkInstallPrepare(
            packageName: XiaomiWireProtocol.targetRpkPackage,
            versionCode: versionCode,
            rpkByteSize: UInt32(rpkData.count)
        )
        sendEncryptedCommand(prep)

        rpkHandshakeWatchdogTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 7_500_000_000)
            guard let self, self.phase == .installingRpk, self.uploadParts.isEmpty else { return }
            self.rpkGlobalFallbackActive = true
            self.phase = .ready
            self.rpkInstallProgress = 0
            self.updateActiveEngineBadge()
            self.appendDiag("! Quá thời gian chờ 20/1 — Tự chuyển sang HUD Tiếng Việt trực tiếp")
            self.statusMessage = "Band không phản hồi cổng RPK (hãy kiểm tra đã đóng hẳn Mi Fitness chưa) — Đã tự bật HUD Dẫn Đường Tiếng Việt trực tiếp!"
        }
    }

    public func launchMapAppOnWrist() {
        guard sessionKeys != nil else { return }
        guard !rpkFingerprint.isEmpty else {
            appendDiag("→ 20/0 Truy vấn danh sách RPK để lấy chữ ký")
            sendEncryptedCommand(XiaomiWireProtocol.buildSimpleCommand(type: 20, subtype: 0))
            return
        }
        // Proactively announce phone status = CONNECTED (20/7) before & after launching 20/4
        let online = XiaomiWireProtocol.buildPhoneAppStatus(
            packageName: XiaomiWireProtocol.targetRpkPackage,
            fingerprint: rpkFingerprint,
            connected: true
        )
        sendEncryptedCommand(online)

        appendDiag("→ 20/4 Mở hap://app/\(XiaomiWireProtocol.targetRpkPackage)/pages/index")
        let launch = XiaomiWireProtocol.buildRpkLaunch(
            packageName: XiaomiWireProtocol.targetRpkPackage,
            fingerprint: rpkFingerprint,
            pagePath: "pages/index"
        )
        sendEncryptedCommand(launch)
    }

    public func syncRiderSettings(_ settings: RiderSmartSettings) {
        self.currentSettings = settings
        updateActiveEngineBadge()
        guard sessionKeys != nil, !rpkFingerprint.isEmpty else { return }
        sendInterconnectJSON([
            "t": "settings",
            "cfg": settings.toWireDict()
        ])
    }

    public func sendRerouteAlert() {
        if sessionKeys != nil, !rpkFingerprint.isEmpty,
           currentSettings.bandDisplayMode != .nativeGlobalHudOnly,
           currentSettings.bandDisplayMode != .iosAncsUniversal {
            sendInterconnectJSON(["t": "reroute"])
        }
        if shouldUseNativeHud {
            pushNativeHudCard(
                title: "🔄 Đang tính lại lộ trình...",
                subTitle: "Bạn vừa rẽ sang hướng mới",
                body: "ProBandNav đang cập nhật đường đi mới cho bạn",
                urgentSound: false
            )
        }
    }

    private var shouldUseNativeHud: Bool {
        switch currentSettings.bandDisplayMode {
        case .nativeGlobalHudOnly, .iosAncsUniversal:
            return true
        case .rpkMiniMapOnly:
            return false
        case .hybridAuto:
            return !bandAppReady
        }
    }

    private func updateActiveEngineBadge() {
        switch currentSettings.bandDisplayMode {
        case .nativeGlobalHudOnly:
            activeEngineBadge = "HUD BLE V2"
        case .iosAncsUniversal:
            activeEngineBadge = "ANCS iOS"
        case .rpkMiniMapOnly:
            activeEngineBadge = bandAppReady ? "Bản đồ RPK 60Hz" : "Mở ProBand Map trên tay"
        case .hybridAuto:
            activeEngineBadge = bandAppReady ? "Bản đồ RPK 60Hz" : "HUD Kép Tự Động"
        }
    }

    // MARK: - Triple-Engine Navigation Start, Pose & Scene Streaming

    public func beginNavigationOnBand(
        destinationTitle: String,
        firstManeuver: String,
        firstDistanceMeters: Double,
        firstRoadName: String,
        speedLimit: Int,
        eta: String,
        remainingMeters: Double
    ) {
        isActivelyNavigating = true
        resetNativeHudDeduplication()
        hybridFallbackTask?.cancel()
        updateActiveEngineBadge()

        let (arrow, label) = XiaomiWireProtocol.maneuverArrowAndLabelVi(for: firstManeuver)
        let distStr = XiaomiWireProtocol.formatCompactDistanceVi(firstDistanceMeters)
        let remStr = XiaomiWireProtocol.formatCompactDistanceVi(remainingMeters)
        let cleanRoad = firstRoadName.isEmpty ? destinationTitle : firstRoadName
        let initialTitle = "\(arrow) \(distStr) • \(label)"
        let initialSub = "Giới hạn \(speedLimit) km/h • Còn \(remStr) • ETA \(eta)"
        let initialBody = cleanRoad
        self.cachedHudForReplay = (initialTitle, initialSub, initialBody)

        let mode = currentSettings.bandDisplayMode

        // Pure iOS ANCS Mode (works even without BLE V2 session or alongside Mi Fitness!)
        if mode == .iosAncsUniversal {
            lastHudStepKey = "\(firstManeuver)|\(cleanRoad)"
            lastHudDistanceMeters = firstDistanceMeters
            onDeliverIosAncsHudCard?(initialTitle, initialSub, initialBody, currentSettings.masterVibrate)
            appendDiag("→ ANCS: Phát thẻ bắt đầu lộ trình tới \(destinationTitle)")
            return
        }

        guard sessionKeys != nil else {
            appendDiag("! BLE V2 chưa mở — phát lộ trình qua Thông báo ANCS iOS dự phòng")
            lastHudStepKey = "\(firstManeuver)|\(cleanRoad)"
            lastHudDistanceMeters = firstDistanceMeters
            onDeliverIosAncsHudCard?(initialTitle, initialSub, initialBody, currentSettings.masterVibrate)
            return
        }

        phase = .streamingMap

        if mode != .nativeGlobalHudOnly {
            launchMapAppOnWrist()
        }

        if mode == .nativeGlobalHudOnly || (!isRpkInstalled || rpkGlobalFallbackActive) && mode == .hybridAuto {
            appendDiag("→ 7/0 Khởi chạy ngay HUD Tiếng Việt tới \(destinationTitle)")
            lastHudStepKey = "\(firstManeuver)|\(cleanRoad)"
            lastHudDistanceMeters = firstDistanceMeters
            pushNativeHudCard(title: initialTitle, subTitle: initialSub, body: initialBody, urgentSound: true)
        } else if mode == .hybridAuto && !bandAppReady {
            // Give Vela 1.3s to boot RPK if screen is unlocked; if user hasn't opened RPK on wrist, fire Native HUD immediately!
            hybridFallbackTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 1_300_000_000)
                guard let self, self.isActivelyNavigating, !self.bandAppReady else { return }
                self.appendDiag("→ RPK chưa mở trên mặt đồng hồ — Tự động đẩy thẻ HUD Tiếng Việt!")
                self.updateActiveEngineBadge()
                self.lastHudStepKey = "\(firstManeuver)|\(cleanRoad)"
                self.lastHudDistanceMeters = firstDistanceMeters
                self.pushNativeHudCard(title: initialTitle, subTitle: initialSub, body: initialBody, urgentSound: true)
            }
        }
    }

    public func sendPoseUpdate(
        sceneId: String,
        dx: Double,
        dy: Double,
        heading: Double,
        speedKmh: Double,
        speedLimit: Int,
        maneuver: String,
        distanceMeters: Double,
        roadName: String,
        eta: String,
        remainingMeters: Double,
        metersPerPixel: Double,
        cameraId: String? = nil,
        cameraDistanceMeters: Double? = nil,
        trafficLightId: String? = nil,
        trafficLightDistanceMeters: Double? = nil
    ) {
        msgCounter += 1
        var payload: [String: Any] = [
            "t": "pose",
            "id": "p\(msgCounter)",
            "sid": sceneId,
            "dx": (dx * 10).rounded() / 10,
            "dy": (dy * 10).rounded() / 10,
            "h": (heading * 10).rounded() / 10,
            "spd": Int(speedKmh.rounded()),
            "lim": speedLimit,
            "turn": maneuver,
            "turnId": "\(maneuver)-\(roadName)",
            "dist": Int(distanceMeters.rounded()),
            "road": roadName,
            "eta": eta,
            "rem": Int(remainingMeters.rounded()),
            "mpp": metersPerPixel
        ]
        if let camD = cameraDistanceMeters, camD > 0 {
            payload["camDist"] = Int(camD.rounded())
            payload["camId"] = cameraId ?? "cam"
        }
        if let tlD = trafficLightDistanceMeters, tlD > 0 {
            payload["lightDist"] = Int(tlD.rounded())
            payload["lightId"] = trafficLightId ?? "tl"
        }
        self.cachedPoseForReplay = payload

        // Engine A: 60Hz Vela RPK Interconnect stream (when BLE V2 & RPK ready)
        if sessionKeys != nil,
           !rpkFingerprint.isEmpty,
           currentSettings.bandDisplayMode != .nativeGlobalHudOnly,
           currentSettings.bandDisplayMode != .iosAncsUniversal {
            sendInterconnectJSON(payload)
            pumpNextSceneEnvelopeBatch(maxCount: 2)
        }

        // Engine B & C: Smart Event-Driven Native BLE V2 7/0 + iOS Bluetooth ANCS HUD
        if shouldUseNativeHud {
            evaluateAndPushNativeHudIfNeeded(
                speedKmh: speedKmh,
                speedLimit: speedLimit,
                maneuver: maneuver,
                distanceMeters: distanceMeters,
                roadName: roadName,
                eta: eta,
                remainingMeters: remainingMeters,
                cameraId: cameraId,
                cameraDistanceMeters: cameraDistanceMeters,
                trafficLightId: trafficLightId,
                trafficLightDistanceMeters: trafficLightDistanceMeters
            )
        }
    }

    public func streamRenderedScene(
        _ scene: DarkMiniMapEncoder.RenderedScene,
        initialDx: Double = 0,
        initialDy: Double = 0,
        initialHeading: Double = 0
    ) {
        self.cachedSceneForReplay = (scene, initialDx, initialDy, initialHeading)

        guard sessionKeys != nil else { return }
        phase = .streamingMap
        updateActiveEngineBadge()

        guard !rpkFingerprint.isEmpty,
              currentSettings.bandDisplayMode != .nativeGlobalHudOnly,
              currentSettings.bandDisplayMode != .iosAncsUniversal else {
            return
        }

        enqueueSceneChunksForRpk(scene, initialDx: initialDx, initialDy: initialDy, initialHeading: initialHeading)
    }

    private func enqueueSceneChunksForRpk(
        _ scene: DarkMiniMapEncoder.RenderedScene,
        initialDx: Double,
        initialDy: Double,
        initialHeading: Double
    ) {
        pendingSceneEnvelopes.removeAll()

        msgCounter += 1
        pendingSceneEnvelopes.append([
            "t": "scene.begin",
            "id": "sb\(msgCounter)",
            "sid": scene.sceneId,
            "fmt": "png",
            "len": scene.pngData.count,
            "hash": scene.fnv1aHash,
            "dx": (initialDx * 10).rounded() / 10,
            "dy": (initialDy * 10).rounded() / 10,
            "h": (initialHeading * 10).rounded() / 10,
            "mpp": scene.metersPerPixel
        ])

        let rawChunkSize = 540
        var offset = 0
        while offset < scene.pngData.count {
            let end = min(scene.pngData.count, offset + rawChunkSize)
            let slice = scene.pngData.subdata(in: offset..<end)
            msgCounter += 1
            pendingSceneEnvelopes.append([
                "t": "scene.chunk",
                "id": "sc\(msgCounter)",
                "sid": scene.sceneId,
                "off": offset,
                "b64": slice.base64EncodedString()
            ])
            offset = end
        }

        msgCounter += 1
        pendingSceneEnvelopes.append([
            "t": "scene.end",
            "id": "se\(msgCounter)",
            "sid": scene.sceneId
        ])

        pumpNextSceneEnvelopeBatch(maxCount: 4)
    }

    public func sendStopNavigation() {
        isActivelyNavigating = false
        hybridFallbackTask?.cancel()
        pendingSceneEnvelopes.removeAll()
        cachedSceneForReplay = nil
        cachedPoseForReplay = nil
        cachedHudForReplay = nil
        resetNativeHudDeduplication()
        onDismissIosAncsHudCard?()

        guard sessionKeys != nil else { return }
        if !rpkFingerprint.isEmpty {
            sendInterconnectJSON(["t": "nav.stop"])
        }
        sendEncryptedCommand(XiaomiWireProtocol.buildDismissNavigationNotification())
        if phase == .streamingMap {
            phase = .ready
        }
        appendDiag("→ Dừng dẫn đường & xoá thẻ HUD trên Band")
    }

    // MARK: - Smart Event-Driven Native Global HUD Planner

    private func resetNativeHudDeduplication() {
        lastNativeHudSentAt = .distantPast
        lastHudStepKey = ""
        lastPrepHudStepKey = ""
        lastImmHudStepKey = ""
        lastHudDistanceMeters = -9999
        lastHudCamId = ""
        lastHudLightId = ""
        lastHudOverspeedAt = .distantPast
        didSendArriveHud = false
    }

    private func pushNativeHudCard(title: String, subTitle: String, body: String, urgentSound: Bool) {
        lastNativeHudSentAt = Date()
        cachedHudForReplay = (title, subTitle, body)

        let mode = currentSettings.bandDisplayMode
        if mode == .iosAncsUniversal {
            onDeliverIosAncsHudCard?(title, subTitle, body, urgentSound && currentSettings.masterVibrate)
            return
        }

        if sessionKeys != nil {
            let fullText = subTitle.isEmpty ? body : "\(body)\n\(subTitle)"
            let packet = XiaomiWireProtocol.buildLiveNavigationNotification(
                title: title,
                body: fullText,
                subTitle: subTitle,
                appName: "ProBandNav"
            )
            sendEncryptedCommand(packet)
        }

        // Also mirror over iOS Bluetooth ANCS when enabled or if BLE V2 session is temporarily offline
        if currentSettings.mirrorToIosAncsWhenRpkClosed || sessionKeys == nil {
            let playAncsSound = (sessionKeys == nil) && urgentSound && currentSettings.masterVibrate
            onDeliverIosAncsHudCard?(title, subTitle, body, playAncsSound)
        }
    }

    private func evaluateAndPushNativeHudIfNeeded(
        speedKmh: Double,
        speedLimit: Int,
        maneuver: String,
        distanceMeters: Double,
        roadName: String,
        eta: String,
        remainingMeters: Double,
        cameraId: String?,
        cameraDistanceMeters: Double?,
        trafficLightId: String?,
        trafficLightDistanceMeters: Double?
    ) {
        let now = Date()
        let sinceLast = now.timeIntervalSince(lastNativeHudSentAt)
        let spd = max(0, Int(speedKmh.rounded()))
        let (arrow, label) = XiaomiWireProtocol.maneuverArrowAndLabelVi(for: maneuver)
        let turnDistStr = XiaomiWireProtocol.formatCompactDistanceVi(distanceMeters)
        let remStr = XiaomiWireProtocol.formatCompactDistanceVi(remainingMeters)
        let cleanRoad = roadName.isEmpty ? "Đi theo lộ trình" : roadName

        // Priority 1: Phạt Nguội / Speed Camera <= 330m
        if let camD = cameraDistanceMeters, camD > 0, camD <= 330 {
            let cid = cameraId ?? "cam-\(Int(camD / 120))"
            if cid != lastHudCamId && sinceLast >= 1.2 {
                lastHudCamId = cid
                appendDiag("→ HUD Cảnh báo PHẠT NGUỘI \(Int(camD))m")
                pushNativeHudCard(
                    title: "🚨 PHẠT NGUỘI \(Int(camD.rounded()))m",
                    subTitle: "Tốc độ: \(spd)/\(speedLimit) km/h",
                    body: "\(arrow) \(turnDistStr): \(cleanRoad)",
                    urgentSound: currentSettings.vibrateCamera
                )
                return
            }
        }

        // Priority 2: Traffic Signal Pole <= 140m
        if let tlD = trafficLightDistanceMeters, tlD > 0, tlD <= 140 {
            let tid = trafficLightId ?? "tl-\(Int(tlD / 90))"
            if tid != lastHudLightId && sinceLast >= 2.0 {
                lastHudLightId = tid
                appendDiag("→ HUD Cảnh báo ĐÈN GIAO THÔNG \(Int(tlD))m")
                pushNativeHudCard(
                    title: "🚦 ĐÈN GT \(Int(tlD.rounded()))m • \(arrow) \(turnDistStr)",
                    subTitle: "\(spd)/\(speedLimit) km/h • Còn \(remStr) • ETA \(eta)",
                    body: cleanRoad,
                    urgentSound: currentSettings.vibrateTrafficLight
                )
                return
            }
        }

        // Priority 3: Over-speed Warning (18s cooldown)
        if speedLimit > 0 && spd > speedLimit + currentSettings.speedToleranceKmh {
            if now.timeIntervalSince(lastHudOverspeedAt) >= 18.0 && sinceLast >= 2.0 {
                lastHudOverspeedAt = now
                appendDiag("→ HUD Cảnh báo QUÁ TỐC ĐỘ \(spd)/\(speedLimit)")
                pushNativeHudCard(
                    title: "⚠️ QUÁ TỐC \(spd)/\(speedLimit) km/h",
                    subTitle: "Giảm tốc độ! Còn \(remStr) • ETA \(eta)",
                    body: "\(arrow) \(turnDistStr): \(cleanRoad)",
                    urgentSound: currentSettings.vibrateSpeed
                )
                return
            }
        }

        // Priority 4: Arrival
        if maneuver == "arrive" {
            if !didSendArriveHud && sinceLast >= 1.5 {
                didSendArriveHud = true
                appendDiag("→ HUD Thông báo ĐÃ TỚI ĐÍCH")
                pushNativeHudCard(
                    title: "🏁 Đã tới điểm đến!",
                    subTitle: "Hoàn thành chuyến đi an toàn",
                    body: cleanRoad,
                    urgentSound: true
                )
            }
            return
        }

        // Priority 5: Turn Transitions (New Street, 200m Prepare, 65m Imminent, or 300m Cruise Milestone)
        let stepKey = "\(maneuver)|\(cleanRoad)"
        var shouldPushTurn = false
        var urgentTurnBuzz = false

        if distanceMeters <= 68 && lastImmHudStepKey != stepKey && sinceLast >= 1.5 {
            lastImmHudStepKey = stepKey
            lastHudStepKey = stepKey
            shouldPushTurn = true
            urgentTurnBuzz = true
        } else if distanceMeters <= 210 && distanceMeters > 72 && lastPrepHudStepKey != stepKey && sinceLast >= 2.5 {
            lastPrepHudStepKey = stepKey
            lastHudStepKey = stepKey
            shouldPushTurn = true
            urgentTurnBuzz = true
        } else if stepKey != lastHudStepKey && sinceLast >= 3.5 {
            lastHudStepKey = stepKey
            shouldPushTurn = true
        } else if abs(distanceMeters - lastHudDistanceMeters) >= 300 && sinceLast >= 10.0 {
            shouldPushTurn = true
        }

        if shouldPushTurn {
            lastHudDistanceMeters = distanceMeters
            pushNativeHudCard(
                title: "\(arrow) \(turnDistStr) • \(label)",
                subTitle: "\(spd)/\(speedLimit) km/h • Còn \(remStr) • ETA \(eta)",
                body: cleanRoad,
                urgentSound: urgentTurnBuzz && currentSettings.vibrateTurns
            )
        }
    }

    private func pumpNextSceneEnvelopeBatch(maxCount: Int) {
        guard !pendingSceneEnvelopes.isEmpty else { return }
        let count = min(maxCount, pendingSceneEnvelopes.count)
        for _ in 0..<count {
            let env = pendingSceneEnvelopes.removeFirst()
            sendInterconnectJSON(env)
        }
        if !pendingSceneEnvelopes.isEmpty {
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 35_000_000)
                self?.pumpNextSceneEnvelopeBatch(maxCount: 4)
            }
        }
    }

    // MARK: - Self-Healing Session Recovery When Mi Fitness Collides in Background

    private func scheduleSelfHealingReauth(reason: String) {
        guard autoReauthTask == nil, peripheral != nil, authKeyData != nil || !candidateAuthKeys.isEmpty else {
            return
        }
        let now = Date()
        collisionTimestamps = collisionTimestamps.filter { now.timeIntervalSince($0) < 25.0 }
        collisionTimestamps.append(now)
        if collisionTimestamps.count >= 2 {
            miFitnessBackgroundWarning = true
        }

        sessionKeys = nil
        bandAppReady = false
        rpkUploadTask?.cancel()
        writeSlices.removeAll()
        recentOutboundDataFrames.removeAll()
        appendDiag("! \(reason) — Tự động khôi phục phiên mã hóa BLE sau 1.6s...")
        statusMessage = miFitnessBackgroundWarning
            ? "⚠️ App Mi Fitness đang mở ngầm giành Bluetooth — Hãy vuốt đóng hẳn Mi Fitness để ổn định!"
            : "Đang tự động đồng bộ lại khóa phiên BLE V2 với Band 9 Pro..."

        autoReauthTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_600_000_000)
            guard let self else { return }
            self.autoReauthTask = nil
            guard self.peripheral?.state == .connected, self.txWriteChar != nil else { return }
            self.txSeq = 0
            self.corruptedDecryptStreak = 0
            self.phase = .handshaking
            self.enqueueFrame(.sessionConfigStart())
        }
    }

    // MARK: - Internal BLE Discovery & Framing

    private func acquireBondedBandPro() {
        let fe95 = CBUUID(string: "FE95")
        let sysServices = [fe95, CBUUID(string: "180A"), CBUUID(string: "180F")]
        let connected = central.retrieveConnectedPeripherals(withServices: sysServices)

        if let chosen = connected.sorted(by: {
            ($0.name?.lowercased().contains("pro") ?? false) && !($1.name?.lowercased().contains("pro") ?? false)
        }).first {
            appendDiag("✓ Tìm thấy thiết bị đã ghép đôi iOS: \(chosen.name ?? "Band Pro")")
            attachAndConnect(chosen)
            return
        }

        statusMessage = "Đang quét sóng BLE Xiaomi Band Pro ở gần..."
        appendDiag("→ Quét quảng bá BLE FE95 ở gần...")
        central.scanForPeripherals(withServices: [fe95], options: nil)
    }

    private func attachAndConnect(_ target: CBPeripheral) {
        central.stopScan()
        self.peripheral = target
        self.connectedBandName = target.name ?? "Xiaomi Smart Band Pro"
        target.delegate = self
        central.connect(target, options: nil)
    }

    private func resetSessionState(message: String) {
        rpkUploadTask?.cancel()
        rpkHandshakeWatchdogTask?.cancel()
        hybridFallbackTask?.cancel()
        autoReauthTask?.cancel()
        autoReauthTask = nil
        phase = .disconnected
        statusMessage = message
        sessionKeys = nil
        bandAppReady = false
        corruptedDecryptStreak = 0
        writeSlices.removeAll()
        recentOutboundDataFrames.removeAll()
        pendingSceneEnvelopes.removeAll()
    }

    private func enqueueFrame(_ frame: XiaomiWireProtocol.V2Frame) {
        guard let p = peripheral, let tx = txWriteChar else { return }
        if frame.type == .data {
            recentOutboundDataFrames.append((frame.sequence, frame))
            if recentOutboundDataFrames.count > 48 {
                recentOutboundDataFrames.removeFirst(recentOutboundDataFrames.count - 48)
            }
        }
        let encoded = frame.encode()
        let mtu = min(244, max(20, p.maximumWriteValueLength(for: .withoutResponse)))
        var offset = 0
        while offset < encoded.count {
            let end = min(encoded.count, offset + mtu)
            writeSlices.append(encoded.subdata(in: offset..<end))
            offset = end
        }
        drainWriteSlices(peripheral: p, characteristic: tx)
    }

    private func drainWriteSlices(peripheral: CBPeripheral, characteristic: CBCharacteristic) {
        while !writeSlices.isEmpty && peripheral.canSendWriteWithoutResponse {
            let next = writeSlices.removeFirst()
            peripheral.writeValue(next, for: characteristic, type: .withoutResponse)
        }
    }

    private func nextSequence() -> UInt8 {
        let s = txSeq
        txSeq &+= 1
        return s
    }

    private func sendPlaintextAuthCommand(_ cmdBytes: Data) {
        var dataPayload = Data(capacity: 2 + cmdBytes.count)
        dataPayload.append(0x01) // Channel 1: Protobuf
        dataPayload.append(0x01) // Opcode 1: Plaintext
        dataPayload.append(cmdBytes)
        enqueueFrame(XiaomiWireProtocol.V2Frame(type: .data, sequence: nextSequence(), payload: dataPayload))
    }

    private func sendEncryptedCommand(_ cmdBytes: Data) {
        guard let keys = sessionKeys else { return }
        let encrypted = XiaomiCrypto.aes128CtrTransform(key: keys.encKey, payload: cmdBytes)
        var dataPayload = Data(capacity: 2 + encrypted.count)
        dataPayload.append(0x01) // Channel 1: Protobuf
        dataPayload.append(0x02) // Opcode 2: Encrypted
        dataPayload.append(encrypted)
        enqueueFrame(XiaomiWireProtocol.V2Frame(type: .data, sequence: nextSequence(), payload: dataPayload))
    }

    private func sendChannel2UploadPart(_ partPayload: Data) {
        var dataPayload = Data(capacity: 2 + partPayload.count)
        dataPayload.append(0x02) // Channel 2: Bulk Data
        dataPayload.append(0x01) // Opcode 1: Plaintext
        dataPayload.append(partPayload)
        enqueueFrame(XiaomiWireProtocol.V2Frame(type: .data, sequence: nextSequence(), payload: dataPayload))
    }

    private func sendInterconnectJSON(_ obj: [String: Any]) {
        guard !rpkFingerprint.isEmpty,
              let cmd = try? XiaomiWireProtocol.buildInterconnectMessage(
                packageName: XiaomiWireProtocol.targetRpkPackage,
                fingerprint: rpkFingerprint,
                jsonObject: obj
              ) else {
            return
        }
        sendEncryptedCommand(cmd)
    }

    // MARK: - Incoming V2 Frame & Command Handler

    private func handleIncomingFrame(_ frame: XiaomiWireProtocol.V2Frame) {
        switch frame.type {
        case .sessionConfig:
            if sessionKeys != nil {
                // Unsolicited SessionConfig means Mi Fitness just reset the shared 005E/005F session!
                scheduleSelfHealingReauth(reason: "Phát hiện Mi Fitness làm mới SessionConfig")
                return
            }
            phase = .handshaking
            appendDiag("← SessionConfig OK • Bắt đầu miwear-auth 1/26")
            var rng = [UInt8](repeating: 0, count: 16)
            for i in 0..<16 { rng[i] = UInt8.random(in: 0...255) }
            phoneNonce = Data(rng)
            sendPlaintextAuthCommand(XiaomiWireProtocol.buildAppVerify(phoneNonce: phoneNonce))

        case .ack:
            lastAckedSeq = frame.sequence

        case .nack:
            if let idx = recentOutboundDataFrames.firstIndex(where: { $0.seq == frame.sequence }) {
                let toReplay = recentOutboundDataFrames[idx...].map(\.frame)
                for f in toReplay {
                    if let p = peripheral, let tx = txWriteChar {
                        let encoded = f.encode()
                        let mtu = min(244, max(20, p.maximumWriteValueLength(for: .withoutResponse)))
                        var offset = 0
                        while offset < encoded.count {
                            let end = min(encoded.count, offset + mtu)
                            writeSlices.append(encoded.subdata(in: offset..<end))
                            offset = end
                        }
                        drainWriteSlices(peripheral: p, characteristic: tx)
                    }
                }
            }

        case .data:
            enqueueFrame(.ack(sequence: frame.sequence))
            guard frame.payload.count >= 2 else { return }
            let channel = frame.payload[frame.payload.startIndex]
            let opcode = frame.payload[frame.payload.startIndex + 1]
            let body = frame.payload.subdata(in: (frame.payload.startIndex + 2)..<frame.payload.endIndex)

            if channel == 1 {
                if opcode == 1 {
                    handlePlaintextCommand(body)
                } else if opcode == 2, let keys = sessionKeys {
                    let plain = XiaomiCrypto.aes128CtrTransform(key: keys.decKey, payload: body)
                    handleDecryptedCommand(plain)
                }
            }
        }
    }

    private func handlePlaintextCommand(_ cmdBytes: Data) {
        let fields = XiaomiWireProtocol.ProtoReader.parse(cmdBytes)
        let cType = fields.first(where: { $0.number == 1 })?.varint ?? 0
        let sub = fields.first(where: { $0.number == 2 })?.varint ?? 0

        if cType == 1 && sub == 26 {
            guard phase == .handshaking, !phoneNonce.isEmpty else {
                // Ignore foreign 1/26 DeviceVerify intended for Mi Fitness background sync
                scheduleSelfHealingReauth(reason: "Mi Fitness vừa gửi 1/26 chạy ngầm")
                return
            }
            guard let dv = XiaomiWireProtocol.parseDeviceVerify(cmdBytes),
                  !candidateAuthKeys.isEmpty || authKeyData != nil else {
                phase = .error
                statusMessage = "Vòng đeo chưa ghép đôi với Mi Fitness (status 4)"
                appendDiag("✕ Lỗi 1/26: Thiết bị chưa ghép đôi Mi Fitness")
                return
            }

            let pool: [(hex: String, data: Data)] = candidateAuthKeys.isEmpty
                ? [("", authKeyData!)]
                : candidateAuthKeys

            var matchedKeys: XiaomiCrypto.SessionKeys?
            var matchedHex: String?
            for candidate in pool {
                let derived = XiaomiCrypto.deriveSessionKeys(
                    authKey: candidate.data,
                    phoneNonce: phoneNonce,
                    bandNonce: dv.bandNonce
                )
                let expectedHmac = XiaomiCrypto.hmacSHA256(
                    key: derived.decKey,
                    message: dv.bandNonce + phoneNonce
                )
                if expectedHmac == dv.hmac {
                    matchedKeys = derived
                    matchedHex = candidate.hex
                    self.authKeyData = candidate.data
                    break
                }
            }

            guard let keys = matchedKeys else {
                // Might be a foreign nonce collision from Mi Fitness background task -> retry cleanly!
                appendDiag("! HMAC không khớp (có thể va chạm phiên Mi Fitness ngầm) — thử kết nối lại")
                scheduleSelfHealingReauth(reason: "Va chạm nonce xác thực ngầm")
                return
            }
            self.sessionKeys = keys
            if let hex = matchedHex, !hex.isEmpty {
                onAuthenticatedKeyHex?(hex)
            }

            let appHmac = XiaomiCrypto.hmacSHA256(
                key: keys.encKey,
                message: phoneNonce + dv.bandNonce
            )
            let nonce12 = keys.encNoncePrefix + Data(repeating: 0, count: 8)
            let cdPlain = XiaomiWireProtocol.buildCompanionDevicePlaintext(phoneModel: "iPhone", region: "VN")
            let cdEnc = XiaomiCrypto.aes128CcmEncrypt(key: keys.encKey, nonce12: nonce12, plaintext: cdPlain)
            appendDiag("← 1/26 Khớp khóa HMAC • Gửi xác nhận 1/27 (iOS)")
            sendPlaintextAuthCommand(XiaomiWireProtocol.buildAppConfirm(appHmac: appHmac, encryptedCompanionDevice: cdEnc))

        } else if cType == 1 && sub == 27 {
            if let errStatus = XiaomiWireProtocol.parseAuthConfirmStatus(cmdBytes), errStatus != 0 {
                appendDiag("✕ 1/27 bị từ chối (status=\(errStatus))")
                scheduleSelfHealingReauth(reason: "1/27 trả về status \(errStatus)")
                return
            }
            guard sessionKeys != nil else { return }

            corruptedDecryptStreak = 0
            phase = isActivelyNavigating ? .streamingMap : .ready
            updateActiveEngineBadge()
            statusMessage = isActivelyNavigating
                ? "Đã khôi phục kênh mã hóa & tiếp tục dẫn đường trên \(connectedBandName)!"
                : "Đã kết nối mã hóa với \(connectedBandName) — Bấm 'Rung & Hiện Thử' để kiểm tra ngay!"
            appendDiag("✓ 1/27 Xác thực BLE V2 hoàn tất! Bật tự sáng màn hình 7/7 & truy vấn 2/2, 2/1, 20/0")

            sendEncryptedCommand(XiaomiWireProtocol.buildSetNotificationWakeScreen(enabled: true))
            sendEncryptedCommand(XiaomiWireProtocol.buildSimpleCommand(type: 2, subtype: 2))
            sendEncryptedCommand(XiaomiWireProtocol.buildSimpleCommand(type: 2, subtype: 1))
            sendEncryptedCommand(XiaomiWireProtocol.buildSimpleCommand(type: 20, subtype: 0))

            if isActivelyNavigating, let hud = cachedHudForReplay, shouldUseNativeHud {
                pushNativeHudCard(title: hud.title, subTitle: hud.subTitle, body: hud.body, urgentSound: false)
            }
        }
    }

    private func handleDecryptedCommand(_ cmdBytes: Data) {
        let fields = XiaomiWireProtocol.ProtoReader.parse(cmdBytes)
        let cType = fields.first(where: { $0.number == 1 })?.varint ?? 0
        let sub = fields.first(where: { $0.number == 2 })?.varint ?? 0

        // Detect session key desynchronization (e.g. Mi Fitness hijacked 005E/005F in background -> cType == 0)
        guard cType >= 1 && cType <= 30 && sub <= 160 else {
            corruptedDecryptStreak += 1
            if corruptedDecryptStreak >= 2 {
                corruptedDecryptStreak = 0
                scheduleSelfHealingReauth(reason: "Khóa giải mã bị Mi Fitness chạy ngầm ghi đè")
            }
            return
        }
        corruptedDecryptStreak = 0
        miFitnessBackgroundWarning = false

        switch (cType, sub) {
        case (2, 1):
            if let sys = fields.first(where: { $0.number == 4 })?.bytes,
               let pwr = XiaomiWireProtocol.ProtoReader.parse(sys).first(where: { $0.number == 2 })?.bytes,
               let bat = XiaomiWireProtocol.ProtoReader.parse(pwr).first(where: { $0.number == 1 })?.bytes,
               let lvl = XiaomiWireProtocol.ProtoReader.parse(bat).first(where: { $0.number == 1 })?.varint {
                self.batteryPercent = Int(lvl)
                appendDiag("← 2/1 Pin vòng đeo: \(lvl)%")
            }

        case (2, 2):
            if let meta = XiaomiWireProtocol.parseDeviceInfo(cmdBytes) {
                self.firmwareVersion = meta.firmware
                self.deviceModelCode = meta.model
                if !meta.model.isEmpty && connectedBandName.isEmpty {
                    self.connectedBandName = meta.model
                }
                appendDiag("← 2/2 Model: \(meta.model) • FW: \(meta.firmware)")
            }

        case (7, 7):
            appendDiag("← 7/7 Đã bật tự sáng màn hình Band khi có thẻ dẫn đường")

        case (20, 0):
            let apps = XiaomiWireProtocol.parseRpkList(cmdBytes)
            let names = apps.map { "\($0.packageName)(v\($0.versionCode))" }.joined(separator: ", ")
            appendDiag("← 20/0 Danh sách RPK: \(apps.count) app\(names.isEmpty ? "" : " [\(names)]")")

            if let ourApp = apps.first(where: { $0.packageName == XiaomiWireProtocol.targetRpkPackage }) {
                self.rpkFingerprint = ourApp.fingerprint
                self.isRpkInstalled = true
                self.installedRpkVersion = ourApp.versionCode
                self.rpkGlobalFallbackActive = false

                let online = XiaomiWireProtocol.buildPhoneAppStatus(
                    packageName: ourApp.packageName,
                    fingerprint: ourApp.fingerprint,
                    connected: true
                )
                sendEncryptedCommand(online)

                if phase == .installingRpk || awaitingPostInstallLaunch {
                    awaitingPostInstallLaunch = false
                    rpkUploadTask?.cancel()
                    rpkHandshakeWatchdogTask?.cancel()
                    self.rpkInstallProgress = 1.0
                    self.phase = isActivelyNavigating ? .streamingMap : .ready
                    self.statusMessage = "✅ Đã cài ProBand Map v2.5 vào đồng hồ! Hãy vuốt menu ứng dụng trên Band 9 Pro mở 'ProBand Map' để xem Bản đồ 60Hz."
                    launchMapAppOnWrist()
                } else if isActivelyNavigating && currentSettings.bandDisplayMode != .nativeGlobalHudOnly && currentSettings.bandDisplayMode != .iosAncsUniversal {
                    launchMapAppOnWrist()
                }
            } else {
                self.isRpkInstalled = false
                self.installedRpkVersion = 0
            }

        case (20, 1):
            rpkHandshakeWatchdogTask?.cancel()
            if let reply = XiaomiWireProtocol.parseRpkInstallPrepareReply(cmdBytes) {
                if let sl = reply.expectedSliceLength, sl >= 256 {
                    self.negotiatedSliceLength = min(sl, 2048)
                }
                appendDiag("← 20/1 Chuẩn bị RPK status=\(reply.status), slice=\(negotiatedSliceLength)")
                if reply.status == 0, let rpkData = pendingRpkData, let md5 = pendingRpkMd5 {
                    let req = XiaomiWireProtocol.buildRpkDataUploadRequest(md5: md5, rpkByteSize: UInt32(rpkData.count))
                    sendEncryptedCommand(req)
                } else {
                    rpkGlobalFallbackActive = true
                    phase = .ready
                    rpkInstallProgress = 0
                    updateActiveEngineBadge()
                    statusMessage = "Band từ chối chuẩn bị RPK (mã \(reply.status)) — Đã tự bật HUD Tiếng Việt trực tiếp!"
                }
            }

        case (22, 0):
            rpkHandshakeWatchdogTask?.cancel()
            guard let rpkData = pendingRpkData, let md5 = pendingRpkMd5 else { return }
            var chunkSize = min(negotiatedSliceLength, 2048)
            if let upBytes = fields.first(where: { $0.number == 24 })?.bytes,
               let ackBytes = XiaomiWireProtocol.ProtoReader.parse(upBytes).first(where: { $0.number == 2 })?.bytes {
                let ackFields = XiaomiWireProtocol.ProtoReader.parse(ackBytes)
                let errno = Int(ackFields.first(where: { $0.number == 2 })?.varint ?? 0)
                let bandChunk = ackFields.first(where: { $0.number == 5 })?.varint
                appendDiag("← 22/0 MassUpload errno=\(errno), sliceLen=\(bandChunk ?? UInt64(chunkSize))")

                if errno == 2 {
                    statusMessage = "Gói ProBand Map 2.5 đã có sẵn trên Band — đang xác nhận..."
                    sendEncryptedCommand(XiaomiWireProtocol.buildSimpleCommand(type: 20, subtype: 0))
                    return
                } else if errno != 0 {
                    if errno == 6 || errno == 255 {
                        rpkGlobalFallbackActive = true
                    }
                    phase = .ready
                    rpkInstallProgress = 0
                    updateActiveEngineBadge()
                    statusMessage = describeMassUploadError(errno)
                    return
                }
                if let bc = bandChunk, bc >= 256 {
                    // Cap at 2048B so BLE RX buffer on Band 9 Pro never resets mid-stream
                    chunkSize = min(Int(bc), 2048)
                }
            }
            self.uploadParts = XiaomiWireProtocol.buildChannel2UploadParts(
                rpkData: rpkData,
                md5: md5,
                chunkSize: chunkSize
            )
            appendDiag("→ Truyền ổn định \(uploadParts.count) mảnh Channel-2 (slice <= \(chunkSize - 6)B)")
            startPacedChannel2UploadTask()

        case (20, 2):
            rpkUploadTask?.cancel()
            let resultCode = XiaomiWireProtocol.parseRpkInstallResult(cmdBytes) ?? 0
            appendDiag("← 20/2 Kết quả cài RPK từ Band: code=\(resultCode)")
            if resultCode == 0 {
                rpkInstallProgress = 0.98
                statusMessage = "Band 9 Pro báo cài RPK v2.5 thành công — đang mở kết nối..."
                sendEncryptedCommand(XiaomiWireProtocol.buildSimpleCommand(type: 20, subtype: 0))
            } else {
                awaitingPostInstallLaunch = false
                rpkGlobalFallbackActive = true
                phase = .ready
                rpkInstallProgress = 0
                updateActiveEngineBadge()
                statusMessage = "Band trả về mã 20/2=\(resultCode) — Đã tự bật HUD Dẫn Đường Tiếng Việt trực tiếp!"
            }

        case (20, 6), (20, 9):
            guard let evt = XiaomiWireProtocol.parseIncomingRpkEvent(cmdBytes),
                  evt.packageName == XiaomiWireProtocol.targetRpkPackage else { return }
            if !evt.fingerprint.isEmpty {
                self.rpkFingerprint = evt.fingerprint
            }
            if evt.subtype == 6 {
                appendDiag("← 20/6 ProBand Map trên đồng hồ vừa gọi getReadyState()!")
                let reply = XiaomiWireProtocol.buildPhoneAppStatus(
                    packageName: evt.packageName,
                    fingerprint: self.rpkFingerprint,
                    connected: true
                )
                sendEncryptedCommand(reply)
                handleRpkBecameReadyOnWrist()
            } else if evt.subtype == 9,
                      let raw = evt.payload,
                      let json = (try? JSONSerialization.jsonObject(with: raw)) as? [String: Any],
                      let topic = json["t"] as? String {
                handleAppMessageFromBand(topic: topic, json: json)
            }

        case (7, 16):
            appendDiag("← 7/16 Band nhận thông báo HUD 7/0 thành công (hỏi icon ứng dụng)")

        default:
            appendDiag("← Lệnh \(cType)/\(sub) (\(cmdBytes.count)B)")
        }
    }

    private func describeMassUploadError(_ errno: Int) -> String {
        switch errno {
        case 1: return "Vòng đeo đang bận xử lý tác vụ khác (errno 1) — vui lòng thử lại sau vài giây."
        case 3: return "Bộ nhớ ứng dụng trên Band đã đầy (errno 3)."
        case 4: return "Pin Band đang quá yếu để cài ứng dụng (errno 4)."
        case 5: return "Phiên bản RPK trên Band đã mới nhất (errno 5)."
        default: return "Không thể truyền RPK (errno \(errno)) — Đã tự bật HUD Dẫn Đường Tiếng Việt trực tiếp!"
        }
    }

    private func startPacedChannel2UploadTask() {
        rpkUploadTask?.cancel()
        let parts = self.uploadParts
        guard !parts.isEmpty else { return }

        rpkUploadTask = Task { @MainActor [weak self] in
            guard let self else { return }
            var index = 0
            let batchSize = 2

            while index < parts.count && !Task.isCancelled && self.phase == .installingRpk {
                var waitGuard = 0
                while self.writeSlices.count > 28 && waitGuard < 25 && !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 20_000_000)
                    waitGuard += 1
                }

                var sentInBatch = 0
                while index < parts.count && sentInBatch < batchSize {
                    self.sendChannel2UploadPart(parts[index])
                    index += 1
                    sentInBatch += 1
                }

                self.rpkInstallProgress = min(0.95, max(0.05, Double(index) / Double(parts.count) * 0.95))
                self.statusMessage = "Đang đẩy ProBand Map 2.5 lên Band 9 Pro (\(Int(self.rpkInstallProgress * 100))%)..."
                try? await Task.sleep(nanoseconds: 38_000_000)
            }

            guard !Task.isCancelled, self.phase == .installingRpk else { return }
            self.appendDiag("✓ Đã gửi đủ \(parts.count)/\(parts.count) mảnh Channel-2 • Chờ kết quả 20/2...")
            self.statusMessage = "Đã truyền 100% gói RPK 2.5 — đang chờ Band 9 Pro xác nhận..."

            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard !Task.isCancelled, self.phase == .installingRpk else { return }
            self.sendEncryptedCommand(XiaomiWireProtocol.buildSimpleCommand(type: 20, subtype: 0))

            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled, self.phase == .installingRpk else { return }
            self.sendEncryptedCommand(XiaomiWireProtocol.buildSimpleCommand(type: 20, subtype: 0))
        }
    }

    private func handleRpkBecameReadyOnWrist() {
        let wasReady = self.bandAppReady
        self.bandAppReady = true
        self.rpkGlobalFallbackActive = false
        hybridFallbackTask?.cancel()
        updateActiveEngineBadge()
        statusMessage = "🟢 Đã thông kênh Bản đồ 60Hz với ProBand Map trên màn hình Band 9 Pro!"

        if currentSettings.bandDisplayMode != .nativeGlobalHudOnly && currentSettings.bandDisplayMode != .iosAncsUniversal {
            onDismissIosAncsHudCard?()
            sendEncryptedCommand(XiaomiWireProtocol.buildDismissNavigationNotification())

            if !wasReady || isActivelyNavigating {
                if let cachedScene = cachedSceneForReplay {
                    appendDiag("→ Truyền ngay Bản đồ True-Black \(cachedScene.scene.sceneId) sang màn hình Band 9 Pro")
                    enqueueSceneChunksForRpk(
                        cachedScene.scene,
                        initialDx: cachedScene.dx,
                        initialDy: cachedScene.dy,
                        initialHeading: cachedScene.heading
                    )
                }
                if let cachedPose = cachedPoseForReplay {
                    sendInterconnectJSON(cachedPose)
                }
            }
        }
    }

    private func handleAppMessageFromBand(topic: String, json: [String: Any]) {
        switch topic {
        case "hello":
            let model = (json["model"] as? String) ?? ""
            appendDiag("← 20/9 RPK hello từ cổ tay (\(model)) — Kênh Bản đồ 60Hz SẴN SÀNG!")
            // Confirm 20/7 connected again + send welcome
            if !rpkFingerprint.isEmpty {
                sendEncryptedCommand(
                    XiaomiWireProtocol.buildPhoneAppStatus(
                        packageName: XiaomiWireProtocol.targetRpkPackage,
                        fingerprint: rpkFingerprint,
                        connected: true
                    )
                )
            }
            sendInterconnectJSON([
                "t": "welcome",
                "v": 5,
                "cfg": currentSettings.toWireDict()
            ])
            handleRpkBecameReadyOnWrist()

        case "pong":
            appendDiag("← 20/9 RPK pong — Bản đồ 2 chiều trên cổ tay phản hồi hoàn hảo!")
            statusMessage = "🟢 Kênh Bản đồ 60Hz hai chiều trên cổ tay đã thông suốt!"

        case "scene.ok":
            if let sid = json["sid"] as? String {
                appendDiag("← 20/9 Band 9 Pro đã hiển thị khung bản đồ \(sid)")
                onSceneConfirmed?(sid)
            }

        case "scene.err":
            let code = (json["code"] as? String) ?? "unknown"
            appendDiag("! 20/9 Lỗi khung bản đồ trên Band: \(code)")

        case "cmd.zoom":
            if let z = json["z"] as? Int {
                onBandZoomCommand?(z)
            }

        case "cmd.pin_camera":
            appendDiag("← 20/9 Người dùng bấm +CAM ghim Phạt nguội từ cổ tay")
            onBandPinCameraCommand?()

        case "cmd.sync_settings":
            if let cfg = json["cfg"] as? [String: Any] {
                var updated = currentSettings
                if let v = cfg["masterVibrate"] as? Bool { updated.masterVibrate = v }
                if let v = cfg["vibrateCamera"] as? Bool { updated.vibrateCamera = v }
                if let v = cfg["vibrateTrafficLight"] as? Bool { updated.vibrateTrafficLight = v }
                if let v = cfg["ecoDimmer"] as? Bool { updated.ecoDimmer = v }
                currentSettings = updated
                onBandSettingsChanged?(updated)
            }

        default:
            break
        }
    }
}

// MARK: - CBCentralManagerDelegate & CBPeripheralDelegate

extension CoreBluetoothBandSession: CBCentralManagerDelegate, CBPeripheralDelegate {
    nonisolated public func centralManagerDidUpdateState(_ central: CBCentralManager) {
        Task { @MainActor in
            if central.state == .poweredOn && self.phase == .searching {
                self.acquireBondedBandPro()
            } else if central.state == .unauthorized {
                self.phase = .error
                self.statusMessage = "Vui lòng cấp quyền Bluetooth cho ProBandNav trong Cài đặt iPhone"
            }
        }
    }

    nonisolated public func centralManager(
        _ central: CBCentralManager,
        didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        Task { @MainActor in
            self.appendDiag("✓ Quét thấy quảng bá FE95: \(peripheral.name ?? "Band Pro") (RSSI \(RSSI))")
            self.attachAndConnect(peripheral)
        }
    }

    nonisolated public func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        Task { @MainActor in
            self.statusMessage = "Đã mở kênh BLE — đang tìm dịch vụ FE95..."
            self.appendDiag("✓ Đã kết nối GATT tới \(peripheral.name ?? "Band Pro")")
            peripheral.discoverServices([CBUUID(string: "FE95")])
        }
    }

    nonisolated public func centralManager(
        _ central: CBCentralManager,
        didDisconnectPeripheral peripheral: CBPeripheral,
        error: Error?
    ) {
        Task { @MainActor in
            if self.phase != .disconnected {
                self.appendDiag("! Vòng đeo đã ngắt kết nối Bluetooth")
                self.resetSessionState(message: "Vòng đeo đã ngắt kết nối Bluetooth")
            }
        }
    }

    nonisolated public func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        Task { @MainActor in
            guard let service = peripheral.services?.first(where: { $0.uuid == CBUUID(string: "FE95") }) else {
                self.phase = .error
                self.statusMessage = "Thiết bị không hỗ trợ dịch vụ Xiaomi Vela FE95"
                self.appendDiag("✕ Không tìm thấy dịch vụ FE95")
                return
            }
            peripheral.discoverCharacteristics(
                [CBUUID(string: "005E"), CBUUID(string: "005F")],
                for: service
            )
        }
    }

    nonisolated public func peripheral(
        _ peripheral: CBPeripheral,
        didDiscoverCharacteristicsFor service: CBService,
        error: Error?
    ) {
        Task { @MainActor in
            for ch in service.characteristics ?? [] {
                if ch.uuid == CBUUID(string: "005E") {
                    self.rxNotifyChar = ch
                    peripheral.setNotifyValue(true, for: ch)
                } else if ch.uuid == CBUUID(string: "005F") {
                    self.txWriteChar = ch
                }
            }
            guard self.rxNotifyChar != nil, self.txWriteChar != nil else {
                self.phase = .error
                self.statusMessage = "Không tìm thấy kênh BLE V2 (005E/005F) — hãy đóng hẳn Mi Fitness"
                self.appendDiag("✕ Thiếu đặc tính 005E/005F — Mi Fitness có thể đang chiếm kênh")
                return
            }
        }
    }

    nonisolated public func peripheral(
        _ peripheral: CBPeripheral,
        didUpdateNotificationStateFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        Task { @MainActor in
            if characteristic.uuid == CBUUID(string: "005E") && characteristic.isNotifying {
                self.appendDiag("→ Đã mở kênh 005E/005F • Gửi SessionConfig V2")
                self.enqueueFrame(.sessionConfigStart())
            }
        }
    }

    nonisolated public func peripheral(
        _ peripheral: CBPeripheral,
        didUpdateValueFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        guard let value = characteristic.value else { return }
        Task { @MainActor in
            let frames = self.reassembler.push(value)
            for frame in frames {
                self.handleIncomingFrame(frame)
            }
        }
    }

    nonisolated public func peripheralIsReady(toSendWriteWithoutResponse peripheral: CBPeripheral) {
        Task { @MainActor in
            if let tx = self.txWriteChar {
                self.drainWriteSlices(peripheral: peripheral, characteristic: tx)
            }
        }
    }
}
#endif
