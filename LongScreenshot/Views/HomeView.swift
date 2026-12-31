import PhotosUI
import SwiftUI

struct HomeView: View {
    @State private var model = HomeModel()
    @State private var capture = ScrollCaptureController.shared
    @State private var router = ResultRouter.shared
    @Environment(\.scenePhase) private var scenePhase
    @State private var controlChecker = ControlInstallChecker()
    @State private var guide: GuideRequest?
    @State private var isStartingInApp = false
    @State private var startsAfterSheet = false
    @AppStorage(ScrollCaptureController.idleKey) private var idle = ScrollCaptureController.defaultIdle

    var body: some View {
        NavigationStack {
            List {
                Group {
                    if isCapturing {
                        // 只留一件事：告诉用户现在该去哪。
                        Section { CapturingCard(controller: capture, idle: idle) }
                    } else {
                        if ScrollCaptureController.isSupported {
                            ScrollCaptureSection(
                                controller: capture, checker: controlChecker, canOpenResult: !model.isBusy,
                                isPlaying: isHomeVisible && guide == nil && !isStartingInApp,
                                showGuide: { guide = GuideRequest(page: $0) },
                                startInApp: { isStartingInApp = true },
                                openResult: { model.open($0, isAlreadySaved: $1) }
                            )
                            VideoImportSection(controller: capture)
                        } else {
                            // 放在最上面，转完不用往下找。
                            if let result = capture.result {
                                CaptureResultSection(result: result) { model.open($0, isAlreadySaved: result.saved) }
                                    .disabled(model.isBusy)
                            }
                            CaptureProblemsSection(controller: capture)
                            VideoImportSection(controller: capture, isPrimary: true,
                                               isPlaying: isHomeVisible && capture.phase == .idle)
                            StatusBarSection(isDisabled: capture.phase != .idle)
                        }

                        Section {
                            picker("选择截图", icon: "photo.on.rectangle.angled", filter: .screenshots)
                            picker("从全部照片选择", icon: "photo.stack", filter: .images)
                        } header: {
                            Text("用已有截图拼接").foregroundStyle(Palette.secondary)
                        } footer: {
                            Text(verbatim: "相邻两张保留一部分重叠，按从上到下的顺序选 2 到 " + String(HomeModel.maxCount)
                                + " 张。别人发来的截图可能没有“截屏”标记，请从全部照片里选。")
                                .foregroundStyle(Palette.secondary)
                        }

                        // 已选图片后，进度和错误显示在底部栏里。
                        if model.shots.isEmpty {
                            if let message = model.busyMessage {
                                Section { progressRow(message) }
                            }
                            if let message = model.errorMessage {
                                Section { errorRow(message) }
                            }
                        }

                        if !model.shots.isEmpty {
                            Section {
                                ForEach(Array(model.shots.enumerated()), id: \.element.id) { index, shot in
                                    HStack(spacing: 12) {
                                        Image(uiImage: shot.thumbnail)
                                            .resizable()
                                            .scaledToFit()
                                            .frame(height: 96)
                                            .accessibilityHidden(true)
                                        Text(verbatim: "第 " + String(index + 1) + " 张")
                                    }
                                    .accessibilityElement(children: .combine)
                                }
                                .onMove { model.move(from: $0, to: $1) }
                                .onDelete { model.remove(at: $0) }
                            } header: {
                                Text(verbatim: "已选 " + String(model.shots.count) + " 张")
                                    .foregroundStyle(Palette.secondary)
                            } footer: {
                                Text("从上到下排列。点“编辑”可拖动排序，左滑可移除。").foregroundStyle(Palette.secondary)
                            }
                            .disabled(model.isBusy)
                        }

                        if !ScrollCaptureController.isSupported {
                            Section {
                                Label {
                                    Text("iOS 27 及以上还能从控制中心直接滚动截图，不用先录屏。")
                                        .font(.subheadline)
                                } icon: {
                                    Image(systemName: "info.circle").foregroundStyle(Palette.secondary)
                                }
                            }
                        }

                        PromotedAppsSection()
                        PrivacyPolicySection()
                    }
                }
                .listRowBackground(Palette.card)
            }
            .paletteList()
            .contentMargins(.top, 8, for: .scrollContent)
            .navigationTitle(AppName.text)
            .toolbarTitleDisplayMode(.inlineLarge)
            .toolbar {
                if !isCapturing, !model.shots.isEmpty { EditButton().disabled(model.isBusy) }
            }
            .safeAreaInset(edge: .bottom) {
                if !isCapturing, !model.shots.isEmpty { bottomBar }
            }
            .onChange(of: model.selection) { model.selectionChanged() }
            .onChange(of: scenePhase) {
                if scenePhase == .active {
                    capture.refreshPermission()
                    StatusBarHeight.remember()
                }
                if scenePhase == .background { capture.enteredBackground() }
            }
            .onAppear {
                capture.refreshPermission()
                StatusBarHeight.remember()
            }
            .modifier(GuidePresentation(checker: controlChecker, guide: $guide, isIdle: capture.phase == .idle,
                                        isCapturing: isCapturing))
            .onOpenURL { if $0.host() == "result" { router.open(nil) } }
            .onChange(of: router.request, initial: true) { openRequestedResult() }
            // 说明页或引导开着时改从控制中心开始了：收掉，也别再开始一次。
            .onChange(of: capture.phase) {
                if capture.phase != .idle { closeStartSheet() }
                if isCapturing { guide = nil }
            }
            .onChange(of: capture.result?.id) { openRequestedResult() }
            .navigationDestination(isPresented: Binding(
                get: { model.preview != nil },
                set: { if !$0 { model.closePreview() } }
            )) {
                if let preview = model.preview {
                    ResultView(model: preview, onDeleteScreenshots: model.removeDeleted)
                        .id(ObjectIdentifier(preview))
                }
            }
            // 等说明页收起再开始，免得和系统弹窗抢。
            .sheet(isPresented: $isStartingInApp, onDismiss: {
                guard startsAfterSheet else { return }
                startsAfterSheet = false
                Task { await capture.start() }
            }) {
                StartInAppSheet(idle: idle) { startsAfterSheet = true }
            }
            .sheet(isPresented: $model.isJoiningManually) {
                if let analysis = model.unmatched {
                    SeamView(plan: analysis.plan, shots: model.shots.map(\.data),
                             gapSeams: analysis.gapSeams) { model.join($0) }
                }
            }
        }
    }

    /// 首页没被预览页或手动接缝盖住，动画才播。
    private var isHomeVisible: Bool {
        scenePhase == .active && model.preview == nil && !model.isJoiningManually
    }

    private var isCapturing: Bool { capture.phase == .capturing || capture.phase == .finishing }

    private func closeStartSheet() {
        startsAfterSheet = false
        isStartingInApp = false
    }

    private func openRequestedResult() {
        // 还在保存时先留着请求，结果出来再开。
        guard let request = router.request, capture.phase != .finishing else { return }
        router.clear()
        closeStartSheet()
        guard let result = capture.result, request.resultID == nil || request.resultID == result.id,
              let segment = result.segments.first else { return }
        model.openFromOutside(segment, isAlreadySaved: result.saved, sharing: request.action == .share)
    }

    private var bottomBar: some View {
        VStack(spacing: 8) {
            if let message = model.errorMessage {
                errorRow(message).font(.footnote)
                if model.unmatched != nil, !model.isBusy {
                    Button("手动接") { model.isJoiningManually = true }
                        .buttonStyle(.bordered)
                        .accessibilityHint("手动选择接缝位置")
                }
            }
            if let message = model.busyMessage {
                progressRow(message)
            } else {
                Button {
                    model.stitch()
                } label: {
                    Label("开始拼接", systemImage: "rectangle.stack")
                        .font(.headline)
                        // 不可点时底是灰的，不能再压白字。
                        .foregroundStyle(model.shots.count < 2 ? Palette.secondary : .white)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .tint(Palette.button)
                .disabled(model.shots.count < 2)
                if model.shots.count < 2 {
                    Text("至少需要 2 张。").font(.footnote).foregroundStyle(Palette.secondary)
                }
            }
        }
        .padding()
        .frame(maxWidth: .infinity)
        .barBackground()
    }

    private func progressRow(_ message: String) -> some View {
        HStack(spacing: 12) {
            ProgressView()
            Text(verbatim: message)
            Spacer()
            Button("取消", role: .cancel) { model.cancel() }
                .buttonStyle(.borderless)
        }
    }

    private func errorRow(_ message: String) -> some View {
        Label {
            Text(verbatim: message)
        } icon: {
            Image(systemName: "exclamationmark.triangle").foregroundStyle(Palette.alert)
        }
        .accessibilityLabel("出错了：" + message)
    }

    private func picker(_ title: String, icon: String, filter: PHPickerFilter) -> some View {
        PhotosPicker(selection: $model.selection,
                     maxSelectionCount: HomeModel.maxCount,
                     selectionBehavior: .ordered,
                     matching: filter,
                     preferredItemEncoding: .current,
                     photoLibrary: .shared()) {
            RowLabel(title: title, icon: icon)
        }
        .disabled(model.isBusy)
    }
}

/// 列表里可点的行：字用正文色，只有图标是蓝的；不可点时一起变淡。
struct RowLabel: View {
    let title: String
    let icon: String
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Label {
            Text(verbatim: title).foregroundStyle(isEnabled ? Color.primary : Palette.secondary)
        } icon: {
            Image(systemName: icon).foregroundStyle(isEnabled ? Palette.accent : Palette.secondary)
        }
    }
}

extension View {
    /// 列表的页面底色。行底色另用 listRowBackground。
    func paletteList() -> some View {
        scrollContentBackground(.hidden).background(Palette.background)
    }

    /// 页面和导航栏同色。
    func pageBackground() -> some View {
        background(Palette.background)
            .toolbarBackground(Palette.background, for: .navigationBar)
            .toolbarBackgroundVisibility(.visible, for: .navigationBar)
    }

    /// 底部操作区：卡片色加顶上一条分隔线。
    func barBackground() -> some View {
        background(Palette.card)
            .overlay(alignment: .top) { Palette.separator.frame(height: 0.5) }
    }
}

/// 审核指南 5.1.1 要求 App 里也能找到隐私政策。交给系统浏览器打开，App 自己不联网。
private struct PrivacyPolicySection: View {
    private static let url = URL(string: "https://jotbee.app/longshot-privacy.html")

    var body: some View {
        if let url = Self.url {
            Section {
                Link(destination: url) {
                    RowLabel(title: "隐私政策", icon: "hand.raised")
                }
                .accessibilityHint("会离开本 App，打开网页")
            }
        }
    }
}
