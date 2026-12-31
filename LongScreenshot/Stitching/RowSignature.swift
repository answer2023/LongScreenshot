import CoreGraphics

/// 一张图的行特征：灰度，保持全高，每行横向均值降采样到 32 格。
struct RowSignature: Sendable {
    static let columns = 32
    /// 右侧被忽略的宽度比例，避免滚动条干扰。
    static let ignoredRightFraction = 0.04

    let height: Int
    /// 按行排列，长度 = height * columns。
    let values: [UInt8]

    init(height: Int, values: [UInt8]) {
        precondition(values.count == height * Self.columns)
        self.height = height
        self.values = values
    }

    init(image: CGImage) throws {
        let width = image.width
        let height = image.height
        let used = max(Self.columns, Int(Double(width) * (1 - Self.ignoredRightFraction)))
        guard width >= Self.columns, height > 0 else { throw StitchError.imageTooSmall }

        var gray = [UInt8](repeating: 0, count: width * height)
        let drawn = gray.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: width, height: height,
                bitsPerComponent: 8, bytesPerRow: width,
                space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { return false }
            context.interpolationQuality = .none
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { throw StitchError.outOfMemory }

        var values = [UInt8](repeating: 0, count: height * Self.columns)
        for y in 0..<height {
            let row = y * width
            for c in 0..<Self.columns {
                let start = c * used / Self.columns
                let end = (c + 1) * used / Self.columns
                var sum = 0
                for x in start..<end { sum += Int(gray[row + x]) }
                values[y * Self.columns + c] = UInt8(sum / (end - start))
            }
        }
        self.init(height: height, values: values)
    }
}
