import SwiftUI

/// 首页的滚动截图（iOS 27 起）：控制中心用法、从 App 里开始、截完之后的设置。
struct ScrollCaptureSection: View {
    let controller: ScrollCaptureController
    let checker: ControlInstallChecker
    let canOpenResult: Bool
    let isPlaying: Bool
    let showGuide: (Int) -> Void
    let startInApp: () -> Void
    let openResult: (CaptureSegment, Bool) -> Void
    @AppStorage(ScrollCaptureController.idleKey) private var idle = ScrollCaptureController.defaultIdle
    @AppStorage(ScrollCaptureController.openKey) private var opensAfterCapture = true

    @ViewBuilder var body: some View {
        Section {
            ControlHero(state: checker.state, idle: idle, isPlaying: isPlaying, showGuide: showGuide)
        } footer: {
            Text("画面只在本机处理，不会上传。").foregroundStyle(Palette.secondary)
        }
        CaptureProblemsSection(controller: controller)
        if let result = controller.result {
            CaptureResultSection(result: result) { openResult($0, result.saved) }
                .disabled(!canOpenResult)
        }
        Section {
            if controller.phase == .choosing {
                Button("取消", role: .cancel) { controller.stop() }
            } else {
                Button(action: startInApp) {
                    RowLabel(title: "从 App 里开始", icon: "arrow.up.and.down.text.horizontal")
                        .font(.subheadline)
                }
                .disabled(controller.phase != .idle)
            }
        } footer: {
            Text("不方便用控制中心时再用，开始后要自己切到要截的 App。").foregroundStyle(Palette.secondary)
        }
        Section {
            Picker("自动停止", selection: $idle) {
                ForEach(ScrollCaptureController.idleChoices, id: \.self) { seconds in
                    Text(verbatim: seconds == ScrollCaptureController.neverStops ? "不自动停"
                        : "停住 " + String(seconds) + " 秒").tag(seconds)
                }
            }
            .disabled(controller.phase != .idle)
            Toggle("截完自动打开编辑", isOn: $opensAfterCapture)
                .tint(Palette.button)
        } header: {
            Text("截完之后").foregroundStyle(Palette.secondary)
        } footer: {
            if idle == ScrollCaptureController.neverStops {
                Text("截完下拉控制中心再点一次按钮，就停止并保存。停住 10 分钟没动会自动收尾。")
                    .foregroundStyle(Palette.secondary)
            }
        }
        StatusBarSection(isDisabled: controller.phase != .idle)
    }
}

/// 长图最上面要不要状态栏。滚动截图和录屏转长图都按它来。
struct StatusBarSection: View {
    let isDisabled: Bool
    @AppStorage(StatusBarHeight.keepsKey) private var keepsStatusBar = false

    var body: some View {
        Section {
            Toggle("保留顶部状态栏", isOn: $keepsStatusBar)
                .tint(Palette.button)
                .disabled(isDisabled)
        } footer: {
            Text("打开后，长图最上面会有一次时间、电量和灵动岛。录屏时灵动岛里可能带录制标记或进度。")
                .foregroundStyle(Palette.secondary)
        }
    }
}

/// 没有相册权限，或没能开始。没问题时什么都不显示。
struct CaptureProblemsSection: View {
    let controller: ScrollCaptureController
    @Environment(\.openURL) private var openURL

    var body: some View {
        if controller.photoDenied || controller.errorMessage != nil {
            Section {
                if controller.photoDenied {
                    Text("没有“添加照片”权限，长截图无法保存到相册。")
                        .foregroundStyle(Palette.alert)
                    Button("打开设置") {
                        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                    }
                }
                if let message = controller.errorMessage {
                    Text(verbatim: message).foregroundStyle(Palette.alert)
                }
            }
        }
    }
}

/// 滚动截图和录屏共用的“这次的结果”，点一张进预览页。
struct CaptureResultSection: View {
    let result: ScrollCaptureResult
    let open: (CaptureSegment) -> Void

    var body: some View {
        Section {
            Label {
                Text(verbatim: result.message)
            } icon: {
                Image(systemName: result.saved ? "checkmark.circle" : "exclamationmark.triangle")
                    .foregroundStyle(result.saved ? Palette.success : Palette.alert)
            }
            ForEach(Array(result.segments.enumerated()), id: \.offset) { index, segment in
                Button { open(segment) } label: {
                    HStack(spacing: 12) {
                        Group {
                            if let image = result.thumbnails[index] {
                                Image(uiImage: image)
                                    .resizable()
                                    .scaledToFill()
                            } else {
                                Image(systemName: "photo")
                                    .foregroundStyle(Palette.secondary)
                            }
                        }
                        .frame(width: 72, height: 160, alignment: .top)
                        .clipShape(.rect(cornerRadius: 6))
                        .accessibilityHidden(true)
                        VStack(alignment: .leading) {
                            Text(verbatim: "第 " + String(index + 1) + " 张")
                            Text(verbatim: String(segment.width) + " × " + String(segment.height) + " 像素")
                                .font(.footnote)
                                .foregroundStyle(Palette.secondary)
                        }
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.footnote)
                            .foregroundStyle(.tertiary)
                            .accessibilityHidden(true)
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityElement(children: .combine)
                .accessibilityHint("查看、裁剪、保存和分享")
            }
            if !result.segments.isEmpty {
                ShareLink(items: result.segments.map(\.url)) {
                    RowLabel(title: "分享", icon: "square.and.arrow.up")
                }
            }
        } header: {
            Text("这次的结果").foregroundStyle(Palette.secondary)
        }
    }
}
