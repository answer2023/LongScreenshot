import AVFoundation
import Foundation
import Testing
@testable import LongScreenshot

/// 把灰度帧编码成 H.264。帧按 30 fps 排。
private func writeVideo(width: Int = Screen.width, height: Int = Screen.height, count: Int,
                        bitRate: Int = 12_000_000, transform: CGAffineTransform = .identity,
                        frame: (Int) -> [UInt8]) async throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mp4")
    let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.h264,
        AVVideoWidthKey: width, AVVideoHeightKey: height,
        AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: bitRate],
        AVVideoColorPropertiesKey: [
            AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
            AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
            AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
        ],
    ])
    input.transform = transform
    input.expectsMediaDataInRealTime = false
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
        kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
    ])
    writer.add(input)
    try #require(writer.startWriting())
    writer.startSession(atSourceTime: .zero)
    for index in 0..<count {
        while !input.isReadyForMoreMediaData {
            try #require(writer.status == .writing)
            try await Task.sleep(for: .milliseconds(5))
        }
        let pixels = frame(index)
        var created: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, try #require(adaptor.pixelBufferPool), &created)
        let buffer = try #require(created)
        CVPixelBufferLockBaseAddress(buffer, [])
        let luma = CVPixelBufferGetBaseAddressOfPlane(buffer, 0)!.assumingMemoryBound(to: UInt8.self)
        let lumaStride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
        for y in 0..<height {
            for x in 0..<width {
                luma[y * lumaStride + x] = UInt8(16 + (Int(pixels[y * width + x]) * 219 + 127) / 255)
            }
        }
        memset(CVPixelBufferGetBaseAddressOfPlane(buffer, 1)!, 128,
               CVPixelBufferGetBytesPerRowOfPlane(buffer, 1) * CVPixelBufferGetHeightOfPlane(buffer, 1))
        CVPixelBufferUnlockBaseAddress(buffer, [])
        try #require(adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(index), timescale: 30)))
    }
    input.markAsFinished()
    await writer.finishWriting()
    try #require(writer.status == .completed)
    return url
}

private func scrollVideo(_ page: SimPage, offsets: [Double], bitRate: Int = 12_000_000,
                         transform: CGAffineTransform = .identity) async throws -> URL {
    try await writeVideo(count: offsets.count, bitRate: bitRate, transform: transform) {
        page.frame(at: offsets[$0], tick: $0 + 1)
    }
}

/// 开头停一下，匀速加抖动滑到底，中间回滑一次，结尾停一下。
private func scrollOffsets(_ page: SimPage) -> [Double] {
    let end = page.maxOffset
    var offsets: [Double] = [0, 0, 0, 0, 0]
    offsets += ramp(from: 0, to: end * 0.5, speed: 25...45, seed: 1)
    offsets += ramp(from: end * 0.5, to: end * 0.4, speed: 30...40, seed: 2)
    offsets += ramp(from: end * 0.4, to: end, speed: 25...45, seed: 3)
    offsets += Array(repeating: end, count: 10)
    return offsets
}

private final class Fractions: @unchecked Sendable {
    var values: [Double] = []
}

@Suite(.serialized)
struct VideoImportTests {
    @Test(arguments: [(12_000_000, false), (12_000_000, true), (2_000_000, false)])
    func scrollingVideoBecomesLongImage(bitRate: Int, legacyReader: Bool) async throws {
        // 页面用滚动核心长页测试的那一个（种子 31）。合成页面里有个一直在变的大广告，
        // 有些种子不经过视频编码也会被它带偏，那是核心的问题，不在这里测。
        let page = SimPage(height: 14000, seed: 31)
        let video = try await scrollVideo(page, offsets: scrollOffsets(page), bitRate: bitRate)
        defer { try? FileManager.default.removeItem(at: video) }
        let progress = Fractions()
        let outcome = try await VideoImporter.run(video: video, directory: captureDirectory(),
                                                  legacyReader: legacyReader) { progress.values.append($0) }
        print("VIDEO bitRate " + String(bitRate) + " legacy " + String(legacyReader) + "\n" + outcome.diagnostics)
        #expect(!outcome.failed)
        #expect(!outcome.hasGap)
        try #require(outcome.segments.count == 1)
        try expectMatches(outcome.segments[0], page, from: 0, to: page.maxOffset,
                          statusBar: StatusBarHeight.rows(width: Screen.width, height: Screen.height),
                          // 压缩过的画面，逐块比对的读数会随起点差 1 行。
                          maxJump: 2)
        #expect(progress.values == progress.values.sorted())
        #expect((progress.values.last ?? 0) > 0.95)
    }

    /// 压缩噪声下静止画面的变化比例，和核心里的 staticFraction (0.002) 对照。
    @Test(arguments: [12_000_000, 2_000_000])
    func stillVideoProducesNothing(bitRate: Int) async throws {
        let page = SimPage(height: 5000, seed: 52)
        let video = try await scrollVideo(page, offsets: Array(repeating: 0, count: 45), bitRate: bitRate)
        defer { try? FileManager.default.removeItem(at: video) }
        let directory = captureDirectory()
        let outcome = try await VideoImporter.run(video: video, directory: directory)
        #expect(outcome.segments.isEmpty)
        #expect(outcome.receivedFrames == 45)
        #expect(CaptureSummary.message(outcome, save: .saved, source: .video)
            == "没有滚动够（至少半屏），没有生成长截图。")

        let asset = AVURLAsset(url: video)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        var signatures: [FrameSignature] = []
        // 广告、录制指示、点赞数都按 tick 变，取同一段 tick 里的相邻两帧。
        for index in 1...2 {
            let image = try await generator.image(at: CMTime(value: CMTimeValue(index), timescale: 30)).image
            let gray = grayBitmap(width: image.width, height: image.height) { $0.drawImageUpright(image, at: 0) }
            withGrayFrame(gray, width: image.width, height: image.height) {
                signatures.append(FrameSignature($0))
            }
        }
        print("VIDEO still changedFraction bitRate " + String(bitRate) + " = "
            + String(Double(signatures[1].changedFraction(from: signatures[0]))))
    }

    @Test(arguments: [false, true])
    func cancellationRemovesOutput(legacyReader: Bool) async throws {
        let page = SimPage(height: 5000, seed: 53)
        let video = try await scrollVideo(page, offsets: ramp(from: 0, to: 2500, speed: 30...40, seed: 1))
        defer { try? FileManager.default.removeItem(at: video) }
        let directory = captureDirectory()
        let task = Task {
            try await VideoImporter.run(video: video, directory: directory, legacyReader: legacyReader) {
                if $0 > 0.6 { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        await #expect(throws: CancellationError.self) { _ = try await task.value }
        #expect(!FileManager.default.fileExists(atPath: directory.path))
    }

    @Test func rotatedVideoIsRejected() async throws {
        let page = SimPage(height: 5000, seed: 54)
        let video = try await scrollVideo(page, offsets: ramp(from: 0, to: 1500, speed: 30...40, seed: 1),
                                          transform: CGAffineTransform(rotationAngle: .pi / 2))
        defer { try? FileManager.default.removeItem(at: video) }
        let outcome = try await VideoImporter.run(video: video, directory: captureDirectory())
        #expect(outcome.segments.isEmpty)
        #expect(outcome.landscapeOnly)
        #expect(CaptureSummary.message(outcome, save: .saved, source: .video).hasPrefix("只支持竖屏"))
    }

    @Test func landscapeVideoIsRejected() async throws {
        let video = try await writeVideo(width: 640, height: 360, count: 10) { _ in
            [UInt8](repeating: 200, count: 640 * 360)
        }
        defer { try? FileManager.default.removeItem(at: video) }
        let outcome = try await VideoImporter.run(video: video, directory: captureDirectory())
        #expect(outcome.landscapeOnly)
    }

    @Test func damagedFileThrows() async throws {
        var random = SeededGenerator(seed: 7)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mp4")
        try Data((0..<100_000).map { _ in UInt8.random(in: 0...255, using: &random) }).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        await #expect(throws: VideoImportError.unreadable) {
            _ = try await VideoImporter.run(video: url, directory: captureDirectory())
        }
    }

    @Test func interruptionIsRecognised() {
        let interrupted = NSError(domain: AVFoundationErrorDomain, code: AVError.Code.operationInterrupted.rawValue)
        #expect(VideoImporter.translate(interrupted) == .interrupted)
        #expect(VideoImporter.translate(CocoaError(.fileReadUnknown)) == .unreadable)
    }

    @Test func videoCopyIsRemoved() throws {
        let source = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mov")
        try Data([1, 2, 3]).write(to: source)
        defer { try? FileManager.default.removeItem(at: source) }
        let copy = try VideoStore.copy(source)
        #expect(copy.pathExtension == "mov")
        #expect(try Data(contentsOf: copy) == Data([1, 2, 3]))
        VideoStore.remove(copy)
        #expect(!FileManager.default.fileExists(atPath: copy.path))
    }
}
