import CoreGraphics
import UIKit
@testable import LongScreenshot

struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/// 原点在左上角的 1x 绘图。
func makeImage(width: Int, height: Int, draw: (CGContext) -> Void) -> CGImage {
    let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                            bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    context.translateBy(x: 0, y: CGFloat(height))
    context.scaleBy(x: 1, y: -1)
    context.setFillColor(UIColor.white.cgColor)
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    UIGraphicsPushContext(context)
    draw(context)
    UIGraphicsPopContext()
    return context.makeImage()!
}

extension CGContext {
    func fill(_ gray: CGFloat, _ rect: CGRect, alpha: CGFloat = 1) {
        setFillColor(UIColor(white: gray, alpha: alpha).cgColor)
        fill(rect)
    }

    /// 在左上角原点的坐标里正着画一张图。
    func drawUpright(_ image: CGImage, in rect: CGRect) {
        UIImage(cgImage: image).draw(in: rect)
    }
}

let pageWidth = 400
let screenHeight = 900

/// 模拟网页 / 聊天内容的高图：随机色块组成的“文字行”。blankEvery > 0 时插入大片空白。
func tallPage(height: Int = 4000, seed: UInt64 = 1, blankEvery: Int = 0, blankHeight: Int = 0) -> CGImage {
    var random = SeededGenerator(seed: seed)
    return makeImage(width: pageWidth, height: height) { context in
        var y = 6
        var sinceBlank = 0
        while y < height - 30 {
            let line = Int.random(in: 8...22, using: &random)
            var x = 12
            while x < pageWidth - 60 {
                let word = Int.random(in: 8...60, using: &random)
                context.fill(CGFloat.random(in: 0...0.7, using: &random),
                             CGRect(x: x, y: y, width: word, height: line))
                x += word + Int.random(in: 4...30, using: &random)
            }
            let step = line + Int.random(in: 4...18, using: &random)
            y += step
            sinceBlank += step
            if blankEvery > 0, sinceBlank >= blankEvery {
                y += blankHeight
                sinceBlank = 0
            }
        }
    }
}

/// 版式完全相同、只有编号不同的列表。
func numberedList(rows: Int, rowHeight: Int = 90, numbered: Bool = true) -> CGImage {
    makeImage(width: pageWidth, height: rows * rowHeight) { context in
        for i in 0..<rows {
            let top = i * rowHeight
            context.fill(0.4, CGRect(x: 14, y: top + 20, width: 48, height: 48))
            context.fill(0.2, CGRect(x: 76, y: top + 58, width: 180, height: 10))
            context.fill(0.8, CGRect(x: 0, y: top + rowHeight - 2, width: pageWidth, height: 2))
            let title = numbered ? "订单 " + String(1000 + i * 37) : "订单"
            (title as NSString).draw(at: CGPoint(x: 76, y: top + 16), withAttributes: [
                .font: UIFont.boldSystemFont(ofSize: 30), .foregroundColor: UIColor.black,
            ])
        }
    }
}

struct Chrome {
    enum Kind { case none, opaque, translucent }
    var kind = Kind.none
    var top = 108      // 12%
    var bottom = 81    // 9%
    var clock: String?
    var scrollbar = false

    static let opaque = Chrome(kind: .opaque)
}

/// 从高图裁一屏，并叠加顶栏 / 底栏 / 时钟 / 滚动条。offset 是内容在屏幕第 0 行对应的高图行号。
func screenshot(_ page: CGImage, offset: Int, chrome: Chrome = Chrome(),
                height: Int = screenHeight) -> CGImage {
    let width = page.width
    return makeImage(width: width, height: height) { context in
        let opaque = chrome.kind == .opaque
        // 不透明栏：内容只出现在两栏之间。半透明 / 无栏：内容铺满全屏。
        let top = opaque ? chrome.top : 0
        let bottom = opaque ? chrome.bottom : 0
        let slice = page.cropping(to: CGRect(x: 0, y: offset + top, width: width,
                                             height: height - top - bottom))!
        context.drawUpright(slice, in: CGRect(x: 0, y: top, width: width, height: slice.height))

        if chrome.kind != .none {
            let bars = [CGRect(x: 0, y: 0, width: width, height: chrome.top),
                        CGRect(x: 0, y: height - chrome.bottom, width: width, height: chrome.bottom)]
            for bar in bars {
                if chrome.kind == .translucent {
                    // 模糊：把栏下内容缩得很小再放大，然后蒙一层半透明白。
                    let under = page.cropping(to: CGRect(x: 0, y: offset + Int(bar.minY),
                                                         width: width, height: Int(bar.height)))!
                    let small = makeImage(width: 16, height: 6) { c in
                        c.interpolationQuality = .high
                        c.drawUpright(under, in: CGRect(x: 0, y: 0, width: 16, height: 6))
                    }
                    context.saveGState()
                    context.clip(to: bar)
                    context.drawUpright(small, in: bar)
                    context.restoreGState()
                    context.fill(0.95, bar, alpha: 0.7)
                } else {
                    context.fill(0.92, bar)
                }
            }
            context.fill(0.1, CGRect(x: 130, y: chrome.top - 40, width: 140, height: 22))
            for i in 0..<4 {
                context.fill(0.3, CGRect(x: 40 + i * 95, y: height - chrome.bottom + 20,
                                         width: 34, height: 34))
            }
        }
        if let clock = chrome.clock {
            (clock as NSString).draw(at: CGPoint(x: 24, y: 10), withAttributes: [
                .font: UIFont.boldSystemFont(ofSize: 26), .foregroundColor: UIColor.black,
            ])
        }
        if chrome.scrollbar {
            context.fill(0.5, CGRect(x: width - 8, y: 120 + offset / 8, width: 5, height: 90))
        }
    }
}

/// 正确的拼接结果：首张的顶部 + 高图中段 + 末张的底部。
func expectedStitch(_ page: CGImage, shots: [CGImage], offsets: [Int], chrome: Chrome) -> CGImage {
    let first = shots.first!, last = shots.last!
    let height = first.height
    let top = chrome.kind == .none ? 0 : chrome.top
    let bottom = chrome.kind == .none ? 0 : chrome.bottom
    let total = offsets.last! - offsets.first! + height
    return makeImage(width: page.width, height: total) { context in
        let middle = total - top - bottom
        let slice = page.cropping(to: CGRect(x: 0, y: offsets.first! + top,
                                             width: page.width, height: middle))!
        context.drawUpright(slice, in: CGRect(x: 0, y: top, width: page.width, height: middle))
        if top > 0 {
            context.drawUpright(first.cropping(to: CGRect(x: 0, y: 0, width: page.width, height: top))!,
                                in: CGRect(x: 0, y: 0, width: page.width, height: top))
        }
        if bottom > 0 {
            context.drawUpright(
                last.cropping(to: CGRect(x: 0, y: height - bottom, width: page.width, height: bottom))!,
                in: CGRect(x: 0, y: total - bottom, width: page.width, height: bottom))
        }
    }
}

/// 灰度差超过 8 的像素比例（忽略右侧 4% 的滚动条区域）。尺寸不同返回 1。
func differingFraction(_ a: CGImage, _ b: CGImage) -> Double {
    guard a.width == b.width, a.height == b.height else { return 1 }
    func gray(_ image: CGImage) -> [UInt8] {
        var buffer = [UInt8](repeating: 0, count: image.width * image.height)
        buffer.withUnsafeMutableBytes { raw in
            let context = CGContext(data: raw.baseAddress, width: image.width, height: image.height,
                                    bitsPerComponent: 8, bytesPerRow: image.width,
                                    space: CGColorSpaceCreateDeviceGray(),
                                    bitmapInfo: CGImageAlphaInfo.none.rawValue)!
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        return buffer
    }
    let x = gray(a), y = gray(b)
    let used = Int(Double(a.width) * 0.96)
    var count = 0
    for row in 0..<a.height {
        for column in 0..<used where abs(Int(x[row * a.width + column]) - Int(y[row * a.width + column])) > 8 {
            count += 1
        }
    }
    return Double(count) / Double(used * a.height)
}

func stitch(_ images: [CGImage], maxPixels: Int = ImageStitcher.maxOutputPixels) async throws -> StitchResult {
    try await ImageStitcher.stitch(count: images.count, maxPixels: maxPixels) { images[$0] }
}
