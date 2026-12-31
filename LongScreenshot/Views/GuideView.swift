import SwiftUI

/// 引导的翻页状态。
struct GuideFlow: Equatable {
    static let pageCount = 3
    var page: Int
    /// 只自动翻一次，免得翻回第 1 步又被推走。
    private(set) var didAutoAdvance = false

    init(page: Int = 0) {
        self.page = min(max(page, 0), Self.pageCount - 1)
    }

    var isLast: Bool { page == Self.pageCount - 1 }

    mutating func next() { page = min(page + 1, Self.pageCount - 1) }

    /// 停在第 1 步时发现按钮已经加好。
    mutating func controlAdded() {
        guard page == 0, !didAutoAdvance else { return }
        didAutoAdvance = true
        page = 1
    }

    /// 首次打开才自动弹；正在截图或转换时不打扰。
    static func shouldAutoPresent(seen: Bool, isAvailable: Bool, isIdle: Bool) -> Bool {
        !seen && isAvailable && isIdle
    }
}

struct GuideRequest: Identifiable {
    let page: Int
    var id: Int { page }
}

/// 首页上和引导有关的部分：“怎么用”入口、首次自动弹出、回到前台重查控件。
struct GuidePresentation: ViewModifier {
    let checker: ControlInstallChecker
    @Binding var guide: GuideRequest?
    let isIdle: Bool
    /// 采集中首页只留一件事，入口也收起来。
    let isCapturing: Bool
    @State private var router = ResultRouter.shared
    @AppStorage(GuideView.seenKey) private var seen = false
    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        content
            .toolbar {
                if ControlInstallChecker.isAvailable, !isCapturing {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("怎么用") { guide = GuideRequest(page: 0) }
                            .disabled(!isIdle)
                    }
                }
            }
            .task { await checker.refresh() }
            .onChange(of: scenePhase) {
                if scenePhase == .active { Task { await checker.refresh() } }
            }
            .onAppear {
                if GuideFlow.shouldAutoPresent(seen: seen, isAvailable: ControlInstallChecker.isAvailable,
                                               isIdle: isIdle && router.request == nil) {
                    guide = GuideRequest(page: 0)
                }
            }
            // 从通知或实时活动进来时，引导让路。
            .onChange(of: router.request) {
                if router.request != nil { guide = nil }
            }
            .fullScreenCover(item: $guide, onDismiss: { seen = true }) { request in
                GuideView(checker: checker, page: request.page)
            }
    }
}

/// 全屏三步引导。
struct GuideView: View {
    static let seenKey = "guideSeen"

    let checker: ControlInstallChecker
    @State private var flow: GuideFlow
    @AppStorage(ScrollCaptureController.idleKey) private var idle = ScrollCaptureController.defaultIdle
    @Environment(\.dismiss) private var dismiss

    init(checker: ControlInstallChecker, page: Int = 0) {
        self.checker = checker
        _flow = State(initialValue: GuideFlow(page: page))
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Spacer()
                Button("跳过") { dismiss() }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 10)
            }
            // 按钮和分镜小字封顶，把大字号的空间留给正文。
            .dynamicTypeSize(...DynamicTypeSize.accessibility2)
            TabView(selection: $flow.page) {
                ForEach(0..<GuideFlow.pageCount, id: \.self) { index in
                    GuidePage(scene: GuideScene(index: index, idle: idle),
                              isCurrent: flow.page == index,
                              isAdded: index == 0 && checker.state == .added)
                        .tag(index)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            footer
                .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        }
        .background(Palette.background)
        .tint(Palette.accent)
        .task { await checker.refresh() }
        .onChange(of: checker.state) { autoAdvance() }
    }

    private var footer: some View {
        VStack(spacing: 12) {
            HStack(spacing: 8) {
                ForEach(0..<GuideFlow.pageCount, id: \.self) { index in
                    Capsule()
                        .fill(index == flow.page ? Palette.accent : Palette.secondary.opacity(0.35))
                        .frame(width: index == flow.page ? 22 : 8, height: 8)
                }
            }
            .accessibilityElement()
            .accessibilityLabel("第 " + String(flow.page + 1) + " 步，共 " + String(GuideFlow.pageCount) + " 步")
            Button {
                if flow.isLast { dismiss() } else { withAnimation { flow.next() } }
            } label: {
                Text(verbatim: flow.isLast ? "开始使用" : "下一步")
                    .font(.headline)
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .tint(Palette.button)
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 12)
    }

    private func autoAdvance() {
        guard checker.state == .added, flow.page == 0 else { return }
        Task {
            // 先让用户看到“已添加”。
            try? await Task.sleep(for: .seconds(1.5))
            withAnimation { flow.controlAdded() }
        }
    }
}

/// 单步：动画（减弱动态效果时是静态分步图）、标题、说明。
private struct GuidePage: View {
    let scene: GuideScene
    let isCurrent: Bool
    let isAdded: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    /// 标题、字幕、说明和间距要占的高度。
    @ScaledMetric(relativeTo: .body) private var textHeight: CGFloat = 200

    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(spacing: 14) {
                    reservingTwoLines(.title2.bold()) {
                        Text(verbatim: scene.title)
                            .font(.title2.bold())
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(scene.title)
                    .accessibilityAddTraits(.isHeader)
                    if reduceMotion {
                        GuideStillSteps(scene: scene)
                    } else {
                        GuideAnimation(scene: scene, isPlaying: isCurrent,
                                       height: phoneHeight(in: geometry.size.height))
                    }
                    if isAdded {
                        Label("已添加", systemImage: "checkmark.circle.fill")
                            .font(.headline)
                            .foregroundStyle(Palette.success)
                    }
                    reservingTwoLines(.subheadline) {
                        Text(verbatim: scene.detail)
                            .font(.subheadline)
                            .foregroundStyle(Palette.secondary)
                    }
                    // 动画不念，操作顺序跟着说明一起念。
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(scene.spokenDetail)
                }
                .padding(.horizontal, 24)
                .padding(.bottom, 8)
                .frame(maxWidth: .infinity, minHeight: geometry.size.height, alignment: .top)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    /// 屏幕小、字大时手机让位，说明文字尽量留在首屏。
    private func phoneHeight(in height: CGFloat) -> CGFloat {
        if typeSize.isAccessibilitySize { return height * 0.45 }
        return min(height * 0.68, height - textHeight - (isAdded ? 36 : 0))
    }

    /// 至少占两行高，翻页时手机不跳；更长时照常换行。
    private func reservingTwoLines(_ font: Font, @ViewBuilder content: () -> some View) -> some View {
        ZStack(alignment: .top) {
            Text(verbatim: "占\n占").font(font).hidden()
            content()
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
    }
}

#Preview("第 1 步") { GuideView(checker: ControlInstallChecker(isSupported: true) { [] }) }
#Preview("第 2 步") { GuideView(checker: ControlInstallChecker(isSupported: true) { [] }, page: 1) }
#Preview("第 3 步") { GuideView(checker: ControlInstallChecker(isSupported: true) { [] }, page: 2) }
