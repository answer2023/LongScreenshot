import Observation
import UserNotifications

/// 从通知或实时活动进来、要打开结果预览的请求。
@MainActor
@Observable
final class ResultRouter {
    enum Action { case view, share }

    struct Request: Equatable {
        /// nil 表示当前这次结果。
        let resultID: UUID?
        let action: Action
        let serial: Int
    }

    static let shared = ResultRouter()
    private(set) var request: Request?
    private var serial = 0

    func open(_ resultID: UUID?, action: Action = .view) {
        serial += 1
        request = Request(resultID: resultID, action: action, serial: serial)
    }

    func clear() { request = nil }
}

/// 要在 App 启动完成前设为通知中心的 delegate，冷启动点通知才收得到。
final class NotificationDelegate: NSObject, UNUserNotificationCenterDelegate, Sendable {
    static let shared = NotificationDelegate()

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler:
                                    @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list, .sound])
    }

    // 用回调版本：async 版本在 Swift 6 下可能在非主线程回调系统而崩溃。
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        // 划掉通知不算。
        if response.actionIdentifier != UNNotificationDismissActionIdentifier,
           let text = response.notification.request.content.userInfo[CaptureNotification.resultKey] as? String,
           let id = UUID(uuidString: text) {
            let action: ResultRouter.Action = response.actionIdentifier == CaptureNotification.shareAction ? .share : .view
            Task { @MainActor in ResultRouter.shared.open(id, action: action) }
        }
        completionHandler()
    }
}
