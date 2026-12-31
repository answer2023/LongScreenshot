#if canImport(ScreenCaptureKit)
import CoreMedia
import Foundation
import ScreenCaptureKit

/// iOS 27 的整屏采集：系统弹窗选屏幕，帧在 App 进程里处理。
@available(iOS 27.0, *)
final class ScreenCaptureSource: NSObject, @unchecked Sendable {
    struct Failure: Sendable {
        let message: String
        let domain: String
        let code: Int

        init(_ error: Error) {
            message = error.localizedDescription
            domain = (error as NSError).domain
            code = (error as NSError).code
        }

        /// 启动成功但迟迟没有画面。
        static let noFrame = Failure(NSError(domain: "noFrame", code: 0))
    }

    enum Event: Sendable {
        case cancelled
        /// 用户在选择器里选好了，采集还没开始。
        case picked
        case started
        /// 采集中的进度，约每半秒一次。
        case progress(CaptureProgress)
        /// 系统选择器没能弹出来。
        case pickerFailed(Failure)
        case failed(Failure)
        /// 需要收尾，参数是诊断里的停止原因。
        case shouldStop(String)
    }

    private static let minInterval = 1.0 / 31
    /// 上次用户选的画面范围，只留在内存里。
    @MainActor private static var savedFilter: SCContentFilter?
    @MainActor static var hasSavedFilter: Bool { savedFilter != nil }

    private let queue = DispatchQueue(label: "com.clearsky.longscreenshot.capture", qos: .userInitiated)
    private let onEvent: @MainActor @Sendable (Event) -> Void
    private let directory: URL
    private let idle: TimeInterval?

    // 以下只在主线程访问。
    @MainActor private var stream: SCStream?
    /// 收尾之后不再启动，迟到的选择结果也不理。
    @MainActor private var isShutDown = false

    // 以下只在采集队列访问。
    private var processor: CaptureProcessor?
    private var pending: CMSampleBuffer?
    private var lastProcessed = 0.0
    private var timer: DispatchSourceTimer?
    private var stopRequested = false
    private var stopReason = ""
    private var receivedFrame = false

    init(directory: URL, idle: TimeInterval?, onEvent: @escaping @MainActor @Sendable (Event) -> Void) {
        self.directory = directory
        self.idle = idle
        self.onEvent = onEvent
    }

    @MainActor func present() {
        let picker = SCContentSharingPicker.shared
        var configuration = picker.defaultConfiguration
        configuration.showsMicrophoneControl = false
        picker.defaultConfiguration = configuration
        picker.add(self)
        picker.isActive = true
        picker.present(using: .display)
    }

    /// 不弹窗，直接用上次选的范围启动。约 2 秒收不到画面就丢掉它。返回 nil 表示成功。
    @MainActor func startWithSavedFilter() async -> Failure? {
        guard let filter = Self.savedFilter else { return .noFrame }
        var failure = Failure.noFrame
        do {
            // 途中被取消时直接返回，上次的范围仍然有效。
            guard let stream = try await open(filter) else { return .noFrame }
            for _ in 0..<20 {
                guard self.stream === stream else { return .noFrame }
                let (received, stopped) = queue.sync { (receivedFrame, stopRequested) }
                // 收到过画面就算成功；已经要求停止的话，didStart 会补发，正常收尾并说明原因。
                if received {
                    didStart()
                    return nil
                }
                if stopped { break }
                try? await Task.sleep(for: .milliseconds(100))
            }
            guard self.stream === stream else { return .noFrame }
        } catch {
            if isShutDown { return .noFrame }
            failure = Failure(error)
        }
        Self.savedFilter = nil
        _ = await shutdown(reason: "reuseFailed")
        return failure
    }

    /// 停止采集并收尾。
    @MainActor func shutdown(reason: String) async -> CaptureOutcome {
        isShutDown = true
        dismissPicker()
        if let stream {
            self.stream = nil
            // 用户从系统指示器停止时流已经停了，这里的错误可以忽略。
            try? await stream.stopCapture()
        }
        return await withCheckedContinuation { continuation in
            queue.async {
                self.timer?.cancel()
                self.timer = nil
                self.pending = nil
                let outcome = self.processor?.finish(reason: reason) ?? CaptureOutcome()
                self.processor = nil
                continuation.resume(returning: outcome)
            }
        }
    }

    @MainActor private func dismissPicker() {
        SCContentSharingPicker.shared.remove(self)
        SCContentSharingPicker.shared.isActive = false
    }

    @MainActor private func start(_ filter: SCContentFilter) async {
        do {
            guard try await open(filter) != nil else { return }
        } catch {
            if isShutDown { return }
            stream = nil
            dismissPicker()
            onEvent(.failed(Failure(error)))
            return
        }
        Self.savedFilter = filter
        didStart()
    }

    /// 返回 nil 表示已经有一路在采集，或启动途中被停掉了。
    @MainActor private func open(_ filter: SCContentFilter) async throws -> SCStream? {
        guard stream == nil, !isShutDown else { return nil }
        let configuration = SCStreamConfiguration()
        let scale = Double(filter.pointPixelScale)
        // 取偶数且大于 0。
        configuration.width = max(2, Int((filter.contentRect.width * scale).rounded()) & ~1)
        configuration.height = max(2, Int((filter.contentRect.height * scale).rounded()) & ~1)
        configuration.capturesAudio = false
        let stream = SCStream(filter: filter, configuration: configuration, delegate: self)
        let style = filter.style.rawValue
        queue.sync {
            processor = CaptureProcessor(directory: directory, idle: idle)
            processor?.filterStyle = style
            stopRequested = false
        }
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        self.stream = stream
        try await stream.startCapture()
        // 启动途中已经被停掉。
        guard self.stream === stream else {
            try? await stream.stopCapture()
            return nil
        }
        return stream
    }

    @MainActor private func didStart() {
        queue.async { self.startTimer() }
        onEvent(.started)
    }

    private func startTimer() {
        if stopRequested {
            // 界面还没进入采集状态时发出的停止会被忽略，这里补发。
            sendStop()
            return
        }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 0.5, repeating: 0.5)
        timer.setEventHandler { [weak self] in
            guard let self, let processor else { return }
            send(.progress(processor.progress))
            if processor.shouldAutoStop(now: ProcessInfo.processInfo.systemUptime) {
                requestStop("auto")
            }
        }
        timer.resume()
        self.timer = timer
    }

    private func requestStop(_ reason: String) {
        guard !stopRequested else { return }
        stopRequested = true
        stopReason = reason
        sendStop()
    }

    private func sendStop() {
        send(.shouldStop(stopReason))
    }

    private func send(_ event: Event) {
        let onEvent = onEvent
        Task { @MainActor in onEvent(event) }
    }

    /// 处理等着的那一帧。
    private func drain() {
        guard let sample = pending, let processor, let buffer = sample.imageBuffer else {
            pending = nil
            return
        }
        pending = nil
        let now = ProcessInfo.processInfo.systemUptime
        lastProcessed = now
        let attachments = Self.attachments(of: sample)
        let orientation = (attachments?[.videoOrientation] as? NSNumber)?.uint32Value ?? 1
        if processor.handle(buffer, orientation: orientation, time: now) {
            requestStop(processor.error == nil ? "limit" : "error")
        }
    }

    private static func attachments(of sample: CMSampleBuffer) -> [SCStreamFrameInfo: Any]? {
        (CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
            as? [[SCStreamFrameInfo: Any]])?.first
    }
}

@available(iOS 27.0, *)
extension ScreenCaptureSource: SCStreamOutput, SCStreamDelegate {
    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
                of type: SCStreamOutputType) {
        guard type == .screen, !stopRequested, sampleBuffer.isValid,
              let raw = Self.attachments(of: sampleBuffer)?[.status] as? Int,
              SCFrameStatus(rawValue: raw) == .complete else { return }
        // 限到约 30 帧：来得太快的只留最新一帧，稍后处理，停下前的最后一帧不会丢。
        receivedFrame = true
        let waiting = pending != nil
        if waiting { processor?.replacedFrames += 1 }
        pending = sampleBuffer
        let delay = lastProcessed + Self.minInterval - ProcessInfo.processInfo.systemUptime
        if delay <= 0 {
            drain()
        } else if !waiting {
            queue.asyncAfter(deadline: .now() + delay) { [weak self] in self?.drain() }
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        let code = (error as NSError).code
        let reason = code == SCStreamError.Code.userStopped.rawValue ? "systemIndicator" : "streamError" + String(code)
        queue.async { self.requestStop(reason) }
    }
}

@available(iOS 27.0, *)
extension ScreenCaptureSource: SCContentSharingPickerObserver {
    func contentSharingPicker(_ picker: SCContentSharingPicker, didCancelFor stream: SCStream?) {
        Task { @MainActor in
            guard self.stream == nil, !self.isShutDown else { return }
            self.dismissPicker()
            self.onEvent(.cancelled)
        }
    }

    func contentSharingPicker(_ picker: SCContentSharingPicker, didUpdateWith filter: SCContentFilter,
                              for stream: SCStream?) {
        nonisolated(unsafe) let filter = filter
        Task { @MainActor in
            guard !self.isShutDown else { return }
            self.onEvent(.picked)
            await self.start(filter)
        }
    }

    func contentSharingPickerStartDidFailWithError(_ error: Error) {
        let failure = Failure(error)
        Task { @MainActor in
            // 采集已经在进行时忽略，否则会丢掉正在录的内容；收尾之后也不理，免得关掉新弹出的选择器。
            guard self.stream == nil, !self.isShutDown else { return }
            self.dismissPicker()
            self.onEvent(.pickerFailed(failure))
        }
    }
}
#endif
