import CoreGraphics
import Foundation
import UIKit

/// 打码样式。
enum RedactStyle: CaseIterable, Sendable {
    case mosaic, blur, solid

    var title: String {
        switch self {
        case .mosaic: "马赛克"
        case .blur: "模糊"
        case .solid: "色块"
        }
    }
}

enum MarkColor: CaseIterable, Sendable {
    case red, yellow, green, blue, black, white

    var title: String {
        switch self {
        case .red: "红色"
        case .yellow: "黄色"
        case .green: "绿色"
        case .blue: "蓝色"
        case .black: "黑色"
        case .white: "白色"
        }
    }

    var uiColor: UIColor {
        switch self {
        case .red: UIColor(red: 1, green: 0.19, blue: 0.16, alpha: 1)
        case .yellow: UIColor(red: 1, green: 0.8, blue: 0, alpha: 1)
        case .green: UIColor(red: 0.16, green: 0.72, blue: 0.3, alpha: 1)
        case .blue: UIColor(red: 0, green: 0.46, blue: 1, alpha: 1)
        case .black: .black
        case .white: .white
        }
    }
}

/// 粗细按图宽取比例。
enum MarkSize: CaseIterable, Sendable {
    case small, medium, large

    var title: String {
        switch self {
        case .small: "细"
        case .medium: "中"
        case .large: "粗"
        }
    }

    func lineWidth(imageWidth: Int) -> CGFloat {
        let ratio: CGFloat = switch self {
        case .small: 0.005
        case .medium: 0.009
        case .large: 0.015
        }
        return max(2, (CGFloat(imageWidth) * ratio).rounded())
    }
}

/// 一处打码或标注。坐标都是未裁剪整图的像素坐标，原点在左上角。
struct Annotation: Identifiable, Equatable, Sendable {
    enum Shape: Equatable, Sendable {
        case redact(RedactStyle, CGRect)
        case box(CGRect)
        case arrow(CGPoint, CGPoint)
        case pen([CGPoint])
        /// 点是文字左上角。
        case text(String, CGPoint)
    }

    var id = UUID()
    var shape: Shape
    var color = MarkColor.red
    var lineWidth: CGFloat

    var isRedaction: Bool {
        if case .redact = shape { true } else { false }
    }

    var fontSize: CGFloat { lineWidth * 6 }

    var textAttributes: [NSAttributedString.Key: Any] {
        [.font: UIFont.boldSystemFont(ofSize: fontSize), .foregroundColor: color.uiColor]
    }

    var arrowHeadLength: CGFloat { lineWidth * 5 }

    /// 画出来会占到的范围。
    var bounds: CGRect {
        switch shape {
        case .redact(_, let rect):
            return rect.integral
        case .box(let rect):
            return rect.insetBy(dx: -lineWidth, dy: -lineWidth)
        case .arrow(let a, let b):
            let margin = arrowHeadLength
            return Self.enclosing([a, b]).insetBy(dx: -margin, dy: -margin)
        case .pen(let points):
            return Self.enclosing(points).insetBy(dx: -lineWidth, dy: -lineWidth)
        case .text(let string, let origin):
            let size = (string as NSString).size(withAttributes: textAttributes)
            return CGRect(origin: origin, size: size).insetBy(dx: -lineWidth, dy: -lineWidth)
        }
    }

    /// point 离这一项不超过 tolerance 就算点中。
    func contains(_ point: CGPoint, tolerance: CGFloat) -> Bool {
        let reach = tolerance + lineWidth / 2
        switch shape {
        case .redact, .text:
            return bounds.insetBy(dx: -tolerance, dy: -tolerance).contains(point)
        case .box(let rect):
            // 只认边框附近，框里的内容还能单独选。
            let inner = rect.insetBy(dx: reach, dy: reach)
            return rect.insetBy(dx: -reach, dy: -reach).contains(point) && (inner.isNull || !inner.contains(point))
        case .arrow(let a, let b):
            return Self.distance(point, a, b) <= max(reach, tolerance + arrowHeadLength / 3)
        case .pen(let points):
            return zip(points, points.dropFirst()).contains { Self.distance(point, $0, $1) <= reach }
        }
    }

    func moved(by offset: CGSize) -> Annotation {
        func move(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x + offset.width, y: p.y + offset.height) }
        var copy = self
        copy.shape = switch shape {
        case .redact(let style, let rect): .redact(style, rect.offsetBy(dx: offset.width, dy: offset.height))
        case .box(let rect): .box(rect.offsetBy(dx: offset.width, dy: offset.height))
        case .arrow(let a, let b): .arrow(move(a), move(b))
        case .pen(let points): .pen(points.map(move))
        case .text(let string, let origin): .text(string, move(origin))
        }
        return copy
    }

    private static func enclosing(_ points: [CGPoint]) -> CGRect {
        guard let first = points.first else { return .null }
        return points.reduce(CGRect(origin: first, size: .zero)) {
            $0.union(CGRect(origin: $1, size: .zero))
        }
    }

    private static func distance(_ p: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = b.x - a.x, dy = b.y - a.y
        let length = dx * dx + dy * dy
        let t = length == 0 ? 0 : min(max(((p.x - a.x) * dx + (p.y - a.y) * dy) / length, 0), 1)
        return hypot(p.x - a.x - t * dx, p.y - a.y - t * dy)
    }
}

/// 全部标注和撤销、重做记录。
struct EditHistory: Equatable, Sendable {
    private(set) var items: [Annotation] = []
    private var past: [[Annotation]] = []
    private var future: [[Annotation]] = []

    var canUndo: Bool { !past.isEmpty }
    var canRedo: Bool { !future.isEmpty }

    mutating func commit(_ new: [Annotation]) {
        guard new != items else { return }
        past.append(items)
        future.removeAll()
        items = new
    }

    mutating func undo() {
        guard let previous = past.popLast() else { return }
        future.append(items)
        items = previous
    }

    mutating func redo() {
        guard let next = future.popLast() else { return }
        past.append(items)
        items = next
    }
}
