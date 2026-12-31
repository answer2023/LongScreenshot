import CoreGraphics
import Observation

enum EditTool: CaseIterable, Sendable {
    case redact, arrow, box, pen, text

    var title: String {
        switch self {
        case .redact: "打码"
        case .arrow: "箭头"
        case .box: "方框"
        case .pen: "画笔"
        case .text: "文字"
        }
    }

    var icon: String {
        switch self {
        case .redact: "checkerboard.rectangle"
        case .arrow: "arrow.up.right"
        case .box: "rectangle"
        case .pen: "scribble"
        case .text: "t.square"
        }
    }
}

/// 一次编辑：当前工具、选中项、正在拖的那一笔。坐标都是整图像素。
@MainActor
@Observable
final class EditSession {
    private struct Move {
        let id: Annotation.ID
        let start: CGPoint
        var offset = CGSize.zero
    }

    private(set) var history: EditHistory
    private let original: EditHistory
    /// 能画的范围：裁剪后看得到的部分。
    let area: CGRect
    private let imageWidth: Int

    /// 换工具时放开选中项，免得选项条还是旧的、起笔时把它拖走。
    var tool: EditTool? = .redact {
        didSet {
            guard tool != oldValue else { return }
            dragCancelled()
            selection = nil
        }
    }
    private(set) var redactStyle = RedactStyle.mosaic
    private(set) var color = MarkColor.red
    private(set) var size = MarkSize.medium
    private(set) var selection: Annotation.ID?
    private var draft: Annotation?
    /// 起笔前选中的；这一笔作废时还给它。
    private var selectionBeforeDraft: Annotation.ID?
    private var dragStart = CGPoint.zero
    private var move: Move?

    init(history: EditHistory, imageWidth: Int, area: CGRect) {
        self.history = history
        original = history
        self.imageWidth = imageWidth
        self.area = area
    }

    var hasChanges: Bool { history.items != original.items }

    /// 画布要显示的内容，含还没提交的一笔。
    var items: [Annotation] {
        var items = history.items
        if let move, let i = items.firstIndex(where: { $0.id == move.id }) {
            items[i] = items[i].moved(by: move.offset)
        }
        if let draft { items.append(draft) }
        return items
    }

    var selected: Annotation? { items.first { $0.id == selection } }

    private func hit(_ point: CGPoint, tolerance: CGFloat) -> Annotation? {
        // 标注画在打码上面，先认标注；同类里后加的在上。
        let items = history.items
        return items.last { !$0.isRedaction && $0.contains(point, tolerance: tolerance) }
            ?? items.last { $0.isRedaction && $0.contains(point, tolerance: tolerance) }
    }

    /// 这里开始单指拖动是否归编辑（否则交给滚动）。
    func canDrag(at point: CGPoint, tolerance: CGFloat) -> Bool {
        if selected?.contains(point, tolerance: tolerance) == true { return true }
        return tool != nil && tool != .text
    }

    /// 点一下：选中或取消选中。返回值非空表示要在那里输入文字。
    func tap(at point: CGPoint, tolerance: CGFloat) -> CGPoint? {
        if let item = hit(point, tolerance: tolerance) {
            selection = item.id
            return nil
        }
        if selection != nil {
            selection = nil
            return nil
        }
        return tool == .text && area.contains(point) ? point : nil
    }

    func dragBegan(at point: CGPoint, tolerance: CGFloat) {
        dragStart = clamped(point)
        if let selected, selected.contains(point, tolerance: tolerance) {
            move = Move(id: selected.id, start: point)
            return
        }
        guard let tool, tool != .text else { return }
        selectionBeforeDraft = selection
        selection = nil
        let shape: Annotation.Shape = switch tool {
        case .redact: .redact(redactStyle, CGRect(origin: dragStart, size: .zero))
        case .box: .box(CGRect(origin: dragStart, size: .zero))
        case .arrow: .arrow(dragStart, dragStart)
        case .pen, .text: .pen([dragStart])
        }
        draft = Annotation(shape: shape, color: color, lineWidth: size.lineWidth(imageWidth: imageWidth))
    }

    func dragChanged(to point: CGPoint) {
        if var current = move, let item = history.items.first(where: { $0.id == current.id }) {
            // 中心不能拖出可见范围，免得找不回来。
            let bounds = item.bounds
            current.offset = CGSize(
                width: min(max(point.x - current.start.x, area.minX - bounds.midX), area.maxX - bounds.midX),
                height: min(max(point.y - current.start.y, area.minY - bounds.midY), area.maxY - bounds.midY))
            move = current
            return
        }
        guard var item = draft else { return }
        let end = clamped(point)
        let rect = CGRect(x: min(dragStart.x, end.x), y: min(dragStart.y, end.y),
                          width: abs(end.x - dragStart.x), height: abs(end.y - dragStart.y))
        switch item.shape {
        case .redact(let style, _): item.shape = .redact(style, rect.integral)
        case .box: item.shape = .box(rect)
        case .arrow(let start, _): item.shape = .arrow(start, end)
        case .pen(let points): item.shape = .pen(points + [end])
        case .text: break
        }
        draft = item
    }

    func dragEnded() {
        if move != nil {
            let moved = items
            move = nil
            history.commit(moved)
        } else if let item = draft {
            draft = nil
            guard isBigEnough(item) else { return }
            history.commit(history.items + [item])
        }
    }

    func dragCancelled() {
        move = nil
        if draft != nil { selection = selectionBeforeDraft }
        draft = nil
    }

    private func isBigEnough(_ item: Annotation) -> Bool {
        // 手指抖一下不算。
        let minimum = CGFloat(imageWidth) / 100
        switch item.shape {
        case .redact(_, let rect), .box(let rect): return rect.width >= minimum && rect.height >= minimum
        case .arrow(let a, let b): return hypot(b.x - a.x, b.y - a.y) >= minimum * 2
        case .pen(let points): return points.count > 1
        case .text: return true
        }
    }

    private func clamped(_ point: CGPoint) -> CGPoint {
        CGPoint(x: min(max(point.x, area.minX), area.maxX), y: min(max(point.y, area.minY), area.maxY))
    }

    func addText(_ string: String, at point: CGPoint) {
        let string = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !string.isEmpty else { return }
        let item = keptInside(Annotation(shape: .text(string, point), color: color,
                                         lineWidth: size.lineWidth(imageWidth: imageWidth)))
        history.commit(history.items + [item])
        selection = item.id
    }

    /// 靠右、贴底的文字往回挪，尽量整句都在图里。
    private func keptInside(_ item: Annotation) -> Annotation {
        guard case .text(_, let origin) = item.shape else { return item }
        let right = max(0, item.bounds.maxX - area.maxX), below = max(0, item.bounds.maxY - area.maxY)
        return item.moved(by: CGSize(width: -min(right, max(0, origin.x - area.minX)),
                                     height: -min(below, max(0, origin.y - area.minY))))
    }

    /// 改颜色和粗细；有选中的标注时一起改，下一笔也用新的。
    func setColor(_ color: MarkColor) {
        self.color = color
        restyle { $0.color = color }
    }

    func setSize(_ size: MarkSize) {
        self.size = size
        restyle {
            $0.lineWidth = size.lineWidth(imageWidth: imageWidth)
            $0 = keptInside($0)
        }
    }

    /// 选中一处打码时显示和修改它自己的样式，否则是下一笔的样式。
    var currentRedactStyle: RedactStyle {
        if case .redact(let style, _) = selected?.shape { style } else { redactStyle }
    }

    var currentSize: MarkSize {
        guard let selected, !selected.isRedaction else { return size }
        return MarkSize.allCases.first { $0.lineWidth(imageWidth: imageWidth) == selected.lineWidth } ?? size
    }

    /// 选中的打码一起改，下一笔也用新的。
    func setRedactStyle(_ style: RedactStyle) {
        redactStyle = style
        var items = history.items
        guard let i = items.firstIndex(where: { $0.id == selection }),
              case .redact(let old, let rect) = items[i].shape, old != style else { return }
        items[i].shape = .redact(style, rect)
        history.commit(items)
    }

    private func restyle(_ change: (inout Annotation) -> Void) {
        var items = history.items
        guard let i = items.firstIndex(where: { $0.id == selection && !$0.isRedaction }) else { return }
        change(&items[i])
        history.commit(items)
    }

    func deleteSelection() {
        history.commit(history.items.filter { $0.id != selection })
        selection = nil
    }

    func undo() {
        dragCancelled()
        history.undo()
        selection = nil
    }

    func redo() {
        dragCancelled()
        history.redo()
        selection = nil
    }
}
