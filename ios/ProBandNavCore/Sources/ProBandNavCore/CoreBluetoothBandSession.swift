#if canImport(CoreBluetooth)
import Foundation
import CoreBluetooth

/// Manages the direct iPhone CoreBluetooth BLE V2 (`FE95` -> `005E` RX / `005F` TX) connection
/// to Xiaomi Smart Band 9 Pro / 10 Pro / 11 Pro, including:
/// 1. Zero-re-pairing pickup via `retrieveConnectedPeripherals(withServices: [FE95])`
/// 2. `miwear-auth` encrypted session handshake (`device_type = iOS`)
/// 3. One-tap over-the-air installation & launch of `com.probandnav.map.rpk`
/// 4. Priority-scheduled streaming of sub-100ms `pose` updates ahead of `480x480` Dark Mini-Map PNG chunks
/// 5. Clean disconnect so official Mi Fitness immediately resumes normal health sync
@MainActor
public final class CoreBluetoothBandSession: NSObject, ObservableObject {

    public enum ConnectionPhase: String, Sendable {
        case disconnected = "Chưa kết nối"
        case searching = "Đang tìm Xiaomi Band Pro..."
        case handshaking = "Đang xác thực khóa bảo mật..."
        case ready = "Đã kết nối Band Pro"
        case installingRpk = "Đang cài ProBand Map lên vòng đeo..."
        case streamingMap = "Đang truyền Bản đồ 60Hz"
        case error = "Lỗi kết nối"
    }

    @Published public private(set) var phase: ConnectionPhase = .disconnected
    @Published public private(set) var statusMessage: String = "Đóng Mi Fitness ở đa nhiệm trước khi bấm Kết nối"
    @Published public private(set) var connectedBandName: String = ""
    @Published public private(set) var firmwareVersion: String = ""
    @Published public private(set) var batteryPercent: Int? = nil
    @Published public private(set) var isRpkInstalled: Bool = false
    @Published public private(set) var installedRpkVersion: UInt32 = 0
    @Published public private(set) var rpkInstallProgress: Double = 0.0
    @Published public private(set) var bandAppReady: Bool = false

    public var currentSettings = RiderSmartSettings()
    public var onBandZoomCommand: ((Int) -> Void)?
    public var onBandPinCameraCommand: (() -> Void)?
    public var onBandSettingsChanged: ((RiderSmartSettings) -> Void)?
    public var onSceneConfirmed: ((String) -> Void)?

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
    private let reassembler = XiaomiWireProtocol.FrameReassembler()

    // Outbound BLE write queue (respects maximumWriteValueLength & canSendWriteWithoutResponse)
    private var writeSlices: [Data] = []
    private var rpkFingerprint = Data()

    // Pending RPK upload state
    private var pendingRpkData: Data?
    private var pendingRpkMd5: Data?
    private var uploadParts: [Data] = []
    private var nextUploadPartIndex = 0

    // Map scene chunk queue (yields priority to real-time pose packets)
    private var pendingSceneEnvelopes: [[String: Any]] = []
    private var msgCounter: Int = 1

    public override init() {
        super.init()
        self.central = CBCentralManager(delegate: nil, queue: .main)
        self.central.delegate = self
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
            return
        }
        self.authKeyData = first.data
        self.candidateAuthKeys = parsed
        self.sessionKeys = nil
        self.txSeq = 0
        self.bandAppReady = false
        self.phase = .searching
        self.statusMessage = "Đang lấy kết nối BLE FE95 từ hệ thống iOS..."

        if central.state == .poweredOn {
            acquireBondedBandPro()
        }
    }

    /// Cleanly releases `005E` subscription and BLE link so official Mi Fitness can sync immediately.
    public func disconnectCleanly() {
        if bandAppReady, !rpkFingerprint.isEmpty {
            sendStopNavigation()
            let bye = XiaomiWireProtocol.buildPhoneAppStatus(
                packageName: XiaomiWireProtocol.targetRpkPackage,
                fingerprint: rpkFingerprint,
                connected: false
            )
            sendEncryptedCommand(bye)
        }
        if let p = peripheral, let rx = rxNotifyChar {
            p.setNotifyValue(false, for: rx)
        }
        if let p = peripheral {
            central.cancelPeripheralConnection(p)
        }
        resetSessionState(message: "Đã ngắt kết nối sạch — Mi Fitness có thể đồng bộ lại bình thường")
    }

    // MARK: - One-Tap RPK Installation over BLE V2

    public func installBundledRpk(_ rpkData: Data, versionCode: UInt32 = 2) {
        guard sessionKeys != nil else {
            statusMessage = "Cần kết nối vòng đeo trước khi cài đặt ứng dụng"
            return
        }
        self.pendingRpkData = rpkData
        self.pendingRpkMd5 = XiaomiCrypto.md5(rpkData)
        self.rpkInstallProgress = 0.02
        self.phase = .installingRpk
        self.statusMessage = "Đang yêu cầu Band Pro cấp phát bộ nhớ cho ProBand Map 2.0..."

        let prep = XiaomiWireProtocol.buildRpkInstallPrepare(
            packageName: XiaomiWireProtocol.targetRpkPackage,
            versionCode: versionCode,
            rpkByteSize: UInt32(rpkData.count)
        )
        sendEncryptedCommand(prep)
    }

    public func launchMapAppOnWrist() {
        guard !rpkFingerprint.isEmpty else {
            sendEncryptedCommand(XiaomiWireProtocol.buildSimpleCommand(type: 20, subtype: 0))
            return
        }
        let launch = XiaomiWireProtocol.buildRpkLaunch(
            packageName: XiaomiWireProtocol.targetRpkPackage,
            fingerprint: rpkFingerprint
        )
        sendEncryptedCommand(launch)
    }

    public func syncRiderSettings(_ settings: RiderSmartSettings) {
        self.currentSettings = settings
        guard sessionKeys != nil, !rpkFingerprint.isEmpty else { return }
        sendInterconnectJSON([
            "t": "settings",
            "cfg": settings.toWireDict()
        ])
    }

    public func sendRerouteAlert() {
        guard sessionKeys != nil, !rpkFingerprint.isEmpty else { return }
        sendInterconnectJSON(["t": "reroute"])
    }

    // MARK: - High-Priority Pose & Background Scene Streaming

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
        guard sessionKeys != nil, !rpkFingerprint.isEmpty else { return }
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
        // Pose packets jump directly onto the wire ahead of remaining background scene chunks
        sendInterconnectJSON(payload)
        pumpNextSceneEnvelopeBatch(maxCount: 2)
    }

    public func streamRenderedScene(
        _ scene: DarkMiniMapEncoder.RenderedScene,
        initialDx: Double = 0,
        initialDy: Double = 0,
        initialHeading: Double = 0
    ) {
        guard sessionKeys != nil, !rpkFingerprint.isEmpty else { return }
        pendingSceneEnvelopes.removeAll()
        phase = .streamingMap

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

        // 540 raw bytes -> 720 Base64 chars -> well below 1,024-byte Vela interconnect envelope ceiling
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
        pendingSceneEnvelopes.removeAll()
        sendInterconnectJSON(["t": "nav.stop"])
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
                try? await Task.sleep(nanoseconds: 35_000_000) // 35ms pacing window
                self?.pumpNextSceneEnvelopeBatch(maxCount: 4)
            }
        }
    }

    // MARK: - Internal BLE Discovery & Framing

    private func acquireBondedBandPro() {
        let fe95 = CBUUID(string: "FE95")
        let sysServices = [fe95, CBUUID(string: "180A"), CBUUID(string: "180F")]
        let connected = central.retrieveConnectedPeripherals(withServices: sysServices)

        // Prefer Pro models first if multiple wearables are bonded to the iPhone
        if let chosen = connected.sorted(by: {
            ($0.name?.lowercased().contains("pro") ?? false) && !($1.name?.lowercased().contains("pro") ?? false)
        }).first {
            attachAndConnect(chosen)
            return
        }

        // Fallback: active BLE scan for FE95 advertisements
        statusMessage = "Đang quét sóng BLE Xiaomi Band Pro ở gần..."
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
        phase = .disconnected
        statusMessage = message
        sessionKeys = nil
        bandAppReady = false
        writeSlices.removeAll()
        pendingSceneEnvelopes.removeAll()
    }

    private func enqueueFrame(_ frame: XiaomiWireProtocol.V2Frame) {
        guard let p = peripheral, let tx = txWriteChar else { return }
        let encoded = frame.encode()
        let mtu = max(20, p.maximumWriteValueLength(for: .withoutResponse))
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
            // SessionConfig ACK received -> start miwear-auth step 1 (Command 1/26)
            phase = .handshaking
            var rng = [UInt8](repeating: 0, count: 16)
            for i in 0..<16 { rng[i] = UInt8.random(in: 0...255) }
            phoneNonce = Data(rng)
            sendPlaintextAuthCommand(XiaomiWireProtocol.buildAppVerify(phoneNonce: phoneNonce))

        case .ack:
            // Pump next RPK upload chunk if an installation is in progress
            if phase == .installingRpk && nextUploadPartIndex < uploadParts.count {
                sendNextRpkUploadWindow()
            }

        case .nack:
            break

        case .data:
            // Always ACK every incoming DATA frame immediately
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
            guard let dv = XiaomiWireProtocol.parseDeviceVerify(cmdBytes),
                  !candidateAuthKeys.isEmpty || authKeyData != nil else {
                phase = .error
                statusMessage = "Vòng đeo chưa ghép đôi với Mi Fitness (status 4)"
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
                phase = .error
                statusMessage = "AuthKey không khớp với vòng đeo đang đeo — hãy mở Mi Fitness đồng bộ 1 lần rồi bấm Lấy khóa lại"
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
            sendPlaintextAuthCommand(XiaomiWireProtocol.buildAppConfirm(appHmac: appHmac, encryptedCompanionDevice: cdEnc))
        } else if cType == 1 && sub == 27 {
            // Login confirmed! Query DeviceInfo (2/2), Battery (2/1), and RPK List (20/0)
            phase = .ready
            statusMessage = "Đã xác thực thành công với \(connectedBandName)"
            sendEncryptedCommand(XiaomiWireProtocol.buildSimpleCommand(type: 2, subtype: 2))
            sendEncryptedCommand(XiaomiWireProtocol.buildSimpleCommand(type: 2, subtype: 1))
            sendEncryptedCommand(XiaomiWireProtocol.buildSimpleCommand(type: 20, subtype: 0))
        }
    }

    private func handleDecryptedCommand(_ cmdBytes: Data) {
        let fields = XiaomiWireProtocol.ProtoReader.parse(cmdBytes)
        let cType = fields.first(where: { $0.number == 1 })?.varint ?? 0
        let sub = fields.first(where: { $0.number == 2 })?.varint ?? 0

        switch (cType, sub) {
        case (2, 1):
            // Battery
            if let sys = fields.first(where: { $0.number == 4 })?.bytes,
               let pwr = XiaomiWireProtocol.ProtoReader.parse(sys).first(where: { $0.number == 2 })?.bytes,
               let bat = XiaomiWireProtocol.ProtoReader.parse(pwr).first(where: { $0.number == 1 })?.bytes,
               let lvl = XiaomiWireProtocol.ProtoReader.parse(bat).first(where: { $0.number == 1 })?.varint {
                self.batteryPercent = Int(lvl)
            }

        case (2, 2):
            // DeviceInfo (Band 9 Pro / 10 Pro / 11 Pro)
            if let meta = XiaomiWireProtocol.parseDeviceInfo(cmdBytes) {
                self.firmwareVersion = meta.firmware
                if !meta.model.isEmpty && connectedBandName.isEmpty {
                    self.connectedBandName = meta.model
                }
            }

        case (20, 0):
            // RPK App List
            let apps = XiaomiWireProtocol.parseRpkList(cmdBytes)
            if let ourApp = apps.first(where: { $0.packageName == XiaomiWireProtocol.targetRpkPackage }) {
                self.rpkFingerprint = ourApp.fingerprint
                self.isRpkInstalled = true
                self.installedRpkVersion = ourApp.versionCode
                if phase == .installingRpk {
                    self.rpkInstallProgress = 1.0
                    self.phase = .ready
                    self.statusMessage = "Đã cài đặt ProBand Map 2.0 thành công lên vòng đeo!"
                    launchMapAppOnWrist()
                } else {
                    let online = XiaomiWireProtocol.buildPhoneAppStatus(
                        packageName: ourApp.packageName,
                        fingerprint: ourApp.fingerprint,
                        connected: true
                    )
                    sendEncryptedCommand(online)
                }
            } else {
                self.isRpkInstalled = false
                self.installedRpkVersion = 0
            }

        case (20, 1):
            // RPK Prepare Install Reply -> send 22/0 upload handshake
            if let rpkMsg = fields.first(where: { $0.number == 22 })?.bytes,
               let replyBytes = XiaomiWireProtocol.ProtoReader.parse(rpkMsg).first(where: { $0.number == 3 })?.bytes {
                let status = XiaomiWireProtocol.ProtoReader.parse(replyBytes).first(where: { $0.number == 1 })?.varint ?? 99
                if status == 0, let rpkData = pendingRpkData, let md5 = pendingRpkMd5 {
                    let req = XiaomiWireProtocol.buildRpkDataUploadRequest(md5: md5, rpkByteSize: UInt32(rpkData.count))
                    sendEncryptedCommand(req)
                } else {
                    phase = .ready
                    statusMessage = "Vòng đeo từ chối cài đặt RPK (mã \(status))"
                }
            }

        case (22, 0):
            // DataUpload Ack -> slice RPK & stream on Channel 2
            guard let rpkData = pendingRpkData, let md5 = pendingRpkMd5 else { return }
            var chunkSize = 2048
            if let upBytes = fields.first(where: { $0.number == 24 })?.bytes,
               let ackBytes = XiaomiWireProtocol.ProtoReader.parse(upBytes).first(where: { $0.number == 2 })?.bytes {
                let ackFields = XiaomiWireProtocol.ProtoReader.parse(ackBytes)
                let errno = ackFields.first(where: { $0.number == 2 })?.varint ?? 0
                if errno != 0 {
                    phase = .ready
                    statusMessage = "Lỗi khởi tạo truyền file RPK (errno \(errno))"
                    return
                }
                if let bandChunk = ackFields.first(where: { $0.number == 5 })?.varint, bandChunk >= 512 {
                    chunkSize = Int(bandChunk)
                }
            }
            self.uploadParts = XiaomiWireProtocol.buildChannel2UploadParts(rpkData: rpkData, md5: md5, chunkSize: chunkSize)
            self.nextUploadPartIndex = 0
            sendNextRpkUploadWindow()

        case (20, 2):
            // RPK Installed notification -> refresh 20/0 list to obtain signing fingerprint
            sendEncryptedCommand(XiaomiWireProtocol.buildSimpleCommand(type: 20, subtype: 0))

        case (20, 6), (20, 9):
            guard let evt = XiaomiWireProtocol.parseIncomingRpkEvent(cmdBytes),
                  evt.packageName == XiaomiWireProtocol.targetRpkPackage else { return }
            if !evt.fingerprint.isEmpty {
                self.rpkFingerprint = evt.fingerprint
            }
            if evt.subtype == 6 {
                // Band app opened! Immediately answer 20/7 (status = 1) so @system.interconnect connects
                let reply = XiaomiWireProtocol.buildPhoneAppStatus(
                    packageName: evt.packageName,
                    fingerprint: self.rpkFingerprint,
                    connected: true
                )
                sendEncryptedCommand(reply)
                self.bandAppReady = true
            } else if evt.subtype == 9,
                      let raw = evt.payload,
                      let json = (try? JSONSerialization.jsonObject(with: raw)) as? [String: Any],
                      let topic = json["t"] as? String {
                handleAppMessageFromBand(topic: topic, json: json)
            }

        default:
            break
        }
    }

    private func sendNextRpkUploadWindow() {
        let window = 4
        var sent = 0
        while nextUploadPartIndex < uploadParts.count && sent < window {
            sendChannel2UploadPart(uploadParts[nextUploadPartIndex])
            nextUploadPartIndex += 1
            sent += 1
        }
        if !uploadParts.isEmpty {
            rpkInstallProgress = min(0.95, Double(nextUploadPartIndex) / Double(uploadParts.count))
            statusMessage = "Đang đẩy ProBand Map lên Band Pro (\(Int(rpkInstallProgress * 100))%)..."
        }
        if nextUploadPartIndex >= uploadParts.count {
            // Poll 20/0 after short install settle delay in case band omits unsolicited 20/2
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 2_200_000_000)
                guard let self, self.phase == .installingRpk else { return }
                self.sendEncryptedCommand(XiaomiWireProtocol.buildSimpleCommand(type: 20, subtype: 0))
            }
        }
    }

    private func handleAppMessageFromBand(topic: String, json: [String: Any]) {
        switch topic {
        case "hello":
            bandAppReady = true
            sendInterconnectJSON([
                "t": "welcome",
                "v": 2,
                "cfg": currentSettings.toWireDict()
            ])
        case "scene.ok":
            if let sid = json["sid"] as? String {
                onSceneConfirmed?(sid)
            }
        case "cmd.zoom":
            if let z = json["z"] as? Int {
                onBandZoomCommand?(z)
            }
        case "cmd.pin_camera":
            onBandPinCameraCommand?()
        case "cmd.sync_settings":
            if let cfg = json["cfg"] as? [String: Any] {
                var updated = currentSettings
                if let v = cfg["masterVibrate"] as? Bool { updated.masterVibrate = v }
                if let v = cfg["vibrateCamera"] as? Bool { updated.vibrateCamera = v }
                if let v = cfg["vibrateTrafficLight"] as? Bool { updated.vibrateTrafficLight = v }
                if let v = cfg["ecoDimmer"] as? Bool { updated.ecoDimmer = v }
                if let v = cfg["useBandGnssBackup"] as? Bool { updated.useBandGnssBackup = v }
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
            self.attachAndConnect(peripheral)
        }
    }

    nonisolated public func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        Task { @MainActor in
            self.statusMessage = "Đã mở kênh BLE — đang tìm dịch vụ FE95..."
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
                self.resetSessionState(message: "Vòng đeo đã ngắt kết nối Bluetooth")
            }
        }
    }

    nonisolated public func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        Task { @MainActor in
            guard let service = peripheral.services?.first(where: { $0.uuid == CBUUID(string: "FE95") }) else {
                self.phase = .error
                self.statusMessage = "Thiết bị không hỗ trợ dịch vụ Xiaomi Vela FE95"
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
                // Kick off BLE V2 SessionConfig right after 005E notifications are armed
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
