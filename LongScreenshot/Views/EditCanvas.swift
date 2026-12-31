import SwiftUI
import UIKit.UIGestureRecognizerSubclass

/// 编辑画布：底下是分块长图，上面一层只画可见部分的打码和标注。
struct EditCanvas: UIViewRepresentable {
    let session: EditSession
    /// 裁剪后显示的图和它在整图里的起始行。
    let image: CGImage
    let fullImage: CGImage
    let top: Int
    let onText: (CGPoint) -> Void

    func makeUIView(context: Context) -> EditScrollView {
        EditScrollView(session: session, image: image, fullImage: fullImage, top: top)
    }

    func updateUIView(_ view: EditScrollView, context: Context) {
        view.onText = onText
        view.show(items: session.items, selection: session.selected, drawing: session.tool != nil && session.tool != .text)
    }
}

/// 有工具时单指画、双指滚动和缩放；没选工具或选了文字时单指滚动，点一下选中或输入。
final class EditScrollView: TiledScrollView {
    var onText: ((CGPoint) -> Void)?

    private let session: EditSession
    private let top: Int
    private let overlay: MarkupOverlay
    let drawPan = DrawPan()

    init(session: EditSession, image: CGImage, fullImage: CGImage, top: Int) {
        self.session = session
        self.top = top
        overlay = MarkupOverlay(renderer: AnnotationRenderer(source: fullImage))
        super.init(image: image)
        addSubview(overlay)
        drawPan.addTarget(self, action: #selector(drag(_:)))
        drawPan.canBegin = { [weak self] in
            guard let self else { return false }
            return self.session.canDrag(at: self.pixel(at: $0), tolerance: self.tolerance)
        }
        addGestureRecognizer(drawPan)
        panGestureRecognizer.require(toFail: drawPan)
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tap(_:))))
        accessibilityLabel = "长图编辑画布"
        accessibilityHint = "选了工具时单指拖动添加，双指滚动和缩放；轻点已加的内容可以选中"
        accessibilityTraits = .allowsDirectInteraction
    }

    func show(items: [Annotation], selection: Annotation?, drawing: Bool) {
        panGestureRecognizer.minimumNumberOfTouches = drawing ? 2 : 1
        overlay.renderer.items = items
        overlay.selection = selection
        accessibilityValue = "已添加 " + String(items.count) + " 处"
        overlay.setNeedsDisplay()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        overlay.frame = bounds
        bringSubviewToFront(overlay)
        let origin = viewPoint(forPixel: .zero)
        overlay.origin = CGPoint(x: origin.x - bounds.minX, y: origin.y - bounds.minY)
        overlay.scale = viewScale
        overlay.setNeedsDisplay()
    }

    /// 一个整图像素在屏幕上多少点。
    private var viewScale: CGFloat { bounds.width / CGFloat(image.width) * zoomScale }

    /// 整图像素 → 本视图坐标。
    func viewPoint(forPixel pixel: CGPoint) -> CGPoint {
        CGPoint(x: pixel.x * viewScale, y: (pixel.y - CGFloat(top)) * viewScale)
    }

    func pixel(at point: CGPoint) -> CGPoint {
        guard viewScale > 0 else { return .zero }
        return CGPoint(x: point.x / viewScale, y: point.y / viewScale + CGFloat(top))
    }

    /// 手指的容差：22pt。
    private var tolerance: CGFloat { viewScale > 0 ? 22 / viewScale : 0 }

    @objc private func drag(_ gesture: UIPanGestureRecognizer) {
        let point = pixel(at: gesture.location(in: self))
        switch gesture.state {
        case .began:
            session.dragBegan(at: pixel(at: drawPan.touchDown), tolerance: tolerance)
            session.dragChanged(to: point)
        case .changed: session.dragChanged(to: point)
        case .ended: session.dragEnded()
        default: session.dragCancelled()
        }
    }

    @objc private func tap(_ gesture: UITapGestureRecognizer) {
        if let point = session.tap(at: pixel(at: gesture.location(in: self)), tolerance: tolerance) {
            onText?(point)
        }
    }
}

/// 单指画的手势：画布上落下第二根手指就作废，让位给双指滚动和缩放。
/// 自己当代理，不占用 UIScrollView 对内置手势的代理方法。
final class DrawPan: UIPanGestureRecognizer, UIGestureRecognizerDelegate {
    /// 手指落下的位置；拖动识别出来时手指已经走了一小段。
    private(set) var touchDown = CGPoint.zero
    /// 从这个位置开始的拖动归不归编辑；不归就让给滚动。
    var canBegin: (CGPoint) -> Bool = { _ in true }

    init() {
        super.init(target: nil, action: nil)
        maximumNumberOfTouches = 1
        delegate = self
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesBegan(touches, with: event)
        guard let view else { return }
        let fingers = (event.allTouches ?? touches).filter {
            $0.phase != .ended && $0.phase != .cancelled && $0.view?.isDescendant(of: view) == true
        }
        guard fingers.count > 1 else { return }
        switch state {
        case .possible: state = .failed
        case .began, .changed: state = .cancelled
        default: break
        }
    }

    func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if numberOfTouches == 0 { touchDown = touch.location(in: view) }
        return true
    }

    /// 自己当代理时系统不会再去问所在视图的同名方法，要在这里答。
    func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool { canBegin(touchDown) }

    /// 两指先后落下时这里可能先识别，不能因此挡住缩放。
    func gestureRecognizer(_ gesture: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        other === (view as? UIScrollView)?.pinchGestureRecognizer
    }
}

/// 视口大小的透明层。
private final class MarkupOverlay: UIView {
    let renderer: AnnotationRenderer
    var selection: Annotation?
    /// 整图左上角在本层的位置和缩放。
    var origin = CGPoint.zero
    var scale: CGFloat = 1

    init(renderer: AnnotationRenderer) {
        self.renderer = renderer
        super.init(frame: .zero)
        isOpaque = false
        backgroundColor = .clear
        isUserInteractionEnabled = false
        contentMode = .redraw
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ rect: CGRect) {
        guard scale > 0, let context = UIGraphicsGetCurrentContext() else { return }
        context.translateBy(x: origin.x, y: origin.y)
        context.scaleBy(x: scale, y: scale)
        let visible = CGRect(x: (rect.minX - origin.x) / scale, y: (rect.minY - origin.y) / scale,
                             width: rect.width / scale, height: rect.height / scale)
        renderer.draw(in: context, visible: visible)
        guard let selection else { return }
        let frame = selection.bounds.insetBy(dx: -4 / scale, dy: -4 / scale)
        // 白底蓝虚线，深浅内容上都看得见。
        context.setLineWidth(3 / scale)
        context.setStrokeColor(UIColor.white.cgColor)
        context.stroke(frame)
        context.setLineDash(phase: 0, lengths: [6 / scale, 4 / scale])
        context.setStrokeColor(UIColor.systemBlue.cgColor)
        context.stroke(frame)
    }
}
