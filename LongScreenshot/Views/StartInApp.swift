import SwiftUI

/// 从 App 里开始之前先看一眼：开始后要自己切到要截的 App。
struct StartInAppSheet: View {
    let idle: Int
    let start: () -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var frame = 0
    @State private var height: CGFloat = 700

    var body: some View {
        let scene = GuideScene(index: GuideScene.switchApp, idle: idle)
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    if reduceMotion {
                        // 步骤写在下面了，这里只放一张静止画面。
                        GuidePhone(scene: scene.index, frame: 2)
                            .frame(height: phoneHeight)
                            .accessibilityHidden(true)
                    } else {
                        GuideAnimation(scene: scene, isPlaying: true, height: phoneHeight, showsCaption: false) { frame = $0 }
                    }
                    Text(verbatim: scene.title)
                        .font(.title2.bold())
                        .multilineTextAlignment(.center)
                        .accessibilityAddTraits(.isHeader)
                    VStack(alignment: .leading, spacing: 14) {
                        GuideStepRow(number: 1, text: "在弹窗里点“共享整个屏幕”", font: .body)
                        GuideStepRow(number: 2, text: "从屏幕底边往上滑，回到主屏幕",
                                     isCurrent: currentStep == 2, font: .body)
                        GuideStepRow(number: 3, text: "打开要截的 App，从开头往下滑",
                                     isCurrent: currentStep == 3, font: .body)
                    }
                    Text(verbatim: GuideScene.switchBackTip)
                        .font(.footnote)
                        .foregroundStyle(Palette.secondary)
                }
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 24)
                .padding(.bottom, 12)
                .frame(maxWidth: .infinity)
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
            .safeAreaInset(edge: .bottom) {
                Button {
                    start()
                    dismiss()
                } label: {
                    Text("知道了，开始")
                        .font(.headline)
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .tint(Palette.button)
                .padding(.horizontal, 24)
                .padding(.vertical, 12)
                .background(Palette.background)
            }
            .background(Palette.background)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
        }
        .tint(Palette.accent)
    }

    /// 屏幕小、字大时手机让位给步骤。
    private var phoneHeight: CGFloat {
        typeSize >= .xxLarge ? 240 : min(max(height * 0.45, 240), 320)
    }

    /// 动画走到第几步。减弱动态效果时不点亮。
    private var currentStep: Int? {
        reduceMotion ? nil : frame < 2 ? 2 : 3
    }
}

/// 采集中首页只显示这一块：告诉用户现在该去哪。
/// 画面正在被录，这里不放动画，免得被当成页面在滚动。
struct CapturingCard: View {
    let controller: ScrollCaptureController
    let idle: Int

    var body: some View {
        if controller.phase == .finishing {
            HStack(spacing: 12) {
                ProgressView()
                Text("正在保存…").font(.headline)
            }
            .padding(.vertical, 8)
        } else {
            VStack(alignment: .leading, spacing: 18) {
                Label {
                    Text("已经开始录了")
                } icon: {
                    Image(systemName: "record.circle")
                }
                .font(.headline)
                .foregroundStyle(Palette.alert)
                .listItemTint(Palette.alert)
                Text("现在切到要截的 App")
                    .font(.title.bold())
                    .accessibilityAddTraits(.isHeader)
                VStack(alignment: .leading, spacing: 16) {
                    GuideStepRow(number: 1, text: "从屏幕底边往上滑，回到主屏幕", font: .body)
                    GuideStepRow(number: 2, text: "打开要截的 App，停在开头", font: .body)
                    GuideStepRow(number: 3, text: idle == ScrollCaptureController.neverStops
                        ? "匀速往下滑，截完回到这里点“停止并保存”"
                        : "匀速往下滑，停住 " + String(idle) + " 秒自动保存", font: .body)
                }
                Label {
                    Text(verbatim: GuideScene.switchBackTip)
                } icon: {
                    Image(systemName: "arrow.right").foregroundStyle(Palette.hint)
                }
                .font(.subheadline)
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Palette.secondaryCard, in: .rect(cornerRadius: 14))
                Button { controller.stop() } label: {
                    Label("停止并保存", systemImage: "stop.fill")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .tint(Palette.accent)
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.vertical, 12)
        }
    }
}

#Preview { StartInAppSheet(idle: 2) {} }
