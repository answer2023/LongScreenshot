import Foundation

/// 认出展开的灵动岛：长按后它会盖住页面最上面一块，录屏时会一起录进来。
enum IslandPanel {
    /// 面板和它下面的虚化最多影响到屏高的这个比例。
    static let reach = 0.25

    static func isPresent(in frame: NV12Frame) -> Bool {
        frame.height > frame.width && frame.width >= 100 && (hasBlackPanel(frame) || hasStopButton(frame))
    }

    /// 状态栏下沿一带：左右靠里全黑，贴边的地方不黑。整页都黑时分不出来，靠按钮认。
    private static func hasBlackPanel(_ frame: NV12Frame) -> Bool {
        let black: UInt8 = frame.fullRange ? 12 : 28
        let width = frame.width
        let inner = Int(Double(width) * 0.066), outer = Int(Double(width) * 0.015)
        let rows = Int(Double(frame.height) * 0.05)..<Int(Double(frame.height) * 0.10)
        let columns = stride(from: inner, to: width - inner, by: 8)
        let needed = (width - inner * 2) / 16
        var filled = 0
        for row in rows {
            let line = frame.y + row * frame.yStride
            guard line[inner] <= black, line[width - 1 - inner] <= black,
                  line[outer] > black + 20, line[width - 1 - outer] > black + 20 else { return false }
            if columns.count(where: { line[$0] <= black }) >= needed { filled += 1 }
        }
        // 中间也得大多是黑的，免得把深色卡片的边当成它。面板下半截是按钮，只要求过半的行。
        return filled * 2 >= rows.count
    }

    /// 我们自己面板上的“停止并保存”：一整条固定的蓝色，两头是面板的黑色。
    private static func hasStopButton(_ frame: NV12Frame) -> Bool {
        let black: UInt8 = frame.fullRange ? 12 : 28
        let width = frame.width, color = Palette.islandButtonHex
        let inner = Int(Double(width) * 0.066)
        let target = [Int(color >> 16 & 0xFF), Int(color >> 8 & 0xFF), Int(color & 0xFF)]
        let columns = Array(stride(from: Int(Double(width) * 0.14), to: Int(Double(width) * 0.86), by: 8))
        var pixels = [UInt8](repeating: 0, count: width * 3)
        var streak = 0
        for row in stride(from: Int(Double(frame.height) * 0.05), to: Int(Double(frame.height) * reach), by: 4) {
            let line = frame.y + row * frame.yStride
            guard line[inner] <= black, line[width - 1 - inner] <= black else {
                streak = 0
                continue
            }
            pixels.withUnsafeMutableBufferPointer {
                NV12Converter.convert(frame, rows: row..<row + 1, into: $0.baseAddress!)
            }
            let hits = columns.count { x in
                (0..<3).allSatisfy { abs(Int(pixels[x * 3 + $0]) - target[$0]) <= 24 }
            }
            streak = hits * 10 >= columns.count * 9 ? streak + 1 : 0
            if streak == 3 { return true }
        }
        return false
    }
}

/// 开始滚动之前留几张静止画面。灵动岛展开时，用它展开之前的那张当长图开头。
struct StillFrames {
    private struct Still {
        let buffer: NV12Buffer
        var signature: FrameSignature
        let start: TimeInterval
        var time: TimeInterval
    }

    /// 每张至少隔这么久，展开动画的半截画面最多挤掉一两张。
    private static let spacing = 0.3
    private static let capacity = 4
    /// 展开、收起动画的前后这么久都不算干净。
    private static let margin = 0.6

    private var stills: [Still] = []
    /// 面板这一次出现的时间，和最近一次看到它的时间。
    private var panelStart: TimeInterval?
    private var panelEnd: TimeInterval?
    /// 最近一张画面里面板是展开的。
    private var isPanelShown = false

    mutating func add(_ frame: NV12Frame, _ signature: FrameSignature, time: TimeInterval) {
        // 视频的时间戳可能无效，没法判断先后。
        guard time.isFinite else { return }
        if let last = stills.last, last.buffer.width != frame.width || last.buffer.height != frame.height {
            stills = []
        }
        isPanelShown = IslandPanel.isPresent(in: frame)
        if isPanelShown {
            panelStart = panelStart ?? time
            panelEnd = time
            return
        }
        if let end = panelEnd {
            if time - end < Self.margin { return }
            panelStart = nil
            panelEnd = nil
        }
        if let last = stills.last, time - last.start < Self.spacing {
            last.buffer.copy(frame)
            stills[stills.count - 1].signature = signature
            stills[stills.count - 1].time = time
            return
        }
        let buffer: NV12Buffer
        if stills.count == Self.capacity {
            buffer = stills.removeFirst().buffer
            buffer.copy(frame)
        } else {
            buffer = NV12Buffer(frame)
        }
        stills.append(Still(buffer: buffer, signature: signature, start: time, time: time))
    }

    /// first 是要当开头的画面。返回该用的画面；被挡住又没有干净的可换时 isCovered 是 true。
    func clean(_ first: NV12Buffer, time: TimeInterval) -> (buffer: NV12Buffer, isCovered: Bool) {
        let isNearPanel = panelEnd.map { time - $0 < Self.margin } ?? false
        guard isNearPanel || IslandPanel.isPresent(in: first.frame) else { return (first, false) }
        let start = panelStart ?? time
        let signature = FrameSignature(first.frame)
        let still = stills.last {
            $0.time <= start - Self.margin && $0.buffer.width == first.width
                && Self.isSamePage($0.signature, signature)
        }
        return still.map { ($0.buffer, false) } ?? (first, true)
    }

    /// 上一张画面一直停到 time：面板那时还在。
    mutating func stayed(until time: TimeInterval) {
        if isPanelShown, time.isFinite { panelEnd = time }
    }

    mutating func removeAll() { self = StillFrames() }

    /// 起点挪了位置，之前的画面对不上了。
    mutating func pageMoved() { stills = [] }

    /// 面板够不着的地方基本一样，才是同一页、同一个位置。
    private static func isSamePage(_ a: FrameSignature, _ b: FrameSignature) -> Bool {
        guard a.height == b.height else { return false }
        let start = Int(Double(a.height) * IslandPanel.reach) * FrameSignature.columns
        let different = (start..<a.values.count).count { abs(Int(a.values[$0]) - Int(b.values[$0])) > 10 }
        return Double(different) < Double(a.values.count - start) * 0.03
    }
}
