import ActivityKit
import Foundation

/// 灵动岛更新的节流：内容变了才发，且两次至少隔 interval 秒。内容一直不变时每 heartbeat 秒也发一次，免得被当成过期。
struct UpdateThrottle<Value: Equatable> {
    var interval: TimeInterval = 1
    var heartbeat: TimeInterval = 120
    private var last: Value?
    private var lastTime = -TimeInterval.infinity

    init(interval: TimeInterval = 1) {
        self.interval = interval
    }

    mutating func shouldSend(_ value: Value, now: TimeInterval) -> Bool {
        guard now - lastTime >= (value == last ? heartbeat : interval) else { return false }
        record(value, now: now)
        return true
    }

    /// 不经节流发出去的内容也要记下。
    mutating func record(_ value: Value, now: TimeInterval) {
        last = value
        lastTime = now
    }
}

/// 管理滚动截图的实时活动。任何更新都不带 AlertConfiguration：展开的灵动岛会盖住页面、被截进长图。
@MainActor
final class CaptureActivity {
    typealias State = ScrollActivityAttributes.ContentState

    static let shared = CaptureActivity()
    /// 结果停留多久后撤掉。
    private static let linger = Duration.seconds(4)
    /// 这么久没更新，说明 App 已被系统结束，界面不再显示进度和停止按钮。
    private static let staleAfter: TimeInterval = 300

    private var activity: Activity<ScrollActivityAttributes>?
    private var throttle = UpdateThrottle<State>()
    /// 这次不自动停，提示用户自己停。
    private var isManual = false
    /// 更新和结束按发出顺序执行。
    private var tail: Task<Void, Never>?
    private var endTask: Task<Void, Never>?

    /// 返回 nil 表示成功，否则是写进诊断的错误。
    func start(isManual: Bool) -> String? {
        endAll()
        self.isManual = isManual
        let state = State(step: .capturing, tenths: 10, isManual: isManual)
        do {
            activity = try Activity.request(attributes: ScrollActivityAttributes(),
                                            content: Self.content(state))
        } catch {
            return "failed " + (error as NSError).domain + " " + String((error as NSError).code)
        }
        throttle = UpdateThrottle()
        throttle.record(state, now: now)
        return nil
    }

    func progress(_ progress: CaptureProgress) {
        // 第一帧还没处理时进度是 0，按 1 屏显示。
        let state = State(step: .capturing, tenths: max(10, progress.tenths), isLost: progress.isLost,
                          isManual: isManual)
        guard activity != nil, throttle.shouldSend(state, now: now) else { return }
        send(state)
    }

    func saving() {
        send(State(step: .saving))
    }

    /// 显示结果，停几秒后撤掉。
    func finish(saved: Bool, message: String) {
        guard activity != nil else { return }
        send(State(step: saved ? .saved : .failed, note: message))
        let background = BackgroundTask()
        endTask = Task {
            try? await Task.sleep(for: Self.linger)
            // 被取消说明已经撤掉或开始了新的一次。
            if !Task.isCancelled {
                endAll()
                await tail?.value
            }
            background.end()
        }
    }

    /// 立即撤掉所有活动，包括上次进程残留的。
    func endAll() {
        endTask?.cancel()
        endTask = nil
        activity = nil
        // 先取快照，之后新建的不受影响。
        let ids = Activity<ScrollActivityAttributes>.activities.map(\.id)
        guard !ids.isEmpty else { return }
        enqueue {
            for activity in Activity<ScrollActivityAttributes>.activities where ids.contains(activity.id) {
                await activity.end(nil, dismissalPolicy: .immediate)
            }
        }
    }

    private static func content(_ state: State) -> ActivityContent<State> {
        ActivityContent(state: state, staleDate: Date(timeIntervalSinceNow: staleAfter))
    }

    /// 等系统真正撤掉再返回。
    func endAllAndWait() async {
        endAll()
        await tail?.value
    }

    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    private func send(_ state: State) {
        guard let id = activity?.id else { return }
        enqueue {
            for activity in Activity<ScrollActivityAttributes>.activities where activity.id == id {
                await activity.update(Self.content(state))
            }
        }
    }

    private func enqueue(_ work: @escaping @MainActor () async -> Void) {
        let previous = tail
        tail = Task {
            await previous?.value
            await work()
        }
    }
}
