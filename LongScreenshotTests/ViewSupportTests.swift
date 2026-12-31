import Foundation
import Testing
import UIKit
@testable import LongScreenshot

@Suite(.serialized)
@MainActor
struct ExportTests {
    private func write() throws -> URL {
        let url = try ExportStore.makeFileURL()
        try Data([1]).write(to: url)
        return url
    }

    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    @Test func eachExportHasItsOwnDirectory() throws {
        let a = try write(), b = try write()
        #expect(a.lastPathComponent == "长截图.png")
        #expect(b.lastPathComponent == "长截图.png")
        #expect(a != b)
        ExportStore.remove(a)
        #expect(!exists(a.deletingLastPathComponent()))
        #expect(exists(b))
        ExportStore.removeAll()
        #expect(!exists(ExportStore.root))
    }

    @Test func removeIgnoresFilesOutsideExportDirectory() throws {
        let outside = FileManager.default.temporaryDirectory
            .appendingPathComponent("keep-" + UUID().uuidString)
        try Data([1]).write(to: outside)
        ExportStore.remove(outside)
        #expect(exists(outside))
    }

    @Test func leavingDuringSaveDeletesOnlyAfterSaveEnds() throws {
        let session = ExportSession()
        let url = try write()
        session.appear()
        session.finishExport(url)
        session.beginSaving()
        session.disappear()
        #expect(exists(url))
        session.endSaving()
        #expect(!exists(url))
    }

    @Test func savingWhileVisibleKeepsFile() throws {
        let session = ExportSession()
        let url = try write()
        session.appear()
        session.finishExport(url)
        session.beginSaving()
        session.endSaving()
        #expect(exists(url))
        session.disappear()
        #expect(!exists(url))
    }

    @Test func exportFinishingAfterLeavingIsDeleted() throws {
        let session = ExportSession()
        session.appear()
        session.disappear()
        let url = try write()
        session.finishExport(url)
        #expect(!exists(url))
    }
}

@MainActor
struct TiledScrollViewTests {
    @Test func marginScrollsWithTheImage() throws {
        let image = try #require(CGContext(data: nil, width: 100, height: 1000, bitsPerComponent: 8, bytesPerRow: 0,
                                           space: CGColorSpaceCreateDeviceRGB(),
                                           bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)?.makeImage())
        let view = TiledScrollView(image: image, margin: 12)
        view.frame = CGRect(x: 0, y: 0, width: 224, height: 400)
        view.layoutIfNeeded()
        // 左右各留 12，从图的最上面开始看，可视区仍是整个视图。
        #expect(view.contentSize == CGSize(width: 200, height: 2000))
        #expect(view.contentOffset == CGPoint(x: -12, y: -12))
        // 变宽后仍停在原来的位置。
        view.contentOffset.y = 988
        view.layoutIfNeeded()
        view.frame.size.width = 424
        view.layoutIfNeeded()
        #expect(view.contentSize.width == 400)
        #expect(abs(view.contentOffset.y - 1988) < 1)
    }

    private func makeView() -> TiledScrollView {
        let image = makeImage(width: 400, height: 30000) { _ in }
        let view = TiledScrollView(image: image)
        view.frame = CGRect(x: 0, y: 0, width: 393, height: 700)
        view.layoutIfNeeded()
        return view
    }

    @Test func mountsOnlyNearbyTilesAndReleasesFarOnes() {
        let view = makeView()
        #expect(view.mountedTiles == [0])
        view.contentOffset = CGPoint(x: 0, y: 15000)
        view.layoutIfNeeded()
        #expect(!view.mountedTiles.contains(0))
        #expect((1...3).contains(view.mountedTiles.count))
    }

    @Test func adjacentTilesShareEdges() {
        let view = makeView()
        view.contentOffset = CGPoint(x: 0, y: 1800)
        view.layoutIfNeeded()
        let frames = view.tileFrames
        #expect(frames.count >= 2)
        for (upper, lower) in zip(frames, frames.dropFirst()) {
            // y + height 的浮点舍入会有 1e-13 量级的差，不到一个像素的十亿分之一。
            #expect(abs(upper.maxY - lower.minY) < 1e-9)
        }
    }

    @Test func rotationKeepsPosition() {
        let view = makeView()
        view.contentOffset = CGPoint(x: 0, y: 9000)
        view.layoutIfNeeded()
        let before = view.contentOffset.y / view.contentSize.height
        view.frame = CGRect(x: 0, y: 0, width: 700, height: 300)
        view.layoutIfNeeded()
        let after = view.contentOffset.y / view.contentSize.height
        #expect(abs(before - after) < 0.001)
    }
}
