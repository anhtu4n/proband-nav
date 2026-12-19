import XCTest
import SQLite3
#if canImport(ImageIO)
import ImageIO
#endif
@testable import ProBandNavCore

final class ProtocolAndMapTests: XCTestCase {

    func testCrc16ArcStandardVector() {
        let crc = XiaomiCrypto.crc16Arc(Data("123456789".utf8))
        XCTAssertEqual(crc, 0xBB3D)
    }

    func testFnv1aCrossLanguageParity() {
        let digest = XiaomiCrypto.fnv1aHex(Data("ProBandNav-Band9Pro".utf8))
        XCTAssertEqual(digest, "c2569932")
    }

    func testV2FrameReassemblyAcrossFragmentedBleNotifications() {
        let f1 = XiaomiWireProtocol.V2Frame.sessionConfigStart()
        let f2 = XiaomiWireProtocol.V2Frame(type: .data, sequence: 7, payload: Data([0x01, 0x02, 0xAA, 0xBB]))
        let stream = f1.encode() + f2.encode()

        let reassembler = XiaomiWireProtocol.FrameReassembler()
        var decoded: [XiaomiWireProtocol.V2Frame] = []
        var idx = 0
        while idx < stream.count {
            let end = min(stream.count, idx + 5)
            decoded.append(contentsOf: reassembler.push(stream.subdata(in: idx..<end)))
            idx = end
        }
        XCTAssertEqual(decoded, [f1, f2])
    }

    func testTrueBlackDarkMiniMapWithRealRoadTiersAndHazards() {
        // Pure True-Black (#000000) must sit at palette index 0 for 0 mA AMOLED power draw
        XCTAssertEqual(DarkMiniMapEncoder.palette[0].0, 0)
        XCTAssertEqual(DarkMiniMapEncoder.palette[0].1, 0)
        XCTAssertEqual(DarkMiniMapEncoder.palette[0].2, 0)

        let center = DarkMiniMapEncoder.GeoPoint(latitude: 10.7769, longitude: 106.7009)
        let route = [
            DarkMiniMapEncoder.GeoPoint(latitude: 10.7755, longitude: 106.6995),
            DarkMiniMapEncoder.GeoPoint(latitude: 10.7769, longitude: 106.7009),
            DarkMiniMapEncoder.GeoPoint(latitude: 10.7782, longitude: 106.7002),
            DarkMiniMapEncoder.GeoPoint(latitude: 10.7790, longitude: 106.7020)
        ]
        let roads = [
            DarkMiniMapEncoder.RoadPolyline(points: [
                .init(latitude: 10.7769, longitude: 106.6980),
                .init(latitude: 10.7769, longitude: 106.7035)
            ], tier: 4),
            DarkMiniMapEncoder.RoadPolyline(points: [
                .init(latitude: 10.7755, longitude: 106.7005),
                .init(latitude: 10.7785, longitude: 106.7005)
            ], tier: 1)
        ]
        let hazards = [
            DarkMiniMapEncoder.MapHazardMarker(coordinate: .init(latitude: 10.7780, longitude: 106.7003), isSpeedCamera: true),
            DarkMiniMapEncoder.MapHazardMarker(coordinate: .init(latitude: 10.7769, longitude: 106.7009), isSpeedCamera: false)
        ]
        let scene = DarkMiniMapEncoder.renderScene(
            sceneId: "s2",
            center: center,
            metersPerPixel: 0.85,
            roads: roads,
            hazards: hazards,
            routePoints: route,
            currentRouteIndex: 1,
            destination: route.last
        )
        XCTAssertEqual(Array(scene.pngData.prefix(4)), [137, 80, 78, 71])
        XCTAssertLessThan(scene.pngData.count, 12_288)
        XCTAssertEqual(scene.pngData[24], 4)
        XCTAssertEqual(scene.pngData[25], 3)
        #if canImport(ImageIO)
        let src = CGImageSourceCreateWithData(scene.pngData as CFData, nil)
        XCTAssertNotNil(src)
        if let src {
            let decoded = CGImageSourceCreateImageAtIndex(src, 0, nil)
            XCTAssertNotNil(decoded)
            XCTAssertEqual(decoded?.width, 480)
            XCTAssertEqual(decoded?.height, 480)
        }
        #endif
    }

    func testOverpassParserExtractsSpeedLimitsTrafficLightsAndCameras() {
        let sampleOverpass = """
        {
          "elements": [
            {
              "type": "way",
              "id": 101,
              "tags": { "highway": "primary", "name": "Đường Võ Văn Kiệt", "maxspeed": "60" },
              "geometry": [
                { "lat": 10.7710, "lon": 106.7050 },
                { "lat": 10.7720, "lon": 106.7090 }
              ]
            },
            {
              "type": "node",
              "id": 202,
              "lat": 10.7715,
              "lon": 106.7070,
              "tags": { "highway": "traffic_signals" }
            },
            {
              "type": "node",
              "id": 303,
              "lat": 10.7718,
              "lon": 106.7082,
              "tags": { "highway": "speed_camera", "maxspeed": "60" }
            }
          ]
        }
        """.data(using: .utf8)!

        let parsed = OSMCorridorSafetyEngine.parseOverpassJSON(sampleOverpass, cellKey: "430_4268")
        XCTAssertNotNil(parsed)
        XCTAssertEqual(parsed?.roads.count, 1)
        XCTAssertEqual(parsed?.roads.first?.maxSpeedKmh, 60)
        XCTAssertEqual(parsed?.hazards.count, 2)
    }

    func testGoogleMapsLinkParserVariants() {
        XCTAssertEqual(
            GoogleMapsLinkParser.parse("https://www.google.com/maps/place/Ben+Thanh+Market/@10.7725,106.6980,17z"),
            .coordinate(latitude: 10.7725, longitude: 106.6980, label: "Ben Thanh Market")
        )
    }

    func testMiFitnessNSKeyedArchiverAndSQLiteWALExtraction() throws {
        let fm = FileManager.default
        let sandbox = fm.temporaryDirectory.appendingPathComponent("MiFitnessTest-\(UUID().uuidString)", isDirectory: true)
        let regDir = sandbox
            .appendingPathComponent("MHWCahe", isDirectory: true)
            .appendingPathComponent("123456789", isDirectory: true)
            .appendingPathComponent("VirtualDevice_registerList", isDirectory: true)
        try fm.createDirectory(at: regDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: sandbox) }

        let expectedHex = "a1b2c3d4e5f60718293a4b5c6d7e8f90"
        let deviceList: [[String: Any]] = [
            [
                "name": "Xiaomi Smart Band 9 Pro",
                "model": "miwear.watch.n65",
                "mac": "DC:23:4E:88:9A:BC",
                "encryptKey": expectedHex
            ]
        ]
        let archivedBplist = try NSKeyedArchiver.archivedData(
            withRootObject: deviceList,
            requiringSecureCoding: false
        )
        // Verify this really produced an NSKeyedArchiver binary plist ("bplist00")
        XCTAssertEqual(String(data: archivedBplist.prefix(6), encoding: .ascii), "bplist")

        let dbPath = regDir.appendingPathComponent("manifest.sqlite").path
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(dbPath, &db), SQLITE_OK)
        // Enable WAL mode and keep connection open so row stays uncheckpointed in manifest.sqlite-wal!
        XCTAssertEqual(sqlite3_exec(db, "PRAGMA journal_mode=WAL;", nil, nil, nil), SQLITE_OK)
        XCTAssertEqual(
            sqlite3_exec(
                db,
                "CREATE TABLE manifest (key TEXT PRIMARY KEY, filename TEXT, size INTEGER, inline_data BLOB, modification_time INTEGER, last_access_time INTEGER, extended_data BLOB);",
                nil, nil, nil
            ),
            SQLITE_OK
        )

        var stmt: OpaquePointer?
        let insertSQL = "INSERT INTO manifest (key, filename, size, inline_data) VALUES ('registerList_sg', NULL, ?, ?);"
        XCTAssertEqual(sqlite3_prepare_v2(db, insertSQL, -1, &stmt, nil), SQLITE_OK)
        sqlite3_bind_int(stmt, 1, Int32(archivedBplist.count))
        _ = archivedBplist.withUnsafeBytes { ptr in
            sqlite3_bind_blob(stmt, 2, ptr.baseAddress, Int32(archivedBplist.count), unsafeBitCast(-1, to: sqlite3_destructor_type.self))
        }
        XCTAssertEqual(sqlite3_step(stmt), SQLITE_DONE)
        sqlite3_finalize(stmt)

        // Extract while `db` is STILL open (data lives in manifest.sqlite-wal, just like live iOS Mi Fitness!)
        let report = MiFitnessKeyExtractor.extractKeysWithReport(from: sandbox)
        sqlite3_close(db)

        XCTAssertEqual(report.manifestsFoundCount, 1)
        XCTAssertEqual(report.keys.count, 1)
        XCTAssertEqual(report.keys.first?.hexKey, expectedHex)
        XCTAssertEqual(report.keys.first?.name, "Xiaomi Smart Band 9 Pro")
        XCTAssertEqual(report.keys.first?.isProBand, true)
        XCTAssertEqual(report.keys.first?.macSuffix, "9A:BC")
    }

    func testMiFitnessZipArchiveAndMultiFileWALExtraction() throws {
        #if os(macOS)
        let fm = FileManager.default
        let sandbox = fm.temporaryDirectory.appendingPathComponent("MiFitnessZipTest-\(UUID().uuidString)", isDirectory: true)
        let regDir = sandbox
            .appendingPathComponent("MHWCahe", isDirectory: true)
            .appendingPathComponent("987654321", isDirectory: true)
            .appendingPathComponent("VirtualDevice_registerList", isDirectory: true)
        try fm.createDirectory(at: regDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: sandbox) }

        let expectedHex = "11223344556677889900aabbccddeeff"
        let deviceList: [[String: Any]] = [
            [
                "name": "Xiaomi Smart Band 9 Pro",
                "model": "miwear.watch.n65",
                "mac": "AA:BB:CC:DD:EE:FF",
                "encryptKey": expectedHex
            ]
        ]
        let archivedBplist = try NSKeyedArchiver.archivedData(
            withRootObject: deviceList,
            requiringSecureCoding: false
        )

        let dbURL = regDir.appendingPathComponent("manifest.sqlite")
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(dbURL.path, &db), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(db, "PRAGMA journal_mode=WAL;", nil, nil, nil), SQLITE_OK)
        XCTAssertEqual(
            sqlite3_exec(
                db,
                "CREATE TABLE manifest (key TEXT PRIMARY KEY, filename TEXT, size INTEGER, inline_data BLOB);",
                nil, nil, nil
            ),
            SQLITE_OK
        )
        var stmt: OpaquePointer?
        XCTAssertEqual(
            sqlite3_prepare_v2(db, "INSERT INTO manifest (key, filename, size, inline_data) VALUES ('registerList_sg', NULL, ?, ?);", -1, &stmt, nil),
            SQLITE_OK
        )
        sqlite3_bind_int(stmt, 1, Int32(archivedBplist.count))
        _ = archivedBplist.withUnsafeBytes { ptr in
            sqlite3_bind_blob(stmt, 2, ptr.baseAddress, Int32(archivedBplist.count), unsafeBitCast(-1, to: sqlite3_destructor_type.self))
        }
        XCTAssertEqual(sqlite3_step(stmt), SQLITE_DONE)
        sqlite3_finalize(stmt)

        // Test 1: Multi-file staging (`asCopy: true` picking manifest.sqlite + manifest.sqlite-wal + -shm)
        let walURL = URL(fileURLWithPath: dbURL.path + "-wal")
        let shmURL = URL(fileURLWithPath: dbURL.path + "-shm")
        var multiInputs = [dbURL]
        if fm.fileExists(atPath: walURL.path) { multiInputs.append(walURL) }
        if fm.fileExists(atPath: shmURL.path) { multiInputs.append(shmURL) }

        let multiReport = MiFitnessKeyExtractor.extractKeysWithReport(fromMultiple: multiInputs)
        XCTAssertEqual(multiReport.keys.first?.hexKey, expectedHex)

        // Test 2: Genuine DEFLATE `.zip` archive (like Apple Files app -> Compress / Nén)
        let zipURL = sandbox.appendingPathComponent("MHWCahe.zip")
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        proc.currentDirectoryURL = sandbox
        proc.arguments = ["-r", "-q", zipURL.path, "MHWCahe"]
        try proc.run()
        proc.waitUntilExit()
        sqlite3_close(db)

        XCTAssertEqual(proc.terminationStatus, 0)
        let zipReport = MiFitnessKeyExtractor.extractKeysWithReport(from: zipURL)
        XCTAssertEqual(zipReport.manifestsFoundCount, 1)
        XCTAssertEqual(zipReport.keys.count, 1)
        XCTAssertEqual(zipReport.keys.first?.hexKey, expectedHex)
        XCTAssertEqual(zipReport.keys.first?.isProBand, true)
        #endif
    }

    func testSideloadProvisioningHealthEvaluation() {
        let wildcard = MiFitnessKeyExtractor.evaluateProvisioningHealth(
            bundleId: "com.probandnav.ios",
            fullApplicationIdentifier: "ABCDE12345.*"
        )
        XCTAssertFalse(wildcard.hasBundleIdMismatch)

        let matchingFixed = MiFitnessKeyExtractor.evaluateProvisioningHealth(
            bundleId: "com.probandnav.ios",
            fullApplicationIdentifier: "ABCDE12345.com.probandnav.ios"
        )
        XCTAssertFalse(matchingFixed.hasBundleIdMismatch)

        let mismatchedFixed = MiFitnessKeyExtractor.evaluateProvisioningHealth(
            bundleId: "com.probandnav.ios",
            fullApplicationIdentifier: "ABCDE12345.com.enterprise.fixedapp"
        )
        XCTAssertTrue(mismatchedFixed.hasBundleIdMismatch)
        XCTAssertEqual(mismatchedFixed.profileAppId, "com.enterprise.fixedapp")
        XCTAssertNotNil(mismatchedFixed.summaryNote)
    }

    func testChannel2RpkSliceRespectsExpectedSliceLengthMinusHeader() {
        let fakeRpk = Data(repeating: 0x5A, count: 15_000)
        let md5 = XiaomiCrypto.md5(fakeRpk)
        let expectedSliceLen = 2048
        let parts = XiaomiWireProtocol.buildChannel2UploadParts(
            rpkData: fakeRpk,
            md5: md5,
            chunkSize: expectedSliceLen
        )
        XCTAssertGreaterThan(parts.count, 7)
        for part in parts {
            // V2 Channel-2 frame payload = 2 bytes (channel 0x02 + opcode 0x01) + part.count
            XCTAssertLessThanOrEqual(
                2 + part.count,
                expectedSliceLen,
                "Channel-2 frame payload must NEVER exceed Band's expected_slice_length"
            )
        }
    }

    func testRpkLaunchUsesCanonicalHapPageUriAndInstallResultParser() {
        let fp = Data([0xDE, 0xAD, 0xBE, 0xEF])
        let launchCmd = XiaomiWireProtocol.buildRpkLaunch(
            packageName: XiaomiWireProtocol.targetRpkPackage,
            fingerprint: fp
        )
        let top = XiaomiWireProtocol.ProtoReader.parse(launchCmd)
        XCTAssertEqual(top.first(where: { $0.number == 1 })?.varint, 20)
        XCTAssertEqual(top.first(where: { $0.number == 2 })?.varint, 4)
        let rpkBytes = top.first(where: { $0.number == 22 })?.bytes
        XCTAssertNotNil(rpkBytes)
        let launchBytes = rpkBytes.flatMap { XiaomiWireProtocol.ProtoReader.parse($0).first(where: { $0.number == 6 })?.bytes }
        XCTAssertNotNil(launchBytes)
        let uriData = launchBytes.flatMap { XiaomiWireProtocol.ProtoReader.parse($0).first(where: { $0.number == 2 })?.bytes }
        let uriString = uriData.flatMap { String(data: $0, encoding: .utf8) }
        XCTAssertEqual(uriString, "hap://app/com.probandnav.map/pages/index")

        // Verify 20/2 install_result parser handles both 0 (OK) and non-zero error codes
        var okReply = XiaomiWireProtocol.ProtoWriter()
        okReply.writeUInt32(1, 20)
        okReply.writeUInt32(2, 2)
        okReply.writeMessage(22) { r in
            r.writeMessage(4) { res in
                res.writeUInt32(1, 0)
            }
        }
        XCTAssertEqual(XiaomiWireProtocol.parseRpkInstallResult(okReply.data), 0)

        var errReply = XiaomiWireProtocol.ProtoWriter()
        errReply.writeUInt32(1, 20)
        errReply.writeUInt32(2, 2)
        errReply.writeMessage(22) { r in
            r.writeMessage(4) { res in
                res.writeString(1, "com.probandnav.map")
                res.writeUInt32(2, 2)
            }
        }
        XCTAssertEqual(XiaomiWireProtocol.parseRpkInstallResult(errReply.data), 2)
    }

    func testNativeGlobalBand9ProHudNotificationAndVibrateEncoding() throws {
        let fixedDate = Date(timeIntervalSince1970: 1_766_112_305)
        let notif = XiaomiWireProtocol.buildLiveNavigationNotification(
            title: "↱ 120m • Rẽ phải",
            body: "Đ. Nguyễn Huệ\n44/50 km/h • ETA 18:30",
            subTitle: "44/50 km/h • ETA 18:30",
            date: fixedDate
        )
        let top = XiaomiWireProtocol.ProtoReader.parse(notif)
        XCTAssertEqual(top.first(where: { $0.number == 1 })?.varint, 7)
        XCTAssertEqual(top.first(where: { $0.number == 2 })?.varint, 0)

        // Vela / HyperOS NotifyData sits directly under notification(9).data(1) with all 10 proto2 required fields
        let n9 = try XCTUnwrap(top.first(where: { $0.number == 9 })?.bytes)
        let data1 = try XCTUnwrap(XiaomiWireProtocol.ProtoReader.parse(n9).first(where: { $0.number == 1 })?.bytes)
        let fields = XiaomiWireProtocol.ProtoReader.parse(data1)

        let appId = fields.first(where: { $0.number == 1 })?.bytes.flatMap { String(data: $0, encoding: .utf8) }
        let appName = fields.first(where: { $0.number == 2 })?.bytes.flatMap { String(data: $0, encoding: .utf8) }
        let title = fields.first(where: { $0.number == 3 })?.bytes.flatMap { String(data: $0, encoding: .utf8) }
        let subTitle = fields.first(where: { $0.number == 4 })?.bytes.flatMap { String(data: $0, encoding: .utf8) }
        let ts = fields.first(where: { $0.number == 6 })?.bytes.flatMap { String(data: $0, encoding: .utf8) }
        let uid = fields.first(where: { $0.number == 7 })?.varint
        let appGroup = fields.first(where: { $0.number == 9 })?.bytes.flatMap { String(data: $0, encoding: .utf8) }
        let callNumber = fields.first(where: { $0.number == 10 })?.bytes.flatMap { String(data: $0, encoding: .utf8) }
        let key = fields.first(where: { $0.number == 12 })?.bytes.flatMap { String(data: $0, encoding: .utf8) }

        XCTAssertEqual(appId, "moe.astralsight.astrobox.plugin.probandnav")
        XCTAssertEqual(appName, "ProBandNav")
        XCTAssertEqual(title, "↱ 120m • Rẽ phải")
        XCTAssertEqual(subTitle, "44/50 km/h • ETA 18:30")
        XCTAssertEqual(ts?.count, 15) // yyyyMMdd'T'HHmmss (always 15 chars in 24h POSIX)
        XCTAssertTrue(ts?.contains("T") == true)
        XCTAssertEqual(uid, UInt64(XiaomiWireProtocol.liveNavigationNotificationId))
        XCTAssertEqual(appGroup, "probandnav")
        XCTAssertEqual(callNumber, "") // proto2 required call_number MUST be serialized on wire even when empty!
        XCTAssertEqual(key, "probandnav:7701")

        // Verify Command 7/1 REMOVE_NOTIFY uses notification(9).id(2) with required app_group=3
        let dismiss = XiaomiWireProtocol.buildDismissNavigationNotification()
        let dTop = XiaomiWireProtocol.ProtoReader.parse(dismiss)
        XCTAssertEqual(dTop.first(where: { $0.number == 1 })?.varint, 7)
        XCTAssertEqual(dTop.first(where: { $0.number == 2 })?.varint, 1)
        let dn9 = try XCTUnwrap(dTop.first(where: { $0.number == 9 })?.bytes)
        let id2 = try XCTUnwrap(XiaomiWireProtocol.ProtoReader.parse(dn9).first(where: { $0.number == 2 })?.bytes)
        let idFields = XiaomiWireProtocol.ProtoReader.parse(id2)
        XCTAssertEqual(idFields.first(where: { $0.number == 3 })?.bytes.flatMap { String(data: $0, encoding: .utf8) }, "probandnav")

        // Verify Command 7/7 SET_AUTO_SCREEN
        let wakeCmd = XiaomiWireProtocol.buildSetNotificationWakeScreen(enabled: true)
        let wTop = XiaomiWireProtocol.ProtoReader.parse(wakeCmd)
        XCTAssertEqual(wTop.first(where: { $0.number == 1 })?.varint, 7)
        XCTAssertEqual(wTop.first(where: { $0.number == 2 })?.varint, 7)

        // Legacy v2.3 JSON without `bandDisplayMode` must decode cleanly to `.hybridAuto` & `mirrorToIosAncsWhenRpkClosed = true`
        let legacyJson = #"{"masterVibrate":true,"speedToleranceKmh":4}"#.data(using: .utf8)!
        let decodedSettings = try JSONDecoder().decode(RiderSmartSettings.self, from: legacyJson)
        XCTAssertEqual(decodedSettings.bandDisplayMode, .hybridAuto)
        XCTAssertEqual(decodedSettings.mirrorToIosAncsWhenRpkClosed, true)
        XCTAssertEqual(decodedSettings.speedToleranceKmh, 4)
    }
}

