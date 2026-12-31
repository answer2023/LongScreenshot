import Foundation

/// 把压缩和写盘放到自己的队列上，采集队列只管交数据，快滑时不会因为写文件而漏掉画面。
/// append / finish / cancel 在同一条队列上调用。
final class BackgroundPNGWriter: @unchecked Sendable {
    /// 最多积压这么多还没写的数据，超过就等，免得占用太多内存。
    private static let maxBacklog = 48 * 1024 * 1024

    let url: URL
    /// 已经交出的行数，包括还在排队的。
    private(set) var height = 0

    private let queue = DispatchQueue(label: "com.clearsky.longscreenshot.png", qos: .userInitiated)
    // 只在 queue 上访问。
    private let writer: StreamingPNGWriter
    // 由 condition 保护。
    private let condition = NSCondition()
    private var backlog = 0
    private var failure: Error?
    private var isCancelled = false

    init(url: URL, width: Int) throws {
        writer = try StreamingPNGWriter(url: url, width: width)
        self.url = url
    }

    /// 之前交出的数据写失败时，在这里抛出。
    func append(_ pixels: [UInt8], rows: Int) throws {
        guard rows > 0 else { return }
        condition.lock()
        while backlog > 0, backlog + pixels.count > Self.maxBacklog, failure == nil { condition.wait() }
        let failure = failure
        if failure == nil { backlog += pixels.count }
        condition.unlock()
        if let failure { throw failure }
        height += rows
        queue.async { self.write(pixels, rows: rows) }
    }

    private func write(_ pixels: [UInt8], rows: Int) {
        condition.lock()
        let skip = failure != nil || isCancelled
        condition.unlock()
        var thrown: Error?
        if !skip {
            do {
                try pixels.withUnsafeBufferPointer { try writer.append($0.baseAddress!, rows: rows) }
            } catch {
                thrown = error
            }
        }
        condition.lock()
        backlog -= pixels.count
        if let thrown { failure = thrown }
        condition.signal()
        condition.unlock()
    }

    /// 等全部写完再返回。
    func finish() throws {
        try queue.sync {
            condition.lock()
            let failure = failure
            condition.unlock()
            if let failure { throw failure }
            try writer.finish()
        }
    }

    /// 不要这个文件了：积压的数据不再写。不等手上这一块。
    func abandon() {
        condition.lock()
        isCancelled = true
        condition.unlock()
    }

    /// 同上，等手上这一块写完再返回。
    func cancel() {
        abandon()
        queue.sync {}
    }
}
