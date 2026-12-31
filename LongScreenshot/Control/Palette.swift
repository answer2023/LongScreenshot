import SwiftUI
import UIKit

/// 全 App 的配色，和 App 图标同一套。蓝色能点，橙色指路，红色只表示录制和出错。
/// 同时编进主 App 和控件扩展。主色和 Assets 里的 AccentColor 一致。
enum Palette {
    static let background = pair(0xF4ECD8, 0x0D1326)
    static let card = pair(0xFFFAEF, 0x18203A)
    /// 看图区的衬底、弱一级的块。
    static let secondaryCard = pair(0xEAE0C8, 0x232C4A)
    static let separator = pair(0xE3D7BC, 0x34405F)

    /// 可点的文字和图标。
    static let accent = pair(0x002FA7, 0x9DB4FF)
    /// 主按钮和开关的底，上面压白字。深色下主色太浅，不能直接当按钮底。
    static let button = pair(0x002FA7, 0x3A5FE0)
    static let selection = pair(0xD3DBF3, 0x2C3D78)
    static let onSelection = pair(0x002FA7, 0xD6E0FF)
    /// 次要文字。
    static let secondary = pair(0x5B6275, 0xA6AEC4)

    static let success = pair(0x1E7440, 0x5CCB87)
    static let warning = pair(0x8F4E00, 0xFFB454)
    /// 出错和录制中。
    static let alert = pair(0xB22712, 0xFF7A6E)
    /// 手指、高亮环、切线。只做图形，不写字。
    static let hint = pair(0xD9783A, 0xF0965A)

    // 引导示意图里的固定颜色，不随深浅色变。
    static let ink = rgb(0x14213D)
    static let paper = rgb(0xF4ECD8)
    static let blue = rgb(0x002FA7)
    static let softBlue = rgb(0xB4C3EA)
    /// 控制中心、主屏幕的底色，比 paper 深一档，白按钮在上面才看得清。
    static let sand = rgb(0xE5D4B6)
    /// 弹窗后面的蒙层，压暗时保持暖色。
    static let shade = rgb(0x492D22)
    static let orange = rgb(0xD9783A)
    /// 示意图手机外框在深色下的底，和卡片分得开。
    static let phoneFrameDark = rgb(0x3A3F5C)

    // 灵动岛底永远是黑的，固定用深色那一档。
    static let islandAccent = rgb(0x9DB4FF)
    /// 截图时也靠这个颜色认出展开的灵动岛。
    nonisolated static let islandButtonHex = 0x3A5FE0
    static let islandButton = rgb(islandButtonHex)
    static let islandWarning = rgb(0xFFB454)

    private static func rgb(_ hex: Int) -> Color { Color(uiColor: uiColor(hex)) }

    private static func pair(_ light: Int, _ dark: Int) -> Color {
        Color(uiColor: UIColor { uiColor($0.userInterfaceStyle == .dark ? dark : light) })
    }

    nonisolated private static func uiColor(_ hex: Int) -> UIColor {
        UIColor(red: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}
