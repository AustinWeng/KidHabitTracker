import SwiftUI
import UIKit

/// 測試用：把 SwiftUI view 用 `ImageRenderer` 畫成點陣圖，讀像素做版面判斷
/// （幾行字、每行的墨跡寬度、色帶下緣在哪）。1.17 版面修正的單元測試共用。
@MainActor
struct RenderedPixels {
    let width: Int
    let height: Int
    let scale: CGFloat
    private let bytes: [UInt8]

    init?<V: View>(_ view: V, scale: CGFloat = 2) {
        let renderer = ImageRenderer(content: view)
        renderer.scale = scale
        guard let cg = renderer.cgImage else { return nil }
        let w = cg.width, h = cg.height
        var buffer = [UInt8](repeating: 0, count: w * h * 4)
        let drawn: Bool = buffer.withUnsafeMutableBytes { raw in
            guard let ctx = CGContext(
                data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { return nil }
        width = w
        height = h
        self.scale = scale
        bytes = buffer
    }

    /// (r, g, b, a)，0–255，第 0 列在最上面。
    func rgba(_ x: Int, _ y: Int) -> (r: Int, g: Int, b: Int, a: Int) {
        let i = (y * width + x) * 4
        return (Int(bytes[i]), Int(bytes[i + 1]), Int(bytes[i + 2]), Int(bytes[i + 3]))
    }

    /// 透明底上的墨跡（alpha 夠高）。
    func isInk(_ x: Int, _ y: Int) -> Bool { rgba(x, y).a > 60 }

    /// 有墨跡的列分成幾段（每段＝一行字），回傳每段的 (上緣, 下緣) 像素列。
    func inkBands() -> [(top: Int, bottom: Int)] {
        var bands: [(Int, Int)] = []
        var start: Int?
        for y in 0..<height {
            let has = (0..<width).contains { isInk($0, y) }
            if has, start == nil { start = y }
            if !has, let s = start { bands.append((s, y - 1)); start = nil }
        }
        if let s = start { bands.append((s, height - 1)) }
        return bands
    }

    /// 某幾列之間墨跡的左右範圍寬度（像素）。
    func inkWidth(rows: ClosedRange<Int>) -> Int {
        var minX = Int.max, maxX = Int.min
        for y in rows {
            for x in 0..<width where isInk(x, y) {
                minX = min(minX, x)
                maxX = max(maxX, x)
            }
        }
        return maxX >= minX ? maxX - minX + 1 : 0
    }

    /// 兩張圖尺寸相同、每個像素都一樣。
    func samePixels(as other: RenderedPixels) -> Bool {
        width == other.width && height == other.height && bytes == other.bytes
    }

    /// 和指定顏色（0–255）每個通道都差在 `tolerance` 以內。
    func matches(_ x: Int, _ y: Int, _ color: (Int, Int, Int), tolerance: Int = 3) -> Bool {
        let p = rgba(x, y)
        return abs(p.r - color.0) <= tolerance && abs(p.g - color.1) <= tolerance && abs(p.b - color.2) <= tolerance
    }
}
