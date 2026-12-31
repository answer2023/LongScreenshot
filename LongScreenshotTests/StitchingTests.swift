import CoreGraphics
import Foundation
import Testing
import UIKit
@testable import LongScreenshot

private func offset(_ a: CGImage, _ b: CGImage) throws -> Int? {
    let result = OverlapMatcher.match(try RowSignature(image: a), try RowSignature(image: b))
    if case .matched(let d, _, _, _, _) = result { return d }
    return nil
}

/// 裁屏、拼接，并要求偏移、高度、像素都与原高图一致。
private func expectExact(_ page: CGImage, offsets: [Int], chrome: Chrome = Chrome(),
                         clocks: [String]? = nil,
                         sourceLocation: SourceLocation = #_sourceLocation) async throws {
    let shots = offsets.enumerated().map { i, y in
        var chrome = chrome
        chrome.clock = clocks?[i]
        return screenshot(page, offset: y, chrome: chrome)
    }
    for i in 1..<shots.count {
        let found = try offset(shots[i - 1], shots[i])
        #expect(found == offsets[i] - offsets[i - 1], sourceLocation: sourceLocation)
    }
    let result = try await stitch(shots)
    let expected = expectedStitch(page, shots: shots, offsets: offsets, chrome: chrome)
    #expect(!result.reversed, sourceLocation: sourceLocation)
    #expect(result.image.height == expected.height, sourceLocation: sourceLocation)
    let difference = differingFraction(result.image, expected)
    #expect(difference < 0.002, sourceLocation: sourceLocation)
}

struct StitchingTests {
    @Test func plainOverlap() async throws {
        try await expectExact(tallPage(), offsets: [0, 437])
    }

    @Test func smallOverlapWithoutBars() async throws {
        try await expectExact(tallPage(), offsets: [0, 741])
    }

    @Test func opaqueBars() async throws {
        try await expectExact(tallPage(seed: 2), offsets: [100, 503], chrome: .opaque)
    }

    @Test func translucentBars() async throws {
        let chrome = Chrome(kind: .translucent)
        let page = tallPage(seed: 3)
        let a = screenshot(page, offset: 0, chrome: chrome)
        let b = screenshot(page, offset: 389, chrome: chrome)
        // 半透明栏下透出内容，两张的顶栏并不逐行相同。
        let bars = OverlapMatcher.fixedBars(try RowSignature(image: a), try RowSignature(image: b))
        #expect(bars.header < chrome.top)
        try await expectExact(page, offsets: [0, 389, 801], chrome: chrome)
    }

    @Test func changingStatusBarClock() async throws {
        try await expectExact(tallPage(seed: 4), offsets: [0, 411], chrome: .opaque,
                              clocks: ["9:41", "10:08"])
    }

    @Test func changingScrollbar() async throws {
        var chrome = Chrome.opaque
        chrome.scrollbar = true
        try await expectExact(tallPage(seed: 5), offsets: [0, 366], chrome: chrome)
    }

    @Test func largeBlankAreas() async throws {
        let page = tallPage(seed: 6, blankEvery: 260, blankHeight: 280)
        try await expectExact(page, offsets: [0, 402], chrome: .opaque)
    }

    @Test func numberedRepeatingList() async throws {
        try await expectExact(numberedList(rows: 40), offsets: [0, 385, 790], chrome: .opaque)
    }

    @Test func identicalRepeatingListIsNotGuessed() throws {
        let page = numberedList(rows: 40, numbered: false)
        let a = screenshot(page, offset: 0, chrome: .opaque)
        let b = screenshot(page, offset: 385, chrome: .opaque)
        #expect(try offset(a, b) == nil)
    }

    @Test func unrelatedImagesThrowNoOverlap() async throws {
        let a = screenshot(tallPage(seed: 7), offset: 0)
        let b = screenshot(tallPage(seed: 8), offset: 0)
        let match = OverlapMatcher.match(try RowSignature(image: a), try RowSignature(image: b))
        #expect(match == .noOverlap)
        await #expect(throws: StitchError.noOverlap(pairs: [.init(upper: 0, lower: 1)])) {
            try await stitch([a, b])
        }
    }

    @Test func noOverlapMessageListsEveryPair() {
        #expect(StitchError.noOverlap(pairs: [.init(upper: 2, lower: 3)]).errorDescription
            == "第 3 张和第 4 张之间没有重叠，中间漏了一截。请补截这一段，或改用滚动截图。")
        #expect(StitchError.noOverlap(pairs: [.init(upper: 0, lower: 1), .init(upper: 2, lower: 3)]).errorDescription
            == "第 1 张和第 2 张之间、第 3 张和第 4 张之间没有重叠，中间漏了一截。请补截这一段，或改用滚动截图。")
    }

    /// 重叠只有约 7% 屏高，底栏里头像和点赞数还变了。
    @Test func smallOverlapWithChangingAvatarAndCount() async throws {
        let page = tallPage(seed: 17)
        func shot(offset: Int, avatar: CGFloat, count: String) -> CGImage {
            let base = screenshot(page, offset: offset, chrome: .opaque)
            return makeImage(width: pageWidth, height: screenHeight) { context in
                context.drawUpright(base, in: CGRect(x: 0, y: 0, width: pageWidth, height: screenHeight))
                context.fill(avatar, CGRect(x: 8, y: screenHeight - 66, width: 34, height: 34))
                (count as NSString).draw(at: CGPoint(x: 340, y: screenHeight - 34), withAttributes: [
                    .font: UIFont.systemFont(ofSize: 20), .foregroundColor: UIColor.black,
                ])
            }
        }
        let overlap = screenHeight * 7 / 100
        let d = screenHeight - 108 - 81 - overlap
        let a = shot(offset: 0, avatar: 0.92, count: "2")
        let b = shot(offset: d, avatar: 0.3, count: "13")
        let strict = OverlapMatcher.fixedBars(try RowSignature(image: a), try RowSignature(image: b))
        #expect(strict.footer < 81)
        #expect(try offset(a, b) == d)
        let result = try await stitch([a, b])
        #expect(result.image.height == screenHeight + d)
    }

    @Test func nonOverlappingPartsOfNumberedList() throws {
        let page = numberedList(rows: 60)
        let a = screenshot(page, offset: 0, chrome: .opaque)
        let b = screenshot(page, offset: 2700, chrome: .opaque)
        #expect(try offset(a, b) == nil)
    }

    @Test func duplicateScreenshotIsSkipped() async throws {
        let page = tallPage(seed: 9)
        var early = Chrome.opaque
        early.clock = "9:41"
        var later = Chrome.opaque
        later.clock = "9:42"
        let a = screenshot(page, offset: 0, chrome: early)
        let again = screenshot(page, offset: 0, chrome: later)
        let b = screenshot(page, offset: 420, chrome: later)
        let match = OverlapMatcher.match(try RowSignature(image: a), try RowSignature(image: again))
        #expect(match == .duplicate)
        let result = try await stitch([a, again, b])
        #expect(result.skippedDuplicates == [1])
        let expected = expectedStitch(page, shots: [a, b], offsets: [0, 420], chrome: early)
        #expect(differingFraction(result.image, expected) < 0.002)
    }

    @Test func reversedSelection() async throws {
        let page = tallPage(seed: 10)
        let offsets = [0, 398, 812]
        let shots = offsets.map { screenshot(page, offset: $0, chrome: .opaque) }
        let result = try await stitch(shots.reversed())
        #expect(result.reversed)
        let expected = expectedStitch(page, shots: shots, offsets: offsets, chrome: .opaque)
        #expect(differingFraction(result.image, expected) < 0.002)
    }

    /// 正序碰巧对上 1 对（前两张无关页面），反序能对上 2 对时采用反序。
    @Test func reversedSelectionWithOneForwardMatch() async throws {
        let other = tallPage(seed: 20), page = tallPage(seed: 21)
        let x0 = screenshot(other, offset: 0, chrome: .opaque)
        let x1 = screenshot(other, offset: 400, chrome: .opaque)
        let a = screenshot(page, offset: 0, chrome: .opaque)
        let b = screenshot(page, offset: 390, chrome: .opaque)
        let c = screenshot(page, offset: 805, chrome: .opaque)
        // 报出的两处缺口按反序排列，说明确实采用了反序。
        await #expect(throws: StitchError.noOverlap(pairs: [.init(upper: 2, lower: 1), .init(upper: 1, lower: 0)])) {
            try await stitch([x0, x1, c, b, a])
        }
    }

    @Test func manyImages() async throws {
        try await expectExact(tallPage(height: 5000, seed: 11),
                              offsets: [0, 350, 790, 1111, 1600, 1990], chrome: .opaque)
    }

    /// 滚动很少时，中间张的起始切口会晚于按中点选的结束切口。
    @Test func tinyScrollStepsNeverProduceNegativeHeight() async throws {
        try await expectExact(tallPage(seed: 12), offsets: [0, 40, 80, 120, 520], chrome: .opaque)
    }

    @Test func differentWidthSameAspectIsScaled() async throws {
        let page = tallPage(seed: 13)
        let a = screenshot(page, offset: 0, chrome: .opaque)
        let b = screenshot(page, offset: 400, chrome: .opaque)
        let larger = makeImage(width: 600, height: 1350) {
            $0.interpolationQuality = .high
            $0.drawUpright(b, in: CGRect(x: 0, y: 0, width: 600, height: 1350))
        }
        let result = try await stitch([a, larger])
        #expect(result.image.width == pageWidth)
        #expect(result.image.height == 1300)
        // 下图经过放大再缩回，像素必然比原高图略糊，所以参照物用同样缩回的下图：
        // 输出的每一行要么等于上图同一行，要么等于缩回后下图的对应行。
        let roundTripped = makeImage(width: pageWidth, height: screenHeight) {
            $0.interpolationQuality = .high
            $0.drawUpright(larger, in: CGRect(x: 0, y: 0, width: pageWidth, height: screenHeight))
        }
        var mismatched: [Int] = []
        for y in 0..<1300 {
            let row = result.image.cropping(to: CGRect(x: 0, y: y, width: pageWidth, height: 1))!
            let fromUpper = y < screenHeight && differingFraction(
                row, a.cropping(to: CGRect(x: 0, y: y, width: pageWidth, height: 1))!) < 0.02
            let fromLower = y >= 400 && differingFraction(
                row, roundTripped.cropping(to: CGRect(x: 0, y: y - 400, width: pageWidth, height: 1))!) < 0.02
            if !fromUpper && !fromLower { mismatched.append(y) }
        }
        #expect(mismatched.isEmpty, "对不上的行数 \(mismatched.count)")
    }

    @Test func differentAspectRatioIsRejected() async {
        let page = tallPage(seed: 14)
        let shots = [screenshot(page, offset: 0), screenshot(page, offset: 300, height: 800)]
        await #expect(throws: StitchError.aspectMismatch(index: 1)) { try await stitch(shots) }
    }

    @Test func outputLimit() async {
        let page = tallPage(seed: 15)
        let shots = [screenshot(page, offset: 0), screenshot(page, offset: 400)]
        await #expect(throws: StitchError.outputTooLarge(height: 1300, limit: 1000)) {
            try await stitch(shots, maxPixels: pageWidth * 1000)
        }
    }

    @Test func needsTwoImages() async {
        let shot = screenshot(tallPage(), offset: 0)
        await #expect(throws: StitchError.notEnoughImages) { try await stitch([shot]) }
    }

    @Test func cancellation() async {
        let page = tallPage(seed: 16)
        let shots = [screenshot(page, offset: 0), screenshot(page, offset: 400)]
        let task = Task {
            while !Task.isCancelled { await Task.yield() }
            _ = try await stitch(shots)
        }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
    }
}

private final class BundleToken {}

struct RealScreenshotTests {
    private func image(_ name: String) throws -> CGImage {
        let url = try #require(Bundle(for: BundleToken.self).url(forResource: name, withExtension: "png"))
        return try ImageStitcher.decode(try Data(contentsOf: url), index: 0)
    }

    @Test(arguments: [("a1", "a2", 719...725), ("a2", "a3", 306...312)])
    func offsetOfRealPair(upper: String, lower: String, expected: ClosedRange<Int>) throws {
        let found = try offset(image(upper), image(lower))
        let value = try #require(found)
        #expect(expected.contains(value), "d = \(value)")
    }

    @Test func wholeRealChain() async throws {
        let shots = try ["a1", "a2", "a3"].map { try image($0) }
        let d1 = try #require(try offset(shots[0], shots[1]))
        let d2 = try #require(try offset(shots[1], shots[2]))
        let result = try await stitch(shots)
        #expect(result.image.height == 2622 + d1 + d2)
    }
}

struct PromotedAppsTests {
    private let linked = PromotedApp(id: "a", name: "甲", tagline: "", icon: "x",
                                     url: URL(string: "https://example.com"))
    private let unlinked = PromotedApp(id: "b", name: "乙", tagline: "", icon: "x", url: nil)

    @Test func releaseHidesEntriesWithoutLink() {
        #expect(PromotedApps.visible([linked, unlinked], includePlaceholders: false) == [linked])
        #expect(PromotedApps.visible([unlinked], includePlaceholders: false).isEmpty)
    }

    @Test func debugShowsPlaceholders() {
        #expect(PromotedApps.visible([linked, unlinked], includePlaceholders: true) == [linked, unlinked])
    }

    @Test func realEntries() throws {
        #expect(PromotedApps.all.map(\.id) == ["jotbee"])
        #expect(PromotedApps.all[0].url?.absoluteString == "https://apps.apple.com/app/id6761894417")
    }

    @Test func resultPromoWaitsForThirdSuccessAndStaysDismissed() throws {
        let name = "promo-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        for expected in [false, false, true] {
            PromotedApps.recordSuccess(defaults)
            let count = defaults.integer(forKey: PromotedApps.successKey)
            #expect(PromotedApps.showsOnResult(successes: count, dismissed: false) == expected)
        }
        #expect(!PromotedApps.showsOnResult(successes: 9, dismissed: true))
    }
}
