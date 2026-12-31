import AppIntents

/// 控制中心按钮。同时编进主 App 和控件扩展，实际动作只在主 App 进程里执行。
/// LiveActivityIntent 让它能在后台启动实时活动。
@available(iOS 27.0, *)
struct ToggleScrollCaptureIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "长截图"
    static let description = IntentDescription("开始或停止滚动截图")
    static var allowedExecutionTargets: IntentExecutionTargets { .main }
    static var supportedModes: IntentModes { [.background, .foreground(.dynamic)] }

    @MainActor
    func perform() async throws -> some IntentResult {
        #if !CONTROL_EXTENSION
        let mode = systemContext.currentMode
        await ScrollCaptureController.shared.handleControl(.init(
            isForeground: mode == .foreground,
            canContinueInForeground: mode.canContinueInForeground,
            continueInForeground: { try await continueInForeground(alwaysConfirm: false) },
            confirmForeground: { try await continueInForeground("长图已存好，打开编辑？", alwaysConfirm: true) }))
        #endif
        return .result()
    }
}

/// 实时活动上的停止按钮。只停不启：点下时刚好自动停了，也不会又开始一次、清掉刚存的结果。
@available(iOS 27.0, *)
struct StopScrollCaptureIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "停止长截图"
    static let isDiscoverable = false
    static var allowedExecutionTargets: IntentExecutionTargets { .main }
    static var supportedModes: IntentModes { [.background, .foreground(.dynamic)] }

    @MainActor
    func perform() async throws -> some IntentResult {
        #if !CONTROL_EXTENSION
        let mode = systemContext.currentMode
        await ScrollCaptureController.shared.stopFromActivity(.init(
            isForeground: mode == .foreground,
            canContinueInForeground: mode.canContinueInForeground,
            continueInForeground: { try await continueInForeground(alwaysConfirm: false) },
            confirmForeground: { try await continueInForeground("长图已存好，打开编辑？", alwaysConfirm: true) }))
        #endif
        return .result()
    }
}
