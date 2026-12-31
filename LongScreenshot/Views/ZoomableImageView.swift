import SwiftUI

/// 可缩放、滚动的长图预览。分块显示，避免超过单个纹理的尺寸上限。
struct ZoomableImageView: UIViewRepresentable {
    let image: CGImage
    /// 带编辑时按需渲染分块：参数是 image 里的行范围。
    var tile: ((Range<Int>) -> CGImage?)?
    /// 图四周的留白，跟着图一起滚动和放大，不裁掉边缘。
    var margin: CGFloat = 0

    func makeUIView(context: Context) -> TiledScrollView {
        TiledScrollView(image: image, tile: tile, margin: margin)
    }
    func updateUIView(_ view: TiledScrollView, context: Context) {}
}

/// 只有可视区附近的分块持有图像，滚远了就释放。
class TiledScrollView: UIScrollView, UIScrollViewDelegate {
    static let tileHeight = 2048

    let image: CGImage
    private let tile: ((Range<Int>) -> CGImage?)?
    private let margin: CGFloat
    private let content = UIView()
    private var tiles: [Int: UIImageView] = [:]
    private var laidOutWidth: CGFloat = 0
    /// 可视区左上角对应的图片像素坐标，旋转后据此恢复位置。
    private var anchor = CGPoint.zero

    /// 当前挂载的分块序号。
    var mountedTiles: [Int] { tiles.keys.sorted() }
    var tileFrames: [CGRect] { mountedTiles.compactMap { tiles[$0]?.frame } }

    init(image: CGImage, tile: ((Range<Int>) -> CGImage?)? = nil, margin: CGFloat = 0) {
        self.image = image
        self.tile = tile
        self.margin = margin
        super.init(frame: .zero)
        if margin > 0 { contentInset = UIEdgeInsets(top: margin, left: margin, bottom: margin, right: margin) }
        delegate = self
        maximumZoomScale = 4
        minimumZoomScale = 1
        addSubview(content)
        isAccessibilityElement = true
        accessibilityLabel = "长图预览"
        accessibilityHint = "双指缩放，滑动查看"
        accessibilityTraits = .image
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// 没放大时图的宽度。
    private var fittingWidth: CGFloat { bounds.width - margin * 2 }

    /// 图片像素到内容坐标（未缩放）的比例。
    private var pointsPerPixel: CGFloat { laidOutWidth / CGFloat(image.width) }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard fittingWidth > 0, bounds.height > 0 else { return }
        if fittingWidth != laidOutWidth {
            relayout()
        } else {
            saveAnchor()
        }
        updateTiles()
    }

    private func relayout() {
        let restoring = laidOutWidth > 0
        let zoom = restoring ? zoomScale : 1
        let target = anchor
        laidOutWidth = fittingWidth
        zoomScale = 1
        tiles.values.forEach { $0.removeFromSuperview() }
        tiles.removeAll()
        content.frame = CGRect(x: 0, y: 0, width: laidOutWidth,
                               height: pixelEdge(CGFloat(image.height) * pointsPerPixel))
        contentSize = content.frame.size
        zoomScale = zoom
        guard restoring else {
            if margin > 0 {
                contentOffset = CGPoint(x: -adjustedContentInset.left, y: -adjustedContentInset.top)
            }
            return
        }
        let inset = adjustedContentInset
        let maxX = max(-inset.left, contentSize.width - bounds.width + inset.right)
        let maxY = max(-inset.top, contentSize.height - bounds.height + inset.bottom)
        contentOffset = CGPoint(
            x: min(max(target.x * pointsPerPixel * zoom - inset.left, -inset.left), maxX),
            y: min(max(target.y * pointsPerPixel * zoom - inset.top, -inset.top), maxY))
        anchor = target
    }

    private func saveAnchor() {
        let factor = pointsPerPixel * zoomScale
        guard factor > 0 else { return }
        anchor = CGPoint(x: (contentOffset.x + adjustedContentInset.left) / factor,
                         y: (contentOffset.y + adjustedContentInset.top) / factor)
    }

    /// 对齐到屏幕像素，相邻分块共用同一条边，不留细缝。
    private func pixelEdge(_ value: CGFloat) -> CGFloat {
        let screenScale = max(traitCollection.displayScale, 1)
        return (value * screenScale).rounded() / screenScale
    }

    private func updateTiles() {
        guard laidOutWidth > 0 else { return }
        // 可视区上下各多留一屏。
        let visible = convert(bounds, to: content)
        let span = CGFloat(Self.tileHeight) * pointsPerPixel
        let count = (image.height + Self.tileHeight - 1) / Self.tileHeight
        let first = max(0, Int((visible.minY - visible.height) / span))
        let last = min(count - 1, Int((visible.maxY + visible.height) / span))
        guard first <= last else { return }

        for (index, view) in tiles where index < first || index > last {
            view.removeFromSuperview()
            tiles[index] = nil
        }
        for index in first...last where tiles[index] == nil {
            let y = index * Self.tileHeight
            let height = min(Self.tileHeight, image.height - y)
            let rect = CGRect(x: 0, y: y, width: image.width, height: height)
            // 渲染失败时宁可空着，不能退回没打码的原图。
            guard let part = tile.map({ $0(y..<(y + height)) }) ?? image.cropping(to: rect) else { continue }
            let view = UIImageView(image: UIImage(cgImage: part))
            let top = pixelEdge(CGFloat(y) * pointsPerPixel)
            let bottom = pixelEdge(CGFloat(y + height) * pointsPerPixel)
            view.frame = CGRect(x: 0, y: top, width: laidOutWidth, height: bottom - top)
            content.addSubview(view)
            tiles[index] = view
        }
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { content }

    func scrollViewDidZoom(_ scrollView: UIScrollView) { setNeedsLayout() }
}
