import ImageIO
import Observation
import Photos
import UIKit
import UserNotifications

enum CaptureSummary {
    enum SaveResult: Equatable {
        case saved, denied
        case failed(String)
    }

    /// 画面从哪来，只影响个别措辞。
    enum Source { case screen, video }

    static func message(_ outcome: CaptureOutcome, save: SaveResult, source: Source = .screen) -> String {
        let count = outcome.segments.count
        var parts: [String] = []
        if count == 0 {
            if outcome.landscapeOnly {
                parts.append("只支持竖屏，收到的画面都是横屏的，没有生成长截图。")
            } else if outcome.failed {
                parts.append("长截图生成失败，可能是存储空间不足。")
            } else if outcome.receivedFrames == 0 {
                parts.append(source == .screen ? "没有收到画面，没有生成长截图。" : "视频读不出画面，没有生成长截图。")
            } else {
                parts.append("没有滚动够（至少半屏），没有生成长截图。")
            }
            return parts.joined()
        }
        switch save {
        case .saved:
            parts.append(count == 1 ? "长截图已保存到相册。" : "长截图已保存到相册，共 " + String(count) + " 张。")
        case .denied:
            parts.append(source == .screen ? "没有相册权限，请打开“" + AppName.text + "”允许添加照片。"
                : "没有保存到相册的权限，请在设置中允许添加照片。")
        case .failed(let reason):
            parts.append("保存到相册失败：" + reason)
        }
        if outcome.hasGap {
            parts.append("中间可能漏了一截，分成 " + String(count) + " 张。")
        }
        if outcome.isTopCovered { parts.append("开头被展开的灵动岛挡住了一块，重截时等它收起再往下滑。") }
        if outcome.reachedLimit { parts.append("已到高度上限，后面的内容没有接上。") }
        if outcome.failed { parts.append("中途写入出错，只保住了前面的部分。") }
        return parts.joined()
    }
}

/// 每次从控制中心启动的诊断，只有数字和状态。边记边写，进程中途被结束也能看到。
private struct ControlLog {
    private var lines: [String] = []

    mutating func add(_ key: String, _ value: String) {
        lines.append(key + " " + value)
        write()
    }

    func write() {
        let url = URL.documentsDirectory.appendingPathComponent("last-control.txt")
        try? Data((lines.joined(separator: "\n") + "\n").utf8).write(to: url)
    }
}

/// 收尾、保存和等系统弹窗期间向系统多要一点后台时间；到期时系统要求必须结束。
@MainActor
final class BackgroundTask {
    private var identifier = UIBackgroundTaskIdentifier.invalid

    init() {
        identifier = UIApplication.shared.beginBackgroundTask(withName: "scroll-capture-save") { [weak self] in
            self?.end()
        }
    }

    func end() {
        guard identifier != .invalid else { return }
        UIApplication.shared.endBackgroundTask(identifier)
        identifier = .invalid
    }
}

struct ScrollCaptureResult {
    var id = UUID()
    let segments: [CaptureSegment]
    /// 和 segments 一一对应，还没生成或生成失败是 nil。
    var thumbnails: [UIImage?]
    let message: String
    let saved: Bool

    /// 发通知用到的部分（可跨线程）。
    struct Notice: Sendable {
        let id: UUID
        let segment: CaptureSegment?
        let message: String
        let saved: Bool
    }
}

@MainActor
@Observable
final class ScrollCaptureController {
    enum Phase: Equatable { case idle, choosing, capturing, finishing, video(VideoStep) }
    enum VideoStep: Equatable {
        case reading
        case converting(Double)
        case saving
    }

    static let idleKey = "autoStopSeconds"
    /// 选了它就不自动停，由用户自己停。
    nonisolated static let neverStops = 0
    static let idleChoices = [2, 3, 5, neverStops]
    static let defaultIdle = 2
    /// 没设过或存的值不认识时用默认。
    static func idle(saved: Int?) -> Int {
        saved.flatMap { idleChoices.contains($0) ? $0 : nil } ?? defaultIdle
    }
    private static var currentIdle: Int {
        idle(saved: UserDefaults.standard.object(forKey: idleKey) as? Int)
    }
    /// 截完自动打开 App 编辑，默认开。
    static let openKey = "openAfterCapture"
    private static var opensAfterCapture: Bool {
        UserDefaults.standard.object(forKey: openKey) as? Bool ?? true
    }
    private static let foregroundKey = "controlNeedsForeground"
    private static let osKey = "controlOSVersion"
    private static let reuseFailedKey = "controlFilterReuseFailed"
    /// 界面和控制中心按钮共用。
    static let shared = ScrollCaptureController()

    private(set) var phase = Phase.idle
    private(set) var result: ScrollCaptureResult?
    private(set) var errorMessage: String?
    private(set) var photoDenied = false
    private(set) var videoError: String?
    private var videoTask: Task<Void, Never>?
    private var wentToBackground = false
    private var stopTask: Task<Void, Never>?
    private var policy = ControlPolicy(
        needsForeground: UserDefaults.standard.bool(forKey: ScrollCaptureController.foregroundKey),
        filterReuseFailed: UserDefaults.standard.bool(forKey: ScrollCaptureController.reuseFailedKey),
        recordedOSVersion: UserDefaults.standard.string(forKey: ScrollCaptureController.osKey) ?? "",
        currentOSVersion: ProcessInfo.processInfo.operatingSystemVersionString
    ) {
        didSet {
            UserDefaults.standard.set(policy.needsForeground, forKey: Self.foregroundKey)
            UserDefaults.standard.set(policy.osVersion, forKey: Self.osKey)
            UserDefaults.standard.set(policy.filterReuseFailed, forKey: Self.reuseFailedKey)
        }
    }

    static var isSupported: Bool {
        #if canImport(ScreenCaptureKit)
        if #available(iOS 27.0, *) { return true }
        #endif
        return false
    }

    /// 实际类型是 ScreenCaptureSource（只在 iOS 27 真机上有）。
    private var source: AnyObject?
    /// 每次开始或取消都换一个号，等权限期间被取消时靠它发现。
    private var attempt = 0
    /// 正在准备的那次控制中心点击。准备好（弹窗或开始采集）之前再点不理。
    private var preparing: UUID?

    private var controlLog = ControlLog()
    private var logOwner: UUID?
    private let store = ResultStore()

    /// 上次的结果还在就恢复。
    init() {
        guard let stored = store.restore() else { return }
        let restored = ScrollCaptureResult(id: stored.id, segments: stored.segments,
                                           thumbnails: Array(repeating: nil, count: stored.segments.count),
                                           message: stored.message, saved: stored.saved)
        result = restored
        Task { await loadThumbnails(restored) }
    }

    func refreshPermission() {
        let status = PHPhotoLibrary.authorizationStatus(for: .addOnly)
        photoDenied = status == .denied || status == .restricted
    }

    /// 录屏转长图。和滚动截图共用 phase，同一时间只能有一个在进行。
    /// load 把视频拷到临时目录，用完由这里删除。
    func importVideo(_ load: @escaping @Sendable () async throws -> URL?) {
        guard phase == .idle else { return }
        // 上次取消得太晚时可能留下一份拷贝。
        VideoStore.removeAll()
        phase = .video(.reading)
        videoError = nil
        attempt += 1
        let mine = attempt
        wentToBackground = false
        videoTask = Task {
            // 权限先要好；不给也照样转，结果留在页面上。
            let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
            var video: URL?
            defer { if let video { VideoStore.remove(video) } }
            do {
                video = try await load()
                // 读取阶段取消后立即回到空闲，这个任务不再碰任何状态。
                guard attempt == mine, !Task.isCancelled else { return }
                guard let video else { throw VideoImportError.unreadable }
                photoDenied = status == .denied || status == .restricted
                await convert(video)
            } catch {
                guard attempt == mine, !Task.isCancelled else { return }
                videoError = VideoImporter.translate(error).errorDescription
                phase = .idle
            }
        }
    }

    private func convert(_ video: URL) async {
        CaptureStore.removeAll()
        result = nil
        phase = .video(.converting(0))
        let application = UIApplication.shared
        let wasDisabled = application.isIdleTimerDisabled
        application.isIdleTimerDisabled = true
        defer { application.isIdleTimerDisabled = wasDisabled }
        do {
            let directory = CaptureStore.root.appendingPathComponent(UUID().uuidString, isDirectory: true)
            let outcome = try await VideoImporter.run(video: video, directory: directory) { fraction in
                Task { @MainActor [weak self] in self?.report(fraction) }
            }
            try Task.checkCancellation()
            application.isIdleTimerDisabled = wasDisabled
            phase = .video(.saving)
            await complete(outcome, source: .video)
        } catch is CancellationError {
            phase = .idle
        } catch {
            let failure = wentToBackground ? .interrupted : VideoImporter.translate(error)
            videoError = failure.errorDescription
            AccessibilityNotification.Announcement(failure.errorDescription ?? "").post()
            phase = .idle
        }
    }

    private func report(_ fraction: Double) {
        guard case .video(.converting(let old)) = phase, fraction > old else { return }
        phase = .video(.converting(fraction))
    }

    func cancelVideo() {
        switch phase {
        case .video(.reading):
            videoTask?.cancel()
            attempt += 1
            phase = .idle
        case .video(.converting):
            // 等后台真正停下再回到空闲，免得和下一次抢目录。
            videoTask?.cancel()
        default:
            break
        }
    }

    func enteredBackground() {
        if case .video = phase { wentToBackground = true }
    }

    func start() async {
        #if canImport(ScreenCaptureKit)
        guard #available(iOS 27.0, *), phase == .idle else { return }
        phase = .choosing
        errorMessage = nil
        attempt += 1
        let mine = attempt
        // 权限在前台先要好，不让用户录完才发现存不了。
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard attempt == mine else { return }
        guard status == .authorized || status == .limited else {
            photoDenied = true
            phase = .idle
            return
        }
        photoDenied = false
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
        guard attempt == mine else { return }
        if ScreenCaptureSource.hasSavedFilter, !policy.filterReuseFailed {
            let failure = await reuseFilter()
            // 成功，或途中被取消。
            guard failure != nil, attempt == mine + 1, phase == .choosing else { return }
        }
        present(.foreground)
        #endif
    }

    /// 用户取消了选择，或在系统弹窗出现后想放弃。
    func stop(reason: String = "app") {
        #if canImport(ScreenCaptureKit)
        guard #available(iOS 27.0, *) else { return }
        let wasChoosing = phase == .choosing
        if wasChoosing {
            // 可能还在等权限，source 尚未创建。
            attempt += 1
            phase = .idle
            policy.resolved()
            resolve(.cancelled)
            CaptureActivity.shared.endAll()
        }
        guard let source = source as? ScreenCaptureSource else { return }
        // 三条停止路径都走这里，第一次之后 source 已清空，只保存一次。
        self.source = nil
        if wasChoosing {
            stopTask = Task { _ = await source.shutdown(reason: reason) }
            return
        }
        phase = .finishing
        CaptureActivity.shared.saving()
        let background = BackgroundTask()
        stopTask = Task {
            let outcome = await source.shutdown(reason: reason)
            await complete(outcome)
            background.end()
        }
        #endif
    }

    #if canImport(ScreenCaptureKit)
    /// 清掉上一次的结果，准备一个新的采集源。
    @available(iOS 27.0, *)
    private func makeSource() -> ScreenCaptureSource {
        CaptureStore.removeAll()
        result = nil
        errorMessage = nil
        phase = .choosing
        attempt += 1
        let mine = attempt
        let idle = Self.currentIdle
        let source = ScreenCaptureSource(
            directory: CaptureStore.root.appendingPathComponent(UUID().uuidString, isDirectory: true),
            idle: idle == Self.neverStops ? nil : TimeInterval(idle)
        ) { [weak self] event in
            // 已经放弃的那一次的回调不理。
            guard let self, self.attempt == mine else { return }
            self.handle(event)
        }
        self.source = source
        return source
    }

    @available(iOS 27.0, *)
    private func present(_ presentation: ControlPolicy.Presentation) {
        let source = makeSource()
        policy.presented(presentation)
        source.present()
    }

    /// 返回 nil 表示成功。
    @available(iOS 27.0, *)
    private func reuseFilter() async -> ScreenCaptureSource.Failure? {
        let source = makeSource()
        let mine = attempt
        let failure = await source.startWithSavedFilter()
        if let failure, attempt == mine {
            self.source = nil
            policy.reuseFailed(domain: failure.domain, code: failure.code)
        }
        return failure
    }

    @available(iOS 27.0, *)
    private func handle(_ event: ScreenCaptureSource.Event) {
        switch event {
        case .cancelled:
            CaptureActivity.shared.endAll()
            policy.resolved()
            source = nil
            phase = .idle
            resolve(.cancelled)
        case .picked:
            policy.resolved()
        case .started:
            policy.resolved()
            if source != nil {
                phase = .capturing
                // 要赶在控制中心那次 perform() 返回之前请求。
                let failure = CaptureActivity.shared.start(isManual: Self.currentIdle == Self.neverStops)
                // 从 App 里开始的不写控制中心诊断。
                if let failure, preparing != nil || waiter != nil { controlLog.add("activity", failure) }
            }
            resolve(.started)
        case .progress(let progress):
            if phase == .capturing { CaptureActivity.shared.progress(progress) }
        case .pickerFailed(let failure):
            CaptureActivity.shared.endAll()
            let retry = policy.pickerFailed()
            source = nil
            phase = .idle
            errorMessage = "无法开始滚动截图：" + failure.message
            resolve(.pickerFailed(domain: failure.domain, code: failure.code, retry: retry))
        case .failed(let failure):
            CaptureActivity.shared.endAll()
            policy.resolved()
            source = nil
            phase = .idle
            errorMessage = "无法开始滚动截图：" + failure.message
            resolve(.failed(domain: failure.domain, code: failure.code))
        case .shouldStop(let reason):
            // 还在试上次的 filter 时由那边自己处理。
            if phase == .capturing { stop(reason: reason) }
        }
    }
    #endif

    // MARK: - 控制中心按钮

    struct ControlContext {
        let isForeground: Bool
        let canContinueInForeground: Bool
        let continueInForeground: @MainActor () async throws -> Void
        /// 系统不让直接切时，弹一句话让用户点一下。
        let confirmForeground: @MainActor () async throws -> Void
    }

    private enum PickerResult {
        case started, cancelled, timedOut
        case pickerFailed(domain: String, code: Int, retry: Bool)
        case failed(domain: String, code: Int)
    }

    /// 还没结束的那次按钮动作。系统只允许它把 App 带到前台，所以截完时要借它打开编辑。
    private struct Opener {
        let id: UUID
        /// 按下按钮（或接手停止）的时间，只用于诊断。
        let since: ContinuousClock.Instant
        let log: @MainActor (String, String) -> Void
        let direct: @MainActor () async throws -> Void
        /// 系统不让直接切时，弹一句话让用户点一下。
        let confirm: @MainActor () async throws -> Void
    }

    /// 从按下按钮起最多留这么久。系统给按钮动作约 30 秒，要给 openWait 留出余地。
    private static let openerBudget = Duration.seconds(25)
    /// 系统迟迟不把 App 带到前台时，等这么久就改发通知。
    private static let openWait = Duration.seconds(4)
    /// 弹了确认框，要留时间给用户点。
    private static let confirmWait = Duration.seconds(8)
    /// 系统给一次动作约 30 秒：过了 confirmLatest 不再弹确认框，到 actionLimit 不再等。
    private static let confirmLatest = Duration.seconds(24)
    private static let actionLimit = Duration.seconds(28)
    private var opener: Opener?
    /// 正在用哪次按钮动作打开 App。
    private var openingID: UUID?

    /// 登记这次按钮动作。用完要 reclaim：动作结束后它的 open 就失效了。
    private func lend(_ context: ControlContext, since: ContinuousClock.Instant = .now,
                      log: @escaping @MainActor (String, String) -> Void) -> UUID? {
        guard Self.opensAfterCapture, context.canContinueInForeground else { return nil }
        let id = UUID()
        opener = Opener(id: id, since: since, log: log,
                        direct: context.continueInForeground, confirm: context.confirmForeground)
        return id
    }

    private func reclaim(_ id: UUID?) {
        if let id, opener?.id == id { opener = nil }
    }

    /// 采集开始后留住这次按钮动作，直到截完、被别的动作接手或时间用完。
    private func holdForOpening(_ context: ControlContext, since start: ContinuousClock.Instant,
                                log: @escaping @MainActor (String, String) -> Void) async {
        guard !context.isForeground, let id = lend(context, since: start, log: log) else { return }
        defer { reclaim(id) }
        let mine = attempt
        while attempt == mine,
              openingID == id || (opener?.id == id && (phase == .capturing || phase == .finishing)) {
            if openingID != id, ContinuousClock.now - start >= Self.openerBudget {
                log("opener", "expired")
                return
            }
            // 系统中止这次动作时 sleep 会立刻抛错，必须退出，否则会空转。
            do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
        }
    }

    /// 打开刚截好的这张。返回 false 表示没打开，要发通知。
    private func openResult(_ id: UUID) async -> Bool {
        let current = opener
        opener = nil
        guard Self.opensAfterCapture else { return false }
        if UIApplication.shared.applicationState == .active {
            ResultRouter.shared.open(id)
            return true
        }
        guard let current else { return false }
        openingID = current.id
        defer { if openingID == current.id { openingID = nil } }
        var failure: String?
        var acceptedAt: ContinuousClock.Instant?
        var confirmStarted: ContinuousClock.Instant?
        let request = Task {
            do {
                try await current.direct()
                acceptedAt = .now
                return
            } catch {
                if Task.isCancelled { return }
                // AppIntentError 的 code 恒为 1，原因只在描述里。
                current.log("autoOpenDirect", "failed " + String(describing: error))
            }
            // 离系统收回这次动作太近，用户来不及点，直接发通知。
            guard ContinuousClock.now - current.since < Self.confirmLatest else {
                failure = "tooLateToConfirm"
                return
            }
            confirmStarted = .now
            do {
                try await current.confirm()
                acceptedAt = .now
            } catch {
                failure = "failed " + String(describing: error)
            }
        }
        // 系统答应了不等于已经到前台，以 App 真的激活为准。
        let started = ContinuousClock.now
        func isWaiting() -> Bool {
            let now = ContinuousClock.now
            // 已经答应切过去了，另外留时间等它激活。
            if let acceptedAt { return now - acceptedAt < Self.openWait }
            guard let confirmStarted else { return now - started < Self.openWait }
            return now - confirmStarted < Self.confirmWait && now - current.since < Self.actionLimit
        }
        var isActive = false
        while !isActive, failure == nil, isWaiting() {
            try? await Task.sleep(for: .milliseconds(50))
            isActive = UIApplication.shared.applicationState == .active
        }
        if isActive { ResultRouter.shared.open(id) }
        if acceptedAt == nil { request.cancel() }
        let waited = (ContinuousClock.now - current.since).components.seconds
        current.log("autoOpenSecondsAfterTap", String(waited))
        current.log("autoOpen", isActive ? "ok" : failure ?? (acceptedAt != nil ? "inactive" : "timedOut"))
        return isActive
    }

    /// 等选择器结果的上限。到时间只是不再等，弹窗留着。
    private static let pickerWait = Duration.seconds(25)
    private var waiter: CheckedContinuation<PickerResult, Never>?
    private var waitTimeout: Task<Void, Never>?

    private func resolve(_ result: PickerResult) {
        waitTimeout?.cancel()
        waitTimeout = nil
        waiter?.resume(returning: result)
        waiter = nil
    }

    /// 实时活动上的停止按钮。没在采集就只收掉残留的活动。
    func stopFromActivity(_ context: ControlContext) async {
        switch phase {
        case .capturing:
            let id = lend(context) { key, value in captureLog.notice("\(key, privacy: .public) \(value, privacy: .public)") }
            defer { reclaim(id) }
            stop(reason: "activity")
            await stopTask?.value
        case .finishing:
            await stopTask?.value
        case .idle, .choosing, .video:
            await CaptureActivity.shared.endAllAndWait()
        }
    }

    func handleControl(_ context: ControlContext) async {
        #if canImport(ScreenCaptureKit)
        guard #available(iOS 27.0, *), preparing == nil else { return }
        let tapped = ContinuousClock.now
        let tap = UUID()
        preparing = tap
        func ready() { if preparing == tap { preparing = nil } }
        defer { ready() }
        // 只写自己的诊断：没登记（这次点击被忽略）或已被后一次点击顶替时不写。
        func log(_ key: String, _ value: String) { if logOwner == tap { controlLog.add(key, value) } }
        var isForeground = context.isForeground || UIApplication.shared.applicationState == .active
        // 一次动作只请求一次前台。
        var hasAskedForeground = false
        let background = BackgroundTask()
        defer { background.end() }

        func moveToForeground() async -> Bool {
            if isForeground { return true }
            guard !hasAskedForeground, context.canContinueInForeground else {
                log("movedToForeground", "unavailable")
                return false
            }
            hasAskedForeground = true
            do {
                try await context.continueInForeground()
            } catch {
                log("movedToForeground", "failed " + (error as NSError).domain + " " + String(describing: error))
                return false
            }
            // 等场景激活再弹，最多约 3 秒。
            for _ in 0..<30 where UIApplication.shared.applicationState != .active {
                do { try await Task.sleep(for: .milliseconds(100)) } catch { return false }
            }
            guard UIApplication.shared.applicationState == .active else {
                log("movedToForeground", "inactive")
                return false
            }
            isForeground = true
            log("movedToForeground", "1")
            return true
        }

        let photo = PHPhotoLibrary.authorizationStatus(for: .addOnly)
        let notification = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        var environment = ControlPolicy.Environment(
            needsPermission: photo == .notDetermined || photo == .denied || photo == .restricted
                || notification == .notDetermined,
            hasSavedFilter: ScreenCaptureSource.hasSavedFilter,
            isForeground: isForeground,
            canContinueInForeground: context.canContinueInForeground)

        let situation: ControlPolicy.Situation = switch phase {
        case .idle: .idle
        case .choosing: .choosing
        case .capturing: .capturing
        case .finishing, .video: .busy
        }
        var action = policy.tap(situation, environment)
        if action != .ignore {
            controlLog = ControlLog()
            logOwner = tap
        }
        log("mode", isForeground ? "foreground" : "background")
        log("action", String(describing: action))

        if action == .reuseFilter {
            let mine = attempt
            if let failure = await reuseFilter() {
                log("filterReuse", "failed " + failure.domain + " " + String(failure.code))
                // 途中被取消就到此为止。
                guard attempt == mine + 1, phase == .choosing else { return }
                environment.isForeground = isForeground
                action = .present(policy.presentation(environment))
            } else {
                log("filterReuse", "ok")
                ready()
                if !hasAskedForeground { await holdForOpening(context, since: tapped, log: log) }
                return
            }
        }

        var presentation: ControlPolicy.Presentation
        var expected = attempt
        switch action {
        case .stopAndSave:
            ready()
            let id = lend(context, log: log)
            defer { reclaim(id) }
            stop(reason: "control")
            await stopTask?.value
            return
        case .ignore, .reuseFilter:
            return
        case .requestPermissionsInForeground:
            let mine = attempt
            if await moveToForeground(), attempt == mine {
                ready()
                await start()
            }
            return
        case .present(let value):
            presentation = value
        case .abandonAndPresentInForeground:
            let old = source as? ScreenCaptureSource
            source = nil
            attempt += 1
            expected = attempt
            resolve(.cancelled)
            // 先收干净，免得它把新的选择器一起关掉。
            _ = await old?.shutdown(reason: "abandoned")
            presentation = .foreground
        }

        var isRetry = false
        while true {
            if presentation == .foreground, !(await moveToForeground()) {
                // 后台已经失败过一次，切不到前台就算了，不再绕回后台。
                if isRetry { return }
                presentation = .background
            }
            // 期间用户可能已经取消，或在界面上开始了别的。
            guard attempt == expected, phase == .idle || phase == .choosing, policy.pending == nil else { return }
            let started = ContinuousClock.now
            present(presentation)
            expected = attempt
            ready()
            let result = await withCheckedContinuation { continuation in
                resolve(.cancelled)
                waiter = continuation
                waitTimeout = Task {
                    try? await Task.sleep(for: Self.pickerWait)
                    if !Task.isCancelled { resolve(.timedOut) }
                }
            }
            let elapsed = (ContinuousClock.now - started).components
            log("pickerMilliseconds", String(elapsed.seconds * 1000 + elapsed.attoseconds / 1_000_000_000_000_000))
            switch result {
            case .started:
                log("picker", "started")
                if !hasAskedForeground { await holdForOpening(context, since: tapped, log: log) }
            case .cancelled:
                log("picker", "cancelled")
            case .timedOut:
                log("picker", "timedOut")
            case .failed(let domain, let code):
                log("picker", "streamFailed " + domain + " " + String(code))
            case .pickerFailed(let domain, let code, let retry):
                log("picker", "startFailed " + domain + " " + String(code))
                if retry, context.canContinueInForeground, preparing == nil {
                    preparing = tap
                    isRetry = true
                    presentation = .foreground
                    continue
                }
            }
            return
        }
        #endif
    }

    /// 滚动截图和录屏共用的收尾：写诊断、存相册、显示结果。录屏时用户在前台，不发通知。
    private func complete(_ outcome: CaptureOutcome, source: CaptureSummary.Source = .screen) async {
        Self.writeDiagnostics(outcome.diagnostics)
        var save = CaptureSummary.SaveResult.saved
        var segments = outcome.segments
        if !segments.isEmpty {
            let assetIDs: [String?]
            (save, assetIDs) = await Self.save(segments.map(\.url))
            for (index, id) in assetIDs.enumerated() { segments[index].assetID = id }
        }
        let message = CaptureSummary.message(outcome, save: save, source: source)
        // 通知的小图要在回到空闲之前做好：之后随时可能开始新的一次，删掉这些文件。
        var notificationImage: URL?
        if source == .screen, let segment = outcome.segments.first {
            notificationImage = await CaptureNotification.makeThumbnail(segment)
        }
        // 先给结果、发通知；页面上的缩略图慢，放最后，免得进程先被挂起。
        let current = ScrollCaptureResult(segments: segments,
                                          thumbnails: Array(repeating: nil, count: segments.count),
                                          message: message, saved: save == .saved && !segments.isEmpty)
        result = current
        if current.saved { PromotedApps.recordSuccess() }
        phase = .idle
        store.save(ResultStore.Stored(id: current.id, segments: current.segments,
                                      message: message, saved: current.saved))
        AccessibilityNotification.Announcement(message).post()
        if source == .screen {
            CaptureActivity.shared.finish(saved: current.saved, message: message)
            // 打开了 App 就不用再发通知。没有长图、没存成时照旧通知。
            if !current.saved { opener = nil }
            let opened = current.saved ? await openResult(current.id) : false
            if opened {
                if let notificationImage { try? FileManager.default.removeItem(at: notificationImage) }
            } else {
                await Self.notify(.init(id: current.id, segment: current.segments.first,
                                        message: message, saved: current.saved), thumbnail: notificationImage)
            }
        }
        await loadThumbnails(current)
    }

    private func loadThumbnails(_ current: ScrollCaptureResult) async {
        for segment in current.segments {
            let image = await Self.thumbnail(segment)
            // 期间开始了新的一次，旧结果已经不在；也可能删掉了其中一张。
            guard result?.id == current.id else { return }
            if let index = result?.segments.firstIndex(of: segment) { result?.thumbnails[index] = image }
        }
    }

    /// 没打码的原图已从相册删掉：首页也不再留这一张，通知里的小图一起撤掉。
    func discard(_ url: URL) {
        guard let old = result, let index = old.segments.firstIndex(where: { $0.url == url }) else { return }
        UNUserNotificationCenter.current().removeAllDeliveredNotifications()
        var segments = old.segments
        var thumbnails = old.thumbnails
        segments.remove(at: index)
        thumbnails.remove(at: index)
        guard !segments.isEmpty else {
            result = nil
            CaptureStore.removeAll()
            return
        }
        try? FileManager.default.removeItem(at: url)
        let message = "另外 " + String(segments.count) + (old.saved ? " 张长截图还在相册里。" : " 张长截图还没存进相册。")
        result = ScrollCaptureResult(id: old.id, segments: segments, thumbnails: thumbnails,
                                     message: message, saved: old.saved)
        store.save(ResultStore.Stored(id: old.id, segments: segments, message: message, saved: old.saved))
    }

    private nonisolated static func writeDiagnostics(_ text: String) {
        captureLog.notice("\(text, privacy: .public)")
        let url = URL.documentsDirectory.appendingPathComponent("last-session.txt")
        try? Data(text.utf8).write(to: url)
    }

    private nonisolated static func save(_ urls: [URL]) async -> (CaptureSummary.SaveResult, [String?]) {
        let status = PHPhotoLibrary.authorizationStatus(for: .addOnly)
        guard status == .authorized || status == .limited else { return (.denied, []) }
        do {
            return (.saved, try await PhotoLibrary.add(urls))
        } catch {
            return (.failed(error.localizedDescription), [])
        }
    }

    /// ImageIO 降采样，不整图解码到内存里。
    @concurrent
    nonisolated static func thumbnail(_ segment: CaptureSegment) async -> UIImage? {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        let longSide = min(4000, max(600, 240 * segment.height / max(segment.width, 1)))
        guard let source = CGImageSourceCreateWithURL(segment.url as CFURL, options),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceThumbnailMaxPixelSize: longSide,
                  kCGImageSourceShouldCache: false,
              ] as CFDictionary)
        else { return nil }
        return UIImage(cgImage: image)
    }

    private nonisolated static func notify(_ notice: ScrollCaptureResult.Notice, thumbnail: URL?) async {
        let content = CaptureNotification.content(message: notice.message, saved: notice.saved,
                                                  resultID: notice.segment == nil ? nil : notice.id,
                                                  thumbnail: thumbnail)
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        do {
            try await UNUserNotificationCenter.current().add(request)
        } catch {
            // 附件有问题时整条会发不出去，去掉图再发。
            content.attachments = []
            try? await UNUserNotificationCenter.current().add(
                UNNotificationRequest(identifier: request.identifier, content: content, trigger: nil))
        }
        // 系统接手后文件已被移走，没接手的话自己删。
        if let thumbnail { try? FileManager.default.removeItem(at: thumbnail) }
    }
}
