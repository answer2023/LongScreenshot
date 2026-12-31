import AVFoundation

enum VideoImportError: Error, Equatable, LocalizedError {
    case unreadable
    case interrupted

    var errorDescription: String? {
        switch self {
        case .unreadable: "没能从视频里读出画面。请换一段录屏重试。"
        case .interrupted: "处理被系统中断了。请保持 App 在前台重试。"
        }
    }
}

/// 把录屏逐帧解码，喂给滚动截图的同一个核心。
enum VideoImporter {
    /// 后台串行执行，可取消。progress 是 0...1，每前进百分之一回调一次。
    /// legacyReader 强制用 iOS 26 以前的读取接口，测试用。
    @concurrent
    static func run(video: URL, directory: URL, legacyReader: Bool = false,
                    progress: @Sendable (Double) -> Void = { _ in }) async throws -> CaptureOutcome {
        do {
            return try await process(video, directory, legacyReader, progress)
        } catch {
            try? FileManager.default.removeItem(at: directory)
            if error is CancellationError || Task.isCancelled { throw CancellationError() }
            throw translate(error)
        }
    }

    static func translate(_ error: Error) -> VideoImportError {
        if let error = error as? VideoImportError { return error }
        let error = error as NSError
        let interrupted = error.domain == AVFoundationErrorDomain
            && (error.code == AVError.Code.operationInterrupted.rawValue
                || error.code == AVError.Code.decoderTemporarilyUnavailable.rawValue)
        return interrupted ? .interrupted : .unreadable
    }

    private static func process(_ video: URL, _ directory: URL, _ legacyReader: Bool,
                                _ progress: @Sendable (Double) -> Void) async throws -> CaptureOutcome {
        let asset = AVURLAsset(url: video)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw VideoImportError.unreadable
        }
        let transform = try await track.load(.preferredTransform)
        let duration = try await asset.load(.duration).seconds
        // 带旋转的视频解出来的画面不是正立的，按横屏处理。
        let upright = transform.a == 1 && transform.b == 0 && transform.c == 0 && transform.d == 1

        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
        ])
        output.alwaysCopiesSampleData = false
        defer { reader.cancelReading() }

        let processor = CaptureProcessor(directory: directory, idle: nil)
        var reported = 0
        var frames = 0
        var full = false
        /// 返回 false 表示不用再读了。
        func feed(_ pixelBuffer: CVPixelBuffer, _ time: CMTime) throws -> Bool {
            try Task.checkCancellation()
            frames += 1
            let seconds = time.seconds
            full = autoreleasepool {
                processor.handle(pixelBuffer, orientation: upright ? 1 : 6, time: seconds)
            }
            // 时间戳无效时是 NaN，转成整数会崩溃。
            if duration.isFinite, duration > 0, seconds.isFinite {
                let percent = Int(min(max(seconds / duration, 0), 1) * 100)
                if percent > reported {
                    reported = percent
                    progress(Double(percent) / 100)
                }
            }
            return !full && upright
        }

        if #available(iOS 26.0, *), !legacyReader {
            let provider = reader.outputProvider(for: output)
            try reader.start()
            while let sample = try await provider.next() {
                guard let frame = CMReadySampleBuffer<CVReadOnlyPixelBuffer>(sample) else { continue }
                let time = frame.presentationTimeStamp
                if try !frame.content.withUnsafeBuffer({ try feed($0, time) }) { break }
            }
        } else {
            guard reader.canAdd(output) else { throw VideoImportError.unreadable }
            reader.add(output)
            guard reader.startReading() else { throw reader.error ?? VideoImportError.unreadable }
            var more = true
            while more {
                more = try autoreleasepool {
                    guard let sample = output.copyNextSampleBuffer() else {
                        if reader.status == .failed { throw reader.error ?? VideoImportError.unreadable }
                        return false
                    }
                    // 只有标记、没有画面的缓冲跳过。
                    guard let pixelBuffer = CMSampleBufferGetImageBuffer(sample) else { return true }
                    return try feed(pixelBuffer, CMSampleBufferGetPresentationTimeStamp(sample))
                }
            }
        }
        try Task.checkCancellation()
        guard frames > 0 else { throw VideoImportError.unreadable }
        // 写盘出错时核心返回 true，结果里会带 failed。
        return processor.finish(reason: full ? "limit" : "video-end")
    }
}
