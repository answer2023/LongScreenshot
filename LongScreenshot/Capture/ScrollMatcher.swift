import Foundation

/// 求两帧之间的滚动位移 d：当前帧第 y 行等于参考帧第 y+d 行。d 可正可负。
struct ScrollMatcher {
    var cellTolerance: UInt8 = 10
    var maxError = 0.25
    /// 预测位置附近的结果误差不超过它才直接采用，否则全范围再搜一次。
    var confidentError = 0.08
    /// 全范围搜索时，次优与最优的误差差距小于它视为有歧义。
    var separation = 0.03
    var minOverlapFraction = 0.06
    var minOverlapRows = 48
    var minTexturedCells = 150
    /// 预测位置附近误差稍高（广告换了画面）时，要比窗口里其他位置好出这么多才采用。
    var prominence = 0.2
    /// 全范围搜索没有位置预测撑腰，误差要更低。
    var maxGlobalError = 0.1
    /// 全范围搜索时，重叠里有内容的格子至少占整屏的这个比例。
    var minEvidenceFraction = 0.15
    /// 跟丢之后要更多：换到版式相同的另一页时，不能误认成原来那页。
    var minEvidenceFractionWhenLost = 0.4
    /// 全范围搜索时，证据比最优多出这个倍数、误差也合格的位置，视为有歧义。
    var evidenceRatio = 1.5
    /// 全范围搜索要求更大的重叠：只靠窄窄一条重叠，撞上相同内容的机会太大。
    var minGlobalOverlapFraction = 0.2
    var coarseStride = 4

    struct Match: Equatable {
        let offset: Double
        let error: Double
    }

    private struct Score {
        let offset: Int
        let error: Double
        let mean: Double
        /// 按全分辨率折算的有内容格子数。
        let evidence: Int
    }

    /// reachable：手指来得及滑到的位移范围，全范围搜索不超出它。
    /// excludeTop / excludeBottom：固定栏（或栏未知时的上下边缘），不作证据。
    func match(reference: ReferenceSignature, current: FrameSignature, predicted: Int,
               reachable: ClosedRange<Int>, isLost: Bool,
               excludeTop: Int, excludeBottom: Int) -> Match? {
        let height = current.height
        guard reference.signature.height == height else { return nil }
        let low = excludeTop, high = height - excludeBottom
        let minOverlap = max(minOverlapRows, Int(Double(height) * minOverlapFraction))
        let limit = high - low - minOverlap
        guard limit >= 0 else { return nil }

        func score(_ d: Int, step: Int) -> Score? {
            self.score(d, reference: reference, current: current, low: low, high: high,
                       step: step, minOverlap: minOverlap)
        }

        func refine(_ coarse: [Score], count: Int, within range: ClosedRange<Int>) -> [Score] {
            var offsets = Set<Int>()
            for candidate in coarse.sorted(by: { $0.error < $1.error }).prefix(count) {
                for d in (candidate.offset - 2)...(candidate.offset + 2) where range.contains(d) {
                    offsets.insert(d)
                }
            }
            return offsets.compactMap { score($0, step: 1) }
        }

        let total = evidence(in: current, rows: low..<high)
        let minEvidence = Int(Double(total) * (isLost ? minEvidenceFractionWhenLost : minEvidenceFraction))

        // 1. 预测位置附近。跟丢后预测是旧的，证据不够不能直接采用。
        let window = 48 + abs(predicted) / 4
        let from = max(-limit, min(predicted - window, limit))
        let to = min(limit, max(predicted + window, -limit))
        let coarseNear = stride(from: from, through: to, by: 1).compactMap { score($0, step: coarseStride) }
        let near = refine(coarseNear, count: 6, within: -limit...limit)
        if let best = pick(near), best.error <= confidentError, !isLost || best.evidence >= minEvidence {
            // 窗口内有多个接近的峰（重复条目）时取离预测最近的。
            let peaks = near.filter { $0.error <= best.error + separation }
            let nearest = peaks.min { abs($0.offset - predicted) < abs($1.offset - predicted) }!
            let cluster = near.filter { abs($0.offset - nearest.offset) <= 2 }
            return refined(pick(cluster)!, score: { score($0, step: 1) })
        }
        if let best = pick(near), best.error <= maxError, best.evidence >= minEvidence,
           !coarseNear.contains(where: { abs($0.offset - best.offset) > 8 && $0.error < best.error + prominence }) {
            return refined(best, score: { score($0, step: 1) })
        }

        // 2. 全范围。
        let globalLimit = high - low - max(minOverlap, Int(Double(high - low) * minGlobalOverlapFraction))
        guard globalLimit >= 0 else { return nil }
        var coarse: [Score] = []
        coarse.reserveCapacity(2 * globalLimit + 1)
        let range = max(-globalLimit, reachable.lowerBound)...max(-globalLimit, reachable.lowerBound, min(globalLimit, reachable.upperBound))
        for d in range where abs(d) <= globalLimit && reachable.contains(d) {
            if let s = score(d, step: coarseStride), s.evidence >= minEvidence { coarse.append(s) }
        }
        let fine = refine(coarse, count: 24, within: range)
        // 粗搜隔行取样，证据可能高估，全分辨率下再核一次。
        guard let best = pick(fine), best.error <= maxGlobalError, best.evidence >= minEvidence else { return nil }
        if fine.contains(where: {
            abs($0.offset - best.offset) > 4 && ($0.error < best.error + separation
                || $0.error <= maxError && Double($0.evidence) > Double(best.evidence) * evidenceRatio)
        }) {
            return nil
        }
        return refined(best, score: { score($0, step: 1) })
    }

    /// 误差接近最小的里面，挑逐格平均差最小的。
    private func pick(_ scores: [Score]) -> Score? {
        guard let least = scores.map(\.error).min() else { return nil }
        return scores.filter { $0.error <= least + 0.02 }
            .min { ($0.mean, $0.offset) < ($1.mean, $1.offset) }
    }

    /// 抛物线插值得到亚像素位移，避免舍入误差逐段累积。
    private func refined(_ best: Score, score: (Int) -> Score?) -> Match {
        var offset = Double(best.offset)
        if let before = score(best.offset - 1), let after = score(best.offset + 1) {
            let curve = before.mean - 2 * best.mean + after.mean
            if curve > 0 {
                offset += min(max(0.5 * (before.mean - after.mean) / curve, -0.5), 0.5)
            }
        }
        return Match(offset: offset, error: best.error)
    }

    private func score(_ d: Int, reference: ReferenceSignature, current: FrameSignature,
                       low: Int, high: Int, step: Int, minOverlap: Int) -> Score? {
        let start = max(low, low - d), end = min(high, high - d)
        guard end - start >= minOverlap else { return nil }
        let tolerance = cellTolerance
        let columns = FrameSignature.columns
        var textured = 0, bad = 0, total = 0
        current.values.withUnsafeBufferPointer { values in
            current.texture.withUnsafeBufferPointer { texture in
                reference.signature.values.withUnsafeBufferPointer { other in
                    reference.signature.texture.withUnsafeBufferPointer { otherTexture in
                        reference.low.withUnsafeBufferPointer { lows in
                            reference.high.withUnsafeBufferPointer { highs in
                                var y = start
                                while y < end {
                                    let i = y &* columns, j = (y &+ d) &* columns
                                    let v = values.baseAddress! + i, t = texture.baseAddress! + i
                                    let o = other.baseAddress! + j, u = otherTexture.baseAddress! + j
                                    let low = lows.baseAddress! + j, high = highs.baseAddress! + j
                                    var rowTextured: UInt8 = 0, rowBad: UInt8 = 0
                                    var rowTotal: UInt16 = 0
                                    for k in 0..<32 {
                                        let used = t[k] | u[k]
                                        let value = v[k]
                                        let under = max(low[k], value) &- value
                                        let over = value &- min(high[k], value)
                                        rowTextured &+= used
                                        rowBad &+= used & (max(under, over) > tolerance ? 1 : 0)
                                        rowTotal &+= UInt16(FrameSignature.distance(value, o[k]) & (0 &- used))
                                    }
                                    textured &+= Int(rowTextured)
                                    bad &+= Int(rowBad)
                                    total &+= Int(rowTotal)
                                    y &+= step
                                }
                            }
                        }
                    }
                }
            }
        }
        guard textured > 0, textured * step >= minTexturedCells else { return nil }
        return Score(offset: d, error: Double(bad) / Double(textured),
                     mean: Double(total) / Double(textured), evidence: textured * step)
    }

    private func evidence(in signature: FrameSignature, rows: Range<Int>) -> Int {
        let columns = FrameSignature.columns
        return signature.texture[rows.lowerBound * columns..<rows.upperBound * columns]
            .reduce(0) { $0 + Int($1) }
    }
}
