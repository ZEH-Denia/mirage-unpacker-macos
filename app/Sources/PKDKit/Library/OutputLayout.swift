import Foundation
import CryptoKit

public enum OutputLayout {
    /// 默认库保留旧命名，自定义库的标识带有库前缀。
    /// 标题可能重复（素材库里有两个都叫「鸣潮」），也可能含 `/`，因此必须清洗并拼上 id。
    public static func folderName(for item: WallpaperItem, sceneImages: SceneImageContent = .both) -> String {
        let sanitized = sanitize(item.title)
        let suffix: String
        switch sceneImages {
        case .complete: suffix = "（整图）"
        case .parts: suffix = "（散件）"
        case .both: suffix = ""
        }
        var title = String(sanitized.prefix(80 - suffix.count))
        var key = item.id
        if item.workshopID != item.id {
            // 加入库前缀后，长标题或文件夹名仍应能导出到按 UTF-8 字节限长的卷。
            if key.utf8.count > 220 {
                key = "lib-" + SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
            }
            let available = 255 - suffix.utf8.count - key.utf8.count - 1
            while title.utf8.count > available { title.removeLast() }
        }
        title += suffix
        return title.isEmpty ? key : "\(title)_\(key)"
    }

    public static func outputDirectory(for item: WallpaperItem, root: URL, sceneImages: SceneImageContent = .both) -> URL {
        root.appendingPathComponent(folderName(for: item, sceneImages: sceneImages), isDirectory: true)
    }

    /// 清洗文件名：替换路径分隔符与冒号，去掉首尾的点与空格，限长。
    public static func sanitize(_ raw: String) -> String {
        var text = raw
        for bad in ["/", ":", "\\", "\u{0}"] {
            text = text.replacingOccurrences(of: bad, with: "_")
        }
        text = text.replacingOccurrences(of: "\n", with: " ")
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        text = text.trimmingCharacters(in: CharacterSet(charactersIn: "."))

        if text.count > 80 {
            text = String(text.prefix(80))
        }
        return text
    }
}
