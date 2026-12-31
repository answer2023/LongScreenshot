import CoreGraphics
import Foundation
import Testing
import UIKit
@testable import LongScreenshot

/// 读成 RGBX，第 0 行是图的顶端。
private struct Pixels {
    let width: Int
    let height: Int
    let bytes: [UInt8]

    init(_ image: CGImage) {
        width = image.width
        height = image.height
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        bytes.withUnsafeMutableBytes { buffer in
            let context = CGContext(data: buffer.baseAddress, width: image.width, height: image.height,
                                    bitsPerComponent: 8, bytesPerRow: image.width * 4,
                                    space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        self.bytes = bytes
    }

    subscript(x: Int, y: Int) -> (Int, Int, Int) {
        let i = (y * width + x) * 4
        return (Int(bytes[i]), Int(bytes[i + 1]), Int(bytes[i + 2]))
    }

    /// 和另一张在 rows、columns 里的最大通道差。
    func difference(_ other: Pixels, x columns: Range<Int>, y rows: Range<Int>, otherTop: Int? = nil) -> Int {
        var result = 0
        for (offset, y) in rows.enumerated() {
            for x in columns {
                let a = self[x, y], b = other[x, (otherTop ?? rows.lowerBound) + offset]
                result = max(result, abs(a.0 - b.0), abs(a.1 - b.1), abs(a.2 - b.2))
            }
        }
        return result
    }
}

/// 黑白相间的细条纹；phase 决定先黑还是先白，两种的局部平均相同。
private func stripes(phase: Int, width: Int = 320, height: Int = 400) -> CGImage {
    makeImage(width: width, height: height) { context in
        context.setShouldAntialias(false)
        for x in stride(from: phase, to: width, by: 2) {
            context.fill(0, CGRect(x: x, y: 0, width: 1, height: height))
        }
    }
}

private func decode(_ url: URL) throws -> CGImage {
    let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
    return try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
}

private func redaction(_ style: RedactStyle, _ rect: CGRect) -> Annotation {
    Annotation(shape: .redact(style, rect), lineWidth: 4)
}

private func everyKind() -> [Annotation] {
    [
        redaction(.mosaic, CGRect(x: 30, y: 200, width: 200, height: 700)),
        redaction(.blur, CGRect(x: 150, y: 450, width: 220, height: 610)),
        redaction(.solid, CGRect(x: 10, y: 1000, width: 100, height: 90)),
        Annotation(shape: .box(CGRect(x: 40, y: 480, width: 300, height: 100)), lineWidth: 6),
        Annotation(shape: .arrow(CGPoint(x: 20, y: 300), CGPoint(x: 370, y: 800)), color: .blue, lineWidth: 8),
        Annotation(shape: .pen([CGPoint(x: 50, y: 900), CGPoint(x: 200, y: 1100), CGPoint(x: 300, y: 950)]),
                   color: .green, lineWidth: 5),
        Annotation(shape: .text("文字标注 Abc", CGPoint(x: 60, y: 500)), color: .black, lineWidth: 6),
    ]
}

struct RedactionTests {
    private let rect = CGRect(x: 40, y: 80, width: 240, height: 160)

    private func render(_ source: CGImage, _ style: RedactStyle) throws -> Pixels {
        let renderer = AnnotationRenderer(source: source, items: [redaction(style, rect)])
        return Pixels(try #require(renderer.strip(0..<source.height)))
    }

    @Test(arguments: [RedactStyle.mosaic, .blur, .solid])
    func originalDetailIsGone(style: RedactStyle) throws {
        let a = try render(stripes(phase: 0), style)
        let b = try render(stripes(phase: 1), style)
        let columns = Int(rect.minX)..<Int(rect.maxX), rows = Int(rect.minY)..<Int(rect.maxY)
        // 原图里这两张处处相反，打码后应当一样：结果和原像素没有对应关系。
        #expect(a.difference(b, x: columns, y: rows) <= 1)
        // 原来的纯黑、纯白一个都不剩（色块整块是黑）。
        for y in rows {
            for x in columns {
                let value = a[x, y].0
                if style == .solid {
                    #expect(value == 0)
                } else {
                    #expect(value > 100 && value < 160)
                }
            }
        }
        // 范围外一个像素都没动。
        let original = Pixels(stripes(phase: 0))
        #expect(a.difference(original, x: 0..<320, y: 0..<80) == 0)
        #expect(a.difference(original, x: 0..<320, y: 240..<400) == 0)
        #expect(a.difference(original, x: 0..<40, y: rows) == 0)
        #expect(a.difference(original, x: 280..<320, y: rows) == 0)
    }

    @Test func mosaicBlocksAreAtLeastTheMinimumSize() throws {
        let page = tallPage(seed: 7)
        let renderer = AnnotationRenderer(
            source: page, items: [redaction(.mosaic, CGRect(x: 0, y: 100, width: 400, height: 130))])
        let pixels = Pixels(try #require(renderer.strip(0..<page.height)))
        #expect(AnnotationRenderer.blockSize(imageWidth: 400) == 25)
        #expect(AnnotationRenderer.blockSize(imageWidth: 1206) == 75)
        // 400 宽分 16 格、130 高分 5 格，格内单色。
        for row in 0..<5 {
            for column in 0..<16 {
                let x = column * 25, y = 100 + row * 26
                for dy in 0..<26 {
                    for dx in 0..<25 { #expect(pixels[x + dx, y + dy] == pixels[x, y]) }
                }
            }
        }
    }
}

struct BandRenderingTests {
    @Test(arguments: 0..<7)
    func bandsMatchRenderingAtOnce(kind: Int) throws {
        let page = tallPage(seed: 8)
        let items = [everyKind()[kind]]
        let whole = Pixels(try #require(AnnotationRenderer(source: page, items: items).strip(0..<1400)))
        let banded = AnnotationRenderer(source: page, items: items)
        for top in stride(from: 0, to: 1400, by: 137) {
            let rows = top..<min(top + 137, 1400)
            let part = Pixels(try #require(banded.strip(rows)))
            // 斜线和曲线的抗锯齿边缘随原点平移有几级灰度的出入，其他应当一致。
            let isStroke = kind == 4 || kind == 5
            #expect(whole.difference(part, x: 0..<400, y: rows, otherTop: 0) <= (isStroke ? 8 : 2))
        }
    }

    @Test func exportedPNGMatchesRendererAndKeepsNoOriginal() async throws {
        let source = stripes(phase: 0, width: 320, height: 1300)
        let items = [redaction(.mosaic, CGRect(x: 0, y: 400, width: 320, height: 300))]
        let url = try ExportStore.makeFileURL()
        defer { ExportStore.remove(url) }
        // 故意不对齐条带高度。
        try await EditedPNG.write(source: source, rows: 100..<1300, items: items, to: url)
        let output = Pixels(try decode(url))
        #expect(output.width == 320 && output.height == 1200)
        for y in 300..<600 {
            for x in 0..<320 { #expect(output[x, y].0 > 100 && output[x, y].0 < 160) }
        }
        let original = Pixels(source)
        #expect(output.difference(original, x: 0..<320, y: 0..<300, otherTop: 100) <= 1)
        #expect(output.difference(original, x: 0..<320, y: 600..<1200, otherTop: 700) <= 1)
    }
}

@MainActor
struct EditModelTests {
    private func model(_ page: CGImage) async throws -> (PreviewModel, URL) {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        try #require(UIImage(cgImage: page).pngData()).write(to: url)
        let model = PreviewModel(segment: CaptureSegment(url: url, width: page.width, height: page.height))
        await model.load()
        return (model, url)
    }

    private func history(_ items: [Annotation]) -> EditHistory {
        var history = EditHistory()
        history.commit(items)
        return history
    }

    @Test func editsStayInPlaceWhenCropChanges() async throws {
        let (model, url) = try await model(tallPage(height: 2000, seed: 9))
        defer {
            model.close()
            try? FileManager.default.removeItem(at: url)
        }
        let revision = model.revision
        model.setEdits(history([redaction(.solid, CGRect(x: 50, y: 600, width: 100, height: 80))]))
        #expect(model.revision == revision + 1)
        for top in [0, 500, 560] {
            model.setCrop(top..<1500)
            let file = try await model.export()
            defer { ExportStore.remove(file) }
            let pixels = Pixels(try decode(file))
            #expect(pixels.height == 1500 - top)
            #expect(pixels[100, 600 - top] == (0, 0, 0))
            #expect(pixels[100, 679 - top] == (0, 0, 0))
            #expect(pixels[100, 599 - top] != (0, 0, 0) || pixels[100, 680 - top] != (0, 0, 0))
            // 预览分块和导出是同一套结果。
            let tile = try #require(model.previewTile())
            let shown = Pixels(try #require(tile(0..<(1500 - top))))
            #expect(shown.difference(pixels, x: 0..<400, y: 0..<(1500 - top)) <= 2)
        }
        model.restore()
        #expect(model.crop == nil)
        #expect(model.edits.items.isEmpty)
        #expect(model.previewTile() == nil)
    }

    @Test func adjustingSeamsClearsEdits() async throws {
        let page = tallPage(seed: 31)
        let shots = [0, 398].map { screenshot(page, offset: $0, chrome: .opaque) }
        let result = try await stitch(shots)
        let data = try shots.map { try #require(UIImage(cgImage: $0).pngData()) }
        let model = PreviewModel(image: result.image, stitched: .init(plan: result.plan, shots: data))
        model.setEdits(history([redaction(.solid, CGRect(x: 0, y: 0, width: 50, height: 50))]))
        var plan = result.plan
        plan.setUpperEnd(plan.segments[0].end - 10, seam: 0)
        await model.apply(plan)
        #expect(model.edits.items.isEmpty)
        #expect(!model.edits.canUndo)
    }
}

@MainActor
struct EditSessionTests {
    private func session(top: CGFloat = 500) -> EditSession {
        EditSession(history: EditHistory(), imageWidth: 400,
                    area: CGRect(x: 0, y: top, width: 400, height: 1000))
    }

    private func drag(_ session: EditSession, from a: CGPoint, to b: CGPoint) {
        session.dragBegan(at: a, tolerance: 10)
        session.dragChanged(to: b)
        session.dragEnded()
    }

    @Test func drawingIsClampedToTheCroppedArea() throws {
        let session = session()
        drag(session, from: CGPoint(x: -20, y: 400), to: CGPoint(x: 100, y: 600))
        let item = try #require(session.history.items.first)
        #expect(item.shape == .redact(.mosaic, CGRect(x: 0, y: 500, width: 100, height: 100)))
    }

    @Test func undoAndRedo() {
        let session = session()
        session.tool = .box
        drag(session, from: CGPoint(x: 10, y: 510), to: CGPoint(x: 100, y: 600))
        session.tool = .arrow
        drag(session, from: CGPoint(x: 200, y: 700), to: CGPoint(x: 300, y: 800))
        let both = session.history.items
        #expect(both.count == 2)
        session.undo()
        #expect(session.history.items == [both[0]])
        session.undo()
        #expect(session.history.items.isEmpty)
        #expect(!session.history.canUndo)
        session.redo()
        session.redo()
        #expect(session.history.items == both)
        session.undo()
        // 撤销后再画，重做记录丢掉。
        drag(session, from: CGPoint(x: 20, y: 900), to: CGPoint(x: 120, y: 990))
        #expect(!session.history.canRedo)
        #expect(session.history.items.count == 2)
    }

    @Test func selectMoveRecolorDelete() throws {
        let session = session()
        session.tool = .box
        drag(session, from: CGPoint(x: 50, y: 600), to: CGPoint(x: 150, y: 700))
        #expect(!session.history.items.isEmpty)
        session.tool = nil
        #expect(!session.canDrag(at: CGPoint(x: 50, y: 650), tolerance: 10))
        #expect(session.tap(at: CGPoint(x: 50, y: 650), tolerance: 10) == nil)
        #expect(session.selected != nil)
        #expect(session.canDrag(at: CGPoint(x: 50, y: 650), tolerance: 10))
        drag(session, from: CGPoint(x: 50, y: 650), to: CGPoint(x: 80, y: 690))
        #expect(session.history.items[0].shape == .box(CGRect(x: 80, y: 640, width: 100, height: 100)))
        session.setColor(.blue)
        #expect(session.history.items[0].color == .blue)
        session.deleteSelection()
        #expect(session.history.items.isEmpty)
        session.undo()
        #expect(session.history.items.count == 1)
    }

    @Test func textAndTinyDrags() {
        let session = session()
        drag(session, from: CGPoint(x: 50, y: 600), to: CGPoint(x: 52, y: 601))
        #expect(session.history.items.isEmpty)
        session.tool = .text
        let point = session.tap(at: CGPoint(x: 390, y: 700), tolerance: 10)
        #expect(point == CGPoint(x: 390, y: 700))
        session.addText("  ", at: CGPoint(x: 390, y: 700))
        #expect(session.history.items.isEmpty)
        session.addText("靠右的字", at: CGPoint(x: 390, y: 700))
        #expect(session.history.items[0].bounds.maxX <= 401)
        session.addText("贴底的字", at: CGPoint(x: 50, y: session.area.maxY - 1))
        #expect(session.history.items[1].bounds.maxY <= session.area.maxY + 1)
        session.setSize(.large)
        #expect(session.history.items[1].bounds.maxY <= session.area.maxY + 1)
        #expect(session.selected != nil)
        session.tool = .arrow
        #expect(session.selected == nil)
    }

    @Test func styleControlsFollowTheSelection() {
        let session = session()
        drag(session, from: CGPoint(x: 50, y: 600), to: CGPoint(x: 150, y: 700))
        session.setRedactStyle(.solid)
        #expect(session.currentRedactStyle == .solid)
        _ = session.tap(at: CGPoint(x: 100, y: 650), tolerance: 1)
        #expect(session.currentRedactStyle == .mosaic)
        session.setRedactStyle(.blur)
        #expect(session.history.items[0].shape == .redact(.blur, CGRect(x: 50, y: 600, width: 100, height: 100)))
        _ = session.tap(at: CGPoint(x: 300, y: 900), tolerance: 1)

        session.tool = .box
        session.setSize(.small)
        drag(session, from: CGPoint(x: 200, y: 600), to: CGPoint(x: 300, y: 700))
        session.setSize(.large)
        _ = session.tap(at: CGPoint(x: 200, y: 650), tolerance: 5)
        #expect(session.currentSize == .small)
        session.setSize(.large)
        #expect(session.currentSize == .large)
    }

    @Test func cancelledStrokeGivesBackTheSelection() {
        let session = EditSession(history: EditHistory(), imageWidth: 400, area: CGRect(x: 0, y: 0, width: 400, height: 800))
        session.dragBegan(at: CGPoint(x: 20, y: 20), tolerance: 5)
        session.dragChanged(to: CGPoint(x: 120, y: 80))
        session.dragEnded()
        #expect(session.tap(at: CGPoint(x: 60, y: 50), tolerance: 5) == nil)
        let id = session.selection
        #expect(id != nil)

        session.dragBegan(at: CGPoint(x: 200, y: 400), tolerance: 5)
        session.dragChanged(to: CGPoint(x: 260, y: 460))
        #expect(session.items.count == 2)
        session.dragCancelled()
        #expect(session.items.count == 1)
        #expect(session.selection == id)

        // 拖到一半换工具：不提交这次移动。
        let before = session.history.items
        session.dragBegan(at: CGPoint(x: 60, y: 50), tolerance: 5)
        session.dragChanged(to: CGPoint(x: 160, y: 250))
        session.tool = .arrow
        session.dragEnded()
        #expect(session.history.items == before)
        #expect(session.selection == nil)
    }

    @Test func drawingYieldsToTwoFingerGestures() {
        let page = tallPage(seed: 2)
        let view = EditScrollView(session: session(), image: page, fullImage: page, top: 0)
        let pan = view.panGestureRecognizer, draw = view.drawPan
        #expect(!draw.gestureRecognizer(draw, shouldRecognizeSimultaneouslyWith: pan))
        view.show(items: [], selection: nil, drawing: true)
        #expect(pan.minimumNumberOfTouches == 2)
        view.show(items: [], selection: nil, drawing: false)
        #expect(pan.minimumNumberOfTouches == 1)
    }

    /// 选“文字”或没选工具时，空白处的单指拖动要让给滚动。
    @Test(arguments: [EditTool.text, nil, .box, .pen])
    func onlyDrawingToolsTakeSingleFingerDrags(tool: EditTool?) {
        let page = tallPage(seed: 2)
        let session = session()
        let view = EditScrollView(session: session, image: page, fullImage: page, top: 0)
        view.frame = CGRect(x: 0, y: 0, width: 200, height: 500)
        view.layoutIfNeeded()
        session.tool = tool
        let begins = view.drawPan.delegate?.gestureRecognizerShouldBegin?(view.drawPan)
        #expect(begins == (tool == .box || tool == .pen))
    }

    @Test func canvasMapsScreenPointsToFullImagePixels() {
        let page = tallPage(seed: 2)
        let shown = page.cropping(to: CGRect(x: 0, y: 1000, width: 400, height: 2000))!
        let view = EditScrollView(session: session(), image: shown, fullImage: page, top: 1000)
        view.frame = CGRect(x: 0, y: 0, width: 200, height: 500)
        view.layoutIfNeeded()
        #expect(view.pixel(at: CGPoint(x: 100, y: 50)) == CGPoint(x: 200, y: 1100))
        view.zoomScale = 2
        view.layoutIfNeeded()
        #expect(view.pixel(at: CGPoint(x: 100, y: 50)) == CGPoint(x: 100, y: 1050))
        #expect(view.viewPoint(forPixel: CGPoint(x: 100, y: 1050)) == CGPoint(x: 100, y: 50))
    }
}

struct PDFExportTests {
    /// 每 100 行里前 60 行是深浅相间的“文字”，后 40 行空白。
    private func lines(width: Int = 400, height: Int) -> CGImage {
        makeImage(width: width, height: height) { context in
            for y in stride(from: 0, to: height, by: 100) {
                for x in stride(from: 20, to: width - 20, by: 40) {
                    context.fill(0, CGRect(x: x, y: y, width: 20, height: 60))
                }
            }
        }
    }

    private func pages(_ source: CGImage, rows: Range<Int>? = nil, _ layout: PDFLayout) async throws -> [CGRect] {
        let url = try ExportStore.makeFileURL(named: PDFExport.fileName)
        defer { ExportStore.remove(url) }
        #expect(url.lastPathComponent == "长截图.pdf")
        try await PDFExport.write(source: source, rows: rows ?? 0..<source.height, items: [],
                                  layout: layout, to: url)
        let document = try #require(CGPDFDocument(url as CFURL))
        return (1...document.numberOfPages).map { document.page(at: $0)!.getBoxRect(.mediaBox) }
    }

    @Test func pagesBreakInBlankRows() throws {
        let source = lines(height: 3000)
        let renderer = AnnotationRenderer(source: source)
        let full = PDFExport.pageRows(width: 400)
        #expect(full == 565)
        var top = 0
        var ends: [Int] = []
        while top < source.height {
            top = try PDFExport.pageEnd(from: top, limit: source.height, renderer: renderer, width: 400)
            ends.append(top)
        }
        for end in ends.dropLast() { #expect(end % 100 > 60, "切在第 \(end) 行") }
        #expect(ends.last == 3000)
        for (a, b) in zip([0] + ends, ends) { #expect(b - a <= full && b > a) }
    }

    @Test func noBlankRowsCutsAtPageHeight() throws {
        let renderer = AnnotationRenderer(source: stripes(phase: 0, width: 400, height: 2000))
        #expect(try PDFExport.pageEnd(from: 0, limit: 2000, renderer: renderer, width: 400) == 565)
    }

    @Test func pageCountAndSizes() async throws {
        let a4 = try await pages(lines(height: 3000), .a4)
        #expect(a4.count == 6)
        for box in a4 {
            #expect(abs(box.width - 595.2) < 0.01 && abs(box.height - 841.8) < 0.01)
        }
        let single = try await pages(lines(height: 3000), rows: 1000..<3000, .singlePage)
        #expect(single.count == 1)
        #expect(abs(single[0].width - 595.2) < 0.01)
        #expect(abs(single[0].height - 2976) < 0.01)
    }

    @Test func veryLongImageStaysWithinPageLimit() async throws {
        let boxes = try await pages(lines(width: 200, height: 30000), .singlePage)
        #expect(boxes.count == 1)
        #expect(boxes[0].height <= 14400.01)
        #expect(abs(boxes[0].width / boxes[0].height - 200.0 / 30000) < 0.0001)
        let size = PDFExport.singlePageSize(width: 1206, height: 60000)
        #expect(size.height <= 14400 && size.width > 280)
    }
}
