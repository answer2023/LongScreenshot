/// 控制中心按钮按下后该做什么。只做判断，不碰系统框架。
struct ControlPolicy: Equatable {
    enum Presentation: Equatable { case background, foreground }
    /// busy：正在收尾，或正在转换录屏。
    enum Situation: Equatable { case idle, choosing, capturing, busy }

    enum Action: Equatable {
        case stopAndSave
        case ignore
        /// 权限弹窗只能在前台要。
        case requestPermissionsInForeground
        /// 直接用上次选的画面范围启动。
        case reuseFilter
        case present(Presentation)
        /// 收掉挂着的那次选择器，再到前台弹。
        case abandonAndPresentInForeground
    }

    struct Environment: Equatable {
        var needsPermission = false
        var hasSavedFilter = false
        var isForeground = false
        var canContinueInForeground = true
    }

    /// 持久化：这台手机要在前台弹选择器。
    private(set) var needsForeground: Bool
    /// 持久化：沿用上次范围启动失败过，以后直接弹选择器。
    private(set) var filterReuseFailed: Bool
    /// 持久化：得出上面结论时的系统版本。
    private(set) var osVersion: String
    /// 只在进程内：弹出去还没有任何回调的选择器。
    private(set) var pending: Presentation?

    init(needsForeground: Bool, filterReuseFailed: Bool = false,
         recordedOSVersion: String, currentOSVersion: String) {
        self.needsForeground = needsForeground && recordedOSVersion == currentOSVersion
        self.filterReuseFailed = filterReuseFailed && recordedOSVersion == currentOSVersion
        osVersion = currentOSVersion
    }

    mutating func tap(_ situation: Situation, _ environment: Environment) -> Action {
        switch situation {
        case .capturing:
            return .stopAndSave
        case .busy:
            return .ignore
        case .choosing:
            // 还在要权限或在试上次的 filter。
            guard let pending else { return .ignore }
            // 后台弹的没有任何回调，用户又点了一次：说明没弹出来。
            if pending == .background { needsForeground = true }
            self.pending = nil
            return .abandonAndPresentInForeground
        case .idle:
            if environment.needsPermission { return .requestPermissionsInForeground }
            if environment.hasSavedFilter, !filterReuseFailed { return .reuseFilter }
            return .present(presentation(environment))
        }
    }

    /// 上次的 filter 用不了时怎么弹。
    func presentation(_ environment: Environment) -> Presentation {
        if environment.isForeground { return .foreground }
        return needsForeground && environment.canContinueInForeground ? .foreground : .background
    }

    /// 只记系统报的采集错误；用户拒绝（-3801）或停止（-3817）不算。
    mutating func reuseFailed(domain: String, code: Int) {
        if domain.hasSuffix("SCStreamErrorDomain"), code != -3801, code != -3817 { filterReuseFailed = true }
    }

    mutating func presented(_ presentation: Presentation) { pending = presentation }

    /// 开始了，或用户主动取消：都不算失败。
    mutating func resolved() { pending = nil }

    /// 返回 true 表示应该切到前台再弹一次。
    mutating func pickerFailed() -> Bool {
        let wasBackground = pending == .background
        pending = nil
        if wasBackground { needsForeground = true }
        return wasBackground
    }
}
