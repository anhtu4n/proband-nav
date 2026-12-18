import Foundation
import SQLite3
#if canImport(Security)
import Security
#endif

/// Extracts the 16-byte Xiaomi wearable `encryptKey` (32 hex chars) directly on iPhone
/// from the official `On My iPhone -> Mi Fitness` folder (no PC, Android, or jailbreak required),
/// and persists it solely in the iOS Keychain.
public enum MiFitnessKeyExtractor {

    public struct DiscoveredBandKey: Sendable, Equatable, Identifiable {
        public var id: String { "\(model)-\(macSuffix)-\(hexKey.prefix(6))" }
        public let name: String
        public let model: String
        public let macSuffix: String
        public let hexKey: String
        public let isProBand: Bool

        public init(name: String, model: String, macSuffix: String, hexKey: String) {
            self.name = name
            self.model = model
            self.macSuffix = macSuffix
            self.hexKey = hexKey.lowercased()
            let combined = "\(name) \(model)".lowercased()
            self.isProBand = combined.contains("pro") || combined.contains("n65") || combined.contains("o65") || combined.contains("p65")
        }
    }

    /// Scans a user-selected `Mi Fitness` directory URL (`startAccessingSecurityScopedResource` handled)
    /// for `VirtualDevice_registerList/manifest.sqlite` (YYKVStorage binary plist cache) and log files.
    public static func extractKeys(from folderURL: URL) -> [DiscoveredBandKey] {
        let scoped = folderURL.startAccessingSecurityScopedResource()
        defer {
            if scoped { folderURL.stopAccessingSecurityScopedResource() }
        }

        var found: [String: DiscoveredBandKey] = [:]
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: folderURL,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        for case let fileURL as URL in enumerator {
            let filename = fileURL.lastPathComponent.lowercased()
            if filename == "manifest.sqlite" {
                let sqliteHits = extractFromManifestSQLite(at: fileURL)
                for item in sqliteHits {
                    found[item.hexKey] = item
                }
            } else if filename.hasSuffix(".log") || filename.contains("registerlist") || fileURL.deletingLastPathComponent().lastPathComponent == "data" {
                if let data = try? Data(contentsOf: fileURL, options: [.mappedIfSafe]), data.count <= 8_000_000 {
                    for item in parseBlobOrText(data) {
                        if found[item.hexKey] == nil {
                            found[item.hexKey] = item
                        }
                    }
                }
            }
        }

        // Sort Xiaomi Smart Band 9 Pro / 10 Pro / 11 Pro entries first
        return found.values.sorted { lhs, rhs in
            if lhs.isProBand != rhs.isProBand { return lhs.isProBand }
            return lhs.name < rhs.name
        }
    }

    private static func extractFromManifestSQLite(at sqliteURL: URL) -> [DiscoveredBandKey] {
        var db: OpaquePointer?
        guard sqlite3_open_v2(sqliteURL.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK,
              let db else {
            return []
        }
        defer { sqlite3_close(db) }

        var results: [DiscoveredBandKey] = []
        let query = "SELECT key, filename, inline_data FROM manifest;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, query, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            return []
        }
        defer { sqlite3_finalize(stmt) }

        let dataDir = sqliteURL.deletingLastPathComponent().appendingPathComponent("data", isDirectory: true)

        while sqlite3_step(stmt) == SQLITE_ROW {
            if let blobPtr = sqlite3_column_blob(stmt, 2) {
                let blobLen = Int(sqlite3_column_bytes(stmt, 2))
                if blobLen > 0 {
                    let data = Data(bytes: blobPtr, count: blobLen)
                    results.append(contentsOf: parseBlobOrText(data))
                }
            }
            if let cFilename = sqlite3_column_text(stmt, 1) {
                let fname = String(cString: cFilename)
                if !fname.isEmpty {
                    let extURL = dataDir.appendingPathComponent(fname)
                    if let extData = try? Data(contentsOf: extURL) {
                        results.append(contentsOf: parseBlobOrText(extData))
                    }
                }
            }
        }
        return results
    }

    public static func parseBlobOrText(_ data: Data) -> [DiscoveredBandKey] {
        var out: [DiscoveredBandKey] = []

        // 1. Try PropertyListSerialization (Mi Fitness iOS YYKVStorage stores NSKeyedArchiver / bplist dicts)
        if let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) {
            collectFromPlistNode(plist, into: &out)
        }

        // 2. Also scan UTF-8 / ASCII text patterns (`"encryptKey":"<32hex>"` or `encryptKey=<32hex>`)
        if let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) {
            out.append(contentsOf: extractFromText(text))
        }
        return out
    }

    private static func collectFromPlistNode(_ node: Any, into out: inout [DiscoveredBandKey]) {
        if let dict = node as? [String: Any] {
            if let rawKey = (dict["encryptKey"] as? String) ?? (dict["encrypt_key"] as? String),
               let validHex = normalizeHexKey(rawKey) {
                let name = ((dict["name"] as? String) ?? "Xiaomi Smart Band Pro").trimmingCharacters(in: .whitespaces)
                let model = (dict["model"] as? String) ?? "miwear.watch.pro"
                let mac = (dict["mac"] as? String) ?? ""
                out.append(DiscoveredBandKey(name: name, model: model, macSuffix: String(mac.suffix(5)), hexKey: validHex))
            }
            for val in dict.values {
                if let strVal = val as? String, strVal.contains("encryptKey") {
                    out.append(contentsOf: extractFromText(strVal))
                } else if let dataVal = val as? Data {
                    if let nested = try? PropertyListSerialization.propertyList(from: dataVal, options: [], format: nil) {
                        collectFromPlistNode(nested, into: &out)
                    } else if let s = String(data: dataVal, encoding: .utf8) {
                        out.append(contentsOf: extractFromText(s))
                    }
                } else {
                    collectFromPlistNode(val, into: &out)
                }
            }
        } else if let arr = node as? [Any] {
            for item in arr {
                collectFromPlistNode(item, into: &out)
            }
        }
    }

    public static func extractFromText(_ text: String) -> [DiscoveredBandKey] {
        let pattern = #"encryptKey["'=:\s]+([0-9a-fA-F]{32})"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let nsRange = NSRange(text.startIndex..<text.endIndex, in: text)
        let matches = regex.matches(in: text, range: nsRange)

        var results: [DiscoveredBandKey] = []
        for match in matches {
            guard match.numberOfRanges >= 2,
                  let keyRange = Range(match.range(at: 1), in: text) else { continue }
            let hexKey = String(text[keyRange]).lowercased()

            // Look at surrounding 400 chars for device name / model / mac context
            let ctxStart = text.index(keyRange.lowerBound, offsetBy: -240, limitedBy: text.startIndex) ?? text.startIndex
            let ctxEnd = text.index(keyRange.upperBound, offsetBy: 240, limitedBy: text.endIndex) ?? text.endIndex
            let context = String(text[ctxStart..<ctxEnd])

            let name = firstRegexGroup(#""name"\s*:\s*"([^"]+)""#, in: context)?.trimmingCharacters(in: .whitespaces)
                ?? "Xiaomi Smart Band Pro"
            let model = firstRegexGroup(#""model"\s*:\s*"([^"]+)""#, in: context) ?? "miwear.watch"
            let mac = firstRegexGroup(#""mac"\s*:\s*"([^"]+)""#, in: context) ?? ""

            results.append(DiscoveredBandKey(
                name: name,
                model: model,
                macSuffix: String(mac.suffix(5)),
                hexKey: hexKey
            ))
        }
        return results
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
        guard s.count == 32, s.allSatisfy({ $0.isHexDigit }) else { return nil }
        return s
    }

    // MARK: - Keychain Persistence

    #if canImport(Security)
    private static let service = "com.probandnav.ios.authkey"
    private static let account = "default_band_pro"

    public static func saveKeyToKeychain(_ hexKey: String) -> Bool {
        guard let normalized = normalizeHexKey(hexKey),
              let data = normalized.data(using: .utf8) else { return false }
        deleteKeyFromKeychain()
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        return SecItemAdd(query as CFDictionary, nil) == errSecSuccess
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
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
    }
    #endif
}
