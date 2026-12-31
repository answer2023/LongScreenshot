import CoreGraphics
import UIKit

/// 矢量数据 + 源图 → 像素。编辑画布、预览分块和导出条带都走这里。不跨线程共用。
final class AnnotationRenderer {
    private let source: CGImage
    var items: [Annotation]
    /// 打码格子的平均色：按打码范围、格子行缓存。
    private var cells: [CGRect: [Int: [UInt8]]] = [:]

    init(source: CGImage, items: [Annotation] = []) {
        self.source = source
        self.items = items
    }

    /// 打码格子的边长下限。文字比格子小得多才认不出来。
    static func blockSize(imageWidth: Int) -> Int { max(12, imageWidth / 16) }

    static func colorSpace(for image: CGImage) -> CGColorSpace {
        image.colorSpace.flatMap { $0.model == .rgb && $0.supportsOutput ? $0 : nil }
            ?? CGColorSpace(name: CGColorSpace.sRGB)!
    }

    /// context 的坐标是整图像素、原点左上、y 向下。只画和 visible 相交的部分。
    /// 打码总在标注下面。
    func draw(in context: CGContext, visible: CGRect) {
        UIGraphicsPushContext(context)
        defer { UIGraphicsPopContext() }
        let shown = items.filter { $0.bounds.intersects(visible) }
        for item in shown {
            if case .redact(let style, let rect) = item.shape {
                redact(rect, style: style, visible: visible, in: context)
            }
        }
        for item in shown where !item.isRedaction {
            mark(item, in: context)
        }
    }

    /// 整图的 rows 这一段（含编辑）。没有东西要画时直接返回源图的裁切，不复制像素。
    func strip(_ rows: Range<Int>, colorSpace: CGColorSpace? = nil) -> CGImage? {
        let area = CGRect(x: 0, y: rows.lowerBound, width: source.width, height: rows.count)
        guard let part = source.cropping(to: area) else { return nil }
        guard items.contains(where: { $0.bounds.intersects(area) }) else { return part }
        guard let context = CGContext(
            data: nil, width: source.width, height: rows.count, bitsPerComponent: 8, bytesPerRow: 0,
            space: colorSpace ?? Self.colorSpace(for: source),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { return nil }
        render(part, area: area, in: context)
        return context.makeImage()
    }

    /// 把 area 这一段画进大小相同的位图。
    func render(_ part: CGImage, area: CGRect, in context: CGContext) {
        context.saveGState()
        defer { context.restoreGState() }
        context.draw(part, in: CGRect(origin: .zero, size: area.size))
        context.translateBy(x: 0, y: area.height)
        context.scaleBy(x: 1, y: -1)
        context.translateBy(x: -area.minX, y: -area.minY)
        draw(in: context, visible: area)
    }

    // MARK: - 打码

    private func redact(_ rect: CGRect, style: RedactStyle, visible: CGRect, in context: CGContext) {
        let area = rect.integral.intersection(CGRect(x: 0, y: 0, width: source.width, height: source.height))
        guard !area.isEmpty else { return }
        context.saveGState()
        defer { context.restoreGState() }
        context.setShouldAntialias(false)
        if style == .solid {
            context.setFillColor(UIColor.black.cgColor)
            context.fill(area)
            return
        }
        // 每个格子都不小于 block，边上不留窄条。
        let block = Self.blockSize(imageWidth: source.width)
        let width = Int(area.width), height = Int(area.height)
        let columns = max(1, width / block), rows = max(1, height / block)
        let shown = area.intersection(visible)
        guard !shown.isEmpty else { return }
        let cellHeight = area.height / CGFloat(rows)
        let first = max(0, Int((shown.minY - area.minY) / cellHeight) - 1)
        let last = min(rows - 1, Int((shown.maxY - area.minY) / cellHeight) + 1)
        let space = Self.colorSpace(for: source)

        if style == .mosaic {
            context.setFillColorSpace(space)
            for row in first...last {
                let colors = averages(area, row: row, rows: rows, columns: columns)
                let top = row * height / rows, bottom = (row + 1) * height / rows
                for column in 0..<columns {
                    let left = column * width / columns, right = (column + 1) * width / columns
                    var components = (0..<3).map { CGFloat(colors[column * 4 + $0]) / 255 }
                    components.append(1)
                    context.setFillColor(components)
                    context.fill(CGRect(x: area.minX + CGFloat(left), y: area.minY + CGFloat(top),
                                        width: CGFloat(right - left), height: CGFloat(bottom - top)))
                }
            }
            return
        }

        // 模糊：只用格子平均色做双线性放大，和原图的细节无关。四周各补一格，边缘才完全不透明。
        var pixels: [UInt8] = []
        for row in (first - 1)...(last + 1) {
            let colors = averages(area, row: min(max(row, 0), rows - 1), rows: rows, columns: columns)
            pixels += colors.prefix(4)
            pixels += colors
            pixels += colors.suffix(4)
        }
        let gridWidth = columns + 2, gridHeight = last - first + 3
        guard let provider = CGDataProvider(data: Data(pixels) as CFData),
              let grid = CGImage(width: gridWidth, height: gridHeight, bitsPerComponent: 8, bitsPerPixel: 32,
                                 bytesPerRow: gridWidth * 4, space: space,
                                 bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                                 provider: provider, decode: nil, shouldInterpolate: true,
                                 intent: .defaultIntent)
        else {
            context.fill(area)
            return
        }
        let cellWidth = area.width / CGFloat(columns)
        context.clip(to: area)
        context.interpolationQuality = .low
        UIImage(cgImage: grid).draw(in: CGRect(
            x: area.minX - cellWidth, y: area.minY + CGFloat(first - 1) * cellHeight,
            width: CGFloat(gridWidth) * cellWidth, height: CGFloat(gridHeight) * cellHeight))
    }

    /// 第 row 行格子的平均色，RGBX。只解这一行格子，内存和打码范围的高度无关。
    private func averages(_ area: CGRect, row: Int, rows: Int, columns: Int) -> [UInt8] {
        if let cached = cells[area]?[row] { return cached }
        // 读不出像素时给黑色，不能露出原图。
        var result = [UInt8](repeating: 0, count: columns * 4)
        let width = Int(area.width), height = Int(area.height)
        let top = row * height / rows, bottom = (row + 1) * height / rows
        let slice = CGRect(x: area.minX, y: area.minY + CGFloat(top),
                           width: area.width, height: CGFloat(bottom - top))
        guard let part = source.cropping(to: slice),
              let context = CGContext(data: nil, width: width, height: bottom - top, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: Self.colorSpace(for: source),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return result }
        context.draw(part, in: CGRect(x: 0, y: 0, width: width, height: bottom - top))
        guard let data = context.data else { return result }
        let bytes = data.assumingMemoryBound(to: UInt8.self)
        for column in 0..<columns {
            let left = column * width / columns, right = (column + 1) * width / columns
            var sum = (0, 0, 0)
            for y in 0..<(bottom - top) {
                for x in left..<right {
                    let i = (y * width + x) * 4
                    sum.0 += Int(bytes[i])
                    sum.1 += Int(bytes[i + 1])
                    sum.2 += Int(bytes[i + 2])
                }
            }
            let count = (right - left) * (bottom - top)
            result[column * 4] = UInt8(sum.0 / count)
            result[column * 4 + 1] = UInt8(sum.1 / count)
            result[column * 4 + 2] = UInt8(sum.2 / count)
        }
        // 拖动时范围一直在变，缓存不能无限长。
        if cells.count > 32 { cells.removeAll() }
        cells[area, default: [:]][row] = result
        return result
    }

    // MARK: - 标注

    private func mark(_ item: Annotation, in context: CGContext) {
        context.saveGState()
        defer { context.restoreGState() }
        context.setStrokeColor(item.color.uiColor.cgColor)
        context.setFillColor(item.color.uiColor.cgColor)
        context.setLineWidth(item.lineWidth)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        switch item.shape {
        case .redact:
            break
        case .box(let rect):
            context.stroke(rect)
        case .arrow(let start, let end):
            let angle = atan2(end.y - start.y, end.x - start.x)
            let head = min(item.arrowHeadLength, hypot(end.x - start.x, end.y - start.y))
            func back(_ spread: CGFloat) -> CGPoint {
                CGPoint(x: end.x - head * cos(angle + spread), y: end.y - head * sin(angle + spread))
            }
            // 线收在箭头根部，尖端才是尖的。
            context.move(to: start)
            context.addLine(to: CGPoint(x: end.x - head * 0.8 * cos(angle), y: end.y - head * 0.8 * sin(angle)))
            context.strokePath()
            context.move(to: end)
            context.addLine(to: back(.pi / 7))
            context.addLine(to: back(-.pi / 7))
            context.closePath()
            context.fillPath()
        case .pen(let points):
            guard let first = points.first else { return }
            context.move(to: first)
            points.dropFirst().forEach { context.addLine(to: $0) }
            context.strokePath()
        case .text(let string, let origin):
            (string as NSString).draw(at: origin, withAttributes: item.textAttributes)
        }
    }
}
