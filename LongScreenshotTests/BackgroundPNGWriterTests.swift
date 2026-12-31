import Foundation
import Testing
@testable import LongScreenshot

struct BackgroundPNGWriterTests {
    private func temporaryURL() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
    }

    /// 总量超过积压上限，确认等待后能继续，写出的文件和同步写的一样。
    @Test func matchesSynchronousWriterPastTheBacklogLimit() throws {
        let width = 1206, rows = 640, batches = 24
        let background = temporaryURL(), direct = temporaryURL()
        defer {
            try? FileManager.default.removeItem(at: background)
            try? FileManager.default.removeItem(at: direct)
        }
        let first = try BackgroundPNGWriter(url: background, width: width)
        let second = try StreamingPNGWriter(url: direct, width: width)
        for batch in 0..<batches {
            let pixels = (0..<width * 3 * rows).map { UInt8(truncatingIfNeeded: $0 / 7 + batch * 31) }
            try first.append(pixels, rows: rows)
            try pixels.withUnsafeBufferPointer { try second.append($0.baseAddress!, rows: rows) }
        }
        try first.finish()
        try second.finish()
        #expect(first.height == rows * batches)
        #expect(try Data(contentsOf: background) == Data(contentsOf: direct))
    }

    @Test func finishingWithoutRowsThrows() throws {
        let url = temporaryURL()
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = try BackgroundPNGWriter(url: url, width: 10)
        #expect(throws: StreamingPNGWriter.WriteError.self) { try writer.finish() }
    }

    @Test func discardRemovesTheFile() throws {
        let url = temporaryURL()
        let output = try SegmentOutput(url: url, width: 64, holdback: 0, maxRows: 1000)
        try withGrayFrame([UInt8](repeating: 90, count: 64 * 200), width: 64, height: 200) {
            try output.append($0, rows: 0..<200)
        }
        output.discard()
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }
}
