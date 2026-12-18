import Foundation
import CoreLocation

/// Parses coordinates or search queries shared or pasted from Google Maps / Apple Maps on iPhone.
/// Supports:
/// - `https://www.google.com/maps/dir//10.7769,106.7009`
/// - `https://www.google.com/maps/place/.../@10.7769,106.7009,17z`
/// - `https://maps.google.com/?q=10.7769,106.7009`
/// - `geo:10.7769,106.7009` or raw `"10.7769, 106.7009"`
/// - Short links `https://maps.app.goo.gl/...` (resolved asynchronously via HTTP HEAD/GET redirect)
public enum GoogleMapsLinkParser {

    public enum ParsedDestination: Sendable, Equatable {
        case coordinate(latitude: Double, longitude: Double, label: String?)
        case placeQuery(String)
    }

    public static func parse(_ input: String) -> ParsedDestination? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // 1. Direct "@lat,lon" or "q=lat,lon" or raw "lat, lon"
        let patterns = [
            #"@(-?\d{1,2}\.\d+),\s*(-?\d{1,3}\.\d+)"#,
            #"[?&](?:q|ll|daddr|destination)=(-?\d{1,2}\.\d+),\s*(-?\d{1,3}\.\d+)"#,
            #"/dir/[^/]*/(-?\d{1,2}\.\d+),\s*(-?\d{1,3}\.\d+)"#,
            #"^geo:(-?\d{1,2}\.\d+),\s*(-?\d{1,3}\.\d+)"#,
            #"^(-?\d{1,2}\.\d+)\s*,\s*(-?\d{1,3}\.\d+)$"#
        ]

        for pattern in patterns {
            if let rx = try? NSRegularExpression(pattern: pattern),
               let m = rx.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)),
               m.numberOfRanges >= 3,
               let r1 = Range(m.range(at: 1), in: trimmed),
               let r2 = Range(m.range(at: 2), in: trimmed),
               let lat = Double(trimmed[r1]),
               let lon = Double(trimmed[r2]),
               abs(lat) <= 90, abs(lon) <= 180 {
                let placeLabel = extractPlaceNameFromGoogleURL(trimmed)
                return .coordinate(latitude: lat, longitude: lon, label: placeLabel)
            }
        }

        // 2. Place name inside `/maps/place/<EncodedName>` or `?q=<EncodedQuery>`
        if let placeName = extractPlaceNameFromGoogleURL(trimmed), !placeName.isEmpty {
            return .placeQuery(placeName)
        }

        if let url = URL(string: trimmed),
           let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
           let q = comps.queryItems?.first(where: { ["q", "query", "destination", "daddr"].contains($0.name.lowercased()) })?.value,
           !q.isEmpty {
            return .placeQuery(q.replacingOccurrences(of: "+", with: " "))
        }

        // 3. Plain search query typed by user
        if !trimmed.lowercased().hasPrefix("http") {
            return .placeQuery(trimmed)
        }
        return nil
    }

    public static func resolveAndParse(_ input: String) async -> ParsedDestination? {
        if let immediate = parse(input) {
            return immediate
        }
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let host = url.host?.lowercased(),
              host.contains("goo.gl") || host.contains("google") || host.contains("maps.apple") else {
            return nil
        }

        var req = URLRequest(url: url)
        req.timeoutInterval = 8
        if let (_, response) = try? await URLSession.shared.data(for: req),
           let finalURL = response.url?.absoluteString {
            return parse(finalURL)
        }
        return nil
    }

    private static func extractPlaceNameFromGoogleURL(_ urlString: String) -> String? {
        let pattern = #"/maps/place/([^/@?]+)"#
        guard let rx = try? NSRegularExpression(pattern: pattern),
              let m = rx.firstMatch(in: urlString, range: NSRange(urlString.startIndex..<urlString.endIndex, in: urlString)),
              m.numberOfRanges >= 2,
              let r = Range(m.range(at: 1), in: urlString) else {
            return nil
        }
        let raw = String(urlString[r]).replacingOccurrences(of: "+", with: " ")
        return raw.removingPercentEncoding ?? raw
    }
}
