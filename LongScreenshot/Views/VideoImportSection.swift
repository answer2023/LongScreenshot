import PhotosUI
import SwiftUI

/// 录屏转长图。用不了滚动截图的老系统上，它是首页的主要用法，放在最上面并带步骤。
struct VideoImportSection: View {
    let controller: ScrollCaptureController
    var isPrimary = false
    var isPlaying = false
    @State private var selection: PhotosPickerItem?

    var body: some View {
        Section {
            if isPrimary { hero }
            if case .video(let step) = controller.phase {
                progress(step)
            } else {
                if isPrimary {
                    primaryPicker
                } else {
                    picker("选择录屏", icon: "play.rectangle", filter: .screenRecordings)
                }
                picker("从全部视频选择", icon: "film.stack", filter: .videos)
            }
            if let message = controller.videoError {
                Label {
                    Text(verbatim: message)
                } icon: {
                    Image(systemName: "exclamationmark.triangle").foregroundStyle(Palette.alert)
                }
                .accessibilityLabel("出错了：" + message)
            }
        } header: {
            if !isPrimary { Text("录屏转长图").foregroundStyle(Palette.secondary) }
        } footer: {
            Text(verbatim: isPrimary
                ? "控制中心里没有“录制”按钮？点左上角的“+”，再点“添加控制”加进去。处理时请保持 App 在前台，画面不会上传。"
                : "用系统录屏录下从上往下滑的过程，再在这里选那段视频。处理时请保持 App 在前台。")
                .foregroundStyle(Palette.secondary)
        }
        .onChange(of: selection) {
            guard let item = selection else { return }
            // 清掉选择，下次还能再选同一段。
            selection = nil
            controller.importVideo { try await item.loadTransferable(type: PickedVideo.self)?.url }
        }
    }

    static let beats: [AnimatedSteps.Beat] = [
        .init(scene: GuideScene.record, frame: 0, step: 0, seconds: 1.3),
        .init(scene: GuideScene.record, frame: 1, step: 0, seconds: 1.7),
        .init(scene: GuideScene.record, frame: 2, step: 1, seconds: 1.0),
        .init(scene: GuideScene.record, frame: 3, step: 1, seconds: 1.5),
        .init(scene: GuideScene.record, frame: 4, step: 2, seconds: 1.8),
        .init(scene: GuideScene.record, frame: 5, step: 3, seconds: 2.2),
    ]
    static let steps = ["从右上角下拉控制中心，点圆形的“录制”按钮",
                        "打开要截的页面，从开头匀速往下滑",
                        "点屏幕顶部的红色标志，停止录制",
                        "回到这里，选刚录的视频"]

    private var hero: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("录一段屏，变成长图")
                    .font(.title2.bold())
                    .accessibilityAddTraits(.isHeader)
                Text("边录边往下滑，录完在这里选一下就接好。")
                    .font(.subheadline)
                    .foregroundStyle(Palette.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
            AnimatedSteps(beats: Self.beats, steps: Self.steps, stillBeat: 1, isPlaying: isPlaying)
        }
        .padding(.vertical, 8)
        .listRowSeparator(.hidden)
    }

    private var primaryPicker: some View {
        PhotosPicker(selection: $selection, matching: .screenRecordings, preferredItemEncoding: .current) {
            Label("选择录屏", systemImage: "play.rectangle")
                .font(.headline)
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        .tint(Palette.button)
        .padding(.bottom, 4)
        .listRowSeparator(.hidden)
    }

    private func picker(_ title: String, icon: String, filter: PHPickerFilter) -> some View {
        PhotosPicker(selection: $selection, matching: filter, preferredItemEncoding: .current) {
            RowLabel(title: title, icon: icon)
        }
        .disabled(controller.phase != .idle)
    }

    @ViewBuilder private func progress(_ step: ScrollCaptureController.VideoStep) -> some View {
        switch step {
        case .reading:
            HStack(spacing: 12) {
                ProgressView()
                Text("正在读取视频…")
                Spacer()
                cancelButton
            }
        case .converting(let fraction):
            VStack(alignment: .leading) {
                ProgressView(value: fraction) {
                    Text(verbatim: "正在生成长图 " + String(Int(fraction * 100)) + "%")
                }
                cancelButton
            }
        case .saving:
            HStack(spacing: 12) {
                ProgressView()
                Text("正在保存…")
            }
        }
    }

    private var cancelButton: some View {
        Button("取消", role: .cancel) { controller.cancelVideo() }
            .buttonStyle(.borderless)
    }
}
