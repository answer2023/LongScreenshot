import SwiftUI

/// 裁头尾。
struct CropView: View {
    private enum Side: Hashable { case start, end }

    let image: CGImage
    let done: (Range<Int>) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var side = Side.start
    @State private var start: Int
    @State private var end: Int

    init(image: CGImage, crop: Range<Int>?, done: @escaping (Range<Int>) -> Void) {
        self.image = image
        self.done = done
        _start = State(initialValue: crop?.lowerBound ?? 0)
        _end = State(initialValue: crop?.upperBound ?? image.height)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("裁剪哪一头", selection: $side) {
                    Text("开头").tag(Side.start)
                    Text("结尾").tag(Side.end)
                }
                .pickerStyle(.segmented)
                .padding()
                Group {
                    switch side {
                    case .start:
                        CutPane(image: image, row: $start, range: 0...(end - 1), line: 0.5,
                                dimmed: .top, label: "开头切点")
                    case .end:
                        CutPane(image: image, row: $end, range: (start + 1)...image.height, line: 0.5,
                                dimmed: .bottom, label: "结尾切点")
                    }
                }
                .id(side)
                VStack(spacing: 0) {
                    VStack(spacing: 4) {
                        Text(verbatim: "保留 " + String(end - start) + " 像素")
                            .fontWeight(.semibold)
                        Text(verbatim: "开头裁掉 " + String(start) + "，结尾裁掉 " + String(image.height - end))
                            .font(.footnote)
                            .foregroundStyle(Palette.secondary)
                    }
                    .monospacedDigit()
                    .multilineTextAlignment(.center)
                    .padding([.top, .horizontal], 12)
                    .padding(.bottom, 6)
                    switch side {
                    case .start: CutStepper(title: "开头", row: $start, range: 0...(end - 1))
                    case .end: CutStepper(title: "结尾", row: $end, range: (start + 1)...image.height)
                    }
                }
                .padding(.bottom, 6)
                .frame(maxWidth: .infinity)
                .barBackground()
            }
            .dynamicTypeSize(...DynamicTypeSize.accessibility2)
            .pageBackground()
            .navigationTitle("裁剪")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") {
                        done(start..<end)
                        dismiss()
                    }
                }
            }
        }
        .interactiveDismissDisabled()
    }
}
