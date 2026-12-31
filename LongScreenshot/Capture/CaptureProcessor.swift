import CoreVideo
import Foundation
import os
import VideoToolbox

let captureLog = Logger(subsystem: "com.clearsky.longscreenshot", category: "capture")

enum MemoryFootprint {
    /// 当前进程的 phys_footprint（字节）。
    static func current() -> UInt64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let status = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return status == KERN_SUCCESS ? info.phys_footprint : 0
    }
}

/// 一次滚动截图结束后的结果。
struct CaptureOutcome: Sendable {
    var segments: [CaptureSegment] = []
    var hasGap = false
    var reachedLimit = false
    var failed = false
    var receivedFrames = 0
    /// 收到的画面全是横屏。
    var landscapeOnly = false
    /// 开头被展开的灵动岛挡住了一块。
    var isTopCovered = false
    /// 只含数字的诊断摘要，不含任何画面内容。
    var diagnostics = ""
}

/// 把像素缓冲喂给拼接核心。非线程安全，只在采集队列里用。
final class CaptureProcessor {
    private let session: ScrollCaptureSession
    private let idle: TimeInterval?
    private var transfer: VTPixelTransferSession?
    private var converted: CVPixelBuffer?
    private var received = 0
    private var skippedOrientation = 0
    private var lockFailures = 0
    private var conversionFailures = 0
    private var maxSeconds = 0.0
    /// 处理超过 50 毫秒的帧数。
    private var slowFrames = 0
    private var firstTime: TimeInterval?
    private var lastTime: TimeInterval?
    /// 来不及处理、被更新的画面顶掉的帧数，由采集源累加。
    var replacedFrames = 0
    private var peakFootprint: UInt64 = 0
    private var pixelFormat: OSType = 0
    private(set) var error: Error?
    /// 用户在系统弹窗里选的范围类型，只写进诊断。
    var filterStyle: Int?

    init(directory: URL, idle: TimeInterval?) {
        session = ScrollCaptureSession(directory: directory, keepsStatusBar: StatusBarHeight.isKept)
        self.idle = idle
    }

    /// 返回 true 表示应该结束（到上限或写盘出错）。
    @discardableResult
    func handle(_ pixelBuffer: CVPixelBuffer, orientation: UInt32, time: TimeInterval) -> Bool {
        if error != nil { return true }
        received += 1
        // 视频的时间戳可能无效。
        if time.isFinite {
            firstTime = firstTime ?? time
            lastTime = max(lastTime ?? time, time)
        }
        pixelFormat = CVPixelBufferGetPixelFormatType(pixelBuffer)
        guard orientation == 1, CVPixelBufferGetHeight(pixelBuffer) > CVPixelBufferGetWidth(pixelBuffer) else {
            if skippedOrientation == 0 { captureLog.notice("忽略非竖屏画面") }
            skippedOrientation += 1
            return false
        }
        let start = ProcessInfo.processInfo.systemUptime
        defer {
            let seconds = ProcessInfo.processInfo.systemUptime - start
            maxSeconds = max(maxSeconds, seconds)
            if seconds > 0.05 { slowFrames += 1 }
            peakFootprint = max(peakFootprint, MemoryFootprint.current())
        }
        do {
            guard let source = nv12(pixelBuffer) else {
                if conversionFailures == 0 {
                    captureLog.error("画面格式转换失败，格式 \(self.fourCC(self.pixelFormat), privacy: .public)")
                }
                conversionFailures += 1
                return false
            }
            return try withFrame(source) { try session.process($0, time: time) == .full } ?? false
        } catch {
            self.error = error
            captureLog.error("处理画面失败：\(String(describing: error), privacy: .public)")
            return true
        }
    }

    var progress: CaptureProgress { session.progress }

    func shouldAutoStop(now: TimeInterval) -> Bool {
        // 一直是横屏时，拼接那边收不到画面，也不能一直录下去。
        if idle == nil, session.stats.processed == 0, let firstTime {
            return now - firstTime >= ScrollCaptureSession.forgottenAfter
        }
        return session.shouldAutoStop(now: now, idle: idle)
    }

    func finish(reason: String) -> CaptureOutcome {
        var outcome = CaptureOutcome()
        do {
            outcome.segments = try session.finish()
        } catch {
            self.error = error
            outcome.segments = session.completedSegments
        }
        peakFootprint = max(peakFootprint, MemoryFootprint.current())
        outcome.hasGap = session.hasGap
        outcome.reachedLimit = session.reachedLimit
        outcome.failed = error != nil
        outcome.isTopCovered = session.isTopCovered
        outcome.receivedFrames = received
        outcome.landscapeOnly = received > 0 && skippedOrientation == received
        let stats = session.stats
        let lines = [
            "frame " + String(stats.frameWidth) + "x" + String(stats.frameHeight),
            "pixelFormat " + fourCC(pixelFormat),
            "filterStyle " + (filterStyle.map { String($0) } ?? "none"),
            "seconds " + String(Int((lastTime ?? 0) - (firstTime ?? 0))),
            "received " + String(received),
            "replaced " + String(replacedFrames),
            "processed " + String(stats.processed),
            "matched " + String(stats.matched),
            "lost " + String(stats.lost),
            "skippedOrientation " + String(skippedOrientation),
            "lockFailures " + String(lockFailures),
            "conversionFailures " + String(conversionFailures),
            "maxMilliseconds " + String(Int((maxSeconds * 1000).rounded(.up))),
            "slowFrames " + String(slowFrames),
            "peakFootprintMB " + String(peakFootprint / 1_048_576),
            "top " + String(stats.top),
            "topReplaced " + String(stats.replacedTop),
            "topCovered " + String(session.isTopCovered),
            "header " + String(stats.header),
            "footer " + String(stats.footer),
            "segmentRows " + outcome.segments.map { String($0.height) }.joined(separator: ","),
            "stopReason " + reason,
        ]
        outcome.diagnostics = lines.joined(separator: "\n") + "\n"
        return outcome
    }

    private func fourCC(_ code: OSType) -> String {
        let bytes = [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: code >> $0) }
        return bytes.allSatisfy { (32..<127).contains($0) } ? String(decoding: bytes, as: UTF8.self) : String(code)
    }

    /// 8 位 NV12 直接用，其他格式先转。
    private func nv12(_ buffer: CVPixelBuffer) -> CVPixelBuffer? {
        let format = CVPixelBufferGetPixelFormatType(buffer)
        if format == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
            || format == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange { return buffer }
        let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer)
        if converted.map({ CVPixelBufferGetWidth($0) != width || CVPixelBufferGetHeight($0) != height }) ?? true {
            converted = nil
            CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                                [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &converted)
        }
        if transfer == nil {
            VTPixelTransferSessionCreate(allocator: nil, pixelTransferSessionOut: &transfer)
            if let transfer {
                VTSessionSetProperty(transfer, key: kVTPixelTransferPropertyKey_DestinationYCbCrMatrix,
                                     value: kCVImageBufferYCbCrMatrix_ITU_R_709_2)
            }
        }
        guard let transfer, let converted,
              VTPixelTransferSessionTransferImage(transfer, from: buffer, to: converted) == noErr
        else { return nil }
        CVBufferSetAttachment(converted, kCVImageBufferYCbCrMatrixKey,
                              kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
        return converted
    }

    /// 锁不住缓冲时返回 nil。
    private func withFrame<T>(_ buffer: CVPixelBuffer, _ body: (NV12Frame) throws -> T) throws -> T? {
        let status = CVPixelBufferLockBaseAddress(buffer, .readOnly)
        guard status == kCVReturnSuccess else {
            if lockFailures == 0 { captureLog.error("锁定画面缓冲失败，代码 \(status, privacy: .public)") }
            lockFailures += 1
            return nil
        }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let y = CVPixelBufferGetBaseAddressOfPlane(buffer, 0),
              let cbcr = CVPixelBufferGetBaseAddressOfPlane(buffer, 1)
        else { throw CocoaError(.fileReadUnknown) }
        let matrix = CVBufferCopyAttachment(buffer, kCVImageBufferYCbCrMatrixKey, nil) as? String
        return try body(NV12Frame(
            // 取偶数，色度按 2×2 取样时不会越界。
            width: CVPixelBufferGetWidth(buffer) & ~1, height: CVPixelBufferGetHeight(buffer) & ~1,
            y: UnsafePointer(y.assumingMemoryBound(to: UInt8.self)),
            yStride: CVPixelBufferGetBytesPerRowOfPlane(buffer, 0),
            cbcr: UnsafePointer(cbcr.assumingMemoryBound(to: UInt8.self)),
            cbcrStride: CVPixelBufferGetBytesPerRowOfPlane(buffer, 1),
            fullRange: CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
            matrix: matrix == (kCVImageBufferYCbCrMatrix_ITU_R_601_4 as String) ? .bt601 : .bt709))
    }
}
