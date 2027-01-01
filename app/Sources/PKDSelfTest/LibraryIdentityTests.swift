import Foundation
import PKDKit

/// 仅使用临时目录，包含一次迁移中断后换库、临时掉盘和立即退出三个生命周期边界。
@MainActor
func runLibraryIdentityTests() async throws {
    let fm = FileManager.default
    let base = fm.temporaryDirectory.appendingPathComponent("pkd-library-\(UUID().uuidString)", isDirectory: true)
    try fm.createDirectory(at: base, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: base) }
    func expect(_ condition: Bool, _ reason: String) throws {
        if !condition {
            throw NSError(domain: "PKD.LibraryIdentityTests", code: 1, userInfo: [NSLocalizedDescriptionKey: reason])
        }
    }

    let rootA = base.appendingPathComponent("Library-A")
    let rootB = base.appendingPathComponent("Library-B")
    for root in [rootA, rootB] {
        for folderName in ["123", "9"] {
            let folder = root.appendingPathComponent(folderName)
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data(#"{"title":"相同标题","type":"scene"}"#.utf8).write(to: folder.appendingPathComponent("project.json"))
            try Data(root.lastPathComponent.utf8).write(to: folder.appendingPathComponent("scene.pkg"))
        }
    }
    let scanner = LibraryScanner(scopeByLibrary: true)
    let listA = scanner.scan(root: rootA, typeFilter: .scene)
    let listB = scanner.scan(root: rootB, typeFilter: .scene)
    guard let a = listA.first(where: { $0.workshopID == "123" }),
          let b = listB.first(where: { $0.workshopID == "123" }) else {
        throw NSError(domain: "PKD.LibraryIdentityTests", code: 2)
    }
    try expect(a.id != b.id, "不同库的同名素材必须彼此隔离")
    try expect(OutputLayout.folderName(for: a) != OutputLayout.folderName(for: b), "输出目录不能共用")
    try expect(LibrarySort.idAsc.apply(to: listA).map(\.workshopID) == ["9", "123"], "按原始工坊编号排序")
    try expect(LibraryScanner().makeItem(folder: a.folderURL).id == "123", "开发副本保留未加前缀的 ID")
    let alias = base.appendingPathComponent("Alias")
    try fm.createSymbolicLink(at: alias, withDestinationURL: rootA)
    try expect(scanner.makeItem(folder: alias.appendingPathComponent("123")).id == a.id, "别名应使用同一库标识")
    let output = base.appendingPathComponent("Example_123")
    try fm.createDirectory(at: output, withIntermediateDirectories: true)
    try Data("visible".utf8).write(to: output.appendingPathComponent("output.png"))
    let historyFile = base.appendingPathComponent("history.json")
    let collectionsFile = base.appendingPathComponent("collections.json")
    let oldHistory = HistoryStore(fileURL: historyFile)
    oldHistory.record(id: "123", outputPath: output, verdict: "成功", fileCount: 1)
    try expect(oldHistory.flush(), "退出时必须同步保存最后一项")
    let oldCollections = LibraryCollections(fileURL: collectionsFile)
    try oldCollections.toggleFavorite("123")
    try oldCollections.recordVisit("123")

    let history = HistoryStore(fileURL: historyFile, legacyLibraryRoot: rootA)
    try expect(history.validatedEntry(for: a.id)?.outputPath == output.path, "原库应恢复旧记录")
    try expect(history.entry(for: b.id) == nil, "另一库不应接管旧记录")
    // 模拟其中一个索引已迁移，另一个尚未迁移就重启并更换素材库。
    let collections = LibraryCollections(fileURL: collectionsFile, legacyLibraryRoot: rootB)
    try expect(collections.favoriteIDs == [a.id] && collections.visits[a.id] != nil, "中断重试仍应绑定原库")
    let reopened = HistoryStore(fileURL: historyFile, legacyLibraryRoot: rootB)
    try expect(reopened.entry(for: a.id) != nil && reopened.entry(for: b.id) == nil, "重启不能重复加前缀")
    let offline = base.appendingPathComponent("Offline")
    try fm.moveItem(at: output, to: offline)
    try expect(reopened.validatedEntry(for: a.id) == nil, "离线时不可打开")
    try expect(reopened.flush(), "离线状态不得破坏持久化")
    try fm.moveItem(at: offline, to: output)
    let restored = HistoryStore(fileURL: historyFile, legacyLibraryRoot: rootB)
    try expect(restored.validatedEntry(for: a.id) != nil, "路径恢复后仍能读取历史")
    try fm.removeItem(at: output.appendingPathComponent("output.png"))
    try expect(restored.validatedEntry(for: a.id) == nil && restored.entry(for: a.id) == nil, "可读空目录不再标记已导出")
    try expect(restored.flush(), "确认空目录后持久化清理结果")
}
