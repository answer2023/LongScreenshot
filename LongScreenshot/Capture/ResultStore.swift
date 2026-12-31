import Foundation

/// 滚动截图和录屏产生的文件。放在 Caches 里，App 被系统结束后结果还在。只清理这个目录。
enum CaptureStore {
    static var root: URL {
        URL.cachesDirectory.appendingPathComponent("ScrollCaptures", isDirectory: true)
    }

    static func removeAll() {
        try? FileManager.default.removeItem(at: root)
    }
}

/// 最近一次结果的存取。
struct ResultStore {
    struct Stored: Equatable {
        var id: UUID
        var segments: [CaptureSegment]
        var message: String
        var saved: Bool
    }

    private struct Record: Codable {
        struct Segment: Codable {
            /// 相对 root 的路径：App 更新后容器路径会变。
            var file: String
            var width: Int
            var height: Int
            var asset: String?
        }

        var id: UUID
        var segments: [Segment]
        var message: String
        var saved: Bool
    }

    var root = CaptureStore.root

    private var index: URL { root.appendingPathComponent("result.json") }

    func save(_ result: Stored) {
        // 段文件都在 root 下一层子目录里。
        let segments = result.segments.map { segment in
            Record.Segment(file: segment.url.deletingLastPathComponent().lastPathComponent
                               + "/" + segment.url.lastPathComponent,
                           width: segment.width, height: segment.height, asset: segment.assetID)
        }
        guard !segments.isEmpty else { return }
        let record = Record(id: result.id, segments: segments, message: result.message, saved: result.saved)
        try? JSONEncoder().encode(record).write(to: index, options: .atomic)
    }

    /// 启动时恢复。文件不全就当没有；同时清掉用不到的残留。
    func restore() -> Stored? {
        let manager = FileManager.default
        guard let data = try? Data(contentsOf: index),
              let record = try? JSONDecoder().decode(Record.self, from: data),
              !record.segments.isEmpty,
              record.segments.allSatisfy({
                  manager.fileExists(atPath: root.appendingPathComponent($0.file).path)
              })
        else {
            try? manager.removeItem(at: root)
            return nil
        }
        let used = Set(record.segments.compactMap { $0.file.split(separator: "/").first.map(String.init) })
        for name in (try? manager.contentsOfDirectory(atPath: root.path)) ?? []
        where name != index.lastPathComponent && !used.contains(name) {
            try? manager.removeItem(at: root.appendingPathComponent(name))
        }
        return Stored(id: record.id, segments: record.segments.map {
            CaptureSegment(url: root.appendingPathComponent($0.file), width: $0.width, height: $0.height,
                           assetID: $0.asset)
        }, message: record.message, saved: record.saved)
    }
}
