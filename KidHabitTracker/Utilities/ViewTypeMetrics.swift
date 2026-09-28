#if DEBUG
import Foundation

/// 1.17.0 (1) 真機當機（主執行緒堆疊溢位）的量測工具。
///
/// 真機主執行緒堆疊只有 1 MB（模擬器 8 MB）。SwiftUI 畫面的具體型別（`ModifiedContent<…>`
/// 一層包一層、`some View` 計算屬性會被整個攤進外層型別）越深，Swift runtime 第一次用
/// mangled name 實例化型別時 `decodeMangledType` 的遞迴就越深；深到一個程度就在 UIKit／
/// SwiftUI 已經很深的渲染堆疊上把最後幾百 KB 用完（`SettingsView.listWithSheet` 在
/// iPhone 15 Pro／iOS 27.0 上實際發生）。
///
/// 這裡只做量測：帶 `-typeMetrics` 啟動時，各大畫面在 onAppear 把 `_typeName(type(of:))`
/// 的長度、泛型巢狀深度（`<`／`(` 的最大巢狀）、`ModifiedContent` 層數寫到
/// `tmp/typeMetrics/<label>.txt`，供 `stack117` 的腳本讀出來當基準。Release 不編這個檔。
enum ViewTypeMetrics {
    static var isRequested: Bool {
        ProcessInfo.processInfo.arguments.contains("-typeMetrics")
    }

    struct Entry {
        let label: String
        let length: Int
        let depth: Int
        let modifiedContentCount: Int
        let typeName: String

        var summaryLine: String {
            "\(label)\tlength=\(length)\tdepth=\(depth)\tmodifiedContent=\(modifiedContentCount)"
        }
    }

    /// 量一個值的動態型別。`some View` 計算屬性傳進來時拿到的是解開後的完整具體型別。
    static func measure<V>(_ label: String, _ value: V) -> Entry {
        let name = _typeName(type(of: value), qualified: false)
        var depth = 0
        var maxDepth = 0
        for byte in name.utf8 {
            switch byte {
            case UInt8(ascii: "<"), UInt8(ascii: "("):
                depth += 1
                maxDepth = max(maxDepth, depth)
            case UInt8(ascii: ">"), UInt8(ascii: ")"):
                depth -= 1
            default:
                break
            }
        }
        let modified = name.components(separatedBy: "ModifiedContent<").count - 1
        return Entry(label: label, length: name.utf8.count, depth: maxDepth,
                     modifiedContentCount: modified, typeName: name)
    }

    /// 寫檔（一個畫面一個檔，重複 onAppear 會覆寫）。同時 print 摘要行，方便看 console。
    static func record(_ screen: String, _ entries: [Entry]) {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("typeMetrics", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var text = ""
        for entry in entries {
            text += entry.summaryLine + "\n"
            print("[typeMetrics] \(screen): \(entry.summaryLine)")
        }
        text += "\n"
        for entry in entries {
            text += "=== \(entry.label) ===\n\(entry.typeName)\n\n"
        }
        try? text.write(to: dir.appendingPathComponent("\(screen).txt"), atomically: true, encoding: .utf8)
    }
}
#endif
