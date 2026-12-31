import Foundation

struct PromotedApp: Identifiable, Sendable, Equatable {
    let id: String
    let name: String
    let tagline: String
    /// Assets 里的图标名。
    let icon: String
    var statusLabel: String? = nil
    let url: URL?

    var accessibilityHint: String {
        url?.host() == "apps.apple.com"
            ? "会离开本 App，打开 App Store"
            : "会离开本 App，打开网页"
    }
}

enum PromotedApps {
    /// 成功存下长图的次数。
    static let successKey = "promoSuccessCount"
    /// 结果页的推荐被关掉过，以后都不再出现。
    static let dismissedKey = "promoDismissed"

    static func recordSuccess(_ defaults: UserDefaults = .standard) {
        defaults.set(defaults.integer(forKey: successKey) + 1, forKey: successKey)
    }

    /// 先让人用顺手，第 3 次成功起才在结果页推荐。
    static func showsOnResult(successes: Int, dismissed: Bool) -> Bool { successes >= 3 && !dismissed }

    static let all: [PromotedApp] = [
        PromotedApp(id: "jotbee", name: "JotBee",
                    tagline: "随手写，一天一页。日记只在你的设备和 iCloud 里。",
                    icon: "IconJotBee",
                    url: URL(string: "https://apps.apple.com/app/id6761894417")),
    ]

    /// 没有链接的条目只在 Debug 里显示。
    static func visible(_ apps: [PromotedApp], includePlaceholders: Bool) -> [PromotedApp] {
        includePlaceholders ? apps : apps.filter { $0.url != nil }
    }

    static var current: [PromotedApp] {
        #if DEBUG
        visible(all, includePlaceholders: true)
        #else
        visible(all, includePlaceholders: false)
        #endif
    }
}
