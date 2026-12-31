import Foundation

/// 逐行投票识别固定顶栏 / 底栏。
struct BarEstimator {
    var cellTolerance: UInt8 = 10
    /// 一行里对不上的格子不超过这个数，算这一行相同。
    var allowedCells = 1
    var maxBarFraction = 0.30
    var maxGapFraction = 0.05
    /// 位移太小时固定行和移动行分不开，不投票。
    var minOffset = 24

    private(set) var header = 0
    /// 底栏只增不减（Safari 底栏会收起，取大值安全）。
    private(set) var footer = 0
    private(set) var pairs = 0

    private var fixed: [Int] = []
    private var moved: [Int] = []

    var isKnown: Bool { pairs >= 3 }

    mutating func add(reference: ReferenceSignature, current: FrameSignature, offset d: Int) {
        let height = current.height
        guard abs(d) >= minOffset, reference.signature.height == height else { return }
        if fixed.count != height {
            fixed = [Int](repeating: 0, count: height)
            moved = fixed
        }
        pairs += 1
        let previous = reference.signature
        let columns = FrameSignature.columns
        let tolerance = cellTolerance

        /// values 的第 row 行是否落在 low...high 的第 other 行范围内（允许 allowedCells 个格子不在）。
        func matches(_ values: [UInt8], _ row: Int, _ low: [UInt8], _ high: [UInt8], _ other: Int) -> Bool {
            values.withUnsafeBufferPointer { values in
                low.withUnsafeBufferPointer { low in
                    high.withUnsafeBufferPointer { high in
                        var wrong: UInt8 = 0
                        for k in 0..<32 {
                            let value = values[row &* columns &+ k]
                            let under = max(low[other &* columns &+ k], value) &- value
                            let over = value &- min(high[other &* columns &+ k], value)
                            wrong &+= max(under, over) > tolerance ? 1 : 0
                        }
                        return wrong <= UInt8(allowedCells)
                    }
                }
            }
        }

        let limit = Int(Double(height) * maxBarFraction)
        for y in 0..<height where y < limit || y >= height - limit {
            let same = matches(current.values, y, previous.values, previous.values, y)
            // 两个方向都看：当前行在参考帧里的来处，参考行在当前帧里的去处。
            // 只看一个方向的话，紧挨着栏的正文行会因为对面被栏盖住而被误判成固定。
            var follows: Bool?
            let forward = y + d, backward = y - d
            if forward >= 0, forward < height {
                follows = matches(current.values, y, reference.low, reference.high, forward)
            }
            if follows != true, backward >= 0, backward < height {
                follows = matches(current.values, backward, reference.low, reference.high, y)
            }
            guard let follows else { continue }
            if same, !follows { fixed[y] += 1 }
            else if follows, !same { moved[y] += 1 }
            else if !same, !follows { fixed[y] += 1 }
        }

        header = bar(limit: limit, height: height) { $0 }
        // 样本少时一两张偶然不一致的画面就能把底栏撑大，攒够了才开始只增不减。
        let estimate = bar(limit: limit, height: height) { height - 1 - $0 }
        footer = pairs <= 5 ? estimate : max(footer, estimate)
    }

    private func bar(limit: Int, height: Int, row: (Int) -> Int) -> Int {
        let maxGap = Int(Double(height) * maxGapFraction)
        var size = 0
        let needed = min(3, pairs)
        for i in 0..<limit {
            let y = row(i)
            if fixed[y] > moved[y], fixed[y] >= needed {
                size = i + 1
            } else if i - size >= maxGap {
                break
            }
        }
        return size
    }
}
