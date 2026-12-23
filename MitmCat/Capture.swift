import Foundation

struct Capture: Codable, Identifiable, Hashable {
    let id: Int64
    let time: String
    let method: String
    let scheme: String
    let host: String
    let path: String
    let status: Int
    let durationMs: Int64
    let reqSize: Int64
    let respSize: Int64
    let reqHeaders: [String: [String]]
    let respHeaders: [String: [String]]
    let reqPreview: String
    let respPreview: String
    let error: String?
    // Missing in history saved by older versions.
    var url: String? = nil
    var reqBodyFile: String? = nil
    var respBodyFile: String? = nil
    var reqBodyTruncated: Bool? = nil
    var respBodyTruncated: Bool? = nil

    var bodyFileNames: [String] {
        [reqBodyFile, respBodyFile].compactMap { $0 }
    }

    var displayTitle: String {
        "\(method) \(host)\(path)"
    }

    var fullURL: String {
        url ?? "\(scheme)://\(host)\(path)"
    }

    var fingerprint: String {
        "\(id)|\(time)|\(method)|\(scheme)|\(host)|\(path)|\(status)|\(reqSize)|\(respSize)"
    }

    var isHTTPS: Bool {
        scheme.lowercased() == "https"
    }

    var hasError: Bool {
        status == 0 || status >= 400 || !(error?.isEmpty ?? true)
    }

    var statusLabel: String {
        status > 0 ? "\(status)" : "ERR"
    }

    var parsedDate: Date? {
        Self.parseDate(time)
    }

    var shortTime: String {
        guard let date = parsedDate else { return time }
        return Self.shortTimeFormatter.string(from: date)
    }

    var compactDateTime: String {
        guard let date = parsedDate else { return time }
        return Self.compactDateTimeFormatter.string(from: date)
    }

    var detailedTime: String {
        guard let date = parsedDate else { return time }
        return Self.detailedTimeFormatter.string(from: date)
    }

    var formattedDuration: String {
        if durationMs >= 1000 {
            return String(format: "%.2f s", Double(durationMs) / 1000.0)
        }
        return "\(durationMs) ms"
    }

    var formattedReqSize: String {
        Self.formatBytes(reqSize)
    }

    var formattedRespSize: String {
        Self.formatBytes(respSize)
    }

    var responseContentType: String? {
        Self.headerValue(named: "content-type", in: respHeaders)
    }

    var requestContentType: String? {
        Self.headerValue(named: "content-type", in: reqHeaders)
    }

    var shortContentType: String? {
        guard let raw = responseContentType?.lowercased() else { return nil }
        let mime = raw.split(separator: ";").first.map { $0.trimmingCharacters(in: .whitespaces) } ?? raw
        if mime.contains("json") { return "JSON" }
        if mime.contains("html") { return "HTML" }
        if mime.contains("javascript") || mime.contains("ecmascript") { return "JS" }
        if mime.contains("css") { return "CSS" }
        if mime.contains("xml") { return "XML" }
        if mime.hasPrefix("image/") { return "IMG" }
        if mime.hasPrefix("video/") { return "VID" }
        if mime.hasPrefix("audio/") { return "AUD" }
        if mime.hasPrefix("font/") { return "FONT" }
        if mime.contains("protobuf") || mime.contains("grpc") { return "PROTO" }
        if mime.hasPrefix("text/") { return "TEXT" }
        if mime.contains("octet-stream") { return "BIN" }
        return mime.split(separator: "/").last.map { String($0).uppercased() }
    }

    var isJSONResponse: Bool {
        if let ct = responseContentType?.lowercased(), ct.contains("json") {
            return true
        }
        let trimmed = respPreview.trimmingCharacters(in: .whitespacesAndNewlines)
        return (trimmed.hasPrefix("{") && trimmed.hasSuffix("}"))
            || (trimmed.hasPrefix("[") && trimmed.hasSuffix("]"))
    }

    var isJSONRequest: Bool {
        if let ct = requestContentType?.lowercased(), ct.contains("json") {
            return true
        }
        let trimmed = reqPreview.trimmingCharacters(in: .whitespacesAndNewlines)
        return (trimmed.hasPrefix("{") && trimmed.hasSuffix("}"))
            || (trimmed.hasPrefix("[") && trimmed.hasSuffix("]"))
    }

    var sortedReqHeaders: [(key: String, value: String)] {
        Self.flattenedHeaders(reqHeaders)
    }

    var sortedRespHeaders: [(key: String, value: String)] {
        Self.flattenedHeaders(respHeaders)
    }

    var cURLCommand: String {
        var parts: [String] = ["curl"]
        let upperMethod = method.uppercased()
        if upperMethod != "GET" {
            parts.append("-X \(upperMethod)")
        }
        let excludedHeaders: Set<String> = ["host", "content-length", "connection", "proxy-connection"]
        for header in sortedReqHeaders {
            if excludedHeaders.contains(header.key.lowercased()) {
                continue
            }
            let escaped = Self.shellEscape("\(header.key): \(header.value)")
            parts.append("-H \(escaped)")
        }
        if !reqPreview.isEmpty && !Self.isBinaryPreview(reqPreview) {
            parts.append("--data-raw \(Self.shellEscape(reqPreview))")
        }
        parts.append(Self.shellEscape(fullURL))
        return parts.joined(separator: " \\\n  ")
    }

    var detailText: String {
        var lines: [String] = []
        lines.append("\(method) \(fullURL)")
        lines.append("Status: \(statusLabel)")
        lines.append("Time: \(time)")
        lines.append("Duration: \(formattedDuration)")
        lines.append("Request size: \(reqSize) bytes")
        lines.append("Response size: \(respSize) bytes")
        if let error, !error.isEmpty {
            lines.append("Error: \(error)")
        }
        lines.append("")
        lines.append("--- Request headers ---")
        lines.append(Self.formatHeaders(reqHeaders))
        if !reqPreview.isEmpty {
            lines.append("")
            lines.append("--- Request body ---")
            lines.append(reqPreview)
        }
        lines.append("")
        lines.append("--- Response headers ---")
        lines.append(Self.formatHeaders(respHeaders))
        if !respPreview.isEmpty {
            lines.append("")
            lines.append("--- Response body ---")
            lines.append(respPreview)
        }
        return lines.joined(separator: "\n")
    }

    func matches(query: String) -> Bool {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return true }
        return host.localizedCaseInsensitiveContains(q)
            || path.localizedCaseInsensitiveContains(q)
            || method.localizedCaseInsensitiveContains(q)
            || statusLabel.localizedCaseInsensitiveContains(q)
            || (shortContentType?.localizedCaseInsensitiveContains(q) ?? false)
            || (error?.localizedCaseInsensitiveContains(q) ?? false)
    }

    static func isBinaryPreview(_ text: String) -> Bool {
        text.hasPrefix("[binary ")
    }

    static func prettyJSON(from raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isBinaryPreview(trimmed) else { return nil }
        guard let data = trimmed.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]),
              JSONSerialization.isValidJSONObject(object),
              let prettyData = try? JSONSerialization.data(
                  withJSONObject: object,
                  options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
              ),
              let prettyString = String(data: prettyData, encoding: .utf8)
        else {
            return nil
        }
        return prettyString
    }

    static func formatBytes(_ bytes: Int64) -> String {
        if bytes < 1024 {
            return "\(bytes) B"
        }
        let kb = Double(bytes) / 1024.0
        if kb < 1024.0 {
            return kb >= 100 ? String(format: "%.0f KB", kb) : String(format: "%.1f KB", kb)
        }
        let mb = kb / 1024.0
        return mb >= 100 ? String(format: "%.0f MB", mb) : String(format: "%.2f MB", mb)
    }

    static func formatHeaders(_ headers: [String: [String]]) -> String {
        flattenedHeaders(headers)
            .map { "\($0.key): \($0.value)" }
            .joined(separator: "\n")
    }

    private static func flattenedHeaders(_ headers: [String: [String]]) -> [(key: String, value: String)] {
        headers.keys.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }.flatMap { key in
            (headers[key] ?? []).map { (key: key, value: $0) }
        }
    }

    private static func headerValue(named name: String, in headers: [String: [String]]) -> String? {
        headerValues(named: name, in: headers).first
    }

    static func headerValues(named name: String, in headers: [String: [String]]) -> [String] {
        let target = name.lowercased()
        return headers.filter { $0.key.lowercased() == target }.flatMap(\.value)
    }

    private static func shellEscape(_ value: String) -> String {
        "'\(value.replacingOccurrences(of: "'", with: "'\\''"))'"
    }

    private static func parseDate(_ raw: String) -> Date? {
        if let date = isoFormatterFractional.date(from: raw) {
            return date
        }
        return isoFormatterBasic.date(from: raw)
    }

    private static let isoFormatterFractional: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private static let isoFormatterBasic: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    private static let shortTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()

    private static let compactDateTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "MM-dd HH:mm:ss"
        return formatter
    }()

    private static let detailedTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return formatter
    }()
}

#if DEBUG
extension Capture {
    static let previewSamples: [Capture] = [
        Capture(
            id: 105,
            time: "2026-12-23T14:40:12.482Z",
            method: "POST",
            scheme: "https",
            host: "api.github.com",
            path: "/graphql",
            status: 200,
            durationMs: 148,
            reqSize: 412,
            respSize: 18420,
            reqHeaders: [
                "Accept": ["application/json"],
                "Authorization": ["Bearer ghp_xxxxxxxxxxxx"],
                "Content-Type": ["application/json"],
                "User-Agent": ["MitmCat/1.0 iOS"],
            ],
            respHeaders: [
                "Cache-Control": ["no-cache"],
                "Content-Type": ["application/json; charset=utf-8"],
                "X-RateLimit-Remaining": ["4981"],
            ],
            reqPreview: #"{"query":"query { viewer { login repositories(first: 5) { nodes { name stargazerCount } } } }"}"#,
            respPreview: #"{"data":{"viewer":{"login":"vincent","repositories":{"nodes":[{"name":"MitmCat","stargazerCount":128,"private":false},{"name":"ProxyKit","stargazerCount":42,"private":true}]}}}}"#,
            error: nil
        ),
        Capture(
            id: 104,
            time: "2026-12-23T14:40:09.120Z",
            method: "GET",
            scheme: "https",
            host: "cdn.jsdelivr.net",
            path: "/npm/tailwindcss@4.0.0/index.css",
            status: 304,
            durationMs: 36,
            reqSize: 188,
            respSize: 0,
            reqHeaders: ["If-None-Match": ["\"abc123\""]],
            respHeaders: ["Content-Type": ["text/css; charset=utf-8"], "ETag": ["\"abc123\""]],
            reqPreview: "",
            respPreview: "",
            error: nil
        ),
        Capture(
            id: 103,
            time: "2026-12-23T14:39:58.801Z",
            method: "DELETE",
            scheme: "https",
            host: "api.example.com",
            path: "/v2/sessions/982341?force=true",
            status: 401,
            durationMs: 214,
            reqSize: 164,
            respSize: 142,
            reqHeaders: ["Accept": ["application/json"]],
            respHeaders: ["Content-Type": ["application/json"]],
            reqPreview: "",
            respPreview: #"{"error":"unauthorized","message":"Session token has expired","code":40102}"#,
            error: nil
        ),
        Capture(
            id: 102,
            time: "2026-12-23T14:39:51.004Z",
            method: "GET",
            scheme: "http",
            host: "captive.apple.com",
            path: "/hotspot-detect.html",
            status: 200,
            durationMs: 52,
            reqSize: 120,
            respSize: 67,
            reqHeaders: ["User-Agent": ["CaptiveNetworkSupport-485.100.1 wispr"]],
            respHeaders: ["Content-Type": ["text/html"]],
            reqPreview: "",
            respPreview: "<HTML><HEAD><TITLE>Success</TITLE></HEAD><BODY>Success</BODY></HTML>",
            error: nil
        ),
        Capture(
            id: 101,
            time: "2026-12-23T14:39:44.910Z",
            method: "PUT",
            scheme: "https",
            host: "telemetry.internal.dev",
            path: "/v1/events/batch",
            status: 0,
            durationMs: 1502,
            reqSize: 2048,
            respSize: 0,
            reqHeaders: ["Content-Type": ["application/json"]],
            respHeaders: [:],
            reqPreview: #"{"batchId":"b-921","events":[{"type":"app_open","ts":1766500784}]}"#,
            respPreview: "",
            error: "dial tcp: lookup telemetry.internal.dev: no such host"
        ),
    ]
}
#endif
