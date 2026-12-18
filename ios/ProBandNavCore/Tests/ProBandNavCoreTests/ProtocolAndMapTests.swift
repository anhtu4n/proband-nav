import XCTest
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
}
