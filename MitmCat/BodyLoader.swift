import Foundation
#if canImport(Compression)
import Compression
#endif

enum BodySide {
    case request
    case response
}

struct CaptureBody {
    var data: Data
    /// Explains why the data is not the full decoded body; nil when it is.
    var note: String?

    /// The body as text, or nil for binary data.
    var text: String? {
        guard !data.contains(0) else { return nil }
        if let text = String(data: data, encoding: .utf8) { return text }
        guard note != nil else { return nil }
        // An incomplete body may end in the middle of a character.
        for cut in 1...3 where data.count > cut {
            if let text = String(data: data.dropLast(cut), encoding: .utf8) { return text }
        }
        return nil
    }
}

/// Reads and decodes bodies. Can be slow, so call it off the main thread.
enum BodyLoader {
    static let maxDecodedBytes = 100 * 1024 * 1024

    static func load(_ capture: Capture, side: BodySide) -> CaptureBody {
        let isRequest = side == .request
        let fileName = isRequest ? capture.reqBodyFile : capture.respBodyFile
        let truncated = (isRequest ? capture.reqBodyTruncated : capture.respBodyTruncated) ?? false
        let preview = isRequest ? capture.reqPreview : capture.respPreview
        let size = isRequest ? capture.reqSize : capture.respSize

        var body: CaptureBody
        if let fileName, let url = BodyStorage.fileURL(named: fileName),
           let data = try? Data(contentsOf: url, options: .mappedIfSafe) {
            body = CaptureBody(data: data, note: truncated ? "Body is incomplete: \(data.count) of \(size) bytes stored" : nil)
        } else {
            body = parsePreview(preview, size: size)
            if fileName != nil, body.note != nil {
                body.note = "Stored body is no longer available, preview only"
            }
        }
        let encodings = Capture.headerValues(named: "content-encoding", in: isRequest ? capture.reqHeaders : capture.respHeaders)
        return decode(body, encodings: encodings)
    }

    /// Reverses makePreview in MitmCatGo/capture.go.
    private static func parsePreview(_ preview: String, size: Int64) -> CaptureBody {
        var data = Data(preview.utf8)
        if Capture.isBinaryPreview(preview), let marker = preview.range(of: "] base64:"),
           let decoded = Data(base64Encoded: String(preview[marker.upperBound...])) {
            data = decoded
        } else {
            let suffix = Data("\n...[truncated]".utf8)
            if size > Int64(data.count - suffix.count), data.count >= suffix.count, data.suffix(suffix.count) == suffix {
                data = Data(data.dropLast(suffix.count))
            }
        }
        let complete = Int64(data.count) == size
        return CaptureBody(data: data, note: complete ? nil : "Preview only, \(size) bytes in total")
    }

    private static func decode(_ input: CaptureBody, encodings: [String]) -> CaptureBody {
        var body = input
        guard !body.data.isEmpty else { return body }
        let names = encodings
            .flatMap { $0.split(separator: ",") }
            .map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
            .filter { !$0.isEmpty && $0 != "identity" }
        for name in names.reversed() {
            guard let output = Decompressor.decode(body.data, encoding: name), !output.data.isEmpty || output.finished else {
                let failure = "Could not decode \(name), raw bytes kept"
                body.note = [body.note, failure].compactMap { $0 }.joined(separator: ". ")
                return body
            }
            body.data = output.data
            if !output.finished, body.note == nil {
                body.note = "Decoded body is incomplete"
            }
        }
        return body
    }
}

enum Decompressor {
    /// Returns nil for unsupported encodings and data that is not in the given encoding.
    static func decode(
        _ data: Data,
        encoding: String,
        limit: Int = BodyLoader.maxDecodedBytes
    ) -> (data: Data, finished: Bool)? {
        #if canImport(Compression)
        switch encoding {
        case "gzip", "x-gzip":
            guard let start = gzipHeaderLength(data) else { return nil }
            return run(data.dropFirst(start), COMPRESSION_ZLIB, limit)
        case "deflate":
            // Servers send either zlib-wrapped or raw deflate under this name.
            let head = [UInt8](data.prefix(2))
            let isZlib = head.count == 2 && head[0] & 0x0f == 8 && (Int(head[0]) << 8 | Int(head[1])) % 31 == 0
            return run(data.dropFirst(isZlib ? 2 : 0), COMPRESSION_ZLIB, limit)
        case "br":
            return run(data, COMPRESSION_BROTLI, limit)
        default:
            return nil
        }
        #else
        return nil
        #endif
    }

    static func gzipHeaderLength(_ data: Data) -> Int? {
        let bytes = [UInt8](data.prefix(64 * 1024))
        guard bytes.count >= 10, bytes[0] == 0x1f, bytes[1] == 0x8b, bytes[2] == 8 else { return nil }
        let flags = bytes[3]
        var offset = 10
        if flags & 0x04 != 0 {
            guard bytes.count >= offset + 2 else { return nil }
            offset += 2 + Int(bytes[offset]) + Int(bytes[offset + 1]) << 8
        }
        // Optional zero-terminated file name and comment.
        for flag in [UInt8(0x08), 0x10] where flags & flag != 0 {
            guard offset < bytes.count, let end = bytes[offset...].firstIndex(of: 0) else { return nil }
            offset = end + 1
        }
        if flags & 0x02 != 0 { offset += 2 }
        return offset <= bytes.count ? offset : nil
    }

    #if canImport(Compression)
    private static func run(_ input: Data, _ algorithm: compression_algorithm, _ limit: Int) -> (data: Data, finished: Bool)? {
        guard !input.isEmpty else { return nil }
        let stream = UnsafeMutablePointer<compression_stream>.allocate(capacity: 1)
        defer { stream.deallocate() }
        guard compression_stream_init(stream, COMPRESSION_STREAM_DECODE, algorithm) == COMPRESSION_STATUS_OK else { return nil }
        defer { compression_stream_destroy(stream) }

        let capacity = 64 * 1024
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: capacity)
        defer { buffer.deallocate() }
        var output = Data()

        return input.withUnsafeBytes { raw -> (data: Data, finished: Bool)? in
            guard let source = raw.bindMemory(to: UInt8.self).baseAddress else { return nil }
            stream.pointee.src_ptr = source
            stream.pointee.src_size = raw.count
            while true {
                stream.pointee.dst_ptr = buffer
                stream.pointee.dst_size = capacity
                let status = compression_stream_process(stream, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
                let produced = capacity - stream.pointee.dst_size
                let room = limit - output.count
                output.append(buffer, count: min(produced, room))
                if produced > room { return (output, false) }
                if status == COMPRESSION_STATUS_END { return (output, true) }
                if status != COMPRESSION_STATUS_OK || produced == 0 {
                    return output.isEmpty ? nil : (output, false)
                }
            }
        }
    }
    #endif
}
