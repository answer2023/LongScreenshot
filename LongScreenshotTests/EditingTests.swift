import CoreGraphics
import Foundation
import Testing
import UIKit
@testable import LongScreenshot

/// 把几张图的若干行上下接起来。
private func stacked(_ parts: [(CGImage, Range<Int>)]) -> CGImage {
    let width = parts[0].0.width
    return makeImage(width: width, height: parts.reduce(0) { $0 + $1.1.count }) { context in
        var y = 0
        for (image, rows) in parts {
            let part = image.cropping(to: CGRect(x: 0, y: rows.lowerBound, width: width, height: rows.count))!
            context.drawUpright(part, in: CGRect(x: 0, y: y, width: width, height: rows.count))
            y += rows.count
        }
    }
}

private func analyze(_ images: [CGImage]) async throws -> StitchAnalysis {
    try await ImageStitcher.analyze(count: images.count) { images[$0] }
}

private func render(_ plan: StitchPlan, _ images: [CGImage]) async throws -> CGImage {
    try await ImageStitcher.render(plan) { images[$0] }
}

/// 中间漏了一截的两张。
private func gappedShots(chrome: Chrome) -> [CGImage] {
    let page = tallPage(seed: 30)
    return [screenshot(page, offset: 0, chrome: chrome), screenshot(page, offset: 2000, chrome: chrome)]
}

struct SeamPlanTests {
    @Test func renderingThePlanMatchesStitching() async throws {
        let page = tallPage(seed: 31)
        let shots = [0, 398, 812].map { screenshot(page, offset: $0, chrome: .opaque) }
        let result = try await stitch(shots)
        #expect(result.plan.seamCount == 2)
        #expect(result.plan.outputHeight == result.image.height)
        #expect(differingFraction(try await render(result.plan, shots), result.image) == 0)
    }

    @Test func everySegmentKeepsAtLeastOneRow() {
        var plan = StitchPlan(segments: [.init(index: 0, start: 100, end: 500), .init(index: 1, start: 200, end: 900)],
                              width: 400, height: 900, colorSpace: nil)
        #expect(plan.upperEndRange(seam: 0) == 101...900)
        #expect(plan.lowerStartRange(seam: 0) == 0...899)
        plan.setUpperEnd(0, seam: 0)
        plan.setLowerStart(5000, seam: 0)
        #expect(plan.segments[0].end == 101)
        #expect(plan.segments[1].start == 899)
        #expect(plan.outputHeight == 2)
        plan.setUpperEnd(5000, seam: 0)
        plan.setLowerStart(-3, seam: 0)
        #expect(plan.segments[0].end == 900)
        #expect(plan.segments[1].start == 0)
    }

    @Test func gapCutsAwayTheBars() async throws {
        let shots = gappedShots(chrome: .opaque)
        let analysis = try await analyze(shots)
        #expect(analysis.gapSeams == [0])
        #expect(analysis.gaps == [.init(upper: 0, lower: 1)])
        let bars = OverlapMatcher.fixedBars(try RowSignature(image: shots[0]), try RowSignature(image: shots[1]))
        #expect(bars.header >= 108)
        #expect(bars.footer >= 81)
        #expect(analysis.plan.segments == [.init(index: 0, start: 0, end: screenHeight - bars.footer),
                                           .init(index: 1, start: bars.header, end: screenHeight)])
    }

    /// 断口下面那张和再下一张几乎重合时也要留在方案里，手动接的缝才对得上提示里说的两张。
    @Test(arguments: [40, 80, 120, 300])
    func gapSeamsPointAtTheReportedShots(step: Int) async throws {
        let page = tallPage(seed: 30)
        let shots = [0, 2000, 2000 + step].map { screenshot(page, offset: $0, chrome: .opaque) }
        let analysis = try await analyze(shots)
        #expect(analysis.gaps == [.init(upper: 0, lower: 1)])
        let seam = try #require(analysis.gapSeams.first)
        #expect(analysis.plan.segments[seam].index == 0)
        #expect(analysis.plan.segments[seam + 1].index == 1)
        #expect(analysis.plan.segments.allSatisfy { $0.end > $0.start })
    }

    @Test func gapWithoutBarsKeepsWholeShots() async throws {
        // 每一行都不一样，认不出任何固定栏。
        let shots = [0.2, 0.8].map { gray in
            makeImage(width: pageWidth, height: screenHeight) { context in
                for y in 0..<screenHeight {
                    context.fill(CGFloat(gray), CGRect(x: (y * 7) % 300, y: y, width: 90, height: 1))
                }
            }
        }
        let analysis = try await analyze(shots)
        #expect(analysis.plan.segments == [.init(index: 0, start: 0, end: screenHeight),
                                           .init(index: 1, start: 0, end: screenHeight)])
    }

    @Test func manualSeamProducesExactPixels() async throws {
        let shots = gappedShots(chrome: .opaque)
        var plan = try await analyze(shots).plan
        plan.setUpperEnd(700, seam: 0)
        plan.setLowerStart(130, seam: 0)
        let output = try await render(plan, shots)
        #expect(output.height == 700 + screenHeight - 130)
        #expect(differingFraction(output, stacked([(shots[0], 0..<700), (shots[1], 130..<screenHeight)])) == 0)
    }

    /// 只有一处没对上时，对上的接缝沿用自动结果。
    @Test func matchedSeamsAreKeptNextToGaps() async throws {
        let page = tallPage(seed: 32)
        let shots = [0, 400, 2500].map { screenshot(page, offset: $0, chrome: .opaque) }
        let analysis = try await analyze(shots)
        let matched = try await analyze([shots[0], shots[1]]).plan
        #expect(analysis.gapSeams == [1])
        #expect(analysis.plan.segments[0] == matched.segments[0])
        #expect(analysis.plan.segments[1].start == matched.segments[1].start)
    }
}

@MainActor
struct PreviewModelTests {
    private func stitchedModel() async throws -> (PreviewModel, [CGImage]) {
        let page = tallPage(seed: 33)
        let shots = [0, 400].map { screenshot(page, offset: $0, chrome: .opaque) }
        let result = try await stitch(shots)
        let data = shots.map { UIImage(cgImage: $0).pngData()! }
        return (PreviewModel(image: result.image, stitched: .init(plan: result.plan, shots: data)), shots)
    }

    @Test func cropAndRestore() async throws {
        let (model, _) = try await stitchedModel()
        let full = try #require(model.image)
        model.setCrop(100..<600)
        #expect(model.crop == 100..<600)
        #expect(model.image?.height == 500)
        #expect(differingFraction(try #require(model.image), stacked([(full, 100..<600)])) == 0)
        let url = try await model.export()
        defer { ExportStore.remove(url) }
        let exported = try ImageStitcher.decode(try Data(contentsOf: url), index: 0)
        #expect(exported.height == 500)
        let revision = model.revision
        model.setCrop(nil)
        #expect(model.image?.height == full.height)
        #expect(model.revision == revision + 1)
    }

    @Test func fullRangeIsNotACrop() async throws {
        let (model, _) = try await stitchedModel()
        model.setCrop(0..<model.fullImage!.height)
        #expect(model.crop == nil)
        model.setCrop(-5..<99999)
        #expect(model.crop == nil)
    }

    @Test func adjustingSeamsRerendersAndClearsCrop() async throws {
        let (model, _) = try await stitchedModel()
        var plan = try #require(model.stitched?.plan)
        let height = try #require(model.image?.height)
        model.setCrop(0..<500)
        await model.apply(plan)
        #expect(model.crop == 0..<500)
        plan.setUpperEnd(plan.segments[0].end - 7, seam: 0)
        await model.apply(plan)
        #expect(model.crop == nil)
        #expect(model.image?.height == height - 7)
        #expect(model.stitched?.plan == plan)
    }

    /// 新方案渲染失败时，原来的图和裁剪都要回来。
    @Test func failedAdjustmentRestoresTheCrop() async throws {
        let (model, _) = try await stitchedModel()
        let plan = try #require(model.stitched?.plan)
        model.setCrop(0..<500)
        // 宽高比对不上，渲染必然失败。
        let broken = StitchPlan(segments: plan.segments, width: plan.width, height: plan.height + 50,
                                colorSpace: plan.colorSpace)
        await model.apply(broken)
        #expect(model.errorMessage != nil)
        #expect(model.stitched?.plan == plan)
        #expect(model.crop == 0..<500)
        #expect(model.image?.height == 500)
    }

    /// 重新渲染期间离开页面：取消，不再占着整图。
    @Test func closingWhileRenderingKeepsNothing() async throws {
        let (model, _) = try await stitchedModel()
        var plan = try #require(model.stitched?.plan)
        plan.setUpperEnd(plan.segments[0].end - 7, seam: 0)
        async let applied: Void = model.apply(plan)
        await Task.yield()
        model.close()
        await applied
        #expect(model.fullImage == nil)
        #expect(model.image == nil)
    }

    private func writePNG(rows: Int) throws -> CaptureSegment {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        let writer = try StreamingPNGWriter(url: url, width: 100)
        let row = (0..<300).map { UInt8($0 % 251) }
        for _ in 0..<rows {
            try row.withUnsafeBufferPointer { try writer.append($0.baseAddress!, rows: 1) }
        }
        try writer.finish()
        return CaptureSegment(url: url, width: 100, height: rows)
    }

    @Test func savedSegmentSurvivesDeletionOfTheSource() async throws {
        let segment = try writePNG(rows: 3000)
        let original = try Data(contentsOf: segment.url)
        let model = PreviewModel(segment: segment)
        // 开始新的一次截图会删掉旧文件。
        try FileManager.default.removeItem(at: segment.url)
        await model.load()
        #expect(model.image?.height == 3000)
        let exported = try await model.export()
        #expect(try Data(contentsOf: exported) == original)
        ExportStore.remove(exported)
        model.setCrop(10..<20)
        #expect(model.image?.height == 10)
        let copy = try #require(model.originalFile)
        model.close()
        #expect(model.image == nil)
        #expect(!FileManager.default.fileExists(atPath: copy.path))
    }

    @Test func missingSourceShowsError() async throws {
        let model = PreviewModel(segment: CaptureSegment(url: URL(filePath: "/nonexistent.png"), width: 1, height: 1))
        await model.load()
        #expect(model.errorMessage != nil)
        #expect(model.image == nil)
    }

    @Test(arguments: [0, 200])
    func damagedSourceShowsError(keptBytes: Int) async throws {
        let segment = try writePNG(rows: 3000)
        try Data(contentsOf: segment.url).prefix(keptBytes).write(to: segment.url)
        defer { try? FileManager.default.removeItem(at: segment.url) }
        let model = PreviewModel(segment: segment)
        defer { model.close() }
        await model.load()
        #expect(model.errorMessage != nil)
        #expect(model.image == nil)
    }
}

@MainActor
struct CutScrollViewTests {
    private func makeView(line: Double) -> CutScrollView {
        let view = CutScrollView(image: makeImage(width: 1206, height: 60000) { _ in }, line: line)
        view.frame = CGRect(x: 0, y: 0, width: 402, height: 600)
        view.layoutIfNeeded()
        return view
    }

    @Test(arguments: [0, 0.5, 1])
    func rowAndOffsetConvertBothWays(line: Double) {
        let view = makeView(line: line)
        for row in [0, 1, 12345, 59999, 60000] {
            view.set(row: row, range: 0...60000)
            view.layoutIfNeeded()
            #expect(view.row == row)
            #expect(abs(view.contentOffset.y - view.offsetY(forRow: row)) < 0.5)
            #expect(view.row(atOffsetY: view.offsetY(forRow: row)) == row)
        }
    }

    /// 两端正好能停到 0 和图高。
    @Test func insetsReachBothEnds() {
        let view = makeView(line: 0.5)
        view.set(row: 0, range: 0...60000)
        view.layoutIfNeeded()
        #expect(abs(view.contentOffset.y + view.contentInset.top) < 0.5)
        view.set(row: 60000, range: 0...60000)
        view.layoutIfNeeded()
        let maxOffset = view.contentSize.height + view.contentInset.bottom - view.bounds.height
        #expect(abs(view.contentOffset.y - maxOffset) < 0.5)
    }

    @Test func scrollingMovesTheCutWithinTheRange() {
        let view = makeView(line: 0.5)
        var reported: [Int] = []
        view.onChange = { reported.append($0) }
        view.set(row: 500, range: 100...2000)
        view.layoutIfNeeded()
        #expect(reported.isEmpty)
        // 1206 像素宽显示成 402 点，1 点 = 3 像素。
        view.contentOffset = CGPoint(x: 0, y: view.offsetY(forRow: 900))
        #expect(view.row == 900)
        view.contentOffset = CGPoint(x: 0, y: -5000)
        #expect(view.row == 100)
        view.contentOffset = CGPoint(x: 0, y: 50000)
        #expect(view.row == 2000)
        #expect(reported == [900, 100, 2000])
    }

    @Test func accessibilityAdjustMovesTheCut() {
        let view = makeView(line: 0.5)
        view.set(row: 0, range: 0...60000)
        view.layoutIfNeeded()
        view.accessibilityIncrement()
        view.layoutIfNeeded()
        #expect(view.row == 50)
        view.accessibilityDecrement()
        view.accessibilityDecrement()
        #expect(view.row == 0)
        #expect(view.accessibilityValue == "切点第 0 行，共 60000 行")
    }
}
