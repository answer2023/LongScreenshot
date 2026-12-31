import Foundation
import Observation

/// 导出文件放在自己的专用目录里，每次导出一个独立子目录。只清理这个目录。
enum ExportStore {
    static let fileName = "长截图.png"

    static var root: URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("LongScreenshotExports", isDirectory: true)
    }

    static func makeFileURL(named name: String = fileName) throws -> URL {
        let directory = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory.appendingPathComponent(name)
    }

    /// 删除某次导出的子目录。不在专用目录里的路径一律不碰。
    static func remove(_ fileURL: URL) {
        let directory = fileURL.deletingLastPathComponent()
        guard directory.deletingLastPathComponent().standardizedFileURL.path
                == root.standardizedFileURL.path else { return }
        try? FileManager.default.removeItem(at: directory)
    }

    /// App 启动时清掉上次残留。
    static func removeAll() {
        try? FileManager.default.removeItem(at: root)
    }
}

/// 结果页这一次导出文件的生命周期：离开页面后删除；正在保存时等保存结束再删。
/// 分享面板弹出不会让结果页消失，所以不算离开。
@MainActor
@Observable
final class ExportSession {
    private(set) var fileURL: URL?
    private var isVisible = false
    private var isSaving = false

    func appear() { isVisible = true }

    func disappear() {
        isVisible = false
        cleanUpIfIdle()
    }

    /// 图换了，丢掉旧文件。
    func reset() {
        if let url = fileURL, !isSaving { ExportStore.remove(url) }
        fileURL = nil
    }

    func finishExport(_ url: URL) {
        if let old = fileURL, old != url, !isSaving { ExportStore.remove(old) }
        fileURL = url
        cleanUpIfIdle()
    }

    func beginSaving() { isSaving = true }

    func endSaving() {
        isSaving = false
        cleanUpIfIdle()
    }

    private func cleanUpIfIdle() {
        guard !isVisible, !isSaving, let url = fileURL else { return }
        ExportStore.remove(url)
        fileURL = nil
    }
}
