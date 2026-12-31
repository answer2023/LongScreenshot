import CoreTransferable
import Foundation
import UniformTypeIdentifiers

/// 从相册选来的视频临时拷贝，放在专用目录里，用完即删。
enum VideoStore {
    static var root: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("VideoImports", isDirectory: true)
    }

    /// 流式拷贝，不整段读进内存。
    static func copy(_ source: URL) throws -> URL {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let url = root.appendingPathComponent(UUID().uuidString)
            .appendingPathExtension(source.pathExtension.isEmpty ? "mov" : source.pathExtension)
        try FileManager.default.copyItem(at: source, to: url)
        return url
    }

    static func remove(_ url: URL) {
        try? FileManager.default.removeItem(at: url)
    }

    static func removeAll() {
        try? FileManager.default.removeItem(at: root)
    }
}

struct PickedVideo: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { received in
            PickedVideo(url: try VideoStore.copy(received.file))
        }
    }
}
