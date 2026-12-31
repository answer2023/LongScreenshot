import SwiftUI
import WidgetKit

@available(iOS 27.0, *)
struct ScrollCaptureControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        // kind 和 App 里的 ControlInstallChecker.kind 一致。
        StaticControlConfiguration(kind: "com.clearsky.longscreenshot.scroll") {
            ControlWidgetButton(action: ToggleScrollCaptureIntent()) {
                Label(AppName.text, systemImage: "arrow.up.and.down.text.horizontal")
                    .controlWidgetActionHint("开始长截图")
            }
        }
        // 带上“长截图”，添加控制时搜功能名也能找到。
        .displayName(LocalizedStringResource(stringLiteral: AppName.text + " 长截图"))
        .description("点“共享整个屏幕”开始，再点一次停止")
    }
}

@main
struct LongScreenshotControlsBundle: WidgetBundle {
    var body: some Widget {
        if #available(iOS 27.0, *) {
            ScrollCaptureControl()
            ScrollCaptureActivityWidget()
        }
    }
}
