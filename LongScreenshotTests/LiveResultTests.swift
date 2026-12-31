import CoreGraphics
import Foundation
import Testing
import UIKit
import UserNotifications
@testable import LongScreenshot

struct ActivityTextTests {
    typealias State = ScrollActivityAttributes.ContentState

    @Test func capturingShowsScreensWithoutGrouping() {
        #expect(State(step: .capturing, tenths: 32).compactText == "3.2 屏")
        #expect(State(step: .capturing, tenths: 12345).compactText == "1234.5 屏")
    }

    @Test func lostAsksToSlowDown() {
        let state = State(step: .capturing, tenths: 20, isLost: true)
        #expect(state.compactText == "慢一点")
        #expect(state.detailText == "滑太快了，往回滑一点")
        #expect(state.needsSlowDown)
    }

    @Test func manualStopIsMentioned() {
        #expect(State(step: .capturing, tenths: 32).detailText == "已接 3.2 屏，停住就自动保存")
        #expect(State(step: .capturing, tenths: 32, isManual: true).detailText == "已接 3.2 屏，截完点停止")
        #expect(State(step: .capturing, isLost: true, isManual: true).needsSlowDown)
    }

    @Test func endingStates() {
        #expect(State(step: .saving).compactText == "保存中")
        #expect(State(step: .saved).compactText == "已保存")
        #expect(State(step: .failed, note: "原因").detailText == "原因")
    }

    @Test func throttleSendsOnlyChangesAtMostOncePerSecond() {
        var throttle = UpdateThrottle<Int>()
        let first = throttle.shouldSend(1, now: 10)
        let tooSoon = throttle.shouldSend(2, now: 10.5)
        let unchanged = throttle.shouldSend(1, now: 12)
        let changed = throttle.shouldSend(2, now: 12)
        throttle.record(3, now: 13)
        let afterRecord = throttle.shouldSend(4, now: 13.9)
        let later = throttle.shouldSend(4, now: 14)
        #expect(first && changed && later)
        #expect(!tooSoon && !unchanged && !afterRecord)
    }
}

struct ResultStoreTests {
    private func makeStore() throws -> (ResultStore, ResultStore.Stored) {
        let store = ResultStore(root: captureDirectory())
        let directory = store.root.appendingPathComponent("a", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("segment-1.png")
        try Data([1]).write(to: url)
        return (store, .init(id: UUID(), segments: [CaptureSegment(url: url, width: 886, height: 4000)],
                             message: "长截图已保存到相册。", saved: true))
    }

    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    @Test func roundTripAndPrunesLeftovers() throws {
        let (store, result) = try makeStore()
        defer { try? FileManager.default.removeItem(at: store.root) }
        let leftover = store.root.appendingPathComponent("abandoned", isDirectory: true)
        try FileManager.default.createDirectory(at: leftover, withIntermediateDirectories: true)
        store.save(result)
        let restored = try #require(store.restore())
        #expect(restored.id == result.id)
        #expect(restored.message == result.message)
        #expect(restored.saved)
        #expect(restored.segments.map(\.height) == [4000])
        #expect(exists(restored.segments[0].url))
        #expect(!exists(leftover))
    }

    @Test func keepsAssetIDAndReadsOldRecords() throws {
        var (store, result) = try makeStore()
        defer { try? FileManager.default.removeItem(at: store.root) }
        store.save(result)
        #expect(try #require(store.restore()).segments[0].assetID == nil)
        // 上一版写的记录里没有这个字段。
        let index = store.root.appendingPathComponent("result.json")
        #expect(!(try String(contentsOf: index, encoding: .utf8)).contains("asset"))
        result.segments[0].assetID = "ABC/L0/001"
        store.save(result)
        #expect(try #require(store.restore()).segments[0].assetID == "ABC/L0/001")
    }

    @Test func missingFileMeansNoResult() throws {
        let (store, result) = try makeStore()
        defer { try? FileManager.default.removeItem(at: store.root) }
        store.save(result)
        try FileManager.default.removeItem(at: result.segments[0].url)
        #expect(store.restore() == nil)
        #expect(!exists(store.root))
    }

    @Test func nothingSavedRestoresNothing() {
        #expect(ResultStore(root: captureDirectory()).restore() == nil)
    }
}

struct NotificationContentTests {
    @Test func savedResultCarriesItsID() {
        let id = UUID()
        let content = CaptureNotification.content(message: "说明", saved: true, resultID: id, thumbnail: nil)
        #expect(content.title == "长截图已保存")
        #expect(content.body == "说明")
        #expect(content.userInfo[CaptureNotification.resultKey] as? String == id.uuidString)
        #expect(content.categoryIdentifier == CaptureNotification.category)
        #expect(content.attachments.isEmpty)
    }

    @Test func failureAndMissingThumbnail() {
        let missing = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jpg")
        let content = CaptureNotification.content(message: "失败", saved: false, resultID: nil, thumbnail: missing)
        #expect(content.title == AppName.text)
        #expect(content.userInfo.isEmpty)
        #expect(content.attachments.isEmpty)
    }

    @Test func thumbnailIsTheTopOfTheLongImage() async throws {
        let url = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        defer { try? FileManager.default.removeItem(at: url) }
        try #require(UIImage(cgImage: makeImage(width: 400, height: 3000) { _ in }).pngData()).write(to: url)
        let thumbnail = try #require(await CaptureNotification.makeThumbnail(
            CaptureSegment(url: url, width: 400, height: 3000)))
        defer { try? FileManager.default.removeItem(at: thumbnail) }
        let image = try #require(UIImage(contentsOfFile: thumbnail.path)?.cgImage)
        #expect(image.width == 360)
        #expect(image.height == 780)
    }
}

struct FilterReuseTests {
    private func policy(failed: Bool = false, recorded: String = "27.0") -> ControlPolicy {
        ControlPolicy(needsForeground: false, filterReuseFailed: failed,
                      recordedOSVersion: recorded, currentOSVersion: "27.0")
    }

    private let saved = ControlPolicy.Environment(hasSavedFilter: true)

    @Test func streamErrorIsRememberedAndGoesStraightToThePicker() {
        var p = policy()
        p.reuseFailed(domain: "com.apple.ScreenCaptureKit.SCStreamErrorDomain", code: -3802)
        #expect(p.filterReuseFailed)
        #expect(p.tap(.idle, saved) == .present(.background))
    }

    @Test(arguments: [("noFrame", 0), ("com.apple.ScreenCaptureKit.SCStreamErrorDomain", -3801),
                      ("com.apple.ScreenCaptureKit.SCStreamErrorDomain", -3817)])
    func cancellationAndOtherDomainsAreNotRemembered(domain: String, code: Int) {
        var p = policy()
        p.reuseFailed(domain: domain, code: code)
        #expect(!p.filterReuseFailed)
        #expect(p.tap(.idle, saved) == .reuseFilter)
    }

    @Test func systemUpdateForgets() {
        #expect(policy(failed: true).filterReuseFailed)
        #expect(!policy(failed: true, recorded: "26.9").filterReuseFailed)
    }
}

/// 长按展开的灵动岛盖住页面开头。
struct IslandPanelTests {
    /// 展开程度 0 是收起，1 是完全展开。
    private func pixels(_ page: SimPage, at offset: Double, tick: Int, open: Double) -> [UInt8] {
        let base = page.frame(at: offset, tick: tick)
        guard open > 0 else { return base }
        let panel = grayBitmap(width: Screen.width, height: Screen.height) { context in
            context.scaleBy(x: Screen.scale, y: Screen.scale)
            let inset = 43 + (1 - open) * 350
            context.setFillColor(UIColor.black.cgColor)
            UIBezierPath(roundedRect: CGRect(x: inset, y: 33, width: Screen.hiWidth - inset * 2,
                                             height: 111 + open * 250), cornerRadius: 55 + open * 75).fill()
            if open == 1 { context.fill(0.38, CGRect(x: 97, y: 236, width: 1014, height: 103)) }
        }
        return zip(base, panel).map { $1 < 250 ? $1 : $0 }
    }

    /// 停在开头 settled 帧，展开灵动岛，再开始滚。
    private func capture(_ page: SimPage, settled: Int) throws -> (ScrollCaptureSession, [CaptureSegment]) {
        let session = ScrollCaptureSession(directory: captureDirectory(), statusBarRows: { _, _ in Screen.statusBar })
        var tick = 0
        func show(_ offset: Double, open: Double) throws {
            tick += 1
            try withGrayFrame(pixels(page, at: offset, tick: tick, open: open),
                              width: Screen.width, height: Screen.height) {
                _ = try session.process($0, time: Double(tick) / 30)
            }
        }
        for _ in 0..<settled { try show(0, open: 0) }
        for step in 1...10 { try show(0, open: Double(step) / 10) }
        for _ in 0..<40 { try show(0, open: 1) }
        // 一滑动就收起。
        for (index, offset) in ramp(from: 0, to: 4000, speed: 25...45, seed: 1).enumerated() {
            try show(offset, open: max(0, 1 - Double(index) / 10))
        }
        return (session, try session.finish())
    }

    @Test func openingIsTakenFromBeforeTheIslandExpanded() throws {
        let page = SimPage(height: 9000, seed: 47)
        let (session, segments) = try capture(page, settled: 30)
        #expect(session.stats.replacedTop)
        #expect(!session.isTopCovered)
        try #require(segments.count == 1)
        try expectMatches(segments[0], page, from: 0, to: 4000)
    }

    @Test func coveredOpeningIsReported() throws {
        let (session, segments) = try capture(SimPage(height: 9000, seed: 47), settled: 2)
        #expect(!session.stats.replacedTop)
        #expect(session.isTopCovered)
        #expect(segments.count == 1)
    }

    /// 面板停了很久、画面一直没变，收起后又等了一会儿才滑：用收起后的画面，也不该误报被挡住。
    /// sparse：画面不变时系统不送新帧，真机就是这样。
    @Test(arguments: [false, true])
    func panelClosedBeforeScrollingIsNotReported(sparse: Bool) throws {
        let page = SimPage(height: 9000, seed: 47)
        let session = ScrollCaptureSession(directory: captureDirectory(), statusBarRows: { _, _ in Screen.statusBar })
        var tick = 0
        // tick 固定，页面自己的时钟和广告不变，画面是真的静止。
        func show(_ offset: Double, open: Double, still: Bool = true) throws {
            tick += 1
            try withGrayFrame(pixels(page, at: offset, tick: still ? 1 : tick, open: open),
                              width: Screen.width, height: Screen.height) {
                _ = try session.process($0, time: Double(tick) / 30)
            }
        }
        func wait(_ ticks: Int, open: Double) throws {
            if sparse { tick += ticks } else { for _ in 0..<ticks { try show(0, open: open) } }
        }
        try show(0, open: 1)
        try wait(60, open: 1)
        for step in (0..<10).reversed() { try show(0, open: Double(step) / 10) }
        try wait(40, open: 0)
        for offset in ramp(from: 0, to: 4000, speed: 25...45, seed: 1) { try show(offset, open: 0, still: false) }
        let segments = try session.finish()
        #expect(!session.isTopCovered)
        try #require(segments.count == 1)
        try expectMatches(segments[0], page, from: 0, to: 4000)
    }

    /// 面板停了很久、期间没有新帧，一收起就滑：开头是收到一半的画面，要提示。
    @Test func scrollingWhileThePanelClosesIsReported() throws {
        let page = SimPage(height: 9000, seed: 47)
        let session = ScrollCaptureSession(directory: captureDirectory(), statusBarRows: { _, _ in Screen.statusBar })
        var tick = 0
        func show(_ offset: Double, open: Double) throws {
            tick += 1
            try withGrayFrame(pixels(page, at: offset, tick: tick, open: open),
                              width: Screen.width, height: Screen.height) {
                _ = try session.process($0, time: Double(tick) / 30)
            }
        }
        try show(0, open: 1)
        tick += 90
        try show(0, open: 0.5)
        for (index, offset) in ramp(from: 0, to: 4000, speed: 25...45, seed: 1).enumerated() {
            try show(offset, open: max(0, 0.4 - Double(index) / 10))
        }
        #expect(try session.finish().count == 1)
        #expect(session.isTopCovered)
    }

    /// 普通页面、收起的灵动岛、整页全黑都不算展开。
    @Test func ordinaryPagesAreNotPanels() {
        let page = SimPage(height: 9000, seed: 47)
        for offset in stride(from: 0.0, to: 6000, by: 700) {
            withGrayFrame(page.frame(at: offset, tick: 1), width: Screen.width, height: Screen.height) {
                #expect(!IslandPanel.isPresent(in: $0))
            }
        }
        withGrayFrame([UInt8](repeating: 0, count: Screen.width * Screen.height),
                      width: Screen.width, height: Screen.height) {
            #expect(!IslandPanel.isPresent(in: $0))
        }
    }

    /// 深色页面上靠按钮的颜色认；同样颜色的横幅、白底上的按钮不算。
    @Test(arguments: [(0, 71..<815, true), (255, 71..<815, false), (0, 0..<886, false)])
    func stopButtonIsFoundOnABlackPage(background: UInt8, button: Range<Int>, expected: Bool) {
        let width = Screen.width, height = Screen.height
        var luma = [UInt8](repeating: background, count: width * height)
        var chroma = [UInt8](repeating: 128, count: width * height / 2)
        // 0x3A5FE0 的 BT.601 full range 值。
        for y in 174..<250 {
            for x in button {
                luma[y * width + x] = 99
                chroma[y / 2 * width + x / 2 * 2] = 199
                chroma[y / 2 * width + x / 2 * 2 + 1] = 99
            }
        }
        luma.withUnsafeBufferPointer { y in
            chroma.withUnsafeBufferPointer { cbcr in
                #expect(IslandPanel.isPresent(in: NV12Frame(
                    width: width, height: height, y: y.baseAddress!, yStride: width,
                    cbcr: cbcr.baseAddress!, cbcrStride: width, fullRange: true)) == expected)
            }
        }
    }

    /// 右下角悬浮按钮的淡阴影不能在接缝处留下一道道印。
    @Test func floatingButtonShadowLeavesNoMarks() throws {
        func capture(shadow: Bool) throws -> (pixels: [UInt8], width: Int, height: Int) {
            let page = SimPage(height: 9000, seed: 47)
            let session = ScrollCaptureSession(directory: captureDirectory(), statusBarRows: { _, _ in Screen.statusBar })
            let bottom = Screen.height - Int((Screen.bottomBar * Screen.scale).rounded())
            for (tick, offset) in ([0, 0] + ramp(from: 0, to: 4000, speed: 25...45, seed: 1)).enumerated() {
                var pixels = page.frame(at: offset, tick: tick)
                if shadow {
                    for y in bottom - 30..<bottom {
                        for x in 440..<Screen.width {
                            pixels[y * Screen.width + x] = UInt8(max(0, Int(pixels[y * Screen.width + x]) - (y - bottom + 30) / 4))
                        }
                    }
                }
                try withGrayFrame(pixels, width: Screen.width, height: Screen.height) {
                    _ = try session.process($0, time: Double(tick) / 30)
                }
            }
            let segments = try session.finish()
            try #require(segments.count == 1)
            return try decodeGray(segments[0].url)
        }
        let clean = try capture(shadow: false), shadowed = try capture(shadow: true)
        try #require(clean.height == shadowed.height)
        // 最后一屏贴着底栏的那一小段除外。
        let end = (clean.height - 40) * clean.width
        #expect(zip(clean.pixels[..<end], shadowed.pixels[..<end]).allSatisfy { abs(Int($0) - Int($1)) <= 2 })
    }
}

/// 没有导航栏的页面，状态栏区域有一个宽度和文字会变的黑色胶囊（模拟灵动岛）。
struct IslandSimulationTests {
    private static let statusBar = 186.0

    private func frame(_ page: SimPage, at offset: Double, tick: Int, opaque: Bool) -> [UInt8] {
        grayBitmap(width: Screen.width, height: Screen.height) { context in
            context.scaleBy(x: Screen.scale, y: Screen.scale)
            context.fill(1, CGRect(x: 0, y: 0, width: Screen.hiWidth, height: Screen.hiHeight + 2))
            context.drawImageUpright(page.image, at: -offset)
            if opaque { context.fill(1, CGRect(x: 0, y: 0, width: Screen.hiWidth, height: Self.statusBar)) }
            "9:41".draw(at: CGPoint(x: 90, y: 60), withAttributes: [
                .font: UIFont.boldSystemFont(ofSize: 52), .foregroundColor: UIColor.black,
            ])
            let phase = tick / 30
            let width = 420.0 + Double(phase % 4) * 60
            context.setFillColor(UIColor.black.cgColor)
            UIBezierPath(roundedRect: CGRect(x: (Screen.hiWidth - width) / 2, y: 40, width: width, height: 111),
                         cornerRadius: 55).fill()
            let text = phase % 5 == 4 ? "慢一点" : String(1 + phase / 10) + "." + String(phase % 10) + " 屏"
            text.draw(at: CGPoint(x: (Screen.hiWidth + width) / 2 - 190, y: 68), withAttributes: [
                .font: UIFont.boldSystemFont(ofSize: 46), .foregroundColor: UIColor.white,
            ])
        }
    }

    @Test(arguments: [true, false])
    func changingCapsuleDoesNotDisturbStitching(opaque: Bool) throws {
        let page = SimPage(height: 12000, seed: 31)
        let session = ScrollCaptureSession(directory: captureDirectory(),
                                           statusBarRows: { _, _ in Int((Self.statusBar * Screen.scale).rounded()) })
        let end = 6000.0
        let offsets = [0, 0, 0] + ramp(from: 0, to: end, speed: 10...60, seed: 3) + [end, end, end]
        for (tick, offset) in offsets.enumerated() {
            let pixels = frame(page, at: offset, tick: tick, opaque: opaque)
            try withGrayFrame(pixels, width: Screen.width, height: Screen.height) {
                _ = try session.process($0, time: Double(tick) / 30)
            }
        }
        let segments = try session.finish()
        #expect(session.stats.lost == 0)
        #expect(!session.hasGap)
        try #require(segments.count == 1)
        let output = try decodeGray(segments[0].url)
        // 末尾停在最后一屏的下沿，开头由输出高度反推。
        let expectedEnd = Int((end * Screen.scale).rounded()) + Screen.height - 2 - session.stats.footer
        let start = expectedEnd - output.height
        // 顶部的状态栏不比，只看它下面接出来的内容。
        let skip = max(0, Int((Self.statusBar * Screen.scale).rounded(.up)) - start)
        let body = (pixels: Array(output.pixels[(skip * output.width)...]), width: output.width,
                    height: output.height - skip)
        let rest = align(body, with: page, expectedStart: start + skip)
        let summary = Comment(rawValue: "rows \(output.height) header \(session.stats.header) footer "
            + "\(session.stats.footer) start \(start) skip \(skip) bodyStart \(rest.startRow) "
            + "error \(rest.worstError) drift \(rest.finalDrift) jump \(rest.maxJump)")
        #expect(abs(rest.startRow - (start + skip)) <= 3, summary)
        #expect(abs(rest.finalDrift) <= 6, summary)
        #expect(rest.maxJump <= 1, summary)
        #expect(rest.worstError < 14, summary)
    }
}
