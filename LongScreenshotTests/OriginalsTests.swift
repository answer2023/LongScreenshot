import CoreGraphics
import Foundation
import Testing
@testable import LongScreenshot

@MainActor
struct OriginalsTests {
    private let mosaic = Annotation(shape: .redact(.mosaic, CGRect(x: 0, y: 0, width: 50, height: 50)), lineWidth: 4)

    private func redacted() -> EditHistory {
        var history = EditHistory()
        history.commit([mosaic])
        return history
    }

    private func captured(assetID: String?, saved: Bool = true) -> PreviewModel {
        PreviewModel(segment: CaptureSegment(url: URL(filePath: "/nonexistent.png"), width: 1, height: 1,
                                             assetID: assetID), isAlreadySaved: saved)
    }

    @Test func capturedImageOffersOnlyAfterRedaction() {
        let model = captured(assetID: "A")
        #expect(model.originals == nil)
        model.setEdits(redacted())
        #expect(model.originals?.ids == ["A"])
        #expect(model.originals?.title == "相册里还有 1 张没打码的长图")
        model.setEdits(EditHistory())
        #expect(model.originals == nil)
    }

    @Test func unknownOrUnsavedOriginalIsNotOffered() {
        for model in [captured(assetID: nil), captured(assetID: "A", saved: false)] {
            model.setEdits(redacted())
            #expect(model.originals == nil)
        }
    }

    /// 打过码的那张绝不能进删除名单。
    @Test func redactedCopyIsNeverAnOriginal() {
        let model = captured(assetID: "A")
        model.didSave("plain", isRedacted: false)
        model.setEdits(redacted())
        model.didSave("masked", isRedacted: true)
        #expect(model.originals?.ids == ["A", "plain"])
    }

    @Test func stitchedOffersScreenshotsWithoutRedaction() throws {
        let image = makeImage(width: 10, height: 20) { _ in }
        let model = PreviewModel(image: image, stitched: .init(plan: StitchPlan(segments: [], width: 10, height: 20, colorSpace: nil), shots: [],
                                                               sources: ["1", "2"]))
        model.didSave("long", isRedacted: false)
        #expect(model.originals?.ids == ["1", "2"])
        model.setEdits(redacted())
        let originals = try #require(model.originals)
        #expect(originals.ids == ["1", "2", "long"])
        #expect(originals.title == "相册里还有用来拼的 2 张截图和 1 张没打码的长图")
        model.didDelete(originals)
        #expect(model.originals == nil)
    }

    @Test func deletingTheOriginalClearsSavedState() throws {
        let model = captured(assetID: "A")
        model.setEdits(redacted())
        model.didDelete(try #require(model.originals))
        #expect(model.originals == nil)
        #expect(!model.isAlreadySaved)
    }

    @Test func limitedAccessNeverDeletesPartially() {
        #expect(PhotoLibrary.outcome(found: 1, wanted: 3, isLimited: true) == .limited)
        #expect(PhotoLibrary.outcome(found: 0, wanted: 1, isLimited: true) == .limited)
        #expect(PhotoLibrary.outcome(found: 3, wanted: 3, isLimited: true) == nil)
        #expect(PhotoLibrary.outcome(found: 0, wanted: 2, isLimited: false) == .deleted)
        #expect(PhotoLibrary.outcome(found: 1, wanted: 2, isLimited: false) == nil)
    }
}
