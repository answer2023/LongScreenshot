import UIKit

/// 画面顶部状态栏（时间、电量、灵动岛）占多少行。长图开头默认去掉它，保留下面的标题栏。
nonisolated enum StatusBarHeight {
    /// [状态栏占屏高的比例, 屏幕高宽比]。合成一个值存，后台读的时候不会只读到一半。
    static let key = "statusBarShape"
    /// 用户选了在长图最上面留一次状态栏，默认不留。
    static let keepsKey = "keepsStatusBar"
    static var isKept: Bool { UserDefaults.standard.bool(forKey: keepsKey) }

    /// App 在前台时记下这台手机的实际比例：从控制中心启动时没有窗口可问。
    @MainActor static func remember() {
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            guard scene.activationState == .foregroundActive, let window = scene.keyWindow else { continue }
            let size = window.bounds.size, top = window.safeAreaInsets.top
            guard size.height > size.width, size.width > 0, top > 0 else { continue }
            UserDefaults.standard.set([Double(top / size.height), Double(size.height / size.width)], forKey: key)
            return
        }
    }

    static func rows(width: Int, height: Int, defaults: UserDefaults = .standard) -> Int {
        guard width > 0, height > 0 else { return 0 }
        let aspect = Double(height) / Double(width)
        // 录屏可能来自别的手机，长宽比对不上就按机型大类估计。
        if let shape = defaults.array(forKey: key) as? [Double], shape.count == 2,
           shape[0] > 0, shape[0] < 0.12, abs(aspect - shape[1]) < 0.01 {
            return Int((shape[0] * Double(height)).rounded())
        }
        return Int(((aspect > 2 ? 0.07 : 0.03) * Double(height)).rounded())
    }
}
