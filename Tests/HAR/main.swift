import Foundation

// Plain executable so it runs without a test target; see Scripts/test_har.sh.
var failures = 0
func check(_ condition: Bool, _ message: String, line: Int = #line) {
    if !condition {
        failures += 1
        print("FAIL line \(line): \(message)")
    }
}

let root = FileManager.default.temporaryDirectory.appendingPathComponent("mitmcat-har-\(UUID().uuidString)")
let shared = root.appendingPathComponent("bodies")
try FileManager.default.createDirectory(at: shared, withIntermediateDirectories: true)
BodyStorage.sharedDirectory = shared
BodyStorage.favoritesDirectory = root.appendingPathComponent("favorites")

func store(_ name: String, _ data: Data) throws {
    try data.write(to: shared.appendingPathComponent(name))
}

func capture(_ overrides: [String: Any] = [:]) throws -> Capture {
    // The base has only the fields that existed before full bodies were added.
    var fields: [String: Any] = [
        "id": 1, "time": "2026-12-24T10:00:02.123456789Z", "method": "GET", "scheme": "https",
        "host": "example.com", "path": "/a?x=1&y=a%20b", "status": 200, "durationMs": 1500,
        "reqSize": 0, "respSize": 2, "reqHeaders": [String: [String]](),
        "respHeaders": ["Content-Type": ["text/plain"]], "reqPreview": "", "respPreview": "ok",
    ]
    fields.merge(overrides) { $1 }
    return try JSONDecoder().decode(Capture.self, from: JSONSerialization.data(withJSONObject: fields))
}

func export(_ captures: [Capture]) throws -> [[String: Any]] {
    let url = root.appendingPathComponent("out.har")
    try HARExporter.write(captures, to: url)
    let object = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
    let log = object["log"] as! [String: Any]
    check(log["version"] as? String == "1.2", "version")
    check((log["creator"] as? [String: Any])?["name"] as? String == "MitmCat", "creator")
    return log["entries"] as! [[String: Any]]
}

func content(_ capture: Capture) throws -> [String: Any] {
    (try export([capture])[0]["response"] as! [String: Any])["content"] as! [String: Any]
}

check(try export([]).isEmpty, "empty export")

// Structure and old history
do {
    let entry = try export([capture()])[0]
    let request = entry["request"] as! [String: Any]
    check(entry["startedDateTime"] as? String == "2026-12-24T10:00:00.623Z", "start \(entry["startedDateTime"]!)")
    check(request["url"] as? String == "https://example.com/a?x=1&y=a%20b", "url")
    check(request["queryString"] as? [[String: String]] == [["name": "x", "value": "1"], ["name": "y", "value": "a b"]], "query")
    check(request["headers"] as? [[String: String]] == [["name": "Host", "value": "example.com"]], "host header")
    check(request["postData"] == nil, "no post data")
    let body = try content(capture())
    check(body["text"] as? String == "ok" && body["comment"] == nil && body["encoding"] == nil, "old text")
}

// Oldest first, although the app keeps the newest first
do {
    let entries = try export([capture(["time": "2026-12-24T11:00:00Z", "path": "/new"]), capture(["path": "/old"])])
    let urls = entries.map { ($0["request"] as! [String: Any])["url"] as! String }
    check(urls == ["https://example.com/old", "https://example.com/new"], "order \(urls)")
}

// Port, cookies, POST body
do {
    let entry = try export([capture([
        "url": "https://example.com:8443/a", "method": "POST", "reqSize": 3, "reqPreview": "a=1",
        "reqHeaders": ["Cookie": ["s=1; t=a=b"], "Content-Type": ["application/x-www-form-urlencoded"]],
    ])])[0]
    let request = entry["request"] as! [String: Any]
    check(request["url"] as? String == "https://example.com:8443/a", "port")
    check((request["headers"] as! [[String: String]])[0]["value"] == "example.com:8443", "host port")
    check(request["cookies"] as? [[String: String]] == [["name": "s", "value": "1"], ["name": "t", "value": "a=b"]], "cookies")
    check((request["postData"] as? [String: Any])?["text"] as? String == "a=1", "post text")
}

// Full stored body replaces the preview
do {
    let long = String(repeating: "їжак ", count: 20_000)
    try store("full", Data(long.utf8))
    let body = try content(capture(["respBodyFile": "full", "respSize": long.utf8.count, "respPreview": "їжак\n...[truncated]"]))
    check(body["text"] as? String == long && body["comment"] == nil, "full body")
}

// Binary
do {
    let bytes = Data([0, 1, 2, 255])
    try store("bin", bytes)
    let body = try content(capture(["respBodyFile": "bin", "respSize": 4]))
    check(body["encoding"] as? String == "base64" && body["text"] as? String == bytes.base64EncodedString(), "binary")
}

// Truncated inside a two-byte character
do {
    try store("cut", Data("аб".utf8).dropLast())
    let body = try content(capture(["respBodyFile": "cut", "respSize": 100, "respBodyTruncated": true]))
    check(body["text"] as? String == "а" && body["encoding"] == nil && body["comment"] != nil, "truncated text")
}

// Missing file and truncated preview
do {
    let body = try content(capture(["respBodyFile": "gone", "respSize": 100, "respPreview": "part\n...[truncated]"]))
    check(body["text"] as? String == "part" && (body["comment"] as? String)?.contains("no longer") == true, "evicted")
}

// Path traversal is refused
check(BodyStorage.fileURL(named: "../out.har") == nil, "traversal")

// Unknown encoding
do {
    let bytes = Data([0x28, 0xb5, 0x2f, 0xfd, 0])
    try store("zstd", bytes)
    let body = try content(capture(["respBodyFile": "zstd", "respSize": 5, "respHeaders": ["Content-Encoding": ["zstd"]]]))
    check(body["text"] as? String == bytes.base64EncodedString(), "zstd raw")
    check((body["comment"] as? String)?.contains("zstd") == true, "zstd note")
}

// Connection error
do {
    let entry = try export([capture(["status": 502, "error": "no such host", "respHeaders": [String: [String]](), "respSize": 0, "respPreview": ""])])[0]
    check((entry["response"] as! [String: Any])["status"] as? Int == 0, "error status")
    check(entry["_error"] as? String == "no such host", "error text")
}

// Favorites survive trimming of the shared folder
do {
    try store("fav", Data("keep".utf8))
    let item = try capture(["respBodyFile": "fav", "respSize": 4])
    BodyStorage.pin(item)
    BodyStorage.deleteShared(names: ["fav"])
    check(BodyLoader.load(item, side: .response).text == "keep", "pinned")
    BodyStorage.unpin(item)
    check(BodyStorage.fileURL(named: "fav") == nil, "unpinned")
}

#if canImport(Compression)
// "hello hello hello hello\n" in each encoding
let expected = "hello hello hello hello\n"
let samples: [(String, String)] = [
    ("gzip", "H4sIAAAAAAAC/8tIzcnJV8hAJ7kAAIhZCxgAAAA="),
    ("deflate", "eJzLSM3JyVfIQCe5AHC+CLs="),
    ("deflate", "y0jNyclXyEAnuQA="),
    ("br", "GxcA+I2Ubt5EVYbWCiBsb0oReeKArhY="),
]
for (index, sample) in samples.enumerated() {
    let data = Data(base64Encoded: sample.1)!
    try store("enc\(index)", data)
    let item = try capture(["respBodyFile": "enc\(index)", "respSize": data.count, "respHeaders": ["content-encoding": [sample.0]]])
    let body = BodyLoader.load(item, side: .response)
    check(body.text == expected && body.note == nil, "\(sample.0) #\(index): \(body)")
}
do {
    let bomb = Decompressor.decode(Data(base64Encoded: samples[0].1)!, encoding: "gzip", limit: 5)
    check(bomb?.data.count == 5 && bomb?.finished == false, "decode limit \(String(describing: bomb))")
    check(Decompressor.decode(Data("plain".utf8), encoding: "gzip") == nil, "not gzip")
}
#endif

try? FileManager.default.removeItem(at: root)
print(failures == 0 ? "HAR tests passed" : "\(failures) HAR checks failed")
exit(failures == 0 ? 0 : 1)
