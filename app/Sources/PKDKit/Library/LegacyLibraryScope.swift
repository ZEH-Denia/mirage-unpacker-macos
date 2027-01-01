import Foundation

/// 1.9.0 只保存目录名，没有逐条来源。升级前最后选中的库是唯一可用的归属线索。
/// 在迁移任意一个索引前先固定该库的匿名标识，重启、切库及中断重试均不能重新认领。
struct LegacyLibraryScope: Codable {
    private let prefix: String

    init(root: URL, beside index: URL) throws {
        let file = index.deletingLastPathComponent().appendingPathComponent("legacy-library-scope.json")
        do {
            self = try JSONDecoder().decode(Self.self, from: Data(contentsOf: file))
        } catch CocoaError.fileReadNoSuchFile {
            prefix = LibraryScanner.libraryPrefix(for: root)
            // 尽管索引使用原子替换，归属记录必须仅写入一次。无法确认来源则保留旧索引。
            try JSONEncoder().encode(self).write(to: file, options: .withoutOverwriting)
        }
    }

    func key(_ id: String) -> String {
        // 临时导入项原本就按文件路径标识。
        if id.hasPrefix("local-"), id.count == 70, id.dropFirst(6).allSatisfy(\.isHexDigit) { return id }
        return prefix + id
    }
}
