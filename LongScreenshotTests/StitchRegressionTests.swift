import CoreGraphics
import CryptoKit
import Foundation
import Testing
@testable import LongScreenshot

private final class BundleToken {}

/// 输出像素的 SHA-256（前 16 个十六进制字符），附带尺寸。
private func fingerprint(_ image: CGImage) -> String {
    let data = image.dataProvider!.data! as Data
    var hasher = SHA256()
    for y in 0..<image.height {
        let start = y * image.bytesPerRow
        hasher.update(data: data[start..<start + image.width * 4])
    }
    let hex = hasher.finalize().prefix(8).map { String(format: "%02x", $0) }.joined()
    return String(image.width) + "x" + String(image.height) + " " + hex
}

/// 拆成“算方案 + 渲染”之前记录下的输出指纹，自动拼接必须逐像素不变。
/// 合成图的指纹和系统的绘图实现有关，换系统版本后如果只有它们变了，需要重新记录。
struct StitchRegressionTests {
    @Test func outputIsPixelIdentical() async throws {
        let fixtures = try ["a1", "a2", "a3"].map { name in
            let url = try #require(Bundle(for: BundleToken.self).url(forResource: name, withExtension: "png"))
            return try ImageStitcher.decode(try Data(contentsOf: url), index: 0)
        }
        var lines = ["fixtures " + fingerprint(try await stitch(fixtures).image)]
        lines.append("reversed " + fingerprint(try await stitch(fixtures.reversed()).image))
        for (name, seed, offsets, chrome) in [
            ("opaque", UInt64(2), [100, 503], Chrome.opaque),
            ("translucent", 3, [0, 389, 801], Chrome(kind: .translucent)),
            ("tiny", 12, [0, 40, 80, 120, 520], Chrome.opaque),
            ("duplicate", 9, [0, 0, 420], Chrome.opaque),
        ] {
            let page = tallPage(seed: seed)
            let shots = offsets.map { screenshot(page, offset: $0, chrome: chrome) }
            lines.append(name + " " + fingerprint(try await stitch(shots).image))
        }
        #expect(lines == [
            "fixtures 1206x3653 c78e741ffe18b689",
            "reversed 1206x3653 c78e741ffe18b689",
            "opaque 400x1303 695706dccc193e11",
            "translucent 400x1701 4a2dcec026791b3a",
            "tiny 400x1420 851c11d5fe731084",
            "duplicate 400x1320 719162207859d588",
        ])
    }
}
