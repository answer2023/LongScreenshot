import SwiftUI

/// 一步引导的文字和动画分镜。
struct GuideScene {
    struct Frame {
        /// 动画下面的小字。
        let caption: String
        let seconds: Double
        /// 减弱动态效果时是否单独画出来。
        var isKey = false
    }

    /// 不在三步引导里：从 App 里开始后怎么切过去。
    static let switchApp = 3
    /// 老系统首页：先录屏再选视频。只有画面，文字写在旁边。
    static let record = 4
    static let switchBackTip = "刚从那个 App 过来？沿屏幕底边向右滑，直接回去。"

    let index: Int
    let title: String
    let detail: String
    let frames: [Frame]
    /// 不自动停，画面里要画出再点一次按钮。
    let stopsManually: Bool

    /// VoiceOver 念的整步说明。
    var spoken: String { title + "。" + spokenDetail }

    /// 说明加操作顺序。
    var spokenDetail: String {
        var steps: [String] = []
        for frame in frames where steps.last != frame.caption { steps.append(frame.caption) }
        return detail + "。操作顺序：" + steps.joined(separator: "；")
    }

    init(index: Int, idle: Int) {
        self.index = index
        stopsManually = idle == ScrollCaptureController.neverStops
        switch index {
        case 0:
            title = "加进控制中心"
            detail = "只需做一次。系统不允许 App 替你添加。"
            frames = [
                Frame(caption: "从屏幕右上角向下轻扫", seconds: 1.1),
                Frame(caption: "从屏幕右上角向下轻扫", seconds: 0.9, isKey: true),
                Frame(caption: "轻点“+”（添加）按钮", seconds: 1.5, isKey: true),
                Frame(caption: "轻点底部的“添加控制”", seconds: 1.5, isKey: true),
                Frame(caption: "找到“" + AppName.text + "”，轻点加入", seconds: 1.8, isKey: true),
                Frame(caption: "加好了", seconds: 1.6),
            ]
        case 1:
            title = "先打开要截的 App，再点按钮"
            detail = "不用先进这个 App。系统弹窗每次都要点一下，第一次还会请求相册和通知权限。"
            frames = [
                Frame(caption: "先打开要截的 App，停在开头", seconds: 1.8, isKey: true),
                Frame(caption: "从屏幕右上角下拉控制中心", seconds: 1.3, isKey: true),
                Frame(caption: "在控制中心轻点“" + AppName.text + "”", seconds: 0.9),
                Frame(caption: "在控制中心轻点“" + AppName.text + "”", seconds: 1.0, isKey: true),
                Frame(caption: "弹出“屏幕共享”", seconds: 1.2),
                Frame(caption: "轻点“共享整个屏幕”，点它就开始", seconds: 2.4, isKey: true),
                Frame(caption: "已经开始，回到页面往下滑", seconds: 1.4),
            ]
        case Self.switchApp:
            title = "开始后，切到要截的 App"
            detail = "先在弹窗里点“共享整个屏幕”。" + Self.switchBackTip
            frames = [
                Frame(caption: "从屏幕底边往上滑，回到主屏幕", seconds: 1.3),
                Frame(caption: "从屏幕底边往上滑，回到主屏幕", seconds: 1.0, isKey: true),
                Frame(caption: "打开要截的 App", seconds: 1.8, isKey: true),
                Frame(caption: "从开头匀速往下滑", seconds: 1.0),
                Frame(caption: "从开头匀速往下滑", seconds: 1.5, isKey: true),
            ]
        default:
            title = stopsManually ? "往下滑，截完再点一次按钮" : "往下滑，停住就自动保存"
            detail = "从开头匀速往下滑。"
                + (stopsManually ? "截完下拉控制中心再点一次按钮，长图存进相册"
                    : "停住 " + String(idle) + " 秒自动保存到相册")
                + "，然后打开编辑；没有自动打开时，点通知查看。"
            frames = [
                Frame(caption: "从开头匀速往下滑", seconds: 0.8),
                Frame(caption: "从开头匀速往下滑", seconds: 1.1, isKey: true),
                Frame(caption: "从开头匀速往下滑", seconds: 1.1),
                Frame(caption: stopsManually ? "下拉控制中心，再点一次" : "停住 " + String(idle) + " 秒", seconds: 1.8, isKey: true),
                Frame(caption: "已保存", seconds: 1.3, isKey: true),
                Frame(caption: "打开编辑，裁掉不要的部分", seconds: 2.0),
            ]
        }
    }
}

/// 循环播放一步的分镜。
struct GuideAnimation: View {
    let scene: GuideScene
    let isPlaying: Bool
    let height: CGFloat
    var showsCaption = true
    /// 画面换了时告诉外面，好点亮对应的步骤。
    var onFrame: ((Int) -> Void)?
    @State private var frame = 0

    var body: some View {
        VStack(spacing: 10) {
            GuidePhone(scene: scene.index, frame: frame, stopsManually: scene.stopsManually)
                .frame(height: min(max(height, 220), 440))
                .accessibilityHidden(true)
            if showsCaption {
                ZStack {
                    // 按最长的一句占位，换字时下面不跳动。相邻几帧同一句话只放一份。
                    ForEach(captions, id: \.self) { caption in
                        let isShown = caption == scene.frames[frame].caption
                        Text(verbatim: caption)
                            .opacity(isShown ? 1 : 0)
                            // 旧的立即消失、新的淡入，两句不叠在一起。
                            .animation(isShown ? .easeIn(duration: 0.2) : nil, value: isShown)
                    }
                }
                .font(.headline)
                .foregroundStyle(Palette.accent)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .dynamicTypeSize(...DynamicTypeSize.accessibility2)
                .accessibilityHidden(true)
            }
        }
        .task(id: isPlaying) {
            frame = 0
            guard isPlaying else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(scene.frames[frame].seconds))
                if Task.isCancelled { return }
                let next = (frame + 1) % scene.frames.count
                // 回到开头时直接跳，不倒放。
                withAnimation(next == 0 ? nil : .easeInOut(duration: 0.45)) { frame = next }
            }
        }
        .onChange(of: frame) { onFrame?(frame) }
    }

    private var captions: [String] {
        scene.frames.map(\.caption).reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
    }
}

/// 减弱动态效果：关键画面排成分步图。
struct GuideStillSteps: View {
    let scene: GuideScene
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let keys = scene.frames.indices.filter { scene.frames[$0].isKey }
        let columns = Array(repeating: GridItem(.flexible(), spacing: 12, alignment: .top),
                            count: typeSize.isAccessibilitySize ? 1 : 2)
        LazyVGrid(columns: columns, spacing: 16) {
            ForEach(Array(keys.enumerated()), id: \.element) { number, index in
                VStack(spacing: 6) {
                    GuidePhone(scene: scene.index, frame: index, stopsManually: scene.stopsManually)
                        .frame(height: 220)
                    Text(verbatim: String(number + 1) + ". " + scene.frames[index].caption)
                        .font(.footnote.weight(.semibold))
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .accessibilityHidden(true)
    }
}
