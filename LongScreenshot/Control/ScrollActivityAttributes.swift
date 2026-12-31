import ActivityKit

/// 实时活动 / 灵动岛的内容。同时编进主 App 和控件扩展。
struct ScrollActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        enum Step: String, Codable { case capturing, saving, saved, failed }

        var step: Step
        /// 已接屏数×10。
        var tenths = 0
        var isLost = false
        /// 不自动停，要用户自己停。
        var isManual = false
        /// 结束时的结果说明。
        var note: String?

        /// 正滑得太快，需要提醒。
        var needsSlowDown: Bool { step == .capturing && isLost }

        var screens: String { String(tenths / 10) + "." + String(tenths % 10) + " 屏" }

        /// 灵动岛收起时右侧的短文字。
        var compactText: String {
            switch step {
            case .capturing: isLost ? "慢一点" : screens
            case .saving: "保存中"
            case .saved: "已保存"
            case .failed: "未保存"
            }
        }

        /// 展开和锁屏上的一行说明。
        var detailText: String {
            switch step {
            case .capturing: isLost ? "滑太快了，往回滑一点" : "已接 " + screens + (isManual ? "，截完点停止" : "，停住就自动保存")
            case .saving: "正在保存…"
            case .saved: note ?? "长截图已保存到相册。"
            case .failed: note ?? "长截图没有保存。"
            }
        }
    }
}
