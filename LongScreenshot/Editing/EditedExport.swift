import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// 带编辑的长图写成 PNG：分条带渲染，边渲染边写，整张图只有源图那一份。
enum EditedPNG {
    static let bandHeight = 512

    @concurrent
    static func write(source: CGImage, rows: Range<Int>, items: [Annotation], to url: URL) async throws {
        let width = source.width
        let renderer = AnnotationRenderer(source: source, items: items)
        let writer = try StreamingPNGWriter(url: url, width: width)
        // StreamingPNGWriter 标的是 sRGB，条带也在 sRGB 里画。
        guard let context = CGContext(
            data: nil, width: width, height: bandHeight, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ), let data = context.data else { throw CocoaError(.fileWriteUnknown) }
        let pixels = data.assumingMemoryBound(to: UInt8.self)
        var packed = [UInt8](repeating: 0, count: width * bandHeight * 3)

        for top in stride(from: rows.lowerBound, to: rows.upperBound, by: bandHeight) {
            try Task.checkCancellation()
            let height = min(bandHeight, rows.upperBound - top)
            let area = CGRect(x: 0, y: top, width: width, height: height)
            try autoreleasepool {
                guard let part = source.cropping(to: area) else { throw CocoaError(.fileWriteUnknown) }
                // 最后一条不足一整条时，内容画在位图的下沿，对应内存的末尾几行。
                renderer.render(part, area: area, in: context)
                let skip = (bandHeight - height) * width
                for i in 0..<(width * height) {
                    packed[i * 3] = pixels[(skip + i) * 4]
                    packed[i * 3 + 1] = pixels[(skip + i) * 4 + 1]
                    packed[i * 3 + 2] = pixels[(skip + i) * 4 + 2]
                }
                try packed.withUnsafeBufferPointer { try writer.append($0.baseAddress!, rows: height) }
            }
        }
        try writer.finish()
    }
}

enum PDFLayout: CaseIterable, Sendable {
    case singlePage, a4

    var title: String {
        switch self {
        case .singlePage: "单页长图"
        case .a4: "A4 分页"
        }
    }
}

enum PDFExport {
    static let fileName = "长截图.pdf"
    static let a4 = CGSize(width: 595.2, height: 841.8)
    /// PDF 规范里单页边长的上限。
    static let maxSide: CGFloat = 14400
    /// 一页里分几段图放进去，免得一次解开太大一块。
    private static let sliceHeight = 1024
    /// 往回找空白行最多找页高的这个比例。
    private static let searchRatio = 0.25

    /// 单页：宽度按 A4 宽，超过上限整页等比缩小。
    static func singlePageSize(width: Int, height: Int) -> CGSize {
        let scale = min(a4.width / CGFloat(width), maxSide / CGFloat(height))
        return CGSize(width: CGFloat(width) * scale, height: CGFloat(height) * scale)
    }

    /// 一页 A4 装得下的像素行数。
    static func pageRows(width: Int) -> Int { max(1, Int(CGFloat(width) * a4.height / a4.width)) }

    @concurrent
    static func write(source: CGImage, rows: Range<Int>, items: [Annotation],
                      layout: PDFLayout, to url: URL) async throws {
        let renderer = AnnotationRenderer(source: source, items: items)
        guard let context = CGContext(url as CFURL, mediaBox: nil, nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        switch layout {
        case .singlePage:
            try addPage(rows, of: renderer, width: source.width,
                        size: singlePageSize(width: source.width, height: rows.count), to: context)
        case .a4:
            var top = rows.lowerBound
            while top < rows.upperBound {
                let end = try autoreleasepool {
                    try pageEnd(from: top, limit: rows.upperBound, renderer: renderer, width: source.width)
                }
                try addPage(top..<end, of: renderer, width: source.width, size: a4, to: context)
                top = end
            }
        }
        context.closePDF()
    }

    /// 从 top 开始的一页切在哪一行（不含）。尽量切在空白处，找不到就按页高硬切。
    static func pageEnd(from top: Int, limit: Int, renderer: AnnotationRenderer, width: Int) throws -> Int {
        try Task.checkCancellation()
        let full = pageRows(width: width)
        guard limit - top > full else { return limit }
        let target = top + full
        let searchTop = target - max(1, Int(Double(full) * searchRatio))
        guard let window = renderer.strip(searchTop..<target),
              let blank = blankRows(window) else { return target }
        // 从下往上找第一段够高的空白，切在中间。
        let minimum = max(2, width / 200)
        var run = 0
        for row in stride(from: blank.count - 1, through: 0, by: -1) {
            run = blank[row] ? run + 1 : 0
            if run >= minimum { return searchTop + row + run / 2 }
        }
        return target
    }

    /// 每一行是不是空白：除两侧边缘外，整行亮度几乎一样。
    private static func blankRows(_ image: CGImage) -> [Bool]? {
        let width = image.width, height = image.height
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                                      bitmapInfo: CGImageAlphaInfo.none.rawValue)
        else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let data = context.data else { return nil }
        let bytes = data.assumingMemoryBound(to: UInt8.self)
        // 边上常有滚动条或分隔线。
        let margin = width / 40
        return (0..<height).map { y in
            var low = UInt8.max, high = UInt8.min
            for x in margin..<(width - margin) {
                let value = bytes[y * width + x]
                low = min(low, value)
                high = max(high, value)
            }
            return high - low <= 10
        }
    }

    private static func addPage(_ rows: Range<Int>, of renderer: AnnotationRenderer, width: Int,
                                size: CGSize, to context: CGContext) throws {
        var box = CGRect(origin: .zero, size: size)
        let info = [kCGPDFContextMediaBox: Data(bytes: &box, count: MemoryLayout<CGRect>.size)]
        context.beginPDFPage(info as CFDictionary)
        defer { context.endPDFPage() }
        let scale = size.width / CGFloat(width)
        for top in stride(from: rows.lowerBound, to: rows.upperBound, by: sliceHeight) {
            try Task.checkCancellation()
            // 多带一行和下一段重叠，阅读器里不露细缝。
            let end = min(top + sliceHeight + 1, rows.upperBound)
            try autoreleasepool {
                guard let slice = renderer.strip(top..<end), let image = compressed(slice) else {
                    throw CocoaError(.fileWriteUnknown)
                }
                context.draw(image, in: CGRect(
                    x: 0, y: size.height - CGFloat(end - rows.lowerBound) * scale,
                    width: size.width, height: CGFloat(end - top) * scale))
            }
        }
    }

    /// 先压成 JPEG：PDF 原样嵌入压缩数据，生成时不用攒着一页的原始像素。
    private static func compressed(_ image: CGImage) -> CGImage? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [
            kCGImageDestinationLossyCompressionQuality: 0.9,
        ] as CFDictionary)
        guard CGImageDestinationFinalize(destination),
              let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(jpegDataProviderSource: provider, decode: nil, shouldInterpolate: true,
                       intent: .defaultIntent)
    }
}
