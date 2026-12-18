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
}

