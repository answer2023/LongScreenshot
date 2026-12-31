import CoreGraphics
import Foundation
import ImageIO

enum StitchError: Error, Equatable, LocalizedError {
    /// 原始选择顺序里的序号（从 0 开始），按拼接后的上下顺序。
    struct Pair: Equatable, Sendable {
        let upper: Int
        let lower: Int
    }

    case notEnoughImages
    case unreadableImage(index: Int)
    case imageTooSmall
    case aspectMismatch(index: Int)
    case outputTooLarge(height: Int, limit: Int)
    case outOfMemory
    case noOverlap(pairs: [Pair])

    var errorDescription: String? {
        switch self {
        case .notEnoughImages: "请至少选择 2 张截图。"
        case .unreadableImage(let index): "第 " + String(index + 1) + " 张图片无法读取。"
        case .imageTooSmall: "图片尺寸太小，无法拼接。"
        case .aspectMismatch(let index):
            "第 " + String(index + 1) + " 张的宽高比和第 1 张不同。请选择同一台设备、同一方向的截图。"
        case .outputTooLarge(let height, let limit):
            "拼接后高度约 " + String(height) + " 像素，超过上限 " + String(limit) + " 像素。请减少张数后分批拼接。"
        case .outOfMemory: "内存不足，请减少张数后重试。"
        case .noOverlap(let pairs):
            pairs.map { "第 " + String($0.upper + 1) + " 张和第 " + String($0.lower + 1) + " 张之间" }
                .joined(separator: "、") + "没有重叠，中间漏了一截。请补截这一段，或改用滚动截图。"
        }
    }
}

/// 拼接方案：从上到下依次取哪张图的哪些行。
struct StitchPlan: Equatable, Sendable {
    struct Segment: Equatable, Sendable {
        /// 原始选择顺序里的序号。
        let index: Int
        var start: Int
        var end: Int
    }

    var segments: [Segment]
    /// 每张图归一化后的尺寸，也就是第 1 张的尺寸。
    let width: Int
    let height: Int
    let colorSpace: CGColorSpace?

    var seamCount: Int { max(0, segments.count - 1) }
    var outputHeight: Int { segments.reduce(0) { $0 + $1.end - $1.start } }

    /// 第 seam 处接缝上图结尾行（不含）的可选范围；上图至少留 1 行。
    func upperEndRange(seam: Int) -> ClosedRange<Int> { (segments[seam].start + 1)...height }

    /// 第 seam 处接缝下图起始行的可选范围；下图至少留 1 行。
    func lowerStartRange(seam: Int) -> ClosedRange<Int> { 0...(segments[seam + 1].end - 1) }

    mutating func setUpperEnd(_ row: Int, seam: Int) {
        let range = upperEndRange(seam: seam)
        segments[seam].end = min(max(row, range.lowerBound), range.upperBound)
    }

    mutating func setLowerStart(_ row: Int, seam: Int) {
        let range = lowerStartRange(seam: seam)
        segments[seam + 1].start = min(max(row, range.lowerBound), range.upperBound)
    }
}

struct StitchAnalysis: Sendable {
    var plan: StitchPlan
    /// 没对上的相邻两张，和 gapSeams 一一对应。
    var gaps: [StitchError.Pair]
    var gapSeams: [Int]
    var skippedDuplicates: [Int]
    var reversed: Bool
}

/// CGImage 是不可变对象，跨任务传递安全。
struct StitchResult: @unchecked Sendable {
    let image: CGImage
    let plan: StitchPlan
    let skippedDuplicates: [Int]
    let reversed: Bool
}

enum ImageStitcher {
    /// 输出像素上限。长图按每像素 4 字节占内存，6000 万像素约 240 MB；编码和预览还要额外内存，
    /// 这个量级在支持 iOS 18 的 iPhone 上留有余量。宽 1206 时约合 49700 像素高。
    static let maxOutputPixels = 60_000_000

    private struct Draft {
        var segments: [StitchPlan.Segment] = []
        var gaps: [StitchError.Pair] = []
        var gapSeams: [Int] = []
        var duplicates: [Int] = []
        var matches = 0
    }

    /// 后台执行，可取消。load 按需解码第 i 张，用完即释放。
    @concurrent
    static func stitch(count: Int, maxPixels: Int = maxOutputPixels,
                       load: @Sendable (Int) throws -> CGImage) async throws -> StitchResult {
        let analysis = try await analyze(count: count, load: load)
        guard analysis.gaps.isEmpty else { throw StitchError.noOverlap(pairs: analysis.gaps) }
        let image = try await render(analysis.plan, maxPixels: maxPixels, load: load)
        return StitchResult(image: image, plan: analysis.plan,
                            skippedDuplicates: analysis.skippedDuplicates, reversed: analysis.reversed)
    }

    /// 只算方案。有接缝对不上时方案里给默认切点，列在 gaps 里。
    @concurrent
    static func analyze(count: Int, load: @Sendable (Int) throws -> CGImage) async throws -> StitchAnalysis {
        guard count >= 2 else { throw StitchError.notEnoughImages }

        var signatures: [RowSignature] = []
        var resampled = false
        var width = 0, height = 0
        var colorSpace: CGColorSpace?
        for i in 0..<count {
            try Task.checkCancellation()
            try autoreleasepool {
                var image = try load(i)
                if i == 0 {
                    width = image.width
                    height = image.height
                    if let space = image.colorSpace, space.model == .rgb, space.supportsOutput {
                        colorSpace = space
                    }
                }
                if image.width != width || image.height != height { resampled = true }
                image = try normalize(image, index: i, width: width, height: height)
                signatures.append(try RowSignature(image: image))
            }
        }

        var configuration = OverlapMatcher.Configuration()
        if resampled { configuration.rowSlack = 1 }

        var draft = try makePlan(signatures, order: Array(0..<count), configuration: configuration)
        var reversed = false
        // 没对上的接缝不少于对上的，就试一次反序；反序对上的更多才采用。
        if !draft.gaps.isEmpty, draft.gaps.count >= draft.matches {
            let backwards = try makePlan(signatures, order: Array((0..<count).reversed()),
                                         configuration: configuration)
            if backwards.matches > draft.matches {
                draft = backwards
                reversed = true
            }
        }

        return StitchAnalysis(
            plan: StitchPlan(segments: draft.segments, width: width, height: height, colorSpace: colorSpace),
            gaps: draft.gaps, gapSeams: draft.gapSeams,
            skippedDuplicates: draft.duplicates.sorted(), reversed: reversed)
    }

    /// 按方案渲染。
    @concurrent
    static func render(_ plan: StitchPlan, maxPixels: Int = maxOutputPixels,
                       load: @Sendable (Int) throws -> CGImage) async throws -> CGImage {
        let width = plan.width, height = plan.height
        let total = plan.outputHeight
        guard total <= maxPixels / width else {
            throw StitchError.outputTooLarge(height: total, limit: maxPixels / width)
        }

        guard let context = CGContext(
            data: nil, width: width, height: total, bitsPerComponent: 8, bytesPerRow: 0,
            space: plan.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { throw StitchError.outOfMemory }
        context.interpolationQuality = .high

        var offset = 0
        for segment in plan.segments {
            try Task.checkCancellation()
            let length = segment.end - segment.start
            guard length > 0 else { continue }
            try autoreleasepool {
                let image = try normalize(try load(segment.index), index: segment.index,
                                          width: width, height: height)
                guard let part = image.cropping(to: CGRect(x: 0, y: segment.start,
                                                           width: width, height: length))
                else { throw StitchError.unreadableImage(index: segment.index) }
                context.draw(part, in: CGRect(x: 0, y: total - offset - length,
                                              width: width, height: length))
            }
            offset += length
        }
        guard let output = context.makeImage() else { throw StitchError.outOfMemory }
        return output
    }

    private static func makePlan(_ signatures: [RowSignature], order: [Int],
                                 configuration: OverlapMatcher.Configuration) throws -> Draft {
        var plan = Draft()
        let height = signatures[order[0]].height
        var current = StitchPlan.Segment(index: order[0], start: 0, end: height)
        for next in order.dropFirst() {
            try Task.checkCancellation()
            let a = signatures[current.index], b = signatures[next]
            let match = OverlapMatcher.match(a, b, configuration: configuration)
            try Task.checkCancellation()
            switch match {
            case .duplicate:
                plan.duplicates.append(next)
            case .noOverlap:
                // 手动接的默认切点：去掉上一张的底栏和下一张的顶栏，认不出栏就用整张。
                let bars = OverlapMatcher.fixedBars(a, b, configuration: configuration)
                current.end = max(current.start + 1, height - bars.footer)
                plan.segments.append(current)
                plan.gaps.append(.init(upper: current.index, lower: next))
                plan.gapSeams.append(plan.segments.count - 1)
                current = StitchPlan.Segment(index: next, start: bars.header, end: height)
            case .matched(let d, var cut, let header, let footer, _):
                // 上面那条缝要手动接，这张至少留一行，否则缝就指到别的图上了。
                let isBelowGap = plan.gapSeams.last.map { $0 == plan.segments.count - 1 } ?? false
                // 本张的起始切口晚于结束切口时，带下限重新选。
                if cut + d < current.start {
                    cut = OverlapMatcher.chooseCut(a, b, offset: d, headerRows: header,
                                                   footerRows: footer,
                                                   minimumCut: current.start - d,
                                                   configuration: configuration)
                }
                current.end = max(current.start, cut + d)
                if isBelowGap, current.end == current.start {
                    current.end += 1
                    cut += 1
                }
                // 一行都没贡献的图不进方案。
                if current.end > current.start { plan.segments.append(current) }
                current = StitchPlan.Segment(index: next, start: cut, end: height)
                plan.matches += 1
            }
        }
        plan.segments.append(current)
        return plan
    }

    /// 缩放到第 1 张的尺寸；宽高比不同则报错。
    static func normalize(_ image: CGImage, index: Int,
                                  width: Int, height: Int) throws -> CGImage {
        if image.width == width, image.height == height { return image }
        let scaled = Double(image.height) * Double(width) / Double(image.width)
        guard abs(scaled - Double(height)) <= 2 else { throw StitchError.aspectMismatch(index: index) }
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: image.colorSpace.flatMap { $0.model == .rgb && $0.supportsOutput ? $0 : nil }
                ?? CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { throw StitchError.outOfMemory }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let result = context.makeImage() else { throw StitchError.outOfMemory }
        return result
    }

    /// 从图片数据解码，按 EXIF 方向转正。
    static func decode(_ data: Data, index: Int) throws -> CGImage {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, options),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, options) as? [CFString: Any]
        else { throw StitchError.unreadableImage(index: index) }
        let orientation = properties[kCGImagePropertyOrientation] as? Int ?? 1
        let image: CGImage?
        if orientation == 1 {
            image = CGImageSourceCreateImageAtIndex(source, 0, options)
        } else {
            let side = max(properties[kCGImagePropertyPixelWidth] as? Int ?? 0,
                           properties[kCGImagePropertyPixelHeight] as? Int ?? 0)
            guard side > 0 else { throw StitchError.unreadableImage(index: index) }
            image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: side,
                kCGImageSourceShouldCache: false,
            ] as CFDictionary)
        }
        guard let image else { throw StitchError.unreadableImage(index: index) }
        return image
    }
}
