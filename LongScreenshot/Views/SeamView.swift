import SwiftUI

/// 调接缝：上半屏是上一张、结尾停在分界线上，下半屏是下一张、开头停在分界线上。
struct SeamView: View {
    private struct Pair {
        let seam: Int
        let upper: CGImage
        let lower: CGImage
    }

    let shots: [Data]
    /// 没对上的接缝。
    let gapSeams: [Int]
    /// 完成后会清掉已有的裁剪、打码标注。
    let clearsCrop: Bool
    let clearsEdits: Bool
    let done: (StitchPlan) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var plan: StitchPlan
    @State private var seam: Int
    @State private var pair: Pair?
    @State private var loadError: String?

    init(plan: StitchPlan, shots: [Data], gapSeams: [Int] = [], clearsCrop: Bool = false,
         clearsEdits: Bool = false, done: @escaping (StitchPlan) -> Void) {
        self.shots = shots
        self.gapSeams = gapSeams
        self.clearsCrop = clearsCrop
        self.clearsEdits = clearsEdits
        self.done = done
        _plan = State(initialValue: plan)
        _seam = State(initialValue: gapSeams.first ?? 0)
    }

    private var upperRow: Binding<Int> {
        Binding(get: { plan.segments[seam].end }, set: { plan.setUpperEnd($0, seam: seam) })
    }

    private var lowerRow: Binding<Int> {
        Binding(get: { plan.segments[seam + 1].start }, set: { plan.setLowerStart($0, seam: seam) })
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                header
                CutStepper(title: "上一张的结尾", row: upperRow, range: plan.upperEndRange(seam: seam))
                if let pair, pair.seam == seam {
                    VStack(spacing: 0) {
                        CutPane(image: pair.upper, row: upperRow, range: plan.upperEndRange(seam: seam),
                                line: 1, label: "上一张的结尾")
                        CutPane(image: pair.lower, row: lowerRow, range: plan.lowerStartRange(seam: seam),
                                line: 0, label: "下一张的开头")
                    }
                    .id(seam)
                } else {
                    Group {
                        if let loadError {
                            Text(verbatim: loadError).foregroundStyle(Palette.alert)
                        } else {
                            ProgressView("正在读取截图…")
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                CutStepper(title: "下一张的开头", row: lowerRow, range: plan.lowerStartRange(seam: seam))
                HStack {
                    Button("上一处") { seam -= 1 }
                        .disabled(seam == 0)
                    Spacer()
                    Button("下一处") { seam += 1 }
                        .disabled(seam >= plan.seamCount - 1)
                }
                .padding()
            }
            .dynamicTypeSize(...DynamicTypeSize.accessibility2)
            .pageBackground()
            .navigationTitle("调整接缝")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") {
                        done(plan)
                        dismiss()
                    }
                }
            }
        }
        .interactiveDismissDisabled()
        .task(id: seam) { await load(seam) }
    }

    private var header: some View {
        VStack(spacing: 2) {
            Text(verbatim: "第 " + String(seam + 1) + " 处，共 " + String(plan.seamCount) + " 处"
                + (gapSeams.contains(seam) ? "（没有重叠）" : ""))
                .font(.headline)
            if clearsCrop || clearsEdits {
                Text(verbatim: "改动接缝并点“完成”后，已做的"
                    + [clearsCrop ? "裁剪" : nil, clearsEdits ? "打码标注" : nil]
                        .compactMap { $0 }.joined(separator: "和") + "会清掉。")
                    .font(.footnote)
                    .foregroundStyle(Palette.secondary)
            }
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal)
        .padding(.top, 8)
    }

    private func load(_ seam: Int) async {
        pair = nil
        loadError = nil
        do {
            let upper = try await Self.shot(plan.segments[seam].index, plan: plan, shots: shots)
            let lower = try await Self.shot(plan.segments[seam + 1].index, plan: plan, shots: shots)
            guard !Task.isCancelled else { return }
            pair = Pair(seam: seam, upper: upper, lower: lower)
        } catch {
            guard !Task.isCancelled else { return }
            loadError = error.localizedDescription
        }
    }

    @concurrent
    private nonisolated static func shot(_ index: Int, plan: StitchPlan, shots: [Data]) async throws -> CGImage {
        try ImageStitcher.normalize(ImageStitcher.decode(shots[index], index: index),
                                    index: index, width: plan.width, height: plan.height)
    }
}
