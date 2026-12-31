import CoreVideo
import Foundation
import ImageIO
import Testing
import UIKit
@testable import LongScreenshot

/// 检查一段输出和真值一致：从 from 偏移开始、到 to 偏移处的可见下沿结束。
func expectMatches(_ segment: CaptureSegment, _ page: SimPage, from: Double, to: Double,
                           statusBar: Int = Screen.statusBar, maxJump: Int = 1,
                           sourceLocation: SourceLocation = #_sourceLocation) throws {
    let keptHeader = Screen.header - statusBar
    let whole = try decodeGray(segment.url)
    #expect(whole.width == Screen.width, sourceLocation: sourceLocation)
    #expect(whole.height == segment.height, sourceLocation: sourceLocation)
    // 开头是一份标题栏：没有时钟，标题块完整。去掉它以后，后面全是正文，栏不会再出现。
    try #require(whole.height > keptHeader, sourceLocation: sourceLocation)
    func isTitle(_ y: Int) -> Bool {
        whole.pixels[y * Screen.width + Screen.width / 2] < 80 && whole.pixels[y * Screen.width + 60] > 200
    }
    let titleRows = (0..<keptHeader).filter(isTitle)
    #expect(abs(titleRows.count - Int(56 * Screen.scale)) <= 2, sourceLocation: sourceLocation)
    #expect(titleRows.first.map { abs($0 + statusBar - Int(190 * Screen.scale)) <= 2 } ?? false,
            sourceLocation: sourceLocation)
    let output = (pixels: Array(whole.pixels[(keptHeader * Screen.width)...]), width: whole.width,
                  height: whole.height - keptHeader)
    let expectedStart = Int((from * Screen.scale).rounded()) + Screen.header
    let footer = Int((Screen.bottomBar * Screen.scale).rounded())
    let expectedEnd = Int((to * Screen.scale).rounded()) + Screen.height - footer - 2
    let expectedHeight = expectedEnd - expectedStart
    let tolerance = expectedHeight / 1000 + 1
    let result = align(output, with: page, expectedStart: expectedStart)
    let summary = Comment(rawValue: "rows \(output.height)/\(expectedHeight) start \(result.startRow)/\(expectedStart)"
        + " drift \(result.finalDrift) jump \(result.maxJump) error \(result.worstError)")
    #expect(abs(output.height - expectedHeight) <= tolerance + 3, summary, sourceLocation: sourceLocation)
    #expect(abs(result.startRow - expectedStart) <= 3, summary, sourceLocation: sourceLocation)
    #expect(abs(result.finalDrift) <= tolerance, summary, sourceLocation: sourceLocation)
    #expect(result.maxJump <= maxJump, summary, sourceLocation: sourceLocation)
    #expect(result.worstError < 14, summary, sourceLocation: sourceLocation)
}

struct PNGWriterTests {
    @Test func batchedRowsRoundTrip() throws {
        var random = SeededGenerator(seed: 5)
        let width = 317, height = 1203
        let pixels = (0..<width * height * 3).map { _ in UInt8.random(in: 0...255, using: &random) }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = try StreamingPNGWriter(url: url, width: width)
        var row = 0
        while row < height {
            let count = min(Int.random(in: 1...97, using: &random), height - row)
            try pixels.withUnsafeBufferPointer { try writer.append($0.baseAddress! + row * width * 3, rows: count) }
            row += count
        }
        try writer.finish()

        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(image.width == width)
        #expect(image.height == height)
        let data = try #require(image.dataProvider?.data as Data?)
        let bytesPerPixel = image.bitsPerPixel / 8
        var mismatched = 0
        for y in 0..<height {
            for x in 0..<width {
                let start = y * image.bytesPerRow + x * bytesPerPixel
                let expected = (y * width + x) * 3
                if data[start..<start + 3].elementsEqual(pixels[expected..<expected + 3]) { continue }
                mismatched += 1
            }
        }
        #expect(mismatched == 0)
    }

    @Test func emptyImageThrows() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = try StreamingPNGWriter(url: url, width: 10)
        #expect(throws: StreamingPNGWriter.WriteError.self) { try writer.finish() }
    }
}

struct NV12Tests {
    @Test(arguments: [false, true], [NV12Frame.Matrix.bt601, .bt709])
    func knownColors(fullRange: Bool, matrix: NV12Frame.Matrix) {
        let colors: [(Double, Double, Double)] = [
            (0, 0, 0), (255, 255, 255), (128, 128, 128), (255, 0, 0), (0, 255, 0), (0, 0, 255), (210, 140, 60),
        ]
        let (kr, kb) = matrix == .bt601 ? (0.299, 0.114) : (0.2126, 0.0722)
        for (r, g, b) in colors {
            let luma = kr * r + (1 - kr - kb) * g + kb * b
            let pb = (b - luma) / (2 * (1 - kb)), pr = (r - luma) / (2 * (1 - kr))
            func byte(_ v: Double) -> UInt8 { UInt8(min(max(v.rounded(), 0), 255)) }
            let y = byte(fullRange ? luma : 16 + luma * 219 / 255)
            let cb = byte(128 + pb * (fullRange ? 1 : 224.0 / 255))
            let cr = byte(128 + pr * (fullRange ? 1 : 224.0 / 255))
            // 奇数起始行，检查色度行对齐。
            let width = 6, height = 6
            let lumaPlane = [UInt8](repeating: y, count: width * height)
            var chroma = [UInt8](repeating: 128, count: width * 3)
            for x in stride(from: 0, to: width, by: 2) {
                chroma[width + x] = cb
                chroma[width + x + 1] = cr
            }
            var out = [UInt8](repeating: 0, count: width * 3)
            lumaPlane.withUnsafeBufferPointer { l in
                chroma.withUnsafeBufferPointer { c in
                    let frame = NV12Frame(width: width, height: height, y: l.baseAddress!, yStride: width,
                                          cbcr: c.baseAddress!, cbcrStride: width, fullRange: fullRange, matrix: matrix)
                    out.withUnsafeMutableBufferPointer {
                        NV12Converter.convert(frame, rows: 3..<4, into: $0.baseAddress!)
                    }
                }
            }
            for x in 0..<width {
                #expect(abs(Double(out[x * 3]) - r) <= 3)
                #expect(abs(Double(out[x * 3 + 1]) - g) <= 3)
                #expect(abs(Double(out[x * 3 + 2]) - b) <= 3)
            }
        }
    }
}

struct StatusBarHeightTests {
    private func defaults() -> UserDefaults { UserDefaults(suiteName: "statusbar-" + UUID().uuidString)! }

    @Test func usesTheRememberedPhoneOnlyWhenTheShapeMatches() {
        let store = defaults()
        #expect(StatusBarHeight.rows(width: 1206, height: 2622, defaults: store) == 184)
        #expect(StatusBarHeight.rows(width: 750, height: 1334, defaults: store) == 40)
        store.set([62.0 / 874, 874.0 / 402], forKey: StatusBarHeight.key)
        #expect(StatusBarHeight.rows(width: 1206, height: 2622, defaults: store) == 186)
        #expect(StatusBarHeight.rows(width: 750, height: 1334, defaults: store) == 40)
        #expect(StatusBarHeight.rows(width: 0, height: 0, defaults: store) == 0)
    }
}

struct ScrollSimulationTests {
    /// 变速、回滑、快速甩动、顶部和末尾回弹。
    @Test func longPageWithEveryKindOfMotion() throws {
        let page = SimPage(height: 14000, seed: 31)
        let session = ScrollCaptureSession(directory: captureDirectory(), statusBarRows: { _, _ in Screen.statusBar })
        let end = page.maxOffset
        var offsets: [Double] = [0, 0, 0]
        offsets += ramp(from: 0, to: -160, speed: 30...40, seed: 1)
        offsets += ramp(from: -160, to: 0, speed: 30...40, seed: 2)
        offsets += [0, 0]
        offsets += ramp(from: 0, to: 2600.4, speed: 2.3...47, seed: 3)
        offsets += ramp(from: 2600.4, to: 1100, speed: 20...90, seed: 4)
        offsets += ramp(from: 1100, to: 5200, speed: 30...110, seed: 5)
        offsets += ramp(from: 5200, to: 8200, speed: 380...620, seed: 6)
        offsets += ramp(from: 8200, to: end, speed: 1.1...70, seed: 7)
        offsets += ramp(from: end, to: end + 260, speed: 25...45, seed: 8)
        offsets += ramp(from: end + 260, to: end, speed: 15...30, seed: 9)
        offsets += [end, end, end]
        var tick = 0
        try feed(session, page, offsets, tick: &tick)
        let segments = try session.finish()
        #expect(session.stats.lost == 0)
        #expect(!session.hasGap)
        try #require(segments.count == 1)
        try expectMatches(segments[0], page, from: 0, to: end)
    }

    /// 大幅动画广告换画面时，不能把别处内容相近的位置当成当前位置，否则会悄悄多出一段。
    @Test(arguments: [(50, 420, 20), (55, 800, 20), (59, 800, 3), (61, 1100, 6)])
    func animatedAdDoesNotDuplicateContent(seed: Int, adHeight: Int, adPeriod: Int) throws {
        let page = SimPage(height: 7000, seed: UInt64(seed), adHeight: adHeight, adPeriod: adPeriod)
        let session = ScrollCaptureSession(directory: captureDirectory(), statusBarRows: { _, _ in Screen.statusBar })
        let end = page.maxOffset
        let offsets = [0, 0, 0] + ramp(from: 0, to: end * 0.5, speed: 25...45, seed: UInt64(seed))
            + ramp(from: end * 0.5, to: end * 0.4, speed: 30...40, seed: 2)
            + ramp(from: end * 0.4, to: end, speed: 25...45, seed: 3) + [end, end, end]
        var tick = seed
        try feed(session, page, offsets, tick: &tick)
        let segments = try session.finish()
        #expect(!session.hasGap)
        try #require(segments.count == 1)
        let expected = Int((end + Screen.hiHeight) * Screen.scale) - Screen.statusBar - session.stats.footer
        #expect(abs(segments[0].height - expected) <= 6)
    }

    /// 从控制中心启动时，开头几帧是控制中心收起的画面，和目标页面完全不同。
    @Test(arguments: [false, true])
    func controlCenterFramesAtTheStartAreDropped(fading: Bool) throws {
        let page = SimPage(height: 14000, seed: 31)
        let session = ScrollCaptureSession(directory: captureDirectory(), statusBarRows: { _, _ in Screen.statusBar })
        var tick = 0
        // 深色背景上几块大圆角按钮，一边收起一边移动。
        for step in 0..<12 {
            tick += 1
            var pixels = grayBitmap(width: Screen.width, height: Screen.height) { context in
                context.fill(0.15, CGRect(x: 0, y: 0, width: Screen.width, height: Screen.height))
                for row in 0..<5 {
                    for column in 0..<2 {
                        context.fill(0.45, CGRect(x: 80 + column * 390, y: 260 + row * 300 - step * 60,
                                                  width: 340, height: 230))
                    }
                }
            }
            if fading {
                // 渐渐透出目标页面。
                let below = page.frame(at: 0, tick: tick)
                for i in pixels.indices {
                    pixels[i] = UInt8((Int(pixels[i]) * (12 - step) + Int(below[i]) * step) / 12)
                }
            }
            try withGrayFrame(pixels, width: Screen.width, height: Screen.height) {
                _ = try session.process($0, time: Double(tick) / 30)
            }
        }
        let offsets = Array(repeating: 0.0, count: 20) + ramp(from: 0, to: 3000, speed: 25...45, seed: 1)
        try feed(session, page, offsets, tick: &tick)
        let segments = try session.finish()
        #expect(!session.hasGap)
        try #require(segments.count == 1)
        try expectMatches(segments[0], page, from: 0, to: 3000)
    }

    /// 开头多留一份标题栏，下面的正文一个字节都不能变。
    @Test func keepingTheTitleChangesNothingBelowIt() throws {
        let page = SimPage(height: 9000, seed: 47)
        func capture(_ rows: Int) throws -> (pixels: [UInt8], width: Int, height: Int) {
            let session = ScrollCaptureSession(directory: captureDirectory(), statusBarRows: { _, _ in rows })
            var tick = 0
            try feed(session, page, [0, 0] + ramp(from: 0, to: 4000, speed: 20...60, seed: 1), tick: &tick)
            let segments = try session.finish()
            try #require(segments.count == 1)
            return try decodeGray(segments[0].url)
        }
        // 状态栏比顶栏还高时，等于把顶栏整段去掉。
        let without = try capture(.max), with = try capture(Screen.statusBar)
        let extra = with.height - without.height
        #expect(extra >= Screen.keptHeader)
        #expect(extra <= Screen.keptHeader + 30)
        #expect(with.pixels.suffix(without.pixels.count).elementsEqual(without.pixels))
    }

    /// 打开“保留顶部状态栏”：只在最上面多出一份状态栏，下面一个字节都不变。
    @Test func keepingTheStatusBarAddsItOnceAtTheTop() throws {
        let page = SimPage(height: 9000, seed: 47)
        func capture(_ keeps: Bool) throws -> (pixels: [UInt8], width: Int, height: Int) {
            let session = ScrollCaptureSession(directory: captureDirectory(), keepsStatusBar: keeps,
                                               statusBarRows: { _, _ in Screen.statusBar })
            var tick = 0
            try feed(session, page, [0, 0] + ramp(from: 0, to: 4000, speed: 20...60, seed: 1), tick: &tick)
            let segments = try session.finish()
            try #require(segments.count == 1)
            return try decodeGray(segments[0].url)
        }
        let without = try capture(false), with = try capture(true)
        #expect(with.height - without.height == Screen.statusBar)
        #expect(with.pixels.suffix(without.pixels.count).elementsEqual(without.pixels))
    }

    /// 中途跟丢分成几张时，状态栏只给第一张。
    @Test func onlyTheFirstImageKeepsTheStatusBar() throws {
        func capture(_ keeps: Bool) throws -> [CaptureSegment] {
            let session = ScrollCaptureSession(directory: captureDirectory(), keepsStatusBar: keeps,
                                               statusBarRows: { _, _ in Screen.statusBar })
            var tick = 0
            for seed in [35, 98] as [UInt64] {
                try feed(session, SimPage(height: 9000, seed: seed),
                         [0, 0] + ramp(from: 0, to: 3000, speed: 25...45, seed: seed), tick: &tick)
            }
            return try session.finish()
        }
        let without = try capture(false), with = try capture(true)
        try #require(without.count == 2 && with.count == 2)
        #expect(with[0].height - without[0].height == Screen.statusBar)
        #expect(with[1].height == without[1].height)
    }

    @Test func scrollIndicatorIsRemoved() throws {
        let page = SimPage(height: 7000, seed: 32)
        let session = ScrollCaptureSession(directory: captureDirectory(), statusBarRows: { _, _ in Screen.statusBar })
        var tick = 0
        try feed(session, page, [0] + ramp(from: 0, to: 3500, speed: 20...60, seed: 1), tick: &tick, scrollbar: true)
        let segments = try session.finish()
        try #require(segments.count == 1)
        let output = try decodeGray(segments[0].url)
        // 指示条在右边距里，正文到不了这几列；广告行除外。
        var dark = 0
        let adTop = Int(page.ad.lowerBound * Screen.scale) - Screen.statusBar
        for y in (Screen.keptHeader + 2)..<output.height where y < adTop - 40 || y > adTop + 360 {
            for x in (Screen.width - 16)..<Screen.width where output.pixels[y * Screen.width + x] < 230 {
                dark += 1
            }
        }
        #expect(dark == 0)
    }

    @Test func lostThenRecovered() throws {
        let page = SimPage(height: 9000, seed: 33), popup = SimPage(height: 4000, seed: 99)
        let session = ScrollCaptureSession(directory: captureDirectory(), statusBarRows: { _, _ in Screen.statusBar })
        var tick = 0
        try feed(session, page, [0] + ramp(from: 0, to: 2500, speed: 20...60, seed: 1), tick: &tick)
        try feed(session, popup, [900, 900, 900, 905, 905], tick: &tick)
        try feed(session, page, ramp(from: 2450, to: 4800, speed: 20...60, seed: 2), tick: &tick)
        let segments = try session.finish()
        #expect(session.stats.lost > 0)
        #expect(!session.hasGap)
        try #require(segments.count == 1)
        try expectMatches(segments[0], page, from: 0, to: 4800)
    }

    @Test func switchingPagesStartsNewSegmentAndReportsGap() throws {
        let first = SimPage(height: 8000, seed: 34), second = SimPage(height: 8000, seed: 35)
        let session = ScrollCaptureSession(directory: captureDirectory(), statusBarRows: { _, _ in Screen.statusBar })
        var tick = 0
        try feed(session, first, [0] + ramp(from: 0, to: 2400, speed: 20...60, seed: 1), tick: &tick)
        try feed(session, second, [0, 0, 0] + ramp(from: 0, to: 2600, speed: 20...60, seed: 2), tick: &tick)
        let segments = try session.finish()
        try #require(segments.count == 2)
        #expect(session.hasGap)
        try expectMatches(segments[0], first, from: 0, to: 2400)
        // 新段从新页面的第一帧开始。
        try expectMatches(segments[1], second, from: 0, to: 2600)
    }

    /// 录制从本 App 开始，没滚就切走：不留下本 App 的画面，也不算漏。
    @Test func unscrolledFirstScreenIsDropped() throws {
        let home = SimPage(height: 4000, seed: 36), page = SimPage(height: 8000, seed: 37)
        let session = ScrollCaptureSession(directory: captureDirectory(), statusBarRows: { _, _ in Screen.statusBar })
        var tick = 0
        try feed(session, home, [0, 0, 0, 0], tick: &tick)
        try feed(session, page, [0, 0] + ramp(from: 0, to: 2200, speed: 20...60, seed: 3), tick: &tick)
        let segments = try session.finish()
        try #require(segments.count == 1)
        #expect(!session.hasGap)
        try expectMatches(segments[0], page, from: 0, to: 2200)
    }

    @Test func tooLittleScrollIsDiscarded() throws {
        let page = SimPage(height: 6000, seed: 38)
        let directory = captureDirectory()
        let session = ScrollCaptureSession(directory: directory, statusBarRows: { _, _ in Screen.statusBar })
        var tick = 0
        try feed(session, page, [0] + ramp(from: 0, to: 1100, speed: 20...50, seed: 1), tick: &tick)
        #expect(!session.shouldAutoStop(now: 100))
        #expect(try session.finish().isEmpty)
        #expect(((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []).isEmpty)
    }

    /// 不自动停：一点没滚，也要在 10 分钟后收尾。
    @Test func forgottenCaptureStopsWithoutScrolling() throws {
        let page = SimPage(height: 6000, seed: 40)
        let session = ScrollCaptureSession(directory: captureDirectory(), statusBarRows: { _, _ in Screen.statusBar })
        #expect(!session.shouldAutoStop(now: 9999, idle: nil))
        var tick = 0
        let started = try feed(session, page, [0], tick: &tick)
        #expect(!session.shouldAutoStop(now: started + 599, idle: nil))
        #expect(session.shouldAutoStop(now: started + 601, idle: nil))
        #expect(!session.shouldAutoStop(now: started + 601, idle: 3))
    }

    @Test func autoStopAfterIdle() throws {
        let page = SimPage(height: 8000, seed: 39)
        let session = ScrollCaptureSession(directory: captureDirectory(), statusBarRows: { _, _ in Screen.statusBar })
        var tick = 0
        #expect(!session.shouldAutoStop(now: 100))
        let stopped = try feed(session, page, [0] + ramp(from: 0, to: 2000, speed: 30...50, seed: 1), tick: &tick)
        #expect(!session.shouldAutoStop(now: stopped + 2.9))
        #expect(session.shouldAutoStop(now: stopped + 3.1))
        #expect(session.shouldAutoStop(now: stopped + 2.1, idle: 2))
        #expect(!session.shouldAutoStop(now: stopped + 4, idle: 5))
        // 不自动停：只在 10 分钟没动时兜底。
        #expect(!session.shouldAutoStop(now: stopped + 599, idle: nil))
        #expect(session.shouldAutoStop(now: stopped + 601, idle: nil))
        // 停住后画面里只有时钟、动画在变：不算移动。
        try feed(session, page, Array(repeating: 2000, count: 120), tick: &tick)
        #expect(session.shouldAutoStop(now: Double(tick) / 30))
        #expect(try session.finish().count == 1)
        #expect(try session.finish().count == 1)
    }

    /// 每帧跳得很大：固定栏认出来之前要换关键帧，内容不能漏，栏也不能写进去。
    @Test func bigJumpsBeforeBarsAreKnown() throws {
        let page = SimPage(height: 9000, seed: 42)
        let session = ScrollCaptureSession(directory: captureDirectory(), statusBarRows: { _, _ in Screen.statusBar })
        var tick = 0
        try feed(session, page, [0, 0, 900, 1800, 2700, 3000, 3300], tick: &tick)
        let segments = try session.finish()
        try #require(segments.count == 1)
        try expectMatches(segments[0], page, from: 0, to: 3300)
    }

    /// 只跳了两次就结束，栏还没认出来：收尾时照样写出，不丢内容。
    @Test func closingBeforeBarsAreKnownStillWritesEverything() throws {
        let page = SimPage(height: 8000, seed: 43)
        let directory = captureDirectory()
        let session = ScrollCaptureSession(directory: directory, statusBarRows: { _, _ in Screen.statusBar })
        var tick = 0
        try feed(session, page, [0, 0, 900], tick: &tick)
        // 只有一次位移，栏还不可信，什么都不写。
        #expect(!FileManager.default.fileExists(atPath: directory.appendingPathComponent("segment-1.png").path))
        try feed(session, page, [1800], tick: &tick)
        let segments = try session.finish()
        try #require(segments.count == 1)
        try expectMatches(segments[0], page, from: 0, to: 1800)
    }

    /// 停在一个对不上、只有小动画的画面上：按正常的停住时间结束。
    @Test func smallAnimationWhileLostDoesNotBlockAutoStop() throws {
        // 弹出页够长，500 处看不到广告，画面里只有小动画。
        let page = SimPage(height: 8000, seed: 44), popup = SimPage(height: 8000, seed: 45)
        let session = ScrollCaptureSession(directory: captureDirectory(), statusBarRows: { _, _ in Screen.statusBar })
        var tick = 0
        try feed(session, page, [0] + ramp(from: 0, to: 2000, speed: 30...50, seed: 1), tick: &tick)
        let switched = try feed(session, popup, [500], tick: &tick)
        // tick 继续走，时钟和录制指示在变。
        try feed(session, popup, Array(repeating: 500, count: 100), tick: &tick)
        #expect(session.stats.matched < 60)
        #expect(session.shouldAutoStop(now: switched + 3.1))
    }

    /// 画面一直大幅变化又一直对不上（全屏动画）：最多 10 秒后结束。
    @Test func endlessMismatchStopsAfterTenSeconds() throws {
        let page = SimPage(height: 8000, seed: 46)
        let session = ScrollCaptureSession(directory: captureDirectory(), statusBarRows: { _, _ in Screen.statusBar })
        var tick = 0
        let start = try feed(session, page, [0] + ramp(from: 0, to: 2000, speed: 30...50, seed: 1), tick: &tick)
        var random = SeededGenerator(seed: 9)
        var time = start
        while time < start + 10.5 {
            tick += 1
            time = Double(tick) / 30
            var noise = [UInt8](repeating: 0, count: Screen.width * Screen.height)
            var block: UInt8 = 0
            for i in noise.indices {
                if i % 27 == 0 { block = UInt8.random(in: 0...255, using: &random) }
                noise[i] = block
            }
            try withGrayFrame(noise, width: Screen.width, height: Screen.height) {
                _ = try session.process($0, time: time)
            }
            if time < start + 9.9 { #expect(!session.shouldAutoStop(now: time)) }
        }
        #expect(session.shouldAutoStop(now: time))
    }

    @Test func tinyFramesAreIgnored() throws {
        let session = ScrollCaptureSession(directory: captureDirectory(), statusBarRows: { _, _ in Screen.statusBar })
        let status = try withGrayFrame([0, 0, 0, 0], width: 2, height: 2) { try session.process($0, time: 0) }
        #expect(status == .unchanged)
        #expect(try session.finish().isEmpty)
    }

    @Test func heightLimitEndsTheSegment() throws {
        let page = SimPage(height: 9000, seed: 40)
        let session = ScrollCaptureSession(directory: captureDirectory(), maxRows: 3000, statusBarRows: { _, _ in Screen.statusBar })
        var tick = 0
        try feed(session, page, [0] + ramp(from: 0, to: 4000, speed: 30...60, seed: 1), tick: &tick)
        #expect(session.reachedLimit)
        let segments = try session.finish()
        try #require(segments.count == 1)
        #expect(segments[0].height == 3000)
        #expect(try decodeGray(segments[0].url).height == 3000)
    }

    /// 单帧耗时和内存。帧按真机原生像素 1206×2622。
    @Test func performanceAtNativeResolution() throws {
        let width = 1206, height = 2622
        var random = SeededGenerator(seed: 41)
        let tall = 9000
        var page = [UInt8](repeating: 255, count: width * tall)
        var y = 10
        while y < tall - 60 {
            let line = Int.random(in: 20...50, using: &random)
            var x = 30
            while x < width - 200 {
                let word = Int.random(in: 20...150, using: &random)
                let gray = UInt8.random(in: 0...160, using: &random)
                for row in y..<y + line {
                    for column in x..<x + word { page[row * width + column] = gray }
                }
                x += word + Int.random(in: 10...60, using: &random)
            }
            y += line + Int.random(in: 14...40, using: &random)
        }
        let session = ScrollCaptureSession(directory: captureDirectory(), statusBarRows: { _, _ in Screen.statusBar })
        let before = MemoryFootprint.current()
        var peak = before
        var times: [Double] = []
        var offset = 0, tick = 0
        var frame = [UInt8](repeating: 0, count: width * height)
        while offset + height < tall {
            frame.replaceSubrange(0..<frame.count, with: page[offset * width..<(offset + height) * width])
            try withGrayFrame(frame, width: width, height: height) { nv12 in
                let start = ProcessInfo.processInfo.systemUptime
                _ = try session.process(nv12, time: Double(tick) / 30)
                times.append(ProcessInfo.processInfo.systemUptime - start)
            }
            peak = max(peak, MemoryFootprint.current())
            offset += 37
            tick += 1
        }
        let segments = try session.finish()
        #expect(segments.count == 1)
        #expect(session.stats.lost == 0)
        times.sort()
        let mean = times.reduce(0, +) / Double(times.count)
        print("PERF frames \(times.count) meanMs \(mean * 1000) medianMs \(times[times.count / 2] * 1000)"
            + " p95Ms \(times[times.count * 95 / 100] * 1000) maxMs \(times.last! * 1000)"
            + " footprintBeforeMB \(before / 1_048_576) peakMB \(peak / 1_048_576)")
    }
}

struct ScrollbarRemoverTests {
    private let width = 886, height = 600

    private func bars(_ draw: (CGContext) -> Void) -> [ScrollbarRemover.Bar] {
        let pixels = grayBitmap(width: width, height: height, draw: draw)
        return withGrayFrame(pixels, width: width, height: height) { ScrollbarRemover.find(in: $0) }
    }

    @Test func findsThinIndicator() throws {
        let found = bars { $0.fill(0.55, CGRect(x: width - 13, y: 100, width: 7, height: 150)) }
        let bar = try #require(found.first)
        #expect(found.count == 1)
        #expect(bar.rows.lowerBound <= 100 && bar.rows.upperBound >= 250)
        #expect(bar.columns == (width - 13)...(width - 7))
    }

    @Test func leavesContentAtTheRightEdgeAlone() {
        // 正文铺到右缘、细分隔线、贴边的宽色块、短竖划。
        #expect(bars { context in
            for i in 0..<8 { context.fill(0.2, CGRect(x: 600, y: 30 + i * 60, width: 286, height: 24)) }
        }.isEmpty)
        #expect(bars { $0.fill(0.6, CGRect(x: width - 10, y: 0, width: 1, height: height)) }.isEmpty)
        #expect(bars { $0.fill(0.3, CGRect(x: width - 40, y: 100, width: 40, height: 200)) }.isEmpty)
        #expect(bars { $0.fill(0.1, CGRect(x: width - 13, y: 100, width: 7, height: 20)) }.isEmpty)
        // 背景复杂（竖条两侧颜色不一样）时不动。
        #expect(bars { context in
            context.fill(0.4, CGRect(x: width - 80, y: 0, width: 70, height: height))
            context.fill(0.1, CGRect(x: width - 13, y: 100, width: 7, height: 150))
        }.isEmpty)
    }
}

struct CaptureProcessorTests {
    @Test func otherPixelFormatsAreConvertedAndLandscapeIgnored() throws {
        func buffer(width: Int, height: Int) throws -> CVPixelBuffer {
            var result: CVPixelBuffer?
            CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA,
                                [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &result)
            return try #require(result)
        }
        let processor = CaptureProcessor(directory: captureDirectory(), idle: 3)
        #expect(!processor.handle(try buffer(width: 400, height: 800), orientation: 1, time: 0))
        #expect(!processor.handle(try buffer(width: 800, height: 400), orientation: 1, time: 0.1))
        #expect(!processor.handle(try buffer(width: 400, height: 800), orientation: 6, time: 0.2))
        #expect(processor.error == nil)
        let outcome = processor.finish(reason: "app")
        #expect(outcome.receivedFrames == 3)
        #expect(outcome.segments.isEmpty)
        #expect(outcome.diagnostics.contains("pixelFormat BGRA"))
        #expect(outcome.diagnostics.contains("skippedOrientation 2"))
        #expect(outcome.diagnostics.contains("processed 1"))
        #expect(outcome.diagnostics.contains("stopReason app"))
        #expect(!outcome.landscapeOnly)
        let manual = CaptureProcessor(directory: captureDirectory(), idle: nil)
        #expect(!manual.shouldAutoStop(now: 9999))
        #expect(!manual.handle(try buffer(width: 800, height: 400), orientation: 1, time: 5))
        #expect(!manual.shouldAutoStop(now: 604))
        #expect(manual.shouldAutoStop(now: 606))
        var landscape = CaptureOutcome()
        landscape.receivedFrames = 3
        landscape.landscapeOnly = true
        #expect(CaptureSummary.message(landscape, save: .saved).hasPrefix("只支持竖屏"))
    }

    @Test func invalidTimestampsDoNotCrashDiagnostics() throws {
        var result: CVPixelBuffer?
        CVPixelBufferCreate(nil, 400, 800, kCVPixelFormatType_32BGRA,
                            [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &result)
        let buffer = try #require(result)
        let processor = CaptureProcessor(directory: captureDirectory(), idle: 3)
        for time in [TimeInterval.nan, 5, .infinity, 4] { processor.handle(buffer, orientation: 1, time: time) }
        #expect(processor.finish(reason: "app").diagnostics.contains("seconds 0"))
    }

    @Test func summaryMessages() {
        let segment = CaptureSegment(url: URL(filePath: "/tmp/a.png"), width: 10, height: 10)
        var outcome = CaptureOutcome()
        #expect(CaptureSummary.message(outcome, save: .saved) == "没有收到画面，没有生成长截图。")
        outcome.receivedFrames = 5
        #expect(CaptureSummary.message(outcome, save: .saved) == "没有滚动够（至少半屏），没有生成长截图。")
        outcome.segments = [segment]
        #expect(CaptureSummary.message(outcome, save: .saved) == "长截图已保存到相册。")
        #expect(CaptureSummary.message(outcome, save: .denied).hasPrefix("没有相册权限"))
        outcome.segments = [segment, segment]
        outcome.hasGap = true
        #expect(CaptureSummary.message(outcome, save: .saved)
            == "长截图已保存到相册，共 2 张。中间可能漏了一截，分成 2 张。")
    }

    @Test func summaryMessagesForVideo() {
        var outcome = CaptureOutcome()
        #expect(CaptureSummary.message(outcome, save: .saved, source: .video) == "视频读不出画面，没有生成长截图。")
        outcome.receivedFrames = 5
        #expect(CaptureSummary.message(outcome, save: .saved, source: .video)
            == "没有滚动够（至少半屏），没有生成长截图。")
        outcome.segments = [CaptureSegment(url: URL(filePath: "/tmp/a.png"), width: 10, height: 10)]
        #expect(CaptureSummary.message(outcome, save: .denied, source: .video)
            == "没有保存到相册的权限，请在设置中允许添加照片。")
    }
}
