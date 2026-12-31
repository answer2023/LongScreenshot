import SwiftUI

/// 首页最上面：怎么在要截的页面上直接开始。这是最主要的用法。
struct ControlHero: View {
    let state: ControlInstallChecker.State
    let idle: Int
    let isPlaying: Bool
    /// 打开引导的第几页。
    let showGuide: (Int) -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    /// 画面借用引导的分镜。
    static let beats: [AnimatedSteps.Beat] = [
        .init(scene: 1, frame: 0, step: 0, seconds: 1.9),
        .init(scene: 1, frame: 1, step: 1, seconds: 1.2),
        .init(scene: 1, frame: 3, step: 1, seconds: 1.5),
        .init(scene: 1, frame: 5, step: 2, seconds: 2.0),
        .init(scene: 2, frame: 1, step: 3, seconds: 1.1),
        .init(scene: 2, frame: 2, step: 3, seconds: 1.1),
        .init(scene: 2, frame: 3, step: 3, seconds: 1.5),
        .init(scene: 2, frame: 4, step: 3, seconds: 1.7),
    ]
    /// 不播动画时停在“点控制中心按钮”。
    private static let stillBeat = 2

    static func steps(idle: Int) -> [String] {
        ["先打开要截的 App，停在开头",
         "从右上角下拉控制中心，点“" + AppName.text + "”",
         "点“共享整个屏幕”",
         idle == ScrollCaptureController.neverStops ? "往下滑，截完再点一次按钮保存"
             : "往下滑，停住 " + String(idle) + " 秒自动保存"]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("下拉控制中心，直接开始")
                    .font(.title2.bold())
                    .accessibilityAddTraits(.isHeader)
                Text("在要截的页面上就能点，不用先进这个 App。")
                    .font(.subheadline)
                    .foregroundStyle(Palette.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
            // 按钮到下面的手机留 20。
            if state == .missing { addButton.padding(.bottom, 4) }
            AnimatedSteps(beats: Self.beats, steps: Self.steps(idle: idle), stillBeat: Self.stillBeat,
                          isPlaying: isPlaying, stopsManually: idle == ScrollCaptureController.neverStops)
            if state != .missing { status }
        }
        .padding(.vertical, 8)
    }

    /// 没有按钮就走不通下面的步骤，所以放在最前面。
    private var addButton: some View {
        VStack(spacing: 8) {
            Button { showGuide(0) } label: {
                Group {
                    // 特大字号时省掉图标，把宽度让给字。
                    if typeSize.isAccessibilitySize {
                        Text("先把按钮加进控制中心")
                    } else {
                        Label("先把按钮加进控制中心", systemImage: "plus.circle.fill")
                    }
                }
                .font(.headline)
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .tint(Palette.button)
            .accessibilityHint("查看添加步骤")
            Text("只需做一次")
                .font(.footnote)
                .foregroundStyle(Palette.secondary)
        }
    }

    /// 查不到有没有加（unknown）时只给入口，不下结论。
    private var status: some View {
        ViewThatFits(in: .horizontal) {
            HStack {
                addedLabel
                Spacer()
                demoButton
            }
            VStack(alignment: .leading, spacing: 10) {
                addedLabel
                demoButton
            }
        }
        .font(.subheadline.weight(.semibold))
    }

    @ViewBuilder private var addedLabel: some View {
        if state == .added {
            Label {
                Text("按钮已在控制中心").foregroundStyle(Palette.secondary)
            } icon: {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(Palette.success)
            }
        }
    }

    private var demoButton: some View {
        Button("看演示") { showGuide(state == .added ? 1 : 0) }
            .buttonStyle(.bordered)
            .tint(Palette.accent)
    }
}

/// 带数字圆点的一步。
struct GuideStepRow: View {
    let number: Int
    let text: String
    var isCurrent = false
    var font = Font.subheadline
    @ScaledMetric(relativeTo: .subheadline) private var dot = 24.0

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(verbatim: String(number))
                .font(.footnote.bold())
                .foregroundStyle(isCurrent ? .white : Palette.accent)
                .frame(width: dot, height: dot)
                .background(isCurrent ? Palette.button : Palette.accent.opacity(0.15), in: .circle)
                .animation(.easeInOut(duration: 0.2), value: isCurrent)
            Text(verbatim: text)
                .font(font.weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}

#Preview("还没加") {
    List { ControlHero(state: .missing, idle: 2, isPlaying: true) { _ in } }
}
