import ImageIO
import PhotosUI
import SwiftUI

struct PickedShot: Identifiable {
    let id = UUID()
    let item: PhotosPickerItem
    let data: Data
    let thumbnail: UIImage
}

@MainActor
@Observable
final class HomeModel {
    static let maxCount = 20

    var selection: [PhotosPickerItem] = []
    private(set) var shots: [PickedShot] = []
    private(set) var busyMessage: String?
    var errorMessage: String?
    private(set) var preview: PreviewModel?
    /// 有接缝没对上的方案，可以手动接。
    private(set) var unmatched: StitchAnalysis?
    var isJoiningManually = false

    private var task: Task<Void, Never>?

    var isBusy: Bool { busyMessage != nil }

    func selectionChanged() {
        let items = selection
        guard items != shots.map(\.item) else { return }
        task?.cancel()
        clearError()
        busyMessage = "正在读取截图…"
        task = Task {
            var loaded: [PickedShot] = []
            var failed: [Int] = []
            for (index, item) in items.enumerated() {
                if let existing = shots.first(where: { $0.item == item }) {
                    loaded.append(existing)
                    continue
                }
                let data = try? await item.loadTransferable(type: Data.self)
                if Task.isCancelled { return }
                var thumbnail: UIImage?
                if let data { thumbnail = await Self.thumbnail(data) }
                if Task.isCancelled { return }
                if let data, let thumbnail {
                    loaded.append(PickedShot(item: item, data: data, thumbnail: thumbnail))
                } else {
                    failed.append(index + 1)
                }
            }
            if Task.isCancelled { return }
            shots = loaded
            selection = loaded.map(\.item)
            busyMessage = nil
            if !failed.isEmpty {
                errorMessage = "第 " + failed.map { String($0) }.joined(separator: "、")
                    + " 张读取失败。如果原图在 iCloud，请先在“照片”中下载。"
            }
        }
    }

    func move(from source: IndexSet, to destination: Int) {
        shots.move(fromOffsets: source, toOffset: destination)
        clearError()
        selection = shots.map(\.item)
    }

    func remove(at offsets: IndexSet) {
        shots.remove(atOffsets: offsets)
        clearError()
        selection = shots.map(\.item)
    }

    /// 从相册删掉的截图，首页也不再留。
    func removeDeleted(_ identifiers: [String]) {
        shots.removeAll { shot in shot.item.itemIdentifier.map(identifiers.contains) ?? false }
        clearError()
        selection = shots.map(\.item)
    }

    func stitch() {
        guard !isBusy, shots.count >= 2 else { return }
        task?.cancel()
        let data = shots.map(\.data)
        let sources = shots.compactMap(\.item.itemIdentifier)
        clearError()
        busyMessage = "正在拼接…"
        task = Task {
            do {
                let analysis = try await ImageStitcher.analyze(count: data.count) { index in
                    try ImageStitcher.decode(data[index], index: index)
                }
                guard analysis.gaps.isEmpty else {
                    try Task.checkCancellation()
                    unmatched = analysis
                    throw StitchError.noOverlap(pairs: analysis.gaps)
                }
                try await show(analysis.plan, analysis: analysis, shots: data, sources: sources)
            } catch {
                if Task.isCancelled { return }
                errorMessage = error.localizedDescription
            }
            busyMessage = nil
        }
    }

    /// 手动接好之后按调整过的方案生成。
    func join(_ plan: StitchPlan) {
        guard !isBusy, let analysis = unmatched else { return }
        let data = shots.map(\.data)
        let sources = shots.compactMap(\.item.itemIdentifier)
        errorMessage = nil
        busyMessage = "正在拼接…"
        task = Task {
            do {
                try await show(plan, analysis: analysis, shots: data, sources: sources)
            } catch {
                if Task.isCancelled { return }
                errorMessage = error.localizedDescription
            }
            busyMessage = nil
        }
    }

    /// 打开存下的一张。拼接进行中或已经打开一张时不理。
    func open(_ segment: CaptureSegment, isAlreadySaved: Bool) {
        guard !isBusy, preview == nil else { return }
        preview = PreviewModel(segment: segment, isAlreadySaved: isAlreadySaved)
    }

    /// 从通知或实时活动进来：换掉正在看的另一张。拼接进行中不打断。
    func openFromOutside(_ segment: CaptureSegment, isAlreadySaved: Bool, sharing: Bool = false) {
        guard !isBusy, !isJoiningManually else { return }
        if preview?.sourceURL != segment.url {
            closePreview()
            preview = PreviewModel(segment: segment, isAlreadySaved: isAlreadySaved)
        }
        if sharing { preview?.wantsShare = true }
    }

    func closePreview() {
        preview?.close()
        preview = nil
    }

    private func show(_ plan: StitchPlan, analysis: StitchAnalysis, shots: [Data],
                      sources: [String]) async throws {
        let image = try await PreviewModel.render(plan, shots: shots)
        try Task.checkCancellation()
        closePreview()
        preview = PreviewModel(image: image, stitched: .init(
            plan: plan, shots: shots,
            skippedDuplicates: analysis.skippedDuplicates, reversed: analysis.reversed,
            sources: sources))
    }

    private func clearError() {
        errorMessage = nil
        unmatched = nil
    }

    func cancel() {
        task?.cancel()
        busyMessage = nil
        selection = shots.map(\.item)
    }

    /// 在后台解码缩略图，不占主线程。
    @concurrent
    private nonisolated static func thumbnail(_ data: Data) async -> UIImage? {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, options),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: 300,
                  kCGImageSourceShouldCache: false,
              ] as CFDictionary)
        else { return nil }
        return UIImage(cgImage: image)
    }
}
