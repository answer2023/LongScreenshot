import SwiftUI
import UserNotifications

@main
struct LongScreenshotApp: App {
    init() {
        ExportStore.removeAll()
        VideoStore.removeAll()
        UNUserNotificationCenter.current().delegate = NotificationDelegate.shared
        CaptureNotification.registerActions()
        // 上次进程留下的实时活动立即撤掉。
        CaptureActivity.shared.endAll()
    }

    var body: some Scene {
        WindowGroup {
            HomeView()
        }
    }
}
