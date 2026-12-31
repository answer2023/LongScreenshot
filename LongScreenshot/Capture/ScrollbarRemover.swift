import Foundation

/// 识别右缘的滚动指示条（约 3pt 宽、距右边约 3pt），写出时用两侧颜色补掉。
/// 只在右缘这一小条背景单一、且细竖条足够长时才动手，背景复杂时一律不动。
enum ScrollbarRemover {
    struct Bar: Equatable {
        var rows: Range<Int>
        var columns: ClosedRange<Int>
    }

    private static let contrast = 12
    private static let flatness = 8

    static func find(in frame: NV12Frame) -> [Bar] {
        let width = frame.width
        // 检查范围只取右缘约 8pt，正文通常离右边 16pt 以上。
        let region = max(16, width * 26 / 1000)
        guard width > region * 4 else { return [] }
        let minWidth = max(3, width * 5 / 1000), maxWidth = max(6, width * 12 / 1000)
        let minLength = max(24, width / 20)

        /// 这一行右缘除了一条细线以外都是同一个底色时，返回细线所在列。
        func run(in row: Int) -> ClosedRange<Int>? {
            let line = frame.y + row * frame.yStride
            let edge = Int(line[width - 1])
            let start = width - region
            guard abs(Int(line[start - 1]) - edge) <= flatness else { return nil }
            var first = -1, last = -1
            for x in start..<width {
                let difference = abs(Int(line[x]) - edge)
                if difference > contrast {
                    if first < 0 { first = x } else if x > last + 1 { return nil }
                    last = x
                }
            }
            guard first > start, last < width - 2, (minWidth...maxWidth).contains(last - first + 1)
            else { return nil }
            for x in start..<width where x < first - 1 || x > last + 1 {
                if abs(Int(line[x]) - edge) > flatness { return nil }
            }
            return first...last
        }

        var bars: [Bar] = []
        var open: Bar?
        func close() {
            if let bar = open, bar.rows.count >= minLength { bars.append(bar) }
            open = nil
        }
        for row in 0..<frame.height {
            guard let columns = run(in: row) else {
                close()
                continue
            }
            if let bar = open, abs(bar.columns.lowerBound - columns.lowerBound) <= 1,
               abs(bar.columns.upperBound - columns.upperBound) <= 1 {
                open = Bar(rows: bar.rows.lowerBound..<row + 1,
                           columns: min(bar.columns.lowerBound, columns.lowerBound)...max(bar.columns.upperBound, columns.upperBound))
            } else {
                close()
                open = Bar(rows: row..<row + 1, columns: columns)
            }
        }
        close()
        // 两端是圆头（比中段窄、对比弱），上下各多盖几行。
        let cap = maxWidth
        return bars.map {
            Bar(rows: max(0, $0.rows.lowerBound - cap)..<min(frame.height, $0.rows.upperBound + cap),
                columns: $0.columns)
        }
    }

    /// pixels 是 rows 对应的紧排 RGB8。
    static func erase(_ bars: [Bar], from pixels: UnsafeMutablePointer<UInt8>, rows: Range<Int>, width: Int) {
        for bar in bars {
            let left = max(0, bar.columns.lowerBound - 3), right = min(width - 1, bar.columns.upperBound + 3)
            for row in bar.rows.clamped(to: rows) {
                let line = pixels + (row - rows.lowerBound) * width * 3
                // 圆头延伸出来的行可能压到别的内容：两侧颜色不接近就跳过。
                guard (0..<3).allSatisfy({ abs(Int(line[left * 3 + $0]) - Int(line[right * 3 + $0])) <= flatness })
                else { continue }
                for x in (left + 1)..<right {
                    for channel in 0..<3 {
                        let a = Int(line[left * 3 + channel]), b = Int(line[right * 3 + channel])
                        line[x * 3 + channel] = UInt8(a + (b - a) * (x - left) / (right - left))
                    }
                }
            }
        }
    }
}
