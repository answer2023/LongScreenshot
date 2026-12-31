import CoreGraphics
import Foundation
import ImageIO
import Observation
import UniformTypeIdentifiers

/// 把长图 PNG 解码成完整位图。串行，同一时间只解一张。
actor BitmapLoader {
    static let shared = BitmapLoader()

    func load(_ url: URL) throws -> CGImage {
        try Task.checkCancellation()
        // ImageIO 对截断的 PNG 也会给出一张图，先确认文件尾的 IEND 块还在。
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let end = try handle.seekToEnd()
        try handle.seek(toOffset: end >= 8 ? end - 8 : 0)
        guard try handle.readToEnd() == Data([0x49, 0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82]) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let options = [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, options),
              CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete
        else { throw CocoaError(.fileReadCorruptFile) }
        return image
    }
}

/// 预览页的内容：选图拼接的结果，或滚动截图 / 录屏存下的一张。裁剪和接缝调整都记在这里。
@MainActor
@Observable
final class PreviewModel {
    /// 选图拼接才有：留着原图和方案，可以重新渲染。
    struct Stitched {
        var plan: StitchPlan
        let shots: [Data]
        var skippedDuplicates: [Int] = []
        var reversed = false
        /// 用来拼的截图在相册里的编号。
        var sources: [String] = []
    }

    /// 存好以后可以从相册删掉的原图。
    struct Originals: Equatable {
        var screenshots: [String] = []
        /// 没打码的长图。
        var unredacted: [String] = []

        var ids: [String] { screenshots + unredacted }

        var title: String {
            var parts: [String] = []
            if !screenshots.isEmpty { parts.append("用来拼的 " + String(screenshots.count) + " 张截图") }
            if !unredacted.isEmpty { parts.append(String(unredacted.count) + " 张没打码的长图") }
            return "相册里还有" + (screenshots.isEmpty ? " " : "") + parts.joined(separator: "和 ")
        }
    }

    private(set) var stitched: Stitched?
    /// 未裁剪的整图。
    private(set) var fullImage: CGImage?
    /// 预览、保存、分享用的图。
    private(set) var image: CGImage?
    private(set) var crop: Range<Int>?
    /// 打码和标注，整图像素坐标，和裁剪互不影响。
    private(set) var edits = EditHistory()
    /// 预览内容（图或编辑）每换一次加一。
    private(set) var revision = 0
    private(set) var errorMessage: String?
    /// 存下的那张的自有拷贝：开始新的截图会删掉原文件。
    private(set) var originalFile: URL?
    /// 打开的是哪个存下的文件。
    private(set) var sourceURL: URL?
    /// 从通知的“分享”进来：文件生成好就弹分享面板。
    var wantsShare = false
    /// 截完时已经自动存进相册。那张被删掉后变回 false。
    private(set) var isAlreadySaved: Bool
    /// 从这里存进相册、没打码的长图。
    private var unredacted: [String] = []
    private(set) var isClosed = false
    /// 正在重新渲染的那次，离开页面时取消，免得和下一张抢内存。
    private var rendering: Task<CGImage, Error>?

    init(image: CGImage, stitched: Stitched) {
        self.stitched = stitched
        isAlreadySaved = false
        fullImage = image
        self.image = image
    }

    init(segment: CaptureSegment, isAlreadySaved: Bool = false) {
        self.isAlreadySaved = isAlreadySaved
        sourceURL = segment.url
        if isAlreadySaved, let id = segment.assetID { unredacted = [id] }
        do {
            let url = try ExportStore.makeFileURL()
            do {
                try FileManager.default.copyItem(at: segment.url, to: url)
                originalFile = url
            } catch {
                ExportStore.remove(url)
                throw error
            }
        } catch {
            errorMessage = "读取长图失败，文件可能已经被删除。"
        }
    }

    func load() async {
        guard fullImage == nil, stitched == nil, let originalFile else { return }
        do {
            let decoded = try await BitmapLoader.shared.load(originalFile)
            guard self.originalFile != nil else { return }
            fullImage = decoded
            update()
        } catch is CancellationError {
        } catch {
            errorMessage = "长图解码失败。"
        }
    }

    /// nil 或整张表示不裁。
    func setCrop(_ range: Range<Int>?) {
        guard let fullImage else { return }
        let new = range.map { $0.clamped(to: 0..<fullImage.height) }
        let value = new == 0..<fullImage.height || new?.isEmpty == true ? nil : new
        guard value != crop else { return }
        crop = value
        update()
    }

    func setEdits(_ history: EditHistory) {
        let changed = history.items != edits.items
        edits = history
        if changed { revision += 1 }
    }

    /// 回到没裁剪、没编辑的整图。
    func restore() {
        guard crop != nil || !edits.items.isEmpty else { return }
        crop = nil
        edits = EditHistory()
        update()
    }

    var isRedacted: Bool { edits.items.contains(where: \.isRedaction) }

    /// 现在这张存好以后，可以删掉哪些原图。没有就是 nil。
    var originals: Originals? {
        let originals = Originals(screenshots: stitched?.sources ?? [], unredacted: isRedacted ? unredacted : [])
        return originals.ids.isEmpty ? nil : originals
    }

    /// 存进相册了一张。打过码的不算原图。
    func didSave(_ assetID: String?, isRedacted: Bool) {
        if !isRedacted, let assetID { unredacted.append(assetID) }
    }

    /// 原图已经从相册删掉。
    func didDelete(_ originals: Originals) {
        stitched?.sources.removeAll { originals.screenshots.contains($0) }
        unredacted.removeAll { originals.unredacted.contains($0) }
        if !originals.unredacted.isEmpty { isAlreadySaved = false }
    }

    /// 预览分块用的渲染函数，没有编辑时为 nil。
    func previewTile() -> ((Range<Int>) -> CGImage?)? {
        guard let fullImage, !edits.items.isEmpty else { return nil }
        let renderer = AnnotationRenderer(source: fullImage, items: edits.items)
        let top = crop?.lowerBound ?? 0
        return { renderer.strip(($0.lowerBound + top)..<($0.upperBound + top)) }
    }

    /// 按新方案重新渲染，裁剪和编辑随之清掉。
    func apply(_ plan: StitchPlan) async {
        guard let old = stitched?.plan, plan != old, let shots = stitched?.shots else { return }
        let oldCrop = crop
        let oldEdits = edits
        errorMessage = nil
        stitched?.plan = plan
        crop = nil
        edits = EditHistory()
        // 先放掉旧图，免得两张整图同时占内存。
        fullImage = nil
        update()
        do {
            fullImage = try await rerender(plan, shots: shots)
        } catch {
            guard !isClosed else { return }
            errorMessage = error.localizedDescription
            stitched?.plan = old
            crop = oldCrop
            edits = oldEdits
            fullImage = try? await rerender(old, shots: shots)
        }
        guard !isClosed else { return }
        update()
    }

    private func rerender(_ plan: StitchPlan, shots: [Data]) async throws -> CGImage {
        let task = Task { try await Self.render(plan, shots: shots) }
        rendering = task
        defer { rendering = nil }
        let image = try await task.value
        guard !isClosed else { throw CancellationError() }
        return image
    }

    /// 生成一份可分享、可保存的文件，调用方负责删除。
    func export() async throws -> URL {
        if !edits.items.isEmpty {
            guard let fullImage else { throw CocoaError(.fileWriteUnknown) }
            let url = try ExportStore.makeFileURL()
            do {
                try await EditedPNG.write(source: fullImage, rows: crop ?? 0..<fullImage.height,
                                          items: edits.items, to: url)
            } catch {
                ExportStore.remove(url)
                throw error
            }
            return url
        }
        if crop == nil, let originalFile {
            let url = try ExportStore.makeFileURL()
            try FileManager.default.copyItem(at: originalFile, to: url)
            return url
        }
        guard let image else { throw CocoaError(.fileWriteUnknown) }
        return try await Self.encode(image)
    }

    /// 生成当前内容的 PDF，调用方负责删除。
    func exportPDF(_ layout: PDFLayout) async throws -> URL {
        guard let fullImage else { throw CocoaError(.fileWriteUnknown) }
        let url = try ExportStore.makeFileURL(named: PDFExport.fileName)
        do {
            try await PDFExport.write(source: fullImage, rows: crop ?? 0..<fullImage.height,
                                      items: edits.items, layout: layout, to: url)
        } catch {
            ExportStore.remove(url)
            throw error
        }
        return url
    }

    /// 离开预览页：放掉位图和拷贝。
    func close() {
        isClosed = true
        rendering?.cancel()
        if let originalFile { ExportStore.remove(originalFile) }
        originalFile = nil
        fullImage = nil
        image = nil
    }

    private func update() {
        if let crop, let fullImage {
            image = fullImage.cropping(to: CGRect(x: 0, y: crop.lowerBound,
                                                  width: fullImage.width, height: crop.count))
        } else {
            image = fullImage
        }
        revision += 1
    }

    static func render(_ plan: StitchPlan, shots: [Data]) async throws -> CGImage {
        try await ImageStitcher.render(plan) { try ImageStitcher.decode(shots[$0], index: $0) }
    }

    @concurrent
    private nonisolated static func encode(_ image: CGImage) async throws -> URL {
        let url = try ExportStore.makeFileURL()
        guard let destination = CGImageDestinationCreateWithURL(
            url as CFURL, UTType.png.identifier as CFString, 1, nil
        ) else {
            ExportStore.remove(url)
            throw CocoaError(.fileWriteUnknown)
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else {
            ExportStore.remove(url)
            throw CocoaError(.fileWriteUnknown)
        }
        return url
    }
}
