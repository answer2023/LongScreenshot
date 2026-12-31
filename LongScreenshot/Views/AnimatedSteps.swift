import SwiftUI

/// 首页顶上的示意手机加分步说明：动画走到哪一步，就点亮哪一步。
struct AnimatedSteps: View {
    /// 一个画面：示意手机的一帧，和它对应的步骤。
    struct Beat {
        let scene: Int
        let frame: Int
        let step: Int
        let seconds: Double
    }

    let beats: [Beat]
    let steps: [String]
    /// 不播动画时停在第几个画面。
    let stillBeat: Int
    let isPlaying: Bool
    var stopsManually = false
    @State private var beat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        Group {
            if typeSize >= .xxLarge {
                VStack(alignment: .leading, spacing: 16) {
                    list
                    phone.frame(maxWidth: .infinity)
                }
            } else {
                HStack(spacing: 16) {
                    phone
                    list
                }
            }
        }
        .task(id: isPlaying && !reduceMotion) {
            beat = stillBeat
            guard isPlaying, !reduceMotion else { return }
            beat = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(beats[beat].seconds))
                if Task.isCancelled { return }
                let next = (beat + 1) % beats.count
                // 回到开头时直接跳，不倒放。
                withAnimation(next == 0 ? nil : .easeInOut(duration: 0.45)) { beat = next }
            }
        }
    }

    private var phone: some View {
        GuidePhone(scene: beats[beat].scene, frame: beats[beat].frame, stopsManually: stopsManually)
            .frame(height: 304)
            .accessibilityHidden(true)
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(Array(steps.enumerated()), id: \.offset) { index, text in
                GuideStepRow(number: index + 1, text: text, isCurrent: !reduceMotion && beats[beat].step == index)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
