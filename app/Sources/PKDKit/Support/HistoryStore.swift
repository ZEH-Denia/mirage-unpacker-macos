import Foundation
import Combine

public struct HistoryEntry: Codable, Sendable, Equatable {
    public var outputPath: String
    public var date: Date
    public var verdict: String
    public var fileCount: Int
    /// X-Ray 正常层图片文件名（解包时自动识别）
    public var xrayCleanFile: String?
    /// X-Ray 层图片文件名
    public var xrayLayerFile: String?
    fileprivate var scoped: Bool?
}

/// 已解包索引：列表上的「已解包」标记与快捷入口。
@MainActor
public final class HistoryStore: ObservableObject {
    @Published public private(set) var entries: [String: HistoryEntry] = [:]

    private let fileURL: URL
    private var saveTask: Task<Void, Never>?

    private var readable = true
    private var dirty = false
    private var scoped: Bool?

    public init(fileURL: URL? = nil, legacyLibraryRoot: URL? = nil) {
        scoped = legacyLibraryRoot == nil ? nil : true
        let base = fileURL?.deletingLastPathComponent() ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/PKD", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        self.fileURL = fileURL ?? base.appendingPathComponent("history.json")
        load(legacyLibraryRoot: legacyLibraryRoot)
    }

    /// 纯字典查询（无 IO），用于列表过滤的高频路径。
    public func entry(for id: String) -> HistoryEntry? {
        entries[id]
    }

    /// 离线、权限不足或路径暂时不可见均不等于已删除。先保留索引，重连后可再次验证。
    /// 仅成功读取且确认没有可见产物时清除标记。应用主动清理时另行调用 remove。
    public func validatedEntry(for id: String) -> HistoryEntry? {
        guard let entry = entries[id] else { return nil }
        let directory = URL(fileURLWithPath: entry.outputPath, isDirectory: true)
        guard let visibleEntries = try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [], options: [.skipsHiddenFiles]
        ) else { return nil }
        guard !visibleEntries.isEmpty else {
            remove(id: id)
            return nil
        }
        return entry
    }

    public func record(id: String,
                       outputPath: URL,
                       verdict: String,
                       fileCount: Int,
                       xrayCleanFile: String? = nil,
                       xrayLayerFile: String? = nil) {
        entries[id] = HistoryEntry(
            outputPath: outputPath.path,
            date: Date(),
            verdict: verdict,
            fileCount: fileCount,
            xrayCleanFile: xrayCleanFile,
            xrayLayerFile: xrayLayerFile,
            scoped: scoped
        )
        scheduleSave()
    }

    public func remove(id: String) {
        entries.removeValue(forKey: id)
        scheduleSave()
    }

    private func load(legacyLibraryRoot: URL?) {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return }
        do {
            let old = try JSONDecoder().decode([String: HistoryEntry].self, from: Data(contentsOf: fileURL))
            if let root = legacyLibraryRoot, old.values.contains(where: { $0.scoped != true }) {
                let scope = try LegacyLibraryScope(root: root, beside: fileURL)
                var migrated: [String: HistoryEntry] = [:]
                for (id, var entry) in old {
                    let key = entry.scoped == true ? id : scope.key(id)
                    // 归属不明确时不要覆盖已有内容。
                    guard migrated[key] == nil else { readable = false; return }
                    entry.scoped = true
                    migrated[key] = entry
                }
                entries = migrated
                dirty = true
                flush()
            } else {
                entries = old
            }
        } catch { readable = false }
    }

    private func scheduleSave() {
        dirty = true
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            guard !Task.isCancelled, let self else { return }
            self.flush()
        }
    }

    /// 应用正常退出时也调用。写入失败保留待保存标记，下一次可重试。
    @discardableResult
    public func flush() -> Bool {
        saveTask?.cancel()
        saveTask = nil
        guard dirty else { return true }
        guard readable else { return false }
        do {
            try JSONEncoder().encode(entries).write(to: fileURL, options: .atomic)
            dirty = false
            return true
        } catch { return false }
    }
}
