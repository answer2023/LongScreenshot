/// 判断上图 A 与下图 B 的重叠。纯逻辑。
///
/// 偏移 d 的定义：B 的第 y 行等于 A 的第 y+d 行。
enum OverlapMatcher {
    enum Result: Equatable, Sendable {
        /// 结果 = A[0 ..< cutInB+offset] + B[cutInB ..< 高]。error 是重叠区内对不上的纹理行比例。
        case matched(offset: Int, cutInB: Int, headerRows: Int, footerRows: Int, error: Double)
        case duplicate
        case noOverlap
    }

    struct Configuration: Sendable {
        /// 两行的 32 格里最大灰度差超过它，就算这一行对不上。
        var rowTolerance = 8
        /// 行内最大灰度差超过它，算有纹理。
        var textureSpread = 6
        /// 与上一行的最大灰度差超过它，也算有纹理。
        var textureStep = 6
        /// 状态栏区域高度比例，区域内的不一致行容忍。
        var statusBarFraction = 0.07
        /// 可能是半透明顶栏的区域：重叠够大时不拿它做证据，切口也避开。
        var topMarginFraction = 0.13
        /// 可能是半透明底栏的区域。
        var bottomMarginFraction = 0.10
        /// 固定顶栏 / 底栏检测上限，防止把大片空白当成固定栏。
        var maxBarFraction = 0.30
        var minOverlapFraction = 0.06
        var minOverlapRows = 48
        var minTexturedFraction = 0.02
        var minTexturedRows = 24
        /// 可接受的最大对不上行比例。
        var maxError = 0.12
        /// 次优（远离最优）必须比最优至少差这么多。
        var minSeparation = 0.03
        /// 次优还必须达到最优的这么多倍。
        var minSeparationRatio = 1.8
        /// 整张中不一致行比例不超过它，视为重复截图。
        var duplicateFraction = 0.003
        var coarseStride = 4
        var refineCandidates = 48
        /// 固定栏里允许对不上的格子比例（头像、点赞数这类局部变化）。0 即逐行严格比较。
        var barCellTolerance = 0.0
        /// 固定栏允许的短暂中断（占屏高）。
        var barGapFraction = 0.0
        /// 缩放过的图文字边缘会发虚：B 的一行落在 A 相邻 ±rowSlack 行的灰度范围内即算对上。
        /// 原尺寸截图用 0（逐行比较）。
        var rowSlack = 0
    }

    private static let columns = RowSignature.columns

    /// 先按严格的固定栏匹配；对不上再放宽固定栏里的局部变化，并按缩放图容忍 ±1 行。
    static func match(_ a: RowSignature, _ b: RowSignature,
                      configuration c: Configuration = .init()) -> Result {
        let strict = matchOnce(a, b, configuration: c)
        guard strict == .noOverlap else { return strict }
        var tolerant = c
        tolerant.barCellTolerance = 0.25
        tolerant.barGapFraction = 0.004
        tolerant.rowSlack = max(1, c.rowSlack)
        return matchOnce(a, b, configuration: tolerant)
    }

    private static func matchOnce(_ a: RowSignature, _ b: RowSignature,
                                  configuration c: Configuration) -> Result {
        guard a.height == b.height, a.height > 0 else { return .noOverlap }
        let height = a.height
        let statusRows = Int(Double(height) * c.statusBarFraction)

        // 整张几乎相同。
        var differing = 0
        for y in statusRows..<height where rowDifference(a, y, b, y, slack: c.rowSlack) > c.rowTolerance {
            differing += 1
        }
        if Double(differing) <= Double(height) * c.duplicateFraction { return .duplicate }

        let (header, footer) = fixedBars(a, b, configuration: c)
        let minOverlap = max(c.minOverlapRows, Int(Double(height) * c.minOverlapFraction))
        let minTextured = max(c.minTexturedRows, Int(Double(height) * c.minTexturedFraction))
        let maxOffset = height - header - footer - minOverlap
        guard maxOffset >= 0 else { return .noOverlap }

        let texturedA = textureMap(a, configuration: c)
        let texturedB = textureMap(b, configuration: c)
        let marginTop = max(header, Int(Double(height) * c.topMarginFraction))
        let marginBottom = max(footer, Int(Double(height) * c.bottomMarginFraction))

        func score(_ d: Int, _ low: Int, _ high: Int, _ step: Int) -> Score? {
            guard high - low >= minOverlap else { return nil }
            var textured = 0, bad = 0, total = 0
            var y = low
            while y < high {
                if texturedB[y] || texturedA[y + d] {
                    textured += 1
                    let difference = rowDifference(a, y + d, b, y)
                    total += difference
                    if difference > c.rowTolerance,
                       c.rowSlack == 0
                        || rowDifference(a, y + d, b, y, slack: c.rowSlack) > c.rowTolerance {
                        bad += 1
                    }
                }
                y += step
            }
            guard textured > 0, textured * step >= minTextured else { return nil }
            return Score(offset: d, error: Double(bad) / Double(textured),
                         mean: Double(total) / Double(textured))
        }

        // 优先只看两张都不在栏区的行；重叠太小时退回到检测出的固定栏之间。
        func evaluate(_ d: Int, step: Int) -> Score? {
            score(d, marginTop, height - marginBottom - d, step)
                ?? score(d, header, height - footer - d, step)
        }

        var coarse: [Score] = []
        coarse.reserveCapacity(maxOffset + 1)
        for d in 0...maxOffset {
            if Task.isCancelled { return .noOverlap }
            if let s = evaluate(d, step: c.coarseStride) { coarse.append(s) }
        }
        coarse.sort()

        var candidates = Set<Int>()
        for s in coarse.prefix(c.refineCandidates) {
            for d in (s.offset - 2)...(s.offset + 2) where d >= 0 && d <= maxOffset {
                candidates.insert(d)
            }
        }
        let fine = candidates.compactMap { evaluate($0, step: 1) }.sorted()
        guard let best = fine.first, best.error <= c.maxError else { return .noOverlap }

        if let second = fine.first(where: { abs($0.offset - best.offset) > 3 }) {
            guard second.error - best.error >= c.minSeparation,
                  second.error >= best.error * c.minSeparationRatio
            else { return .noOverlap }
        }
        if best.offset == 0 { return .duplicate }

        let cut = chooseCut(a, b, offset: best.offset, headerRows: header, footerRows: footer,
                            configuration: c)
        return .matched(offset: best.offset, cutInB: cut, headerRows: header, footerRows: footer,
                        error: best.error)
    }

    /// 在重叠区中部附近挑局部差最小的行作为切口（返回 B 中的行号）。
    static func chooseCut(_ a: RowSignature, _ b: RowSignature, offset d: Int,
                          headerRows: Int, footerRows: Int, minimumCut: Int = 0,
                          configuration c: Configuration = .init()) -> Int {
        let height = a.height
        var low = max(headerRows, Int(Double(height) * c.topMarginFraction))
        var high = height - max(footerRows, Int(Double(height) * c.bottomMarginFraction)) - d
        if high < low {
            low = headerRows
            high = height - footerRows - d
        }
        low = max(low, minimumCut)
        // 起始行晚于可用的结束行时，切在起始处（上图贡献 0 行，不出现负高度）。
        if high < low { return min(max(minimumCut, 0), height - d) }

        let middle = (low + high) / 2
        let span = max(1, (high - low) / 2)
        let window = 4
        var bestRow = middle
        var bestCost = Double.greatestFiniteMagnitude
        for y in low...high {
            var sum = 0, count = 0
            for k in (y - window)...(y + window) where k >= 0 && k + d < height && k < height {
                sum += rowDifference(a, k + d, b, k, slack: c.rowSlack)
                count += 1
            }
            let cost = Double(sum) / Double(max(count, 1)) + Double(abs(y - middle)) / Double(span)
            if cost < bestCost {
                bestCost = cost
                bestRow = y
            }
        }
        return bestRow
    }

    private struct Score: Comparable {
        let offset: Int
        let error: Double
        let mean: Double
        static func < (l: Score, r: Score) -> Bool {
            (l.error, l.mean, l.offset) < (r.error, r.mean, r.offset)
        }
    }

    static func fixedBars(_ a: RowSignature, _ b: RowSignature,
                          configuration c: Configuration = .init()) -> (header: Int, footer: Int) {
        let height = a.height
        let statusRows = Int(Double(height) * c.statusBarFraction)
        let limit = Int(Double(height) * c.maxBarFraction)

        if c.barCellTolerance > 0 {
            let allowed = Int(Double(columns) * c.barCellTolerance)
            let gap = Int(Double(height) * c.barGapFraction)
            func extent(from start: Int, row: (Int) -> Int) -> Int {
                var size = start
                for i in start..<limit {
                    let y = row(i)
                    if differingCells(a, y, b, y, configuration: c) <= allowed {
                        size = i + 1
                    } else if i - size >= gap {
                        break
                    }
                }
                return size
            }
            // 状态栏区域里时钟、灵动岛变化很大，从它下面开始数。
            return (extent(from: statusRows) { $0 }, extent(from: 0) { height - 1 - $0 })
        }

        var header = 0
        for y in 0..<limit {
            if rowDifference(a, y, b, y, slack: c.rowSlack) <= c.rowTolerance {
                header = y + 1
            } else if y >= statusRows {
                break
            }
        }
        var footer = 0
        while footer < limit,
              rowDifference(a, height - 1 - footer, b, height - 1 - footer,
                            slack: c.rowSlack) <= c.rowTolerance {
            footer += 1
        }
        return (header, footer)
    }

    private static func differingCells(_ a: RowSignature, _ ya: Int, _ b: RowSignature, _ yb: Int,
                                       configuration c: Configuration) -> Int {
        (0..<columns).reduce(0) { count, k in
            let difference = abs(Int(a.values[ya * columns + k]) - Int(b.values[yb * columns + k]))
            return count + (difference > c.rowTolerance ? 1 : 0)
        }
    }

    /// 两行 32 格里的最大灰度差。用最大值而不是均值，编号这类局部差异才不会被抹平。
    private static func rowDifference(_ a: RowSignature, _ ya: Int,
                                      _ b: RowSignature, _ yb: Int, slack: Int = 0) -> Int {
        a.values.withUnsafeBufferPointer { pa in
            b.values.withUnsafeBufferPointer { pb in
                var result = 0
                let i = ya * columns, j = yb * columns
                for k in 0..<columns {
                    var low = Int(pa[i + k]), high = low
                    if slack > 0 {
                        for y in max(0, ya - slack)...min(a.height - 1, ya + slack) {
                            low = min(low, Int(pa[y * columns + k]))
                            high = max(high, Int(pa[y * columns + k]))
                        }
                    }
                    let value = Int(pb[j + k])
                    result = max(result, low - value, value - high)
                }
                return result
            }
        }
    }

    private static func textureMap(_ s: RowSignature, configuration c: Configuration) -> [Bool] {
        (0..<s.height).map { y in
            let row = s.values[(y * columns)..<((y + 1) * columns)]
            if Int(row.max()!) - Int(row.min()!) > c.textureSpread { return true }
            return y > 0 && rowDifference(s, y, s, y - 1) > c.textureStep
        }
    }
}
