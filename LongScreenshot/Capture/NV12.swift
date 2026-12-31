import Foundation

/// 一帧 NV12 画面的只读视图。指针只在调用期间有效。
struct NV12Frame {
    enum Matrix { case bt601, bt709 }

    let width: Int
    let height: Int
    let y: UnsafePointer<UInt8>
    let yStride: Int
    let cbcr: UnsafePointer<UInt8>
    let cbcrStride: Int
    var fullRange = false
    var matrix = Matrix.bt601
}

/// 帧像素的自有拷贝，缓冲分配一次反复使用。
final class NV12Buffer {
    let width: Int
    let height: Int
    private let chromaRowBytes: Int
    private let y: UnsafeMutablePointer<UInt8>
    private let cbcr: UnsafeMutablePointer<UInt8>
    private var fullRange = false
    private var matrix = NV12Frame.Matrix.bt601

    init(width: Int, height: Int) {
        self.width = width
        self.height = height
        chromaRowBytes = (width + 1) / 2 * 2
        y = .allocate(capacity: width * height)
        cbcr = .allocate(capacity: chromaRowBytes * ((height + 1) / 2))
    }

    convenience init(_ frame: NV12Frame) {
        self.init(width: frame.width, height: frame.height)
        copy(frame)
    }

    deinit {
        y.deallocate()
        cbcr.deallocate()
    }

    func copy(_ frame: NV12Frame) {
        precondition(frame.width == width && frame.height == height)
        for row in 0..<height {
            (y + row * width).update(from: frame.y + row * frame.yStride, count: width)
        }
        for row in 0..<(height + 1) / 2 {
            (cbcr + row * chromaRowBytes).update(from: frame.cbcr + row * frame.cbcrStride,
                                                 count: min(chromaRowBytes, frame.cbcrStride))
        }
        fullRange = frame.fullRange
        matrix = frame.matrix
    }

    var frame: NV12Frame {
        NV12Frame(width: width, height: height, y: UnsafePointer(y), yStride: width,
                  cbcr: UnsafePointer(cbcr), cbcrStride: chromaRowBytes,
                  fullRange: fullRange, matrix: matrix)
    }
}

enum NV12Converter {
    /// 把 rows 这几行转成 RGB8，写到 out（长度至少 rows.count * width * 3）。
    /// 色度按帧内绝对行号取，起始行是奇数也对齐。
    static func convert(_ frame: NV12Frame, rows: Range<Int>, into out: UnsafeMutablePointer<UInt8>) {
        // 16 位定点系数。
        let yScale: Int32, yOffset: Int32, rv: Int32, gu: Int32, gv: Int32, bu: Int32
        func fixed(_ value: Double) -> Int32 { Int32((value * 65536).rounded()) }
        switch (frame.fullRange, frame.matrix) {
        case (false, .bt601): (rv, gu, gv, bu) = (fixed(1.596027), fixed(0.391762), fixed(0.812968), fixed(2.017232))
        case (false, .bt709): (rv, gu, gv, bu) = (fixed(1.792741), fixed(0.213249), fixed(0.532909), fixed(2.112402))
        case (true, .bt601): (rv, gu, gv, bu) = (fixed(1.402), fixed(0.344136), fixed(0.714136), fixed(1.772))
        case (true, .bt709): (rv, gu, gv, bu) = (fixed(1.5748), fixed(0.187324), fixed(0.468124), fixed(1.8556))
        }
        yScale = frame.fullRange ? 65536 : fixed(255.0 / 219.0)
        yOffset = frame.fullRange ? 0 : 16

        @inline(__always) func clamp(_ value: Int32) -> UInt8 {
            UInt8(truncatingIfNeeded: min(max(value >> 16, 0), 255))
        }
        var target = out
        for row in rows {
            let luma = frame.y + row * frame.yStride
            let chroma = frame.cbcr + (row / 2) * frame.cbcrStride
            var x = 0
            while x < frame.width {
                // 奇数宽度的最后一列不能读过色度行尾。
                let pair = min(x & ~1, frame.cbcrStride - 2)
                let cb = Int32(chroma[pair]) - 128
                let cr = Int32(chroma[pair + 1]) - 128
                let r = rv * cr + 32768
                let g = -gu * cb - gv * cr + 32768
                let b = bu * cb + 32768
                for _ in 0..<min(2, frame.width - x) {
                    let l = (Int32(luma[x]) - yOffset) * yScale
                    target[0] = clamp(l + r)
                    target[1] = clamp(l + g)
                    target[2] = clamp(l + b)
                    target += 3
                    x += 1
                }
            }
        }
    }
}
