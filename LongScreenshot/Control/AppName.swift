import Foundation

/// App 的名字，只在 project.yml 的 APP_DISPLAY_NAME 里改。主 App 和控件扩展共用。
/// “长截图”在别处指功能和生成的图，不是 App 名，改名时不用动。
enum AppName {
    static let text = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "长截图"
}
