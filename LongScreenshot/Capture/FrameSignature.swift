import Foundation

/// 亮度平面的行特征：每行横向 32 格均值，忽略右侧 4%（滚动条）。按行紧排，长度 = 高 × 32。
/// 比较都写成定长 32 的简单循环，让编译器自动向量化（泛型 SIMD32 实测慢两个数量级）。
struct FrameSignature: Sendable {
    static let columns = 32
    static let ignoredRightFraction = 0.04
    /// 与上一行差超过它，算有纹理。竖直的边上下移动看不出差别，不能当位移的证据，所以不看左右。
    static let textureStep: UInt8 = 6
    /// 变化处上下这么多行也算有纹理。
    static let textureReach = 6

    let height: Int
    let values: [UInt8]
    /// 有纹理的格为 1，否则 0。
    let texture: [UInt8]

    init(y: UnsafePointer<UInt8>, width: Int, height: Int, stride: Int) {
        let columns = Self.columns
        let used = max(columns, Int(Double(width) * (1 - Self.ignoredRightFraction)))
        var bounds = [Int](repeating: 0, count: columns + 1)
        for c in 0...columns { bounds[c] = c * used / columns }
        // 格子够宽时隔一个像素取样。
        let step = used / columns >= 8 ? 2 : 1

        let values = [UInt8](unsafeUninitializedCapacity: height * columns) { out, count in
            bounds.withUnsafeBufferPointer { bounds in
                for row in 0..<height {
                    let line = y + row * stride
                    for c in 0..<columns {
                        var sum = 0, n = 0
                        var x = bounds[c]
                        while x < bounds[c + 1] {
                            sum &+= Int(line[x])
                            n &+= 1
                            x &+= step
                        }
                        out[row * columns + c] = UInt8(truncatingIfNeeded: sum / max(n, 1))
                    }
                }
            }
            count = height * columns
        }

        var texture = [UInt8](repeating: 0, count: height * columns)
        values.withUnsafeBufferPointer { values in
            texture.withUnsafeMutableBufferPointer { out in
                let limit = Self.textureStep
                // 每格还要再标记几行。
                var remaining = [Int](repeating: 0, count: columns)
                for row in 1..<max(height, 1) {
                    let line = values.baseAddress! + row * columns
                    let above = line - columns
                    for c in 0..<columns {
                        if Self.distance(line[c], above[c]) > limit {
                            // 上一个变化就在附近时，前面几行已经标过。
                            let from = max(0, row - Self.textureReach + remaining[c])
                            for back in min(from, row)...row { out[back * columns + c] = 1 }
                            remaining[c] = Self.textureReach
                        } else if remaining[c] > 0 {
                            out[row * columns + c] = 1
                            remaining[c] -= 1
                        }
                    }
                }
            }
        }
        self.height = height
        self.values = values
        self.texture = texture
    }

    init(_ frame: NV12Frame) {
        self.init(y: frame.y, width: frame.width, height: frame.height, stride: frame.yStride)
    }

    @inline(__always)
    static func distance(_ a: UInt8, _ b: UInt8) -> UInt8 {
        max(a, b) &- min(a, b)
    }

    /// 与另一帧同位置相差超过 tolerance 的格子占比。
    func changedFraction(from other: FrameSignature, tolerance: UInt8 = 3) -> Double {
        guard other.height == height, height > 0 else { return 1 }
        var changed = 0
        values.withUnsafeBufferPointer { a in
            other.values.withUnsafeBufferPointer { b in
                for i in 0..<a.count {
                    changed &+= Self.distance(a[i], b[i]) > tolerance ? 1 : 0
                }
            }
        }
        return Double(changed) / Double(values.count)
    }
}

/// 参考帧：另存相邻 ±1 行的最小 / 最大值，容忍缩放带来的半像素相位差。
struct ReferenceSignature: Sendable {
    let signature: FrameSignature
    let low: [UInt8]
    let high: [UInt8]

    init(_ signature: FrameSignature) {
        self.signature = signature
        let columns = FrameSignature.columns
        let values = signature.values
        var low = values, high = values
        values.withUnsafeBufferPointer { values in
            low.withUnsafeMutableBufferPointer { low in
                high.withUnsafeMutableBufferPointer { high in
                    for i in 0..<values.count {
                        if i >= columns {
                            low[i] = min(low[i], values[i - columns])
                            high[i] = max(high[i], values[i - columns])
                        }
                        if i + columns < values.count {
                            low[i] = min(low[i], values[i + columns])
                            high[i] = max(high[i], values[i + columns])
                        }
                    }
                }
            }
        }
        self.low = low
        self.high = high
    }
}
