import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Writes captures as HAR 1.2, one entry at a time to keep memory use low.
enum HARExporter {
    static func fileName(date: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return "MitmCat-\(formatter.string(from: date)).har"
    }

    static func write(_ captures: [Capture], to url: URL) throws {
        try Data().write(to: url)
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }

        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
        let creator = try json(["name": "MitmCat", "version": version])
        try handle.write(contentsOf: Data(#"{"log":{"version":"1.2","creator":"#.utf8) + creator + Data(#","entries":["#.utf8))

        let ordered = captures
            .map { (capture: $0, start: startDate(of: $0)) }
            .sorted { ($0.start, $0.capture.id) < ($1.start, $1.capture.id) }
        for (index, item) in ordered.enumerated() {
            try withPool {
                if index > 0 { try handle.write(contentsOf: Data(",\n".utf8)) }
                try handle.write(contentsOf: json(entry(item.capture, start: item.start)))
            }
        }
        try handle.write(contentsOf: Data("]}}\n".utf8))
    }

    // MARK: - Entries

    private static func entry(_ capture: Capture, start: Date) -> [String: Any] {
        let error = capture.error.flatMap { $0.isEmpty ? nil : $0 }
        // The proxy answers 502 itself when the server could not be reached.
        let hasResponse = error == nil || !capture.respHeaders.isEmpty
        var entry: [String: Any] = [
            "startedDateTime": isoString(start),
            "time": capture.durationMs,
            "request": request(capture),
            "response": response(capture, hasResponse: hasResponse),
            "cache": [String: Any](),
            // Only the total duration is measured.
            "timings": ["send": 0, "wait": capture.durationMs, "receive": 0],
        ]
        if let error { entry["_error"] = error }
        return entry
    }

    private static func request(_ capture: Capture) -> [String: Any] {
        var headers = capture.sortedReqHeaders
        if !headers.contains(where: { $0.key.lowercased() == "host" }) {
            // Go removes Host from the header map.
            headers.insert((key: "Host", value: authority(of: capture)), at: 0)
        }
        let cookies = Capture.headerValues(named: "cookie", in: capture.reqHeaders)
            .flatMap { $0.split(separator: ";") }
            .map { pair(String($0)) }
        var result: [String: Any] = [
            "method": capture.method,
            "url": capture.fullURL,
            "httpVersion": "HTTP/1.1",
            "cookies": cookies,
            "headers": pairs(headers),
            "queryString": query(capture.fullURL),
            "headersSize": -1,
            "bodySize": capture.reqSize,
        ]
        if capture.reqSize > 0 || !capture.reqPreview.isEmpty {
            let body = BodyLoader.load(capture, side: .request)
            var post: [String: Any] = ["mimeType": capture.requestContentType ?? "application/octet-stream"]
            if let text = body.text {
                post["text"] = text
            } else {
                // HAR has no standard field for binary request bodies.
                post["text"] = body.data.base64EncodedString()
                post["_encoding"] = "base64"
            }
            if let note = body.note { post["comment"] = note }
            result["postData"] = post
        }
        return result
    }

    private static func response(_ capture: Capture, hasResponse: Bool) -> [String: Any] {
        let body = BodyLoader.load(capture, side: .response)
        var content: [String: Any] = [
            "size": body.data.count,
            "mimeType": capture.responseContentType ?? "application/octet-stream",
        ]
        if let text = body.text {
            content["text"] = text
        } else {
            content["text"] = body.data.base64EncodedString()
            content["encoding"] = "base64"
        }
        if let note = body.note { content["comment"] = note }

        let status = hasResponse ? capture.status : 0
        let cookies = Capture.headerValues(named: "set-cookie", in: capture.respHeaders)
            .map { pair(String($0.prefix { $0 != ";" })) }
        return [
            "status": status,
            "statusText": status > 0 ? HTTPURLResponse.localizedString(forStatusCode: status) : "",
            "httpVersion": "HTTP/1.1",
            "cookies": cookies,
            "headers": pairs(capture.sortedRespHeaders),
            "content": content,
            "redirectURL": Capture.headerValues(named: "location", in: capture.respHeaders).first ?? "",
            "headersSize": -1,
            "bodySize": capture.respSize,
        ]
    }

    // MARK: - Fields

    private static func pairs(_ headers: [(key: String, value: String)]) -> [[String: String]] {
        headers.map { ["name": $0.key, "value": $0.value] }
    }

    private static func pair(_ raw: String) -> [String: String] {
        let parts = raw.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        return ["name": parts.first ?? "", "value": parts.count > 1 ? parts[1] : ""]
    }

    private static func query(_ url: String) -> [[String: String]] {
        guard let mark = url.firstIndex(of: "?") else { return [] }
        return url[url.index(after: mark)...].split(separator: "&").map { item in
            pair(String(item)).mapValues { value in
                let spaced = value.replacingOccurrences(of: "+", with: " ")
                return spaced.removingPercentEncoding ?? spaced
            }
        }
    }

    private static func authority(of capture: Capture) -> String {
        guard let start = capture.fullURL.range(of: "://")?.upperBound else { return capture.host }
        return String(capture.fullURL[start...].prefix { $0 != "/" && $0 != "?" })
    }

    /// Captures are stamped when they finish, while HAR needs the start.
    private static func startDate(of capture: Capture) -> Date {
        finishDate(capture.time).addingTimeInterval(-Double(capture.durationMs) / 1000)
    }

    /// Go writes up to nine fractional digits, so the fraction is parsed separately.
    private static func finishDate(_ raw: String) -> Date {
        let parser = ISO8601DateFormatter()
        guard let dot = raw.firstIndex(of: ".") else {
            return parser.date(from: raw) ?? Date(timeIntervalSince1970: 0)
        }
        let digits = raw[raw.index(after: dot)...].prefix { $0.isNumber }
        let base = String(raw[..<dot]) + String(raw[digits.endIndex...])
        guard let date = parser.date(from: base) else { return Date(timeIntervalSince1970: 0) }
        return date.addingTimeInterval(Double("0.\(digits)") ?? 0)
    }

    private static func isoString(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss.SSS'Z'"
        // DateFormatter truncates, so round to whole milliseconds first.
        let millis = (date.timeIntervalSince1970 * 1000).rounded()
        return formatter.string(from: Date(timeIntervalSince1970: (millis + 0.1) / 1000))
    }

    private static func json(_ object: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
    }

    private static func withPool(_ work: () throws -> Void) rethrows {
        #if canImport(Darwin)
        try autoreleasepool(invoking: work)
        #else
        try work()
        #endif
    }
}
