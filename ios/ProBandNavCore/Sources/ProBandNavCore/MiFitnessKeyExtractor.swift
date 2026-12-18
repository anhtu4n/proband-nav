import Foundation
import SQLite3
#if canImport(Compression)
import Compression
#endif
#if canImport(Security)
import Security
#endif

/// Extracts the 16-byte Xiaomi wearable `encryptKey` (32 hex chars) directly on iPhone
/// from the official `On My iPhone -> Mi Fitness` folder, a pasted copy inside
/// `On My iPhone -> ProBandNav`, a compressed `.zip` archive (`MHWCahe.zip` / `Mi Fitness.zip`),
/// or directly selected `manifest.sqlite` (+ `-wal`/`-shm`) files.
public enum MiFitnessKeyExtractor {

    public struct ProvisioningHealth: Sendable, Equatable {
        public let bundleId: String
        public let profileAppId: String?
        public let hasBundleIdMismatch: Bool
        public let summaryNote: String?

        public init(bundleId: String, profileAppId: String?, hasBundleIdMismatch: Bool, summaryNote: String?) {
            self.bundleId = bundleId
            self.profileAppId = profileAppId
            self.hasBundleIdMismatch = hasBundleIdMismatch
            self.summaryNote = summaryNote
        }
    }

    public static let dropFolderGuideFileName = "0_Huong_dan_ProBandNav.txt"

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

    // MARK: - Sideload Provisioning Mismatch Inspector

    /// Detects the exact iOS sideload signing condition where `CFBundleIdentifier` differs from the
    /// fixed `application-identifier` inside `embedded.mobileprovision`, which causes iOS `fileproviderd`
    /// to reject external folder picks with `Cocoa 257` (making the "Open" button unresponsive).
    public static func inspectSideloadProvisioning(bundle: Bundle = .main) -> ProvisioningHealth {
        let bundleId = bundle.bundleIdentifier ?? "com.probandnav.ios"
        guard let provURL = bundle.url(forResource: "embedded", withExtension: "mobileprovision"),
              let raw = try? Data(contentsOf: provURL),
              let parsed = parseMobileProvisionEntitlements(raw),
              let fullAppId = parsed["application-identifier"] as? String else {
            return ProvisioningHealth(
                bundleId: bundleId,
                profileAppId: nil,
                hasBundleIdMismatch: false,
                summaryNote: nil
            )
        }

        return evaluateProvisioningHealth(bundleId: bundleId, fullApplicationIdentifier: fullAppId)
    }

    public static func evaluateProvisioningHealth(
        bundleId: String,
        fullApplicationIdentifier: String
    ) -> ProvisioningHealth {
        let strippedAppId: String
        if let dotIdx = fullApplicationIdentifier.firstIndex(of: ".") {
            strippedAppId = String(fullApplicationIdentifier[fullApplicationIdentifier.index(after: dotIdx)...])
        } else {
            strippedAppId = fullApplicationIdentifier
        }

        let matches: Bool
        if strippedAppId == "*" || strippedAppId.isEmpty {
            matches = true
        } else if strippedAppId.hasSuffix(".*") {
            let prefix = String(strippedAppId.dropLast(1)) // keep trailing dot
            matches = bundleId.hasPrefix(prefix)
        } else {
            matches = (strippedAppId == bundleId)
        }

        if matches {
            return ProvisioningHealth(
                bundleId: bundleId,
                profileAppId: strippedAppId,
                hasBundleIdMismatch: false,
                summaryNote: nil
            )
        }

        let note = "Chứng chỉ ký IPA hiện tại dùng App ID cố định '\(strippedAppId)' khác với Bundle ID '\(bundleId)'. iOS sẽ chặn nút 'Mở' thư mục ngoài (lỗi Cocoa 257). Hãy dùng Cách 1 (Sao chép MHWCahe dán vào thư mục ProBandNav) hoặc Cách 2 (Chọn tệp .zip / manifest.sqlite) — chạy 100% không cần ký lại!"
        return ProvisioningHealth(
            bundleId: bundleId,
            profileAppId: strippedAppId,
            hasBundleIdMismatch: true,
            summaryNote: note
        )
    }

    private static func parseMobileProvisionEntitlements(_ data: Data) -> [String: Any]? {
        let startMarker = Data("<plist".utf8)
        let endMarker = Data("</plist>".utf8)
        guard let startRange = data.range(of: startMarker),
              let endRange = data.range(of: endMarker, in: startRange.lowerBound..<data.endIndex) else {
            return nil
        }
        let plistSlice = data.subdata(in: startRange.lowerBound..<endRange.upperBound)
        guard let root = try? PropertyListSerialization.propertyList(from: plistSlice, options: [], format: nil) as? [String: Any],
              let entitlements = root["Entitlements"] as? [String: Any] else {
            return nil
        }
        return entitlements
    }

    // MARK: - On My iPhone -> ProBandNav Drop Folder Helpers (Zero-Picker, Immune to Cocoa 257)

    public static func appDocumentsDirectory() -> URL? {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
    }

    /// Writes a lightweight Vietnamese guide file into `Documents/` so iOS immediately reveals
    /// `Trên iPhone của tôi → ProBandNav` inside Apple's native Files app.
    @discardableResult
    public static func ensureDropFolderVisibleInFilesApp() -> URL? {
        guard let docs = appDocumentsDirectory() else { return nil }
        let fm = FileManager.default
        try? fm.createDirectory(at: docs, withIntermediateDirectories: true)
        let guideURL = docs.appendingPathComponent(dropFolderGuideFileName)
        if !fm.fileExists(atPath: guideURL.path) {
            let text = """
            ProBandNav — Thư mục nhận khóa Mi Fitness tự động

            CÁCH LẤY KHÓA BAND 9 PRO / 10 PRO / 11 PRO (100% THÀNH CÔNG):
            1. Mở ứng dụng Tệp (Files) -> Trên iPhone của tôi -> Mi Fitness
            2. Nhấn giữ thư mục 'MHWCahe' (hoặc cả thư mục 'Mi Fitness') -> chọn Sao chép (Copy)
            3. Vào Trên iPhone của tôi -> ProBandNav -> bấm Dán (Paste)
            4. Mở lại ứng dụng ProBandNav: app sẽ tự động đọc khóa bảo mật, lưu vào Keychain và tự dọn bản sao để tiết kiệm bộ nhớ!
            """
            try? text.data(using: .utf8)?.write(to: guideURL, options: .atomic)
        }
        return docs
    }

    public static func countUserItemsInDropFolder() -> Int {
        guard let docs = appDocumentsDirectory(),
              let items = try? FileManager.default.contentsOfDirectory(at: docs, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else {
            return 0
        }
        return items.filter { $0.lastPathComponent != dropFolderGuideFileName }.count
    }

    /// Deletes temporary user-pasted Mi Fitness / MHWCahe copies inside `Documents/` once the
    /// AuthKey has been safely persisted in Keychain, keeping the guide file so the folder stays visible.
    public static func cleanupImportedItemsInDropFolder() {
        guard let docs = appDocumentsDirectory(),
              let items = try? FileManager.default.contentsOfDirectory(at: docs, includingPropertiesForKeys: nil, options: []) else {
            return
        }
        for item in items where item.lastPathComponent != dropFolderGuideFileName {
            try? FileManager.default.removeItem(at: item)
        }
    }

    // MARK: - Key Extraction Entry Points

    /// Backwards-compatible convenience entry point.
    public static func extractKeys(from folderURL: URL) -> [DiscoveredBandKey] {
        extractKeysWithReport(from: folderURL).keys
    }

    /// Extracts keys from 1 or more selected files/folders (e.g. `manifest.sqlite` + `manifest.sqlite-wal`
    /// picked together with `asCopy: true`, or a `.zip` archive, or a full `Mi Fitness` / `MHWCahe` folder).
    public static func extractKeysWithReport(fromMultiple urls: [URL]) -> KeyExtractionReport {
        if urls.isEmpty {
            return KeyExtractionReport(
                keys: [],
                scannedFilesCount: 0,
                manifestsFoundCount: 0,
                selectedFolderName: "",
                diagnosticMessage: "Chưa có tệp hoặc thư mục nào được chọn."
            )
        }
        if urls.count == 1 {
            return extractKeysWithReport(from: urls[0])
        }

        let fm = FileManager.default
        let stagingDir = fm.temporaryDirectory.appendingPathComponent("pbn-multi-\(UUID().uuidString)", isDirectory: true)
        do {
            try fm.createDirectory(at: stagingDir, withIntermediateDirectories: true)
        } catch {
            return extractKeysWithReport(from: urls[0])
        }
        defer { try? fm.removeItem(at: stagingDir) }

        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let dst = stagingDir.appendingPathComponent(url.lastPathComponent)
            try? fm.removeItem(at: dst)
            if let raw = try? Data(contentsOf: url) {
                try? raw.write(to: dst, options: .atomic)
            } else {
                try? fm.copyItem(at: url, to: dst)
            }
        }
        return extractKeysWithReport(from: stagingDir)
    }

    /// Full diagnostic extraction from a security-scoped `Mi Fitness` / `MHWCahe` directory,
    /// `ProBandNav` drop folder, `.zip` archive, or individual `manifest.sqlite` / blob file.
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
        var zipNotes: [String] = []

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
        var tempZipRoots: [URL] = []
        defer {
            for root in tempZipRoots {
                try? fm.removeItem(at: root)
            }
        }

        func collectDirectory(_ dirURL: URL, recordTopLevel: Bool) {
            if recordTopLevel,
               let topItems = try? fm.contentsOfDirectory(at: dirURL, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
                topLevelNames = topItems
                    .map(\.lastPathComponent)
                    .filter { $0 != dropFolderGuideFileName }
                    .sorted()
            }
            if let enumerator = fm.enumerator(
                at: dirURL,
                includingPropertiesForKeys: [.isRegularFileKey],
                options: []
            ) {
                while let next = enumerator.nextObject() as? URL {
                    if next.lastPathComponent == dropFolderGuideFileName { continue }
                    candidateFiles.append(next)
                }
            }
        }

        if exists && !isDir.boolValue {
            if isLikelyZipFile(selectedURL) {
                if let unzipped = extractZipArchiveToTempDirectory(selectedURL) {
                    tempZipRoots.append(unzipped)
                    zipNotes.append("giải nén \(folderName)")
                    collectDirectory(unzipped, recordTopLevel: true)
                } else {
                    candidateFiles = [selectedURL]
                }
            } else {
                candidateFiles = [selectedURL]
            }
        } else {
            collectDirectory(selectedURL, recordTopLevel: true)

            // Fallback with NSFileCoordinator only if direct enumeration returned nothing
            if candidateFiles.isEmpty {
                var coordError: NSError?
                let coordinator = NSFileCoordinator()
                coordinator.coordinate(readingItemAt: selectedURL, options: [.withoutChanges], error: &coordError) { coordURL in
                    collectDirectory(coordURL, recordTopLevel: true)
                }
            }

            // Also automatically decompress any `.zip` archive placed inside the folder (e.g. `MHWCahe.zip` / `Mi Fitness.zip`)
            let embeddedZips = candidateFiles.filter { isLikelyZipFile($0) }
            for zipURL in embeddedZips {
                if let unzipped = extractZipArchiveToTempDirectory(zipURL) {
                    tempZipRoots.append(unzipped)
                    zipNotes.append("giải nén \(zipURL.lastPathComponent)")
                    collectDirectory(unzipped, recordTopLevel: false)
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
            if lname == "manifest.sqlite" || lname.hasSuffix("-wal") || lname.hasSuffix("-shm") || lname.hasSuffix(".zip") {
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

        // Pass 3: Raw fallback scan directly inside SQLite / `-wal` pages if SQLite query yielded 0 keys
        if orderedKeys.isEmpty {
            let rawDbFiles = candidateFiles.filter {
                let n = $0.lastPathComponent.lowercased()
                return n == "manifest.sqlite" || n.hasSuffix("-wal")
            }
            for rawURL in rawDbFiles {
                if let rawData = try? Data(contentsOf: rawURL), !rawData.isEmpty, rawData.count <= 16_000_000 {
                    for item in scanEmbeddedBinaryPlistsAndText(in: rawData) {
                        appendKey(item)
                    }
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
            message = "Chưa thấy tệp Mi Fitness nào trong '\(folderName)'. Hãy mở ứng dụng Tệp (Files) → Mi Fitness → Sao chép thư mục 'MHWCahe' → Dán vào 'Trên iPhone của tôi → ProBandNav', rồi quay lại app!"
        } else if manifestsFound == 0 {
            let insideInfo = previewItems.isEmpty ? "" : " (Bên trong có: \(previewItems))"
            message = "Đã quét \(candidateFiles.count) mục trong '\(folderName)'\(insideInfo) nhưng chưa thấy VirtualDevice_registerList/manifest.sqlite. Hãy sao chép đúng thư mục 'MHWCahe' (hoặc nén thành MHWCahe.zip) từ 'Trên iPhone của tôi → Mi Fitness'."
        } else {
            let allNotes = (zipNotes + sqliteNotes).joined(separator: " • ")
            message = "Đã đọc \(manifestsFound) cơ sở dữ liệu Mi Fitness (\(allNotes)) nhưng chưa thấy khóa encryptKey. Hãy mở app Mi Fitness đồng bộ với Band 9 Pro 1 lần rồi sao chép lại MHWCahe."
        }

        return KeyExtractionReport(
            keys: sorted,
            scannedFilesCount: max(scannedFiles, candidateFiles.count),
            manifestsFoundCount: manifestsFound,
            selectedFolderName: folderName,
            diagnosticMessage: message
        )
    }

    // MARK: - Pure-Swift PKZIP Extractor (Supports Apple iOS Files 'Compress / Nén' & Data Descriptors)

    private static func isLikelyZipFile(_ url: URL) -> Bool {
        if url.pathExtension.lowercased() == "zip" { return true }
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        let header = (try? handle.read(upToCount: 4)) ?? Data()
        return header.count == 4 && header[0] == 0x50 && header[1] == 0x4B && header[2] == 0x03 && header[3] == 0x04
    }

    private static func extractZipArchiveToTempDirectory(_ zipURL: URL) -> URL? {
        guard let zipData = try? Data(contentsOf: zipURL), zipData.count >= 22 else { return nil }

        // Locate End of Central Directory (EOCD: 0x06054b50) scanning backwards
        let maxSearch = min(zipData.count, 65_557)
        let minOffset = zipData.count - maxSearch
        var eocdOffset: Int? = nil
        var cursor = zipData.count - 22
        while cursor >= minOffset {
            if readUInt32LE(zipData, at: cursor) == 0x06054b50 {
                eocdOffset = cursor
                break
            }
            cursor -= 1
        }
        guard let eocd = eocdOffset else { return nil }

        let totalEntries = Int(readUInt16LE(zipData, at: eocd + 10))
        let cdSize = Int(readUInt32LE(zipData, at: eocd + 12))
        let cdOffset = Int(readUInt32LE(zipData, at: eocd + 16))
        guard cdOffset >= 0, cdOffset + cdSize <= zipData.count else { return nil }

        let fm = FileManager.default
        let destRoot = fm.temporaryDirectory.appendingPathComponent("pbn-zip-\(UUID().uuidString)", isDirectory: true)
        do {
            try fm.createDirectory(at: destRoot, withIntermediateDirectories: true)
        } catch {
            return nil
        }

        var pos = cdOffset
        var extractedAny = false
        for _ in 0..<totalEntries {
            guard pos + 46 <= zipData.count,
                  readUInt32LE(zipData, at: pos) == 0x02014b50 else { break }

            let method = readUInt16LE(zipData, at: pos + 10)
            let compSize = Int(readUInt32LE(zipData, at: pos + 20))
            let uncompSize = Int(readUInt32LE(zipData, at: pos + 24))
            let nameLen = Int(readUInt16LE(zipData, at: pos + 28))
            let extraLen = Int(readUInt16LE(zipData, at: pos + 30))
            let commentLen = Int(readUInt16LE(zipData, at: pos + 32))
            let localHeaderOffset = Int(readUInt32LE(zipData, at: pos + 42))

            let nameStart = pos + 46
            let nameEnd = nameStart + nameLen
            guard nameEnd <= zipData.count else { break }
            let rawName = String(data: zipData.subdata(in: nameStart..<nameEnd), encoding: .utf8)
                ?? String(data: zipData.subdata(in: nameStart..<nameEnd), encoding: .isoLatin1)
                ?? ""

            pos = nameEnd + extraLen + commentLen

            // Skip directories, AppleDouble metadata, traversal paths, and overly large unrelated files
            guard !rawName.isEmpty,
                  !rawName.hasSuffix("/"),
                  !rawName.contains(".."),
                  !rawName.hasPrefix("__MACOSX/"),
                  !rawName.contains("/._"),
                  uncompSize <= 64_000_000,
                  compSize <= 64_000_000 else { continue }

            // Fast-filter: only inflate files that can hold Mi Fitness SQLite / YYKV / plist / json / log data
            let lowerPath = rawName.lowercased()
            let baseName = (lowerPath as NSString).lastPathComponent
            let isRelevant = baseName == "manifest.sqlite"
                || baseName == "manifest.sqlite-wal"
                || baseName == "manifest.sqlite-shm"
                || lowerPath.contains("registerlist")
                || lowerPath.contains("/data/")
                || baseName.hasSuffix(".sqlite")
                || baseName.hasSuffix(".sqlite-wal")
                || baseName.hasSuffix(".sqlite-shm")
                || baseName.hasSuffix(".plist")
                || baseName.hasSuffix(".json")
                || baseName.hasSuffix(".log")
                || baseName.hasSuffix(".txt")
                || baseName.contains("xiaomifit")
                || baseName.contains("device")
            guard isRelevant else { continue }

            guard localHeaderOffset + 30 <= zipData.count,
                  readUInt32LE(zipData, at: localHeaderOffset) == 0x04034b50 else { continue }
            let localNameLen = Int(readUInt16LE(zipData, at: localHeaderOffset + 26))
            let localExtraLen = Int(readUInt16LE(zipData, at: localHeaderOffset + 28))
            let dataStart = localHeaderOffset + 30 + localNameLen + localExtraLen
            let dataEnd = dataStart + compSize
            guard dataStart >= 0, dataEnd <= zipData.count else { continue }

            let payload = zipData.subdata(in: dataStart..<dataEnd)
            let outData: Data?
            if method == 0 {
                outData = payload
            } else if method == 8 {
                outData = inflateRawDeflate(payload, expectedSize: uncompSize)
            } else {
                outData = nil
            }

            guard let fileData = outData else { continue }
            let outURL = destRoot.appendingPathComponent(rawName)
            try? fm.createDirectory(at: outURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            if (try? fileData.write(to: outURL, options: .atomic)) != nil {
                extractedAny = true
            }
        }

        if !extractedAny {
            try? fm.removeItem(at: destRoot)
            return nil
        }
        return destRoot
    }

    private static func inflateRawDeflate(_ compressed: Data, expectedSize: Int) -> Data? {
        #if canImport(Compression)
        if compressed.isEmpty { return Data() }
        let dstCapacity = max(expectedSize + 64, 4096)
        let chunkSize = min(dstCapacity, 65_536)
        var output = Data()
        if expectedSize > 0 && expectedSize <= 64_000_000 {
            output.reserveCapacity(expectedSize)
        }

        let dummyPtr = UnsafeMutablePointer<UInt8>.allocate(capacity: 1)
        defer { dummyPtr.deallocate() }
        var stream = compression_stream(
            dst_ptr: dummyPtr,
            dst_size: 0,
            src_ptr: UnsafePointer(dummyPtr),
            src_size: 0,
            state: nil
        )
        guard compression_stream_init(&stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else {
            return nil
        }
        defer { compression_stream_destroy(&stream) }

        let dstBuf = UnsafeMutablePointer<UInt8>.allocate(capacity: chunkSize)
        defer { dstBuf.deallocate() }

        let ok: Bool = compressed.withUnsafeBytes { rawBuf in
            guard let srcBase = rawBuf.bindMemory(to: UInt8.self).baseAddress else { return false }
            stream.src_ptr = srcBase
            stream.src_size = compressed.count

            while true {
                stream.dst_ptr = dstBuf
                stream.dst_size = chunkSize
                let status = compression_stream_process(&stream, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
                let produced = chunkSize - stream.dst_size
                if produced > 0 {
                    output.append(dstBuf, count: produced)
                }
                if status == COMPRESSION_STATUS_END {
                    return true
                }
                if status == COMPRESSION_STATUS_ERROR {
                    return false
                }
                if produced == 0 && stream.src_size == 0 {
                    return false
                }
            }
        }
        return ok ? output : nil
        #else
        return nil
        #endif
    }

    private static func readUInt16LE(_ data: Data, at offset: Int) -> UInt16 {
        UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
    }

    private static func readUInt32LE(_ data: Data, at offset: Int) -> UInt32 {
        UInt32(data[offset])
            | (UInt32(data[offset + 1]) << 8)
            | (UInt32(data[offset + 2]) << 16)
            | (UInt32(data[offset + 3]) << 24)
    }

    private static func scanEmbeddedBinaryPlistsAndText(in data: Data) -> [DiscoveredBandKey] {
        var found: [DiscoveredBandKey] = []
        if let text = String(data: data, encoding: .isoLatin1) {
            found.append(contentsOf: extractFromText(text))
        }
        let magic = Data("bplist00".utf8)
        var searchStart = 0
        var scannedPlists = 0
        while searchStart < data.count && scannedPlists < 24,
              let range = data.range(of: magic, in: searchStart..<data.count) {
            scannedPlists += 1
            let maxLen = min(data.count - range.lowerBound, 65_536)
            let candidate = data.subdata(in: range.lowerBound..<(range.lowerBound + maxLen))
            if let root = try? PropertyListSerialization.propertyList(from: candidate, options: [], format: nil) {
                if let dict = root as? [String: Any], let objects = dict["$objects"] as? [Any] {
                    found.append(contentsOf: extractFromKeyedArchiverObjects(objects))
                } else {
                    collectFromPlainNode(root, into: &found)
                }
            }
            searchStart = range.upperBound
        }
        return found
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
