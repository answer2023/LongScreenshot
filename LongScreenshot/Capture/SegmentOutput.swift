import Foundation

/// 一段长图的输出。末尾保留一小截行不急着写盘，收尾时可以裁掉回弹露出的空白。
final class SegmentOutput {
    private static let batchRows = 64
    /// 判断“整行一个颜色”时的通道容差。
    private static let blankTolerance = 6

    private let writer: BackgroundPNGWriter
    private let width: Int
    private let holdback: Int
    private let maxRows: Int
    private var pending: [UInt8] = []
    private(set) var reachedLimit = false

    private var rowBytes: Int { width * 3 }
    private var pendingRows: Int { pending.count / rowBytes }
    var rows: Int { writer.height + pendingRows }
    var url: URL { writer.url }

    init(url: URL, width: Int, holdback: Int, maxRows: Int) throws {
        writer = try BackgroundPNGWriter(url: url, width: width)
        self.width = width
        self.holdback = holdback
        self.maxRows = maxRows
        pending.reserveCapacity((holdback + Self.batchRows) * width * 3)
    }

    /// 没收尾就被丢掉（取消、出错）时，别再写剩下的。
    deinit { writer.abandon() }

    func append(_ frame: NV12Frame, rows range: Range<Int>) throws {
        let scrollbars = ScrollbarRemover.find(in: frame)
        var start = range.lowerBound
        while start < range.upperBound, !reachedLimit {
            var count = min(Self.batchRows, range.upperBound - start)
            if rows + count >= maxRows {
                count = maxRows - rows
                reachedLimit = true
            }
            guard count > 0 else { return }
            let offset = pending.count
            pending.append(contentsOf: repeatElement(0, count: count * rowBytes))
            pending.withUnsafeMutableBufferPointer {
                let target = $0.baseAddress! + offset
                NV12Converter.convert(frame, rows: start..<start + count, into: target)
                ScrollbarRemover.erase(scrollbars, from: target, rows: start..<start + count, width: frame.width)
            }
            start += count
            try drain(keeping: holdback)
        }
    }

    /// 从末尾删掉最多 limit 行单色空白。
    func trimBlankTail(limit: Int) {
        var removed = 0
        while removed < limit, pendingRows > 0, isBlank(row: pendingRows - 1) {
            pending.removeLast(rowBytes)
            removed += 1
        }
    }

    func finish() throws {
        try drain(keeping: 0)
        try writer.finish()
    }

    /// 不要这一段了，连文件一起删掉。
    func discard() {
        writer.cancel()
        try? FileManager.default.removeItem(at: url)
    }

    private func drain(keeping keep: Int) throws {
        let extra = pendingRows - keep
        guard extra > 0 else { return }
        try writer.append(Array(pending[..<(extra * rowBytes)]), rows: extra)
        pending.removeFirst(extra * rowBytes)
    }

    private func isBlank(row: Int) -> Bool {
        let base = row * rowBytes
        // 右侧 4% 可能有滚动条。
        for x in 1..<max(2, width * 96 / 100) {
            for channel in 0..<3
            where abs(Int(pending[base + x * 3 + channel]) - Int(pending[base + channel])) > Self.blankTolerance {
                return false
            }
        }
        return true
    }
}
