import CoreGraphics
import Foundation
import ImageIO
import UIKit
@testable import LongScreenshot

/// 原点在左上角的灰度画布。返回紧排的像素。
func grayBitmap(width: Int, height: Int, draw: (CGContext) -> Void) -> [UInt8] {
    var pixels = [UInt8](repeating: 255, count: width * height)
    pixels.withUnsafeMutableBytes { buffer in
        let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                                bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        context.interpolationQuality = .high
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 1, y: -1)
        UIGraphicsPushContext(context)
        draw(context)
        UIGraphicsPopContext()
    }
    return pixels
}

/// 灰度画面当作 full range 的 NV12 帧用（色度恒为 128）。
func withGrayFrame<T>(_ y: [UInt8], width: Int, height: Int, _ body: (NV12Frame) throws -> T) rethrows -> T {
    let chroma = [UInt8](repeating: 128, count: (width + 1) / 2 * 2 * ((height + 1) / 2))
    return try y.withUnsafeBufferPointer { luma in
        try chroma.withUnsafeBufferPointer { cbcr in
            try body(NV12Frame(width: width, height: height, y: luma.baseAddress!, yStride: width,
                               cbcr: cbcr.baseAddress!, cbcrStride: (width + 1) / 2 * 2, fullRange: true))
        }
    }
}

/// 模拟屏幕：高分辨率（1206 宽）渲染，缩到 886×1920。
enum Screen {
    static let width = 886
    static let height = 1920
    static let hiWidth = 1206.0
    static let scale = 886.0 / 1206.0
    static let hiHeight = 1920 / scale
    static let topBar = 300.0
    static let bottomBar = 210.0
    static var header: Int { Int((topBar * scale).rounded()) }
    /// 时钟和录制指示都在这条线以上，标题块在下面。
    static var statusBar: Int { Int((150 * scale).rounded()) }
    /// 长图开头保留的标题栏行数。
    static var keptHeader: Int { header - statusBar }
}

struct SimPage {
    let image: CGImage
    let height: Double
    /// 内容会变的广告所在区域（高分辨率坐标）。
    let ad: ClosedRange<Double>
    /// 缩到 886 宽的真值。
    let truth: [UInt8]
    let truthRows: Int

    /// 能滚到的最大偏移：页尾正好停在底栏上沿。
    var maxOffset: Double { height - (Screen.hiHeight - Screen.bottomBar) }

    /// 广告高度和每隔几个 tick 换一次画面。
    let adHeight: Int
    let adPeriod: Int

    init(height: Int, seed: UInt64, adHeight: Int = 420, adPeriod: Int = 20) {
        self.adHeight = adHeight
        self.adPeriod = adPeriod
        var random = SeededGenerator(seed: seed)
        let ad = Double(height) * 0.4...Double(height) * 0.4 + Double(adHeight)
        let width = Int(Screen.hiWidth)
        var pixels = grayBitmap(width: width, height: height) { context in
            var y = 320
            var sinceBlank = 0
            var block = 0
            while y < height - 80 {
                block += 1
                if block % 9 == 0 {
                    // 一串版式相同、只有编号不同的条目。
                    for item in 0..<5 where y < height - 200 {
                        context.fill(0.5, CGRect(x: 40, y: y + 10, width: 90, height: 90))
                        ("订单 " + String(Int(seed) * 1000 + block * 10 + item)).draw(at: CGPoint(x: 160, y: y + 14), withAttributes: [
                            .font: UIFont.boldSystemFont(ofSize: 48), .foregroundColor: UIColor.black,
                        ])
                        context.fill(0.4, CGRect(x: 160, y: y + 82, width: 480, height: 18))
                        y += 140
                    }
                }
                let line = Int.random(in: 24...50, using: &random)
                var x = 40
                while x < width - 140 {
                    let word = Int.random(in: 20...150, using: &random)
                    context.fill(CGFloat.random(in: 0...0.65, using: &random),
                                 CGRect(x: x, y: y, width: min(word, width - 60 - x), height: line))
                    x += word + Int.random(in: 14...80, using: &random)
                }
                let step = line + Int.random(in: 16...48, using: &random)
                y += step
                sinceBlank += step
                if sinceBlank > 1800 {
                    y += 500
                    sinceBlank = 0
                }
            }
            context.fill(1, CGRect(x: 0, y: ad.lowerBound, width: Screen.hiWidth, height: Double(adHeight)))
        }
        image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: width,
                        space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: 0),
                        provider: CGDataProvider(data: Data(bytes: &pixels, count: pixels.count) as CFData)!,
                        decode: nil, shouldInterpolate: true, intent: .defaultIntent)!
        self.height = Double(height)
        self.ad = ad
        truthRows = Int(Double(height) * Screen.scale)
        let page = image
        let rows = truthRows
        truth = grayBitmap(width: Screen.width, height: rows) { context in
            context.scaleBy(x: Screen.scale, y: Screen.scale)
            context.drawImageUpright(page, at: 0)
        }
    }

    /// 偏移 offset 处的一屏。tick 用来驱动时钟、录制动画、头像和广告的变化。
    func frame(at offset: Double, tick: Int, scrollbar: Bool = false) -> [UInt8] {
        grayBitmap(width: Screen.width, height: Screen.height) { context in
            context.scaleBy(x: Screen.scale, y: Screen.scale)
            context.fill(1, CGRect(x: 0, y: 0, width: Screen.hiWidth, height: Screen.hiHeight + 2))
            context.drawImageUpright(image, at: -offset)
            // 广告：随时间换内容。
            let adTop = ad.lowerBound - offset
            let phase = tick / adPeriod
            context.fill(0.55 + CGFloat(phase % 3) * 0.12, CGRect(x: 60, y: adTop + 30, width: 1080, height: Double(adHeight) - 60))
            context.fill(0.15, CGRect(x: 100 + (phase % 4) * 150, y: Int(adTop) + 120, width: 300, height: adHeight * 3 / 14))
            if scrollbar {
                let y = Screen.topBar + 20 + max(0, offset) / height * (Screen.hiHeight - 800)
                context.setFillColor(UIColor(white: 0.55, alpha: 1).cgColor)
                UIBezierPath(roundedRect: CGRect(x: Screen.hiWidth - 18, y: y, width: 9, height: 200),
                             cornerRadius: 4.5).fill()
            }
            // 顶栏：时钟和录制指示动画。
            context.fill(0.88, CGRect(x: 0, y: 0, width: Screen.hiWidth, height: Screen.topBar))
            context.fill(0.5, CGRect(x: 0, y: Screen.topBar - 3, width: Screen.hiWidth, height: 3))
            ("9:" + String(41 + tick / 90)).draw(at: CGPoint(x: 80, y: 40), withAttributes: [
                .font: UIFont.boldSystemFont(ofSize: 52), .foregroundColor: UIColor.black,
            ])
            context.fill(tick / 8 % 2 == 0 ? 0.05 : 0.45, CGRect(x: 480, y: 30, width: 240, height: 80))
            context.fill(0.2, CGRect(x: 360, y: 190, width: 480, height: 56))
            // 底栏：头像、点赞数会变。
            let bottom = Screen.hiHeight - Screen.bottomBar
            context.fill(0.9, CGRect(x: 0, y: bottom, width: Screen.hiWidth, height: Screen.bottomBar + 2))
            context.fill(0.5, CGRect(x: 0, y: bottom, width: Screen.hiWidth, height: 3))
            context.fill(0.2 + CGFloat(tick / 40 % 3) * 0.2, CGRect(x: 50, y: bottom + 40, width: 100, height: 100))
            ("赞 " + String(120 + tick / 15)).draw(at: CGPoint(x: 700, y: bottom + 55), withAttributes: [
                .font: UIFont.systemFont(ofSize: 48), .foregroundColor: UIColor.black,
            ])
            for i in 0..<3 {
                context.fill(0.3, CGRect(x: 240 + i * 150, y: Int(bottom) + 55, width: 70, height: 70))
            }
        }
    }
}

extension CGContext {
    /// 在左上角原点坐标里把整页画在 y = top 处。
    func drawImageUpright(_ image: CGImage, at top: Double) {
        saveGState()
        translateBy(x: 0, y: top + Double(image.height))
        scaleBy(x: 1, y: -1)
        draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        restoreGState()
    }
}

/// 匀速加抖动地从 from 走到 to。
func ramp(from: Double, to: Double, speed: ClosedRange<Double>, seed: UInt64) -> [Double] {
    var random = SeededGenerator(seed: seed)
    var result: [Double] = []
    var y = from
    while abs(to - y) > 0.01 {
        let step = Double.random(in: speed, using: &random)
        y = to > y ? min(y + step, to) : max(y - step, to)
        result.append(y)
    }
    return result
}

/// 把偏移序列逐帧喂给会话，返回用过的时间。
@discardableResult
func feed(_ session: ScrollCaptureSession, _ page: SimPage, _ offsets: [Double],
          tick: inout Int, scrollbar: Bool = false) throws -> TimeInterval {
    var time = Double(tick) / 30
    for offset in offsets {
        tick += 1
        time = Double(tick) / 30
        let pixels = page.frame(at: offset, tick: tick, scrollbar: scrollbar)
        try withGrayFrame(pixels, width: Screen.width, height: Screen.height) {
            _ = try session.process($0, time: time)
        }
    }
    return time
}

func captureDirectory() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("capture-test-" + UUID().uuidString)
}

func decodeGray(_ url: URL) throws -> (pixels: [UInt8], width: Int, height: Int) {
    let source = CGImageSourceCreateWithURL(url as CFURL, nil)!
    let image = CGImageSourceCreateImageAtIndex(source, 0, nil)!
    let pixels = grayBitmap(width: image.width, height: image.height) {
        $0.drawImageUpright(image, at: 0)
    }
    return (pixels, image.width, image.height)
}

struct Alignment {
    var startRow = 0
    /// 相对首块的最大累计错位。
    var finalDrift = 0
    /// 相邻有效块之间最大的错位跳变。
    var maxJump = 0
    var worstError = 0.0
    var endRow = 0
}

/// 逐块把输出对到真值长页上。expectedStart 是首行应当落在的真值行。
func align(_ output: (pixels: [UInt8], width: Int, height: Int), with page: SimPage,
           expectedStart: Int) -> Alignment {
    let width = Screen.width, used = width * 94 / 100, block = 32
    let adRows = Int(page.ad.lowerBound * Screen.scale) - 2...Int(page.ad.upperBound * Screen.scale) + 2
    func error(_ row: Int, _ truthRow: Int) -> Double? {
        guard truthRow >= 0, truthRow + block <= page.truthRows else { return nil }
        var sum = 0, count = 0
        for y in 0..<block {
            for x in stride(from: 0, to: used, by: 2) {
                sum += abs(Int(output.pixels[(row + y) * width + x]) - Int(page.truth[(truthRow + y) * width + x]))
                count += 1
            }
        }
        return count > 0 ? Double(sum) / Double(count) : nil
    }
    func informative(_ row: Int) -> Bool {
        var changes = 0
        for y in 1..<block where abs(Int(output.pixels[(row + y) * width + 300]) - Int(output.pixels[(row + y - 1) * width + 300])) > 20
            || abs(Int(output.pixels[(row + y) * width + 100]) - Int(output.pixels[(row + y - 1) * width + 100])) > 20 {
            changes += 1
        }
        return changes > 0
    }
    var result = Alignment()
    var shift = 0
    var isFirst = true
    var row = 0
    while row + block <= output.height {
        defer { row += block }
        guard informative(row) else { continue }
        // 广告内容每帧可能不同，碰到广告区的块整块不比。
        let expected = expectedStart + row + shift
        if !isFirst, expected + block + 12 > adRows.lowerBound, expected - 12 < adRows.upperBound { continue }
        let radius = isFirst ? 40 : 10
        let base = expectedStart + row + shift
        let candidates = (-radius...radius).compactMap { d in error(row, base + d).map { (d, $0) } }
        guard let best = candidates.min(by: { $0.1 < $1.1 }) else { continue }
        shift += best.0
        result.worstError = max(result.worstError, best.1)
        if isFirst {
            result.startRow = expectedStart + shift
            isFirst = false
        } else {
            result.maxJump = max(result.maxJump, abs(best.0))
        }
        result.finalDrift = expectedStart + shift - result.startRow
    }
    result.endRow = expectedStart + shift + output.height
    return result
}
