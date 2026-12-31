import Foundation
import zlib

/// 边来边写的 RGB8 PNG。高度事先未知，结束时回填 IHDR。内存里只有一行和压缩缓冲。
final class StreamingPNGWriter {
    enum WriteError: Error { case compression, closed, empty }

    let url: URL
    let width: Int
    private(set) var height = 0

    private let handle: FileHandle
    private let stream: UnsafeMutablePointer<z_stream>
    private let chunk: UnsafeMutablePointer<UInt8>
    private let filtered: UnsafeMutablePointer<UInt8>
    private let previous: UnsafeMutablePointer<UInt8>
    private static let chunkSize = 64 * 1024
    /// IHDR 块紧跟在 8 字节签名后面。
    private static let headerOffset: UInt64 = 8
    private var isClosed = false

    init(url: URL, width: Int) throws {
        self.url = url
        self.width = width
        try Data().write(to: url)
        handle = try FileHandle(forWritingTo: url)

        stream = .allocate(capacity: 1)
        stream.initialize(to: z_stream())
        guard deflateInit_(stream, 5, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
            stream.deallocate()
            throw WriteError.compression
        }
        chunk = .allocate(capacity: Self.chunkSize)
        filtered = .allocate(capacity: 1 + width * 3)
        previous = .allocate(capacity: width * 3)
        previous.initialize(repeating: 0, count: width * 3)
        stream.pointee.next_out = chunk
        stream.pointee.avail_out = uInt(Self.chunkSize)

        try handle.write(contentsOf: Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]))
        try writeChunk("IHDR", header())
        try writeChunk("sRGB", Data([0]))
    }

    deinit {
        deflateEnd(stream)
        stream.deallocate()
        chunk.deallocate()
        filtered.deallocate()
        previous.deallocate()
        try? handle.close()
    }

    /// pixels 是 rows 行紧排的 RGB8。
    func append(_ pixels: UnsafePointer<UInt8>, rows: Int) throws {
        guard !isClosed else { throw WriteError.closed }
        let rowBytes = width * 3
        for row in 0..<rows {
            let line = pixels + row * rowBytes
            filtered[0] = 2 // Up 滤波
            for i in 0..<rowBytes { filtered[i + 1] = line[i] &- previous[i] }
            previous.update(from: line, count: rowBytes)
            try compress(filtered, count: rowBytes + 1, flush: Z_NO_FLUSH)
            height += 1
        }
    }

    func finish() throws {
        guard !isClosed else { throw WriteError.closed }
        guard height > 0 else { throw WriteError.empty }
        try compress(filtered, count: 0, flush: Z_FINISH)
        try flushChunk()
        try writeChunk("IEND", Data())
        try handle.seek(toOffset: Self.headerOffset)
        try writeChunk("IHDR", header())
        try handle.close()
        isClosed = true
    }

    private func compress(_ input: UnsafeMutablePointer<UInt8>, count: Int, flush: Int32) throws {
        stream.pointee.next_in = input
        stream.pointee.avail_in = uInt(count)
        while true {
            let status = deflate(stream, flush)
            guard status == Z_OK || status == Z_STREAM_END || status == Z_BUF_ERROR else {
                throw WriteError.compression
            }
            if stream.pointee.avail_out == 0 {
                try flushChunk()
                continue
            }
            if flush == Z_FINISH, status != Z_STREAM_END { throw WriteError.compression }
            return
        }
    }

    private func flushChunk() throws {
        let used = Self.chunkSize - Int(stream.pointee.avail_out)
        if used > 0 { try writeChunk("IDAT", Data(bytes: chunk, count: used)) }
        stream.pointee.next_out = chunk
        stream.pointee.avail_out = uInt(Self.chunkSize)
    }

    private func header() -> Data {
        var data = Data()
        data.appendBigEndian(UInt32(width))
        data.appendBigEndian(UInt32(height))
        data.append(contentsOf: [8, 2, 0, 0, 0]) // 8 位、RGB
        return data
    }

    private func writeChunk(_ type: String, _ payload: Data) throws {
        var body = Data(type.utf8)
        body.append(payload)
        var out = Data()
        out.appendBigEndian(UInt32(payload.count))
        out.append(body)
        let crc = body.withUnsafeBytes {
            crc32(0, $0.bindMemory(to: UInt8.self).baseAddress, uInt($0.count))
        }
        out.appendBigEndian(UInt32(truncatingIfNeeded: crc))
        try handle.write(contentsOf: out)
    }
}

private extension Data {
    mutating func appendBigEndian(_ value: UInt32) {
        Swift.withUnsafeBytes(of: value.bigEndian) { append(contentsOf: $0) }
    }
}
