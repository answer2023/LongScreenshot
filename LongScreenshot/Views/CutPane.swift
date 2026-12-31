import SwiftUI

/// 全宽显示长图，屏幕上一条固定的切线；滚动图片就是在移动切点。
struct CutPane: View {
    let image: CGImage
    /// 切点：切线处的像素行，0...image.height。
    @Binding var row: Int
    let range: ClosedRange<Int>
    /// 切线在本区域里的位置，0 顶部，1 底部。
    let line: Double
    /// 裁掉的是切线哪一侧，只压暗那一侧的图。
    var dimmed: VerticalEdge?
    let label: String

    var body: some View {
        CutScroller(image: image, row: $row, range: range, line: line, label: label)
            .overlay {
                GeometryReader { geometry in
                    let y = geometry.size.height * line
                    ZStack(alignment: .top) {
                        if let dimmed {
                            // 只盖真正裁掉的图，图外面露出衬底。
                            let cut = dimmed == .top ? row : image.height - row
                            let height = max(0, min(dimmed == .top ? y : geometry.size.height - y,
                                                    CGFloat(cut) * geometry.size.width / CGFloat(image.width)))
                            Color.black.opacity(0.55)
                                .frame(height: height)
                                .offset(y: dimmed == .top ? y - height : y)
                        }
                        // 对接缝时上下两条线挨在一起，要细，才看得清对没对齐。
                        // 裁剪时线和剪刀都放在裁掉的一侧，不挡住留下的内容。
                        let thickness: CGFloat = dimmed == nil ? 1 : 3
                        Palette.hint
                            .frame(height: thickness)
                            .offset(y: min(max(dimmed == .top ? y - thickness : dimmed == .bottom ? y : y - thickness / 2, 0),
                                           geometry.size.height - thickness))
                        if dimmed != nil {
                            Image(systemName: "scissors")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(Palette.ink)
                                .frame(width: 28, height: 28)
                                .background(Palette.hint, in: .circle)
                                .offset(y: min(max(dimmed == .top ? y - 28 : y, 0), geometry.size.height - 28))
                                .frame(maxWidth: .infinity, alignment: .trailing)
                                .padding(.trailing, 8)
                        }
                    }
                    .frame(width: geometry.size.width, height: geometry.size.height, alignment: .top)
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
            .background(Palette.secondaryCard)
            .clipped()
    }
}

/// −1 / +1 像素微调。
struct CutStepper: View {
    let title: String
    @Binding var row: Int
    let range: ClosedRange<Int>

    var body: some View {
        HStack {
            Text(verbatim: title)
                .font(.footnote)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                row = max(range.lowerBound, row - 1)
            } label: {
                Text(verbatim: "−1").monospacedDigit().frame(minWidth: 32)
            }
            .accessibilityLabel(title + "，切点上移 1 像素")
            .disabled(row <= range.lowerBound)
            Button {
                row = min(range.upperBound, row + 1)
            } label: {
                Text(verbatim: "+1").monospacedDigit().frame(minWidth: 32)
            }
            .accessibilityLabel(title + "，切点下移 1 像素")
            .disabled(row >= range.upperBound)
        }
        .buttonStyle(.bordered)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }
}

private struct CutScroller: UIViewRepresentable {
    let image: CGImage
    @Binding var row: Int
    let range: ClosedRange<Int>
    let line: Double
    let label: String

    func makeUIView(context: Context) -> CutScrollView {
        CutScrollView(image: image, line: line)
    }

    func updateUIView(_ view: CutScrollView, context: Context) {
        view.accessibilityLabel = label
        view.onChange = { row = $0 }
        view.set(row: row, range: range)
    }
}

/// 复用 TiledScrollView 的分块显示，加上切点和滚动位置的换算。
final class CutScrollView: TiledScrollView {
    private static let accessibilityStep = 50

    /// 用户滚动使切点改变时回调。
    var onChange: ((Int) -> Void)?
    private(set) var row = 0
    private var range: ClosedRange<Int>
    private let line: Double
    private var placedSize = CGSize.zero
    private var needsPlacement = true
    /// 自己在改 contentOffset，不算用户滚动。
    private var isPlacing = false

    init(image: CGImage, line: Double) {
        self.line = line
        range = 0...image.height
        super.init(image: image)
        maximumZoomScale = 1
        contentInsetAdjustmentBehavior = .never
        scrollsToTop = false
        alwaysBounceVertical = true
        accessibilityTraits = .adjustable
        accessibilityHint = "上下轻扫调整切点"
    }

    private var scale: CGFloat { bounds.width / CGFloat(image.width) }
    private var lineY: CGFloat { bounds.height * line }

    func offsetY(forRow row: Int) -> CGFloat { CGFloat(row) * scale - lineY }

    func row(atOffsetY y: CGFloat) -> Int {
        guard scale > 0 else { return row }
        let value = Int(((y + lineY) / scale).rounded())
        return min(max(value, range.lowerBound), range.upperBound)
    }

    func set(row: Int, range: ClosedRange<Int>) {
        let clamped = min(max(row, range.lowerBound), range.upperBound)
        guard clamped != self.row || range != self.range else { return }
        self.row = clamped
        self.range = range
        needsPlacement = true
        setNeedsLayout()
    }

    override func layoutSubviews() {
        let wasPlacing = isPlacing
        isPlacing = true
        defer { isPlacing = wasPlacing }
        super.layoutSubviews()
        guard bounds.width > 0, bounds.height > 0 else { return }
        if needsPlacement || bounds.size != placedSize {
            needsPlacement = false
            placedSize = bounds.size
            // 上下留出 inset，切线正好能停在上下限那两行。
            contentInset = UIEdgeInsets(
                top: lineY - CGFloat(range.lowerBound) * scale, left: 0,
                bottom: bounds.height - lineY - CGFloat(image.height - range.upperBound) * scale, right: 0)
            setContentOffset(CGPoint(x: 0, y: offsetY(forRow: row)), animated: false)
            super.layoutSubviews()
        }
    }

    @objc func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard !isPlacing, !needsPlacement, bounds.size == placedSize else { return }
        let value = row(atOffsetY: contentOffset.y)
        guard value != row else { return }
        row = value
        onChange?(value)
    }

    override var accessibilityValue: String? {
        get { "切点第 " + String(row) + " 行，共 " + String(image.height) + " 行" }
        set {}
    }

    override func accessibilityIncrement() { step(Self.accessibilityStep) }
    override func accessibilityDecrement() { step(-Self.accessibilityStep) }

    private func step(_ delta: Int) {
        let value = min(max(row + delta, range.lowerBound), range.upperBound)
        guard value != row else { return }
        row = value
        needsPlacement = true
        setNeedsLayout()
        onChange?(value)
    }
}
