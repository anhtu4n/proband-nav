import Foundation

/// Clean-room implementation of Xiaomi Vela BLE V2 (Service FE95: 005E RX / 005F TX)
/// framing, zero-dependency Protobuf wire codec, RPK installer, and Interconnect bridge.
public enum XiaomiWireProtocol {

    public static let serviceUUIDString = "0000FE95-0000-1000-8000-00805F9B34FB"
    public static let rxNotifyUUIDString = "0000005E-0000-1000-8000-00805F9B34FB"
    public static let txWriteUUIDString = "0000005F-0000-1000-8000-00805F9B34FB"
    public static let targetRpkPackage = "com.probandnav.map"

    // MARK: - SPP / BLE V2 Frame (A5 A5)

    public enum FrameType: UInt8, Sendable {
        case nack = 0
        case ack = 1
        case sessionConfig = 2
        case data = 3
    }

    public struct V2Frame: Sendable, Equatable {
        public let type: FrameType
        public let sequence: UInt8
        public let payload: Data

        public init(type: FrameType, sequence: UInt8, payload: Data) {
            self.type = type
            self.sequence = sequence
            self.payload = payload
        }

        public func encode() -> Data {
            let crc = XiaomiCrypto.crc16Arc(payload)
            let len = UInt16(payload.count)
            var out = Data(capacity: 8 + payload.count)
            out.append(0xA5)
            out.append(0xA5)
            out.append(type.rawValue & 0x0F)
            out.append(sequence)
            out.append(UInt8(len & 0xFF))
            out.append(UInt8((len >> 8) & 0xFF))
            out.append(UInt8(crc & 0xFF))
            out.append(UInt8((crc >> 8) & 0xFF))
            out.append(payload)
            return out
        }

        public static func sessionConfigStart() -> V2Frame {
            var p = Data()
            p.append(0x01) // opcode 1 = START_SESSION_REQUEST
            // TLV 1: version 01.00.00
            p.append(contentsOf: [0x01, 0x03, 0x00, 0x01, 0x00, 0x00])
            // TLV 2: max frame size 0xFC00
            p.append(contentsOf: [0x02, 0x02, 0x00, 0x00, 0xFC])
            // TLV 3: tx window 32
            p.append(contentsOf: [0x03, 0x02, 0x00, 0x20, 0x00])
            // TLV 4: send timeout 10000 ms (0x2710)
            p.append(contentsOf: [0x04, 0x02, 0x00, 0x10, 0x27])
            return V2Frame(type: .sessionConfig, sequence: 0, payload: p)
        }

        public static func ack(sequence: UInt8) -> V2Frame {
            V2Frame(type: .ack, sequence: sequence, payload: Data())
        }
    }

    /// Reassembles fragmented BLE notifications from characteristic 005E into validated V2Frames.
    public final class FrameReassembler {
        private var buffer = Data()

        public init() {}

        public func push(_ chunk: Data) -> [V2Frame] {
            buffer.append(chunk)
            var frames: [V2Frame] = []

            while buffer.count >= 8 {
                // Re-sync to A5 A5 magic if misaligned
                if buffer[buffer.startIndex] != 0xA5 || buffer[buffer.startIndex + 1] != 0xA5 {
                    buffer.removeFirst()
                    continue
                }
                let base = buffer.startIndex
                let rawType = buffer[base + 2] & 0x0F
                let seq = buffer[base + 3]
                let len = Int(buffer[base + 4]) | (Int(buffer[base + 5]) << 8)
                let expectedCrc = UInt16(buffer[base + 6]) | (UInt16(buffer[base + 7]) << 8)

                if buffer.count < 8 + len {
                    break
                }
                let payload = buffer.subdata(in: (base + 8)..<(base + 8 + len))
                buffer.removeFirst(8 + len)

                guard let fType = FrameType(rawValue: rawType),
                      XiaomiCrypto.crc16Arc(payload) == expectedCrc else {
                    continue
                }
                frames.append(V2Frame(type: fType, sequence: seq, payload: payload))
            }
            return frames
        }
    }

    // MARK: - Minimal Protobuf Wire Codec

    public struct ProtoWriter {
        public private(set) var data = Data()

        public init() {}

        public mutating func writeVarint(_ value: UInt64) {
            var v = value
            while v >= 0x80 {
                data.append(UInt8((v & 0x7F) | 0x80))
                v >>= 7
            }
            data.append(UInt8(v))
        }

        public mutating func writeTag(field: Int, wireType: Int) {
            writeVarint(UInt64((field << 3) | wireType))
        }

        public mutating func writeUInt32(_ field: Int, _ value: UInt32) {
            writeTag(field: field, wireType: 0)
            writeVarint(UInt64(value))
        }

        public mutating func writeInt32(_ field: Int, _ value: Int32) {
            writeTag(field: field, wireType: 0)
            writeVarint(UInt64(bitPattern: Int64(value)))
        }

        public mutating func writeBool(_ field: Int, _ value: Bool) {
            writeUInt32(field, value ? 1 : 0)
        }

        public mutating func writeFloat(_ field: Int, _ value: Float) {
            writeTag(field: field, wireType: 5)
            var bits = value.bitPattern.littleEndian
            withUnsafeBytes(of: &bits) { data.append(contentsOf: $0) }
        }

        public mutating func writeBytes(_ field: Int, _ bytes: Data) {
            writeTag(field: field, wireType: 2)
            writeVarint(UInt64(bytes.count))
            data.append(bytes)
        }

        public mutating func writeString(_ field: Int, _ text: String) {
            writeBytes(field, Data(text.utf8))
        }

        public mutating func writeMessage(_ field: Int, _ build: (inout ProtoWriter) -> Void) {
            var nested = ProtoWriter()
            build(&nested)
            writeBytes(field, nested.data)
        }
    }

    public struct ProtoField: Sendable {
        public let number: Int
        public let varint: UInt64?
        public let bytes: Data?
    }

    public enum ProtoReader {
        public static func parse(_ data: Data) -> [ProtoField] {
            var fields: [ProtoField] = []
            let raw = [UInt8](data)
            var i = 0

            func readVarint() -> UInt64? {
                var result: UInt64 = 0
                var shift: UInt64 = 0
                while i < raw.count && shift < 64 {
                    let b = raw[i]
                    i += 1
                    result |= UInt64(b & 0x7F) << shift
                    if (b & 0x80) == 0 { return result }
                    shift += 7
                }
                return nil
            }

            while i < raw.count {
                guard let tag = readVarint() else { break }
                let fieldNum = Int(tag >> 3)
                let wire = Int(tag & 0x07)
                switch wire {
                case 0:
                    guard let v = readVarint() else { return fields }
                    fields.append(ProtoField(number: fieldNum, varint: v, bytes: nil))
                case 1:
                    guard i + 8 <= raw.count else { return fields }
                    let slice = Data(raw[i..<(i + 8)])
                    i += 8
                    fields.append(ProtoField(number: fieldNum, varint: nil, bytes: slice))
                case 2:
                    guard let lenU64 = readVarint() else { return fields }
                    let len = Int(lenU64)
                    guard len >= 0 && i + len <= raw.count else { return fields }
                    let slice = Data(raw[i..<(i + len)])
                    i += len
                    fields.append(ProtoField(number: fieldNum, varint: nil, bytes: slice))
                case 5:
                    guard i + 4 <= raw.count else { return fields }
                    let slice = Data(raw[i..<(i + 4)])
                    i += 4
                    fields.append(ProtoField(number: fieldNum, varint: nil, bytes: slice))
                default:
                    return fields
                }
            }
            return fields
        }
    }

    // MARK: - Domain Models & Builders

    public struct RpkAppEntry: Sendable, Equatable {
        public let packageName: String
        public let fingerprint: Data
        public let versionCode: UInt32
        public let canRemove: Bool
        public let displayName: String
    }

    public struct DeviceMetadata: Sendable, Equatable {
        public let serial: String
        public let firmware: String
        public let model: String

        public var isBandProFamily: Bool {
            let lower = model.lowercased()
            return lower.contains("pro") || lower.contains("n65") || lower.contains("o65") || lower.contains("p65")
        }
    }

    /// Command 1/26 AppVerify (phone -> band)
    public static func buildAppVerify(phoneNonce: Data) -> Data {
        var cmd = ProtoWriter()
        cmd.writeUInt32(1, 1)
        cmd.writeUInt32(2, 26)
        cmd.writeMessage(3) { account in
            account.writeMessage(30) { appVerify in
                appVerify.writeBytes(1, phoneNonce)
            }
        }
        return cmd.data
    }

    /// Parses Command 1/26 DeviceVerify reply -> (bandNonce, bandHmac)
    public static func parseDeviceVerify(_ commandBytes: Data) -> (bandNonce: Data, hmac: Data)? {
        let top = ProtoReader.parse(commandBytes)
        guard let accountBytes = top.first(where: { $0.number == 3 })?.bytes else { return nil }
        let account = ProtoReader.parse(accountBytes)
        guard let dvBytes = account.first(where: { $0.number == 31 })?.bytes else { return nil }
        let dv = ProtoReader.parse(dvBytes)
        guard let nonce = dv.first(where: { $0.number == 1 })?.bytes,
              let hmac = dv.first(where: { $0.number == 2 })?.bytes else { return nil }
        return (nonce, hmac)
    }

    /// Command 1/27 AppConfirm (phone -> band, device_type = 1 for iOS)
    public static func buildAppConfirm(
        appHmac: Data,
        encryptedCompanionDevice: Data
    ) -> Data {
        var cmd = ProtoWriter()
        cmd.writeUInt32(1, 1)
        cmd.writeUInt32(2, 27)
        cmd.writeMessage(3) { account in
            account.writeMessage(32) { confirm in
                confirm.writeBytes(1, appHmac)
                confirm.writeBytes(2, encryptedCompanionDevice)
            }
        }
        return cmd.data
    }

    public static func buildCompanionDevicePlaintext(
        phoneModel: String = "iPhone",
        region: String = "VN"
    ) -> Data {
        var cd = ProtoWriter()
        cd.writeUInt32(1, 1) // 1 = iOS (0 = Android)
        cd.writeFloat(2, 1.0)
        cd.writeString(3, phoneModel)
        cd.writeUInt32(4, 0xFFFF_FFFF) // Full companion capability mask (Type 20 RPK + Interconnect)
        cd.writeString(5, region)
        return cd.data
    }

    /// Parses Command 1/27 status (`0` or `nil` = authenticated OK; non-zero = rejected).
    public static func parseAuthConfirmStatus(_ commandBytes: Data) -> UInt32? {
        let top = ProtoReader.parse(commandBytes)
        if let topStatus = top.first(where: { $0.number == 100 })?.varint {
            return UInt32(clamping: topStatus)
        }
        if let accountBytes = top.first(where: { $0.number == 3 })?.bytes {
            let acc = ProtoReader.parse(accountBytes)
            if let accStatus = acc.first(where: { $0.number == 8 })?.varint {
                return UInt32(clamping: accStatus)
            }
        }
        return nil
    }

    /// Command 2/1 Battery & Command 2/2 DeviceInfo
    public static func buildSimpleCommand(type: UInt32, subtype: UInt32) -> Data {
        var cmd = ProtoWriter()
        cmd.writeUInt32(1, type)
        cmd.writeUInt32(2, subtype)
        return cmd.data
    }

    public static func parseDeviceInfo(_ commandBytes: Data) -> DeviceMetadata? {
        let top = ProtoReader.parse(commandBytes)
        guard let sysBytes = top.first(where: { $0.number == 4 })?.bytes else { return nil }
        let sys = ProtoReader.parse(sysBytes)
        guard let infoBytes = sys.first(where: { $0.number == 3 })?.bytes else { return nil }
        let info = ProtoReader.parse(infoBytes)
        let serial = info.first(where: { $0.number == 1 })?.bytes.flatMap { String(data: $0, encoding: .utf8) } ?? ""
        let fw = info.first(where: { $0.number == 2 })?.bytes.flatMap { String(data: $0, encoding: .utf8) } ?? ""
        let model = info.first(where: { $0.number == 4 })?.bytes.flatMap { String(data: $0, encoding: .utf8) } ?? ""
        return DeviceMetadata(serial: serial, firmware: fw, model: model)
    }

    // MARK: - Quick App (Type 20 / Field 22) Commands

    /// Command 20/0: List installed RPK apps (captures signing fingerprint needed for 20/4, 20/7, 20/8).
    public static func parseRpkList(_ commandBytes: Data) -> [RpkAppEntry] {
        let top = ProtoReader.parse(commandBytes)
        guard let rpkBytes = top.first(where: { $0.number == 22 })?.bytes else { return [] }
        let rpk = ProtoReader.parse(rpkBytes)
        guard let listBytes = rpk.first(where: { $0.number == 1 })?.bytes else { return [] }
        let entries = ProtoReader.parse(listBytes).filter { $0.number == 1 }

        return entries.compactMap { field in
            guard let itemBytes = field.bytes else { return nil }
            let item = ProtoReader.parse(itemBytes)
            guard let pkgData = item.first(where: { $0.number == 1 })?.bytes,
                  let pkg = String(data: pkgData, encoding: .utf8) else { return nil }
            let fp = item.first(where: { $0.number == 2 })?.bytes ?? Data()
            let ver = UInt32(item.first(where: { $0.number == 3 })?.varint ?? 1)
            let removable = (item.first(where: { $0.number == 4 })?.varint ?? 1) != 0
            let name = item.first(where: { $0.number == 5 })?.bytes.flatMap { String(data: $0, encoding: .utf8) } ?? pkg
            return RpkAppEntry(
                packageName: pkg,
                fingerprint: fp,
                versionCode: ver,
                canRemove: removable,
                displayName: name
            )
        }
    }

    /// Command 20/1: Prepare RPK installation on Xiaomi Smart Band 9 Pro / 10 Pro / 11 Pro.
    public static func buildRpkInstallPrepare(
        packageName: String,
        versionCode: UInt32,
        rpkByteSize: UInt32
    ) -> Data {
        var cmd = ProtoWriter()
        cmd.writeUInt32(1, 20)
        cmd.writeUInt32(2, 1)
        cmd.writeMessage(22) { rpk in
            rpk.writeMessage(2) { start in
                start.writeString(1, packageName)
                start.writeUInt32(2, versionCode)
                start.writeUInt32(3, rpkByteSize)
            }
        }
        return cmd.data
    }

    /// Command 22/0: Handshake for bulk RPK upload (type = 64).
    public static func buildRpkDataUploadRequest(md5: Data, rpkByteSize: UInt32) -> Data {
        var cmd = ProtoWriter()
        cmd.writeUInt32(1, 22)
        cmd.writeUInt32(2, 0)
        cmd.writeMessage(24) { upload in
            upload.writeMessage(1) { req in
                req.writeUInt32(1, 64) // 64 = Quick App (.rpk)
                req.writeBytes(2, md5)
                req.writeUInt32(3, rpkByteSize)
            }
        }
        return cmd.data
    }

    /// Parses Command 20/1 (`install_response(3)`) -> `(prepareStatus, expectedSliceLength)`.
    public static func parseRpkInstallPrepareReply(_ commandBytes: Data) -> (status: Int, expectedSliceLength: Int?)? {
        let top = ProtoReader.parse(commandBytes)
        guard let rpkBytes = top.first(where: { $0.number == 22 })?.bytes else { return nil }
        let rpk = ProtoReader.parse(rpkBytes)
        guard let replyBytes = rpk.first(where: { $0.number == 3 })?.bytes else { return nil }
        let reply = ProtoReader.parse(replyBytes)
        let status = Int(reply.first(where: { $0.number == 1 })?.varint ?? 99)
        let sliceLen = reply.first(where: { $0.number == 2 })?.varint.map { Int($0) }
        return (status, sliceLen)
    }

    /// Parses Command 20/2 (`install_result(4)`) -> result code (`0` = installed OK, non-zero = rejected/error).
    public static func parseRpkInstallResult(_ commandBytes: Data) -> Int? {
        let top = ProtoReader.parse(commandBytes)
        guard let rpkBytes = top.first(where: { $0.number == 22 })?.bytes else { return nil }
        let rpk = ProtoReader.parse(rpkBytes)
        if let resField = rpk.first(where: { $0.number == 4 }) {
            if let v = resField.varint {
                return Int(v)
            }
            if let resBytes = resField.bytes {
                let inner = ProtoReader.parse(resBytes)
                if let code2 = inner.first(where: { $0.number == 2 })?.varint {
                    return Int(code2)
                }
                if let code1 = inner.first(where: { $0.number == 1 })?.varint {
                    return Int(code1)
                }
                // Empty message `{}` in Protobuf defaults uint32 code = 0 (success)
                return 0
            }
        }
        return nil
    }

    /// Slices the RPK file into Channel-2 upload part payloads (`partCount u16 LE | partIndex u16 LE | slice`).
    /// Per Xiaomi BLE V2 Mass Upload spec, `chunkSize` (`expected_slice_length`) includes the 2-byte V2 data
    /// header (`channel=0x02, opcode=0x01`) + 4-byte part header (`total u16 | index u16`), so each data slice
    /// MUST be at most `chunkSize - 6` bytes.
    public static func buildChannel2UploadParts(
        rpkData: Data,
        md5: Data,
        chunkSize: Int = 2048
    ) -> [Data] {
        precondition(md5.count == 16 && chunkSize > 16)
        var blob = Data(capacity: 2 + 16 + 4 + rpkData.count + 4)
        blob.append(0x00)
        blob.append(64) // Quick app type byte
        blob.append(md5)
        var lenLE = UInt32(rpkData.count).littleEndian
        withUnsafeBytes(of: &lenLE) { blob.append(contentsOf: $0) }
        blob.append(rpkData)

        let crc = XiaomiCrypto.crc32(blob)
        var crcLE = crc.littleEndian
        withUnsafeBytes(of: &crcLE) { blob.append(contentsOf: $0) }

        let sliceCap = max(128, chunkSize - 6)
        let totalParts = max(1, (blob.count + sliceCap - 1) / sliceCap)
        var parts: [Data] = []
        parts.reserveCapacity(totalParts)

        var offset = 0
        var partIdx: UInt16 = 1
        let countLE = UInt16(totalParts)
        while offset < blob.count {
            let end = min(blob.count, offset + sliceCap)
            var part = Data(capacity: 4 + (end - offset))
            part.append(UInt8(countLE & 0xFF))
            part.append(UInt8((countLE >> 8) & 0xFF))
            part.append(UInt8(partIdx & 0xFF))
            part.append(UInt8((partIdx >> 8) & 0xFF))
            part.append(blob.subdata(in: offset..<end))
            parts.append(part)
            offset = end
            partIdx &+= 1
        }
        return parts
    }

    /// Command 20/4: Launch Quick App directly on the user's wrist using canonical Vela `hap://app/<pkg>/pages/index` URI.
    public static func buildRpkLaunch(
        packageName: String,
        fingerprint: Data,
        pagePath: String = "pages/index"
    ) -> Data {
        let hapUri = pagePath.isEmpty ? "" : "hap://app/\(packageName)/\(pagePath)"
        var cmd = ProtoWriter()
        cmd.writeUInt32(1, 20)
        cmd.writeUInt32(2, 4)
        cmd.writeMessage(22) { rpk in
            rpk.writeMessage(6) { launch in
                launch.writeMessage(1) { ref in
                    ref.writeString(1, packageName)
                    ref.writeBytes(2, fingerprint)
                }
                if !hapUri.isEmpty {
                    launch.writeString(2, hapUri)
                }
            }
        }
        return cmd.data
    }

    // MARK: - Universal Native Global Band 9 Pro HUD & Haptic Commands (Type 7 & Type 2)

    public static let liveNavigationNotificationId: UInt32 = 7701
    public static let defaultNotificationAppGroup = "probandnav"

    /// Formats a POSIX-safe 24-hour local timestamp `"yyyyMMdd'T'HHmmss"` required by Xiaomi `wear_notification.proto`.
    /// Note: Vela firmware parses `strchr(date, 'T') + 1` directly, so the `'T'` separator and 15-char length are mandatory.
    public static func formatNotificationTimestamp(_ date: Date = Date(), timeZone: TimeZone = .current) -> String {
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.calendar = Calendar(identifier: .gregorian)
        fmt.timeZone = timeZone
        fmt.dateFormat = "yyyyMMdd'T'HHmmss"
        return fmt.string(from: date)
    }

    /// Command 7/7 (`SET_AUTO_SCREEN`): Ensures the Band 9 Pro wakes its AMOLED screen automatically when a `7/0` HUD card arrives.
    public static func buildSetNotificationWakeScreen(enabled: Bool = true) -> Data {
        var cmd = ProtoWriter()
        cmd.writeUInt32(1, 7)
        cmd.writeUInt32(2, 7)
        cmd.writeMessage(9) { notif in
            notif.writeBool(7, enabled)
        }
        return cmd.data
    }

    /// Command 7/0 (`ADD_NOTIFY`): Native Vela / HyperOS `notification(9).data(1)` (`NotifyData`).
    /// Encodes all 10 `proto2 required` fields (`app_id=1`, `app_name=2`, `title=3`, `sub_title=4`, `text=5`,
    /// `date=6`, `uid=7`, `app_group=9`, `call_number=10`, `key=12`) required by Vela's `nanopb` decoder.
    public static func buildLiveNavigationNotification(
        title: String,
        body: String,
        subTitle: String = "",
        appName: String = "ProBandNav",
        packageName: String = "moe.astralsight.astrobox.plugin.probandnav",
        appGroup: String = defaultNotificationAppGroup,
        notificationId: UInt32 = liveNavigationNotificationId,
        date: Date = Date()
    ) -> Data {
        let safeAppName = appName.isEmpty ? "ProBandNav" : appName
        let safeGroup = appGroup.isEmpty ? defaultNotificationAppGroup : appGroup
        let key = "\(safeGroup):\(notificationId)"
        let timestamp = formatNotificationTimestamp(date)

        var cmd = ProtoWriter()
        cmd.writeUInt32(1, 7)
        cmd.writeUInt32(2, 0)
        cmd.writeMessage(9) { notif in
            notif.writeMessage(1) { data in
                data.writeString(1, packageName)
                data.writeString(2, safeAppName)
                data.writeString(3, title)
                data.writeString(4, subTitle)
                data.writeString(5, body)
                data.writeString(6, timestamp)
                data.writeUInt32(7, notificationId)
                data.writeString(9, safeGroup) // proto2 required app_group
                data.writeString(10, "")       // proto2 required call_number (must serialize empty string)
                data.writeBool(11, false)      // support_reply = false
                data.writeString(12, key)      // proto2 required key
                data.writeBool(13, false)      // support_open = false
            }
        }
        return cmd.data
    }

    /// Command 7/1 (`REMOVE_NOTIFY`): Dismisses an active navigation HUD card (`notification(9).id(2)` `NotifyId`)
    /// with all 4 `proto2 required` fields (`uid=1`, `app_id=2`, `app_group=3`, `key=4`).
    public static func buildDismissNavigationNotification(
        notificationId: UInt32 = liveNavigationNotificationId,
        packageName: String = "moe.astralsight.astrobox.plugin.probandnav",
        appGroup: String = defaultNotificationAppGroup
    ) -> Data {
        let safeGroup = appGroup.isEmpty ? defaultNotificationAppGroup : appGroup
        let key = "\(safeGroup):\(notificationId)"
        var cmd = ProtoWriter()
        cmd.writeUInt32(1, 7)
        cmd.writeUInt32(2, 1)
        cmd.writeMessage(9) { notif in
            notif.writeMessage(2) { target in
                target.writeUInt32(1, notificationId)
                target.writeString(2, packageName)
                target.writeString(3, safeGroup)
                target.writeString(4, key)
            }
        }
        return cmd.data
    }

    /// Command 2/18: Direct hardware wrist vibration & screen wake (`system(4).findDevice(5)`: `0` = start, `1` = stop).
    /// Unlike notifications when "Only notify when worn" is enabled, Command 2/18 vibrates even when testing the band off-wrist on a desk.
    public static func buildFindBandVibrate(start: Bool) -> Data {
        var cmd = ProtoWriter()
        cmd.writeUInt32(1, 2)
        cmd.writeUInt32(2, 18)
        cmd.writeMessage(4) { sys in
            sys.writeUInt32(5, start ? 0 : 1)
        }
        return cmd.data
    }

    public static func maneuverArrowAndLabelVi(for maneuver: String) -> (arrow: String, label: String) {
        switch maneuver {
        case "left": return ("↰", "Rẽ trái")
        case "right": return ("↱", "Rẽ phải")
        case "slight_left": return ("↖", "Chếch trái")
        case "slight_right": return ("↗", "Chếch phải")
        case "uturn": return ("🔄", "Quay đầu")
        case "roundabout": return ("⟳", "Vòng xuyến")
        case "arrive": return ("🏁", "Tới đích")
        default: return ("⬆️", "Đi thẳng")
        }
    }

    public static func formatCompactDistanceVi(_ meters: Double) -> String {
        if meters >= 1000 {
            return String(format: "%.1fkm", meters / 1000.0)
        }
        return "\(max(0, Int(meters.rounded())))m"
    }

    /// Command 20/7: Phone status response (status = 1 activates `@system.interconnect` on the band).
    public static func buildPhoneAppStatus(
        packageName: String,
        fingerprint: Data,
        connected: Bool
    ) -> Data {
        var cmd = ProtoWriter()
        cmd.writeUInt32(1, 20)
        cmd.writeUInt32(2, 7)
        cmd.writeMessage(22) { rpk in
            rpk.writeMessage(8) { status in
                status.writeMessage(1) { ref in
                    ref.writeString(1, packageName)
                    ref.writeBytes(2, fingerprint)
                }
                status.writeInt32(2, connected ? 1 : 2)
            }
        }
        return cmd.data
    }

    /// Command 20/8: Send UTF-8 JSON message from iPhone to `connect.onmessage` on Band 9 Pro+.
    public static func buildInterconnectMessage(
        packageName: String,
        fingerprint: Data,
        jsonObject: [String: Any]
    ) throws -> Data {
        let jsonData = try JSONSerialization.data(withJSONObject: jsonObject, options: [])
        var cmd = ProtoWriter()
        cmd.writeUInt32(1, 20)
        cmd.writeUInt32(2, 8)
        cmd.writeMessage(22) { rpk in
            rpk.writeMessage(9) { msg in
                msg.writeMessage(1) { ref in
                    ref.writeString(1, packageName)
                    ref.writeBytes(2, fingerprint)
                }
                msg.writeBytes(2, jsonData)
            }
        }
        return cmd.data
    }

    /// Parses incoming Command 20/6 (app status query) or 20/9 (app -> phone JSON message).
    public static func parseIncomingRpkEvent(_ commandBytes: Data) -> (
        subtype: UInt32,
        packageName: String,
        fingerprint: Data,
        payload: Data?
    )? {
        let top = ProtoReader.parse(commandBytes)
        guard let cType = top.first(where: { $0.number == 1 })?.varint, cType == 20,
              let sub = top.first(where: { $0.number == 2 })?.varint,
              let rpkBytes = top.first(where: { $0.number == 22 })?.bytes else {
            return nil
        }
        let rpk = ProtoReader.parse(rpkBytes)
        if sub == 6, let refBytes = rpk.first(where: { $0.number == 5 })?.bytes {
            let ref = ProtoReader.parse(refBytes)
            guard let pkgData = ref.first(where: { $0.number == 1 })?.bytes,
                  let pkg = String(data: pkgData, encoding: .utf8) else { return nil }
            let fp = ref.first(where: { $0.number == 2 })?.bytes ?? Data()
            return (6, pkg, fp, nil)
        }
        if sub == 9, let msgBytes = rpk.first(where: { $0.number == 9 })?.bytes {
            let msg = ProtoReader.parse(msgBytes)
            guard let refBytes = msg.first(where: { $0.number == 1 })?.bytes else { return nil }
            let ref = ProtoReader.parse(refBytes)
            guard let pkgData = ref.first(where: { $0.number == 1 })?.bytes,
                  let pkg = String(data: pkgData, encoding: .utf8) else { return nil }
            let fp = ref.first(where: { $0.number == 2 })?.bytes ?? Data()
            let payload = msg.first(where: { $0.number == 2 })?.bytes
            return (9, pkg, fp, payload)
        }
        return nil
    }
}
