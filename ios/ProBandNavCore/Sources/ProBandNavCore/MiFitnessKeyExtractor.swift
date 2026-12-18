import Foundation
import SQLite3
#if canImport(Security)
import Security
#endif

/// Extracts the 16-byte Xiaomi wearable `encryptKey` (32 hex chars) directly on iPhone
/// from the official `On My iPhone -> Mi Fitness` folder (no PC, Android, or jailbreak required),
/// supporting YYKVStorage SQLite WAL databases (`manifest.sqlite` + `-wal`/`-shm`),
/// `NSKeyedArchiver` (`$objects` + `CFKeyedArchiverUID`), plain plists, JSON, and log files.
public enum MiFitnessKeyExtractor {

    public struct DiscoveredBandKey: Sendable, Equatable, Identifiable, Codable {
        public var id: String { "\(model)-\(macSuffix)-\(hexKey.prefix(8))" }
        public let name: String
        public let model: String
        public let macSuffix: String
        public let hexKey: String
        public let isProBand: Bool

        public var maskedKey: String {
            "••••••••••••" + String(hexKey.suffix(4))
        }

        public init(name: String, model: String, macSuffix: String, hexKey: String) {
            let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
            self.name = cleanName.isEmpty ? "Xiaomi Smart Band Pro" : cleanName
            self.model = model.trimmingCharacters(in: .whitespacesAndNewlines)
            self.macSuffix = macSuffix
            self.hexKey = hexKey.lowercased()
            let combined = "\(self.name) \(self.model)".lowercased()
            self.isProBand = combined.contains("pro")
                || combined.contains("n65")
                || combined.contains("o65")
                || combined.contains("p65")
                || combined.contains("n66")
        }
    }

    public struct KeyExtractionReport: Sendable, Equatable {
        public let keys: [DiscoveredBandKey]
        public let scannedFilesCount: Int
        public let manifestsFoundCount: Int
        public let selectedFolderName: String
        public let diagnosticMessage: String
    }

    /// Backwards-compatible convenience entry point.
    public static func extractKeys(from folderURL: URL) -> [DiscoveredBandKey] {
        extractKeysWithReport(from: folderURL).keys
    }

    /// Full diagnostic extraction from a security-scoped `Mi Fitness` directory (or individual file) URL.
    public static func extractKeysWithReport(from selectedURL: URL) -> KeyExtractionReport {
        let scoped = selectedURL.startAccessingSecurityScopedResource()
        defer {
            if scoped { selectedURL.stopAccessingSecurityScopedResource() }
        }

        let folderName = selectedURL.lastPathComponent
        var orderedKeys: [DiscoveredBandKey] = []
        var seenHex = Set<String>()
        var scannedFiles = 0
        var manifestsFound = 0
        var sqliteNotes: [String] = []

        func appendKey(_ item: DiscoveredBandKey) {
            if seenHex.insert(item.hexKey).inserted {
                orderedKeys.append(item)
            } else if let idx = orderedKeys.firstIndex(where: { $0.hexKey == item.hexKey }) {
                if item.isProBand && !orderedKeys[idx].isProBand {
                    orderedKeys[idx] = item
                }
            }
        }

        let fm = FileManager.default
        var isDir: ObjCBool = false
        let exists = fm.fileExists(atPath: selectedURL.path, isDirectory: &isDir)

        var candidateFiles: [URL] = []
        var topLevelNames: [String] = []

        if exists && !isDir.boolValue {
            candidateFiles = [selectedURL]
        } else {
            if let topItems = try? fm.contentsOfDirectory(at: selectedURL, includingPropertiesForKeys: nil, options: []) {
                topLevelNames = topItems.map(\.lastPathComponent).sorted()
            }
            if let enumerator = fm.enumerator(
                at: selectedURL,
                includingPropertiesForKeys: nil,
                options: []
            ) {
                while let next = enumerator.nextObject() as? URL {
                    candidateFiles.append(next)
                }
            }
            // Fallback with NSFileCoordinator only if direct enumeration returned nothing
            if candidateFiles.isEmpty {
                var coordError: NSError?
                let coordinator = NSFileCoordinator()
                coordinator.coordinate(readingItemAt: selectedURL, options: [.withoutChanges], error: &coordError) { coordURL in
                    if let topItems = try? fm.contentsOfDirectory(at: coordURL, includingPropertiesForKeys: nil, options: []) {
                        topLevelNames = topItems.map(\.lastPathComponent).sorted()
                    }
                    if let enumerator = fm.enumerator(at: coordURL, includingPropertiesForKeys: nil, options: []) {
                        while let next = enumerator.nextObject() as? URL {
                            candidateFiles.append(next)
                        }
                    }
                }
            }
        }

        // Pass 1: Prioritize VirtualDevice_registerList/manifest.sqlite & any manifest.sqlite files
        let manifestFiles = candidateFiles.filter { $0.lastPathComponent.lowercased() == "manifest.sqlite" }
            .sorted { lhs, rhs in
                let lVirt = lhs.path.lowercased().contains("virtualdevice_registerlist")
                let rVirt = rhs.path.lowercased().contains("virtualdevice_registerlist")
                return lVirt && !rVirt
            }

        for sqliteURL in manifestFiles {
            manifestsFound += 1
            scannedFiles += 1
            let (hits, note) = extractFromManifestSQLiteCopyingWAL(at: sqliteURL)
            sqliteNotes.append(note)
            for item in hits { appendKey(item) }
        }

        // Pass 2: Scan YYKVStorage external `data/` blobs, `.log`, `.json`, `.plist`, `.txt` (and any file under VirtualDevice_registerList)
        for fileURL in candidateFiles {
            let lname = fileURL.lastPathComponent.lowercased()
            if lname == "manifest.sqlite" || lname.hasSuffix("-wal") || lname.hasSuffix("-shm") {
                continue
            }
            let parentName = fileURL.deletingLastPathComponent().lastPathComponent.lowercased()
            let inRegList = fileURL.path.lowercased().contains("registerlist")
            let shouldInspect = parentName == "data"
                || inRegList
                || lname.contains("xiaomifit")
                || lname.contains("device")
                || lname.hasSuffix(".log")
                || lname.hasSuffix(".plist")
                || lname.hasSuffix(".json")
                || lname.hasSuffix(".txt")
                || (candidateFiles.count == 1)

            guard shouldInspect else { continue }
            scannedFiles += 1
            if let data = try? Data(contentsOf: fileURL), !data.isEmpty, data.count <= 10_000_000 {
                for item in parseBlobOrText(data) {
                    appendKey(item)
                }
            }
        }

        let sorted = orderedKeys.sorted { lhs, rhs in
            if lhs.isProBand != rhs.isProBand { return lhs.isProBand }
            return lhs.name < rhs.name
        }

        let previewItems = topLevelNames.prefix(5).joined(separator: ", ")
        let message: String
        if let primary = sorted.first {
            if sorted.count == 1 {
                message = "Đã lấy khóa thành công cho \(primary.name) (\(primary.maskedKey)) và lưu an toàn vào Keychain!"
            } else {
                message = "Đã tìm thấy \(sorted.count) khóa thiết bị (ưu tiên \(primary.name) • \(primary.maskedKey)) và lưu vào Keychain!"
            }
        } else if candidateFiles.isEmpty {
            message = "Không đọc được tệp nào trong '\(folderName)'. Hãy mở Mi Fitness đồng bộ Band 9 Pro 1 lần, rồi chọn đúng: Trên iPhone của tôi → chạm mở Mi Fitness → bấm Mở (góc trên phải)."
        } else if manifestsFound == 0 {
            let insideInfo = previewItems.isEmpty ? "" : " (Bên trong có: \(previewItems))"
            message = "Đã quét \(candidateFiles.count) mục trong '\(folderName)'\(insideInfo) nhưng chưa thấy VirtualDevice_registerList/manifest.sqlite. Hãy chọn đúng thư mục gốc 'Mi Fitness' trong 'Trên iPhone của tôi'."
        } else {
            let detail = sqliteNotes.joined(separator: " • ")
            message = "Đã đọc \(manifestsFound) cơ sở dữ liệu Mi Fitness (\(detail)) nhưng chưa thấy khóa encryptKey. Hãy mở app Mi Fitness đồng bộ với Band 9 Pro 1 lần rồi thử lại."
        }

        return KeyExtractionReport(
            keys: sorted,
            scannedFilesCount: max(scannedFiles, candidateFiles.count),
            manifestsFoundCount: manifestsFound,
            selectedFolderName: folderName,
            diagnosticMessage: message
        )
    }

    // MARK: - SQLite WAL-Safe Temp Copy Reader

    private static func extractFromManifestSQLiteCopyingWAL(at sqliteURL: URL) -> ([DiscoveredBandKey], String) {
        let fm = FileManager.default
        let workDir = fm.temporaryDirectory.appendingPathComponent("pbn-mf-\(UUID().uuidString)", isDirectory: true)
        do {
            try fm.createDirectory(at: workDir, withIntermediateDirectories: true)
        } catch {
            return ([], "không tạo được thư mục tạm")
        }
        defer { try? fm.removeItem(at: workDir) }

        let localSQLite = workDir.appendingPathComponent("manifest.sqlite")
        var copiedMain = false
        for suffix in ["", "-wal", "-shm"] {
            let src = URL(fileURLWithPath: sqliteURL.path + suffix)
            let dst = URL(fileURLWithPath: localSQLite.path + suffix)
            if let raw = try? Data(contentsOf: src) {
                if (try? raw.write(to: dst, options: .atomic)) != nil, suffix.isEmpty {
                    copiedMain = true
                }
            } else if fm.fileExists(atPath: src.path) {
                try? fm.copyItem(at: src, to: dst)
                if suffix.isEmpty && fm.fileExists(atPath: dst.path) {
                    copiedMain = true
                }
            }
        }

        guard copiedMain else {
            return ([], "không thể sao chép manifest.sqlite")
        }

        var db: OpaquePointer?
        guard sqlite3_open(localSQLite.path, &db) == SQLITE_OK, let db else {
            if let db { sqlite3_close(db) }
            return ([], "lỗi mở SQLite")
        }
        defer { sqlite3_close(db) }

        var results: [DiscoveredBandKey] = []
        let query = "SELECT key, filename, inline_data FROM manifest ORDER BY CASE WHEN key LIKE 'registerList%' THEN 0 ELSE 1 END;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, query, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            return ([], "bảng manifest trống")
        }
        defer { sqlite3_finalize(stmt) }

        let dataDir = sqliteURL.deletingLastPathComponent().appendingPathComponent("data", isDirectory: true)
        var rowCount = 0

        while sqlite3_step(stmt) == SQLITE_ROW {
            rowCount += 1
            var rowBlob = Data()
            if let blobPtr = sqlite3_column_blob(stmt, 2) {
                let blobLen = Int(sqlite3_column_bytes(stmt, 2))
                if blobLen > 0 {
                    rowBlob = Data(bytes: blobPtr, count: blobLen)
                }
            }
            if !rowBlob.isEmpty {
                results.append(contentsOf: parseBlobOrText(rowBlob))
            }
            if let cFilename = sqlite3_column_text(stmt, 1) {
                let fname = String(cString: cFilename)
                if !fname.isEmpty {
                    let extURL = dataDir.appendingPathComponent(fname)
                    if let extData = try? Data(contentsOf: extURL), !extData.isEmpty {
                        results.append(contentsOf: parseBlobOrText(extData))
                    }
                }
            }
        }

        return (results, "\(rowCount) mục cache, \(results.count) khóa")
    }

    // MARK: - NSKeyedArchiver ($objects + CFKeyedArchiverUID), Plain Plist, JSON & Log Parser

    public static func parseBlobOrText(_ data: Data) -> [DiscoveredBandKey] {
        var out: [DiscoveredBandKey] = []

        // 1. Structured PropertyList (including NSKeyedArchiver bplist00!) or JSON
        let rootObject = (try? PropertyListSerialization.propertyList(from: data, options: [], format: nil))
            ?? (try? JSONSerialization.jsonObject(with: data, options: []))

        if let root = rootObject {
            if let rootDict = root as? [String: Any], let objects = rootDict["$objects"] as? [Any] {
                out.append(contentsOf: extractFromKeyedArchiverObjects(objects))
            } else {
                collectFromPlainNode(root, into: &out)
            }
        }

        // 2. UTF-8 / Latin-1 text & log regex scan
        if let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) {
            out.append(contentsOf: extractFromText(text))
        }

        return out
    }

    private static func extractFromKeyedArchiverObjects(_ objects: [Any]) -> [DiscoveredBandKey] {
        func deref(_ value: Any?, depth: Int = 0) -> Any? {
            guard let value, depth < 8 else { return nil }
            if let idx = keyedArchiverUIDIndex(value) {
                guard idx >= 0, idx < objects.count else { return nil }
                let target = objects[idx]
                if (target as? String) == "$null" { return nil }
                return deref(target, depth: depth + 1)
            }
            return value
        }

        func resolveString(_ value: Any?, depth: Int = 0) -> String? {
            guard depth < 8, let resolved = deref(value, depth: depth) else { return nil }
            if let s = resolved as? String {
                return s == "$null" ? nil : s
            }
            if let d = resolved as? Data {
                if d.count == 16 {
                    return d.map { String(format: "%02x", $0) }.joined()
                }
                return String(data: d, encoding: .utf8)
            }
            if let dict = resolved as? [String: Any] {
                return resolveString(dict["NS.string"], depth: depth + 1)
                    ?? resolveString(dict["NS.bytes"], depth: depth + 1)
                    ?? resolveString(dict["NS.data"], depth: depth + 1)
            }
            return nil
        }

        var candidateDicts: [[String: Any]] = []
        for case let objDict as [String: Any] in objects {
            if let nsKeys = objDict["NS.keys"] as? [Any],
               let nsVals = objDict["NS.objects"] as? [Any] {
                var rebuilt: [String: Any] = [:]
                for (kRef, vRef) in zip(nsKeys, nsVals) {
                    if let keyName = resolveString(kRef) {
                        rebuilt[keyName] = vRef
                    }
                }
                candidateDicts.append(rebuilt)
            } else {
                candidateDicts.append(objDict)
            }
        }

        var results: [DiscoveredBandKey] = []
        for dict in candidateDicts {
            // Check nested JSON strings stored inside archived properties as well
            for val in dict.values {
                if let str = resolveString(val),
                   (str.contains("encryptKey") || str.contains("authKey")),
                   let nestedData = str.data(using: .utf8) {
                    results.append(contentsOf: parseBlobOrText(nestedData))
                }
            }

            guard let keyField = dict.keys.first(where: { isAuthKeyFieldName($0) }),
                  let rawHex = resolveString(dict[keyField]),
                  let validHex = normalizeHexKey(rawHex) else {
                continue
            }

            let name = resolveString(dict["name"])
                ?? resolveString(dict["deviceName"])
                ?? resolveString(dict["nickName"])
                ?? "Xiaomi Smart Band Pro"
            let model = resolveString(dict["model"])
                ?? resolveString(dict["productId"])
                ?? "miwear.watch.pro"
            let mac = resolveString(dict["mac"])
                ?? resolveString(dict["randomMac"])
                ?? resolveString(dict["bleMac"])
                ?? ""

            results.append(DiscoveredBandKey(
                name: name,
                model: model,
                macSuffix: formatMacSuffix(mac),
                hexKey: validHex
            ))
        }

        // Ultimate zero-fragility fallback: if $objects string table contains "encryptKey"
        // but CFKeyedArchiverUID description format changed on a future OS, scan plain Strings in $objects.
        if results.isEmpty {
            let strings = objects.compactMap { $0 as? String }
            let hasEncryptKeyLabel = strings.contains { isAuthKeyFieldName($0) }
            if hasEncryptKeyLabel {
                let detectedName = strings.first {
                    let l = $0.lowercased()
                    return l.contains("smart band") || l.contains("mi band") || l.contains("xiaomi") || l.contains("redmi")
                } ?? "Xiaomi Smart Band Pro"
                let detectedModel = strings.first {
                    let l = $0.lowercased()
                    return l.hasPrefix("miwear.") || l.hasPrefix("hmpace.")
                } ?? "miwear.watch.pro"
                let detectedMac = strings.first {
                    $0.range(of: #"^([0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2}$"#, options: .regularExpression) != nil
                } ?? ""

                for s in strings {
                    if let validHex = normalizeHexKey(s) {
                        results.append(DiscoveredBandKey(
                            name: detectedName,
                            model: detectedModel,
                            macSuffix: formatMacSuffix(detectedMac),
                            hexKey: validHex
                        ))
                    }
                }
            }
        }

        return results
    }

    private static func keyedArchiverUIDIndex(_ value: Any) -> Int? {
        let desc = String(describing: value)
        guard desc.contains("CFKeyedArchiverUID"),
              let range = desc.range(of: #"value\s*=\s*(\d+)"#, options: .regularExpression) else {
            return nil
        }
        let digits = desc[range].filter(\.isNumber)
        return Int(digits)
    }

    private static func collectFromPlainNode(_ node: Any, into out: inout [DiscoveredBandKey]) {
        if let dict = node as? [String: Any] {
            if let keyField = dict.keys.first(where: { isAuthKeyFieldName($0) }) {
                var rawHex: String?
                if let s = dict[keyField] as? String {
                    rawHex = s
                } else if let d = dict[keyField] as? Data, d.count == 16 {
                    rawHex = d.map { String(format: "%02x", $0) }.joined()
                }
                if let rawHex, let validHex = normalizeHexKey(rawHex) {
                    let name = ((dict["name"] as? String) ?? (dict["deviceName"] as? String) ?? "Xiaomi Smart Band Pro")
                    let model = (dict["model"] as? String) ?? "miwear.watch.pro"
                    let mac = (dict["mac"] as? String) ?? (dict["randomMac"] as? String) ?? ""
                    out.append(DiscoveredBandKey(
                        name: name,
                        model: model,
                        macSuffix: formatMacSuffix(mac),
                        hexKey: validHex
                    ))
                }
            }
            for val in dict.values {
                if let strVal = val as? String,
                   (strVal.contains("encryptKey") || strVal.contains("authKey")) {
                    out.append(contentsOf: extractFromText(strVal))
                } else if let dataVal = val as? Data {
                    out.append(contentsOf: parseBlobOrText(dataVal))
                } else {
                    collectFromPlainNode(val, into: &out)
                }
            }
        } else if let arr = node as? [Any] {
            for item in arr {
                collectFromPlainNode(item, into: &out)
            }
        }
    }

    public static func extractFromText(_ text: String) -> [DiscoveredBandKey] {
        let pattern = #"(?i)(?:encrypt_?key|auth_?key|huamiauthkey)["'=:\s\\]+(?:0x)?([0-9a-fA-F]{32})"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let nsRange = NSRange(text.startIndex..<text.endIndex, in: text)
        let matches = regex.matches(in: text, range: nsRange)

        var results: [DiscoveredBandKey] = []
        for match in matches {
            guard match.numberOfRanges >= 2,
                  let keyRange = Range(match.range(at: 1), in: text),
                  let hexKey = normalizeHexKey(String(text[keyRange])) else { continue }

            let ctxStart = text.index(keyRange.lowerBound, offsetBy: -260, limitedBy: text.startIndex) ?? text.startIndex
            let ctxEnd = text.index(keyRange.upperBound, offsetBy: 260, limitedBy: text.endIndex) ?? text.endIndex
            let context = String(text[ctxStart..<ctxEnd])

            let name = firstRegexGroup(#""(?:name|deviceName)"\s*:\s*"([^"]+)""#, in: context)
                ?? "Xiaomi Smart Band Pro"
            let model = firstRegexGroup(#""model"\s*:\s*"([^"]+)""#, in: context) ?? "miwear.watch.pro"
            let mac = firstRegexGroup(#""(?:mac|randomMac)"\s*:\s*"([^"]+)""#, in: context) ?? ""

            results.append(DiscoveredBandKey(
                name: name,
                model: model,
                macSuffix: formatMacSuffix(mac),
                hexKey: hexKey
            ))
        }
        return results
    }

    private static func isAuthKeyFieldName(_ key: String) -> Bool {
        let cleaned = key.lowercased().replacingOccurrences(of: "_", with: "")
        return cleaned == "encryptkey" || cleaned == "authkey" || cleaned == "huamiauthkey"
    }

    private static func formatMacSuffix(_ mac: String) -> String {
        let hexOnly = mac.uppercased().filter(\.isHexDigit)
        if hexOnly.count >= 4 {
            let s = hexOnly.suffix(4)
            return "\(s.prefix(2)):\(s.suffix(2))"
        }
        return String(mac.suffix(5))
    }

    private static func firstRegexGroup(_ pattern: String, in text: String) -> String? {
        guard let rx = try? NSRegularExpression(pattern: pattern),
              let m = rx.firstMatch(in: text, range: NSRange(text.startIndex..<text.endIndex, in: text)),
              m.numberOfRanges >= 2,
              let r = Range(m.range(at: 1), in: text) else {
            return nil
        }
        return String(text[r])
    }

    public static func normalizeHexKey(_ input: String) -> String? {
        var s = input.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if s.hasPrefix("0x") { s.removeFirst(2) }
        guard s.count == 32,
              s.allSatisfy(\.isHexDigit),
              s != String(repeating: "0", count: 32) else {
            return nil
        }
        return s
    }

    // MARK: - Keychain Persistence (Stores Primary + Candidate Keys)

    #if canImport(Security)
    private static let service = "com.probandnav.ios.authkey"
    private static let account = "default_band_pro"
    private static let candidatesAccount = "candidate_band_pro_list"

    public static func saveKeyToKeychain(_ hexKey: String) -> Bool {
        guard let normalized = normalizeHexKey(hexKey),
              let data = normalized.data(using: .utf8) else { return false }
        deleteAccount(account)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        return SecItemAdd(query as CFDictionary, nil) == errSecSuccess
    }

    public static func saveCandidateKeysToKeychain(_ keys: [String]) {
        var unique: [String] = []
        for k in keys {
            if let norm = normalizeHexKey(k), !unique.contains(norm) {
                unique.append(norm)
            }
        }
        if let first = unique.first {
            _ = saveKeyToKeychain(first)
        }
        guard !unique.isEmpty,
              let data = unique.joined(separator: ",").data(using: .utf8) else { return }
        deleteAccount(candidatesAccount)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: candidatesAccount,
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        _ = SecItemAdd(query as CFDictionary, nil)
    }

    public static func loadCandidateKeysFromKeychain() -> [String] {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: candidatesAccount,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        if SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
           let data = item as? Data,
           let str = String(data: data, encoding: .utf8) {
            let list = str.split(separator: ",").compactMap { normalizeHexKey(String($0)) }
            if !list.isEmpty { return list }
        }
        if let single = loadKeyFromKeychain() { return [single] }
        return []
    }

    public static func loadKeyFromKeychain() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data,
              let str = String(data: data, encoding: .utf8) else {
            return nil
        }
        return normalizeHexKey(str)
    }

    public static func deleteKeyFromKeychain() {
        deleteAccount(account)
        deleteAccount(candidatesAccount)
    }

    private static func deleteAccount(_ acc: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: acc
        ]
        SecItemDelete(query as CFDictionary)
    }
    #endif
}
