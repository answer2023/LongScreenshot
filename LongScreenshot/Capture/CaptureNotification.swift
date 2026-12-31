import ImageIO
import UniformTypeIdentifiers
import UserNotifications

/// 完成通知：内容和缩略图。
enum CaptureNotification {
    static let resultKey = "resultID"
    static let category = "result"
    static let editAction = "edit"
    static let shareAction = "share"

    /// 有长图的通知带“编辑”“分享”两个按钮。启动时登记一次。
    static func registerActions() {
        let edit = UNNotificationAction(identifier: editAction, title: "编辑", options: .foreground,
                                        icon: UNNotificationActionIcon(systemImageName: "crop"))
        let share = UNNotificationAction(identifier: shareAction, title: "分享", options: .foreground,
                                         icon: UNNotificationActionIcon(systemImageName: "square.and.arrow.up"))
        UNUserNotificationCenter.current().setNotificationCategories([
            UNNotificationCategory(identifier: category, actions: [edit, share], intentIdentifiers: []),
        ])
    }

    static func content(message: String, saved: Bool, resultID: UUID?,
                        thumbnail: URL?) -> UNMutableNotificationContent {
        let content = UNMutableNotificationContent()
        content.title = saved ? "长截图已保存" : AppName.text
        content.body = message
        content.sound = .default
        if let resultID {
            content.userInfo = [resultKey: resultID.uuidString]
            content.categoryIdentifier = category
        }
        // 带不上图就不带。
        if let thumbnail, FileManager.default.fileExists(atPath: thumbnail.path),
           let attachment = try? UNNotificationAttachment(identifier: "thumbnail", url: thumbnail) {
            content.attachments = [attachment]
        }
        return content
    }

    /// 长图顶部约一屏的小图，写到临时文件。系统接手附件时会把文件移走。
    @concurrent
    static func makeThumbnail(_ segment: CaptureSegment) async -> URL? {
        let longSide = min(8000, max(360, 360 * segment.height / max(segment.width, 1)))
        guard let source = CGImageSourceCreateWithURL(segment.url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceThumbnailMaxPixelSize: longSide,
                  kCGImageSourceShouldCache: false,
              ] as CFDictionary),
              let top = image.cropping(to: CGRect(x: 0, y: 0, width: image.width,
                                                  height: min(image.height, image.width * 13 / 6)))
        else { return nil }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("notification-" + UUID().uuidString + ".jpg")
        guard let destination = CGImageDestinationCreateWithURL(
            url as CFURL, UTType.jpeg.identifier as CFString, 1, nil
        ) else { return nil }
        CGImageDestinationAddImage(destination, top, nil)
        if CGImageDestinationFinalize(destination) { return url }
        try? FileManager.default.removeItem(at: url)
        return nil
    }
}
