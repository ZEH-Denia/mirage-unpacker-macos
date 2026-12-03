import Foundation
import PKDKit

/// 在独立开发副本中验证真实 AppModel 的跨启动状态与导入生命周期。
/// 只使用显式开发根目录内生成的占位包；不将这些检查记作 UI/辅助功能验收。
extension AppModel {
    func runLibraryDevelopmentScenarioIfRequested() -> Bool {
        guard let root = DevelopmentEnvironment.root,
              let scenario = ProcessInfo.processInfo.environment["PKD_DEVELOPMENT_SCENARIO"],
              ["library-seed", "library-verify", "library-inspect", "library-export-refresh"].contains(scenario) else { return false }
        Task {
            var checks: [String] = []
            var failure: String?
            do {
                try await waitForLibrary { !self.isScanning }
                guard let first = items.first(where: { $0.id == "800000" }),
                      let second = items.first(where: { $0.id == "800001" }) else {
                    throw validationError("缺少占位素材")
                }
                if scenario == "library-export-refresh" {
                    failure = try await verifyExportAndRefresh(root: root, first: first, checks: &checks)
                } else if scenario == "library-inspect" {
                    let source = root.appendingPathComponent("Incoming/ValidationPlaceholder")
                    guard FileManager.default.fileExists(atPath: source.appendingPathComponent("scene.pkg").path) else {
                        throw validationError("请先运行 library-verify 生成交互占位包")
                    }
                    importWallpapers([source])
                    try await waitForLibrary { !self.isImporting }
                    try requireLibrary(items.contains { $0.folderURL == source }, "交互占位素材已导入", &checks)
                } else if scenario == "library-seed" {
                    if !collections.favoriteIDs.contains(first.id) { toggleFavorite(first) }
                    markVisited(second)
                    try requireLibrary(collections.favoriteIDs.contains(first.id), "收藏写入", &checks)
                    try requireLibrary(collections.visits[second.id] != nil, "最近使用写入", &checks)
                } else {
                    filter = .favorites
                    try requireLibrary(filteredItems.contains { $0.id == first.id }, "重启后收藏页面数据恢复", &checks)
                    filter = .recent
                    try requireLibrary(filteredItems.contains { $0.id == second.id }, "重启后最近使用页面数据恢复", &checks)
                    filter = .all
                    selection = [first.id, second.id]
                    sort = .sizeDesc
                    try requireLibrary(selection == [first.id, second.id], "排序保留选择", &checks)
                    searchText = first.title
                    try requireLibrary(!filteredItems.contains { $0.id == second.id }, "搜索隐藏另一选中项", &checks)
                    clearHiddenSelection()
                    try requireLibrary(selection == [first.id], "仅清除隐藏选择", &checks)
                    searchText = ""

                    let fm = FileManager.default
                    let source = root.appendingPathComponent("Incoming/ValidationPlaceholder")
                    try fm.createDirectory(at: source, withIntermediateDirectories: true)
                    for name in ["scene.pkg", "project.json", "preview.png"] {
                        let data = try Data(contentsOf: first.folderURL.appendingPathComponent(name))
                        try data.write(to: source.appendingPathComponent(name), options: .atomic)
                    }
                    let names = try fm.contentsOfDirectory(atPath: source.path).sorted()
                    let original = try names.map { try Data(contentsOf: source.appendingPathComponent($0)) }
                    let originalCount = items.count
                    importWallpapers([source])
                    try await waitForLibrary { !self.isImporting }
                    guard let imported = items.first(where: { $0.folderURL == source }) else {
                        throw validationError("导入项未出现")
                    }
                    try requireLibrary(items.count == originalCount + 1 && selection == [imported.id], "导入并选中新素材", &checks)
                    importWallpapers([source.appendingPathComponent("scene.pkg")])
                    try await waitForLibrary { !self.isImporting }
                    try requireLibrary(items.count == originalCount + 1, "重复导入不增加卡片", &checks)
                    refresh()
                    try await waitForLibrary { !self.isScanning }
                    try requireLibrary(items.contains { $0.id == imported.id } && selection.contains(imported.id), "刷新保留临时素材及选择", &checks)
                    removeImported(imported)
                    try requireLibrary(items.count == originalCount && !selection.contains(imported.id), "移出临时素材及选择", &checks)
                    let finalNames = try fm.contentsOfDirectory(atPath: source.path).sorted()
                    let finalData = try finalNames.map { try Data(contentsOf: source.appendingPathComponent($0)) }
                    try requireLibrary(names == finalNames && original == finalData, "导入刷新移出不修改来源", &checks)
                    clearRecent()
                    try requireLibrary(collections.visits.isEmpty && collections.favoriteIDs.contains(first.id), "清空最近使用保留收藏", &checks)
                    filter = .favorites
                    selection = [first.id]
                }
                if let message = alertMessage { throw validationError(message) }
            } catch { failure = error.localizedDescription }
            let report: [String: Any] = ["scenario": scenario, "checks": checks,
                                       "passed": failure == nil, "error": failure ?? "",
                                       "pid": ProcessInfo.processInfo.processIdentifier]
            do {
                let data = try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
                try data.write(to: root.appendingPathComponent("\(scenario).json"), options: .atomic)
            } catch { NSLog("占位素材验收报告写入失败：%@", error.localizedDescription) }
        }
        return true
    }

    private func verifyExportAndRefresh(root: URL, first: WallpaperItem, checks: inout [String]) async throws -> String? {
        var failures: [String] = []
        func check(_ passed: Bool, _ label: String) {
            if passed { checks.append(label) }
            else { failures.append(label) }
        }

        let legacyFolder = root.appendingPathComponent("Images/EmptyFromPreviousVersion")
        try FileManager.default.createDirectory(at: legacyFolder, withIntermediateDirectories: true)
        try Data().write(to: legacyFolder.appendingPathComponent(".pkd-output-marker"))
        history.record(id: first.id, outputPath: legacyFolder, verdict: "部分成功", fileCount: 5)
        check(history.validatedEntry(for: first.id) == nil, "旧版空导出移除已解包标记")

        let empty = LibraryScanner().makeItem(folder: root.appendingPathComponent("Incoming/EmptyImageExport"))
        settings.imageConflictPolicy = .skip
        performExtraction([empty, first])
        try await waitForLibrary { self.queue.activeCount == 0 }
        guard let emptyResult = queue.jobs.first?.exportedImages, emptyResult.isEmpty,
              let imageResult = queue.jobs.last?.exportedImages, !imageResult.files.isEmpty else {
            throw validationError("缺少预期的测试导出结果")
        }
        check(history.entry(for: empty.id) == nil, "无图片导出不标记为已解包")
        check(queue.jobs.first?.resultDirectory == nil, "无图片的队列任务不提供结果入口")
        check(!FileManager.default.fileExists(atPath: emptyResult.directory.path), "无可导出的图片时不创建空目录")
        check(ownershipStore.ownedRecord(forCanonicalPath: StorageScanner.canonicalPath(emptyResult.directory)) == nil,
              "无图片导出不登记产物归属")
        check(history.entry(for: first.id)?.fileCount == imageResult.files.count, "历史仅统计真正导出的图片")
        check(ownershipStore.ownedRecord(forCanonicalPath: StorageScanner.canonicalPath(imageResult.directory)) != nil,
              "有图片的导出仍登记产物归属")
        performExtraction([first])
        try await waitForLibrary { self.queue.activeCount == 0 }
        guard let skipped = queue.jobs.last?.exportedImages, skipped.files.isEmpty, !skipped.skippedFiles.isEmpty else {
            throw validationError("跳过模式没有保留预期的已有图片")
        }
        check(history.entry(for: first.id)?.fileCount == skipped.skippedFiles.count, "全部跳过仍可查看已有图片")
        check(queue.jobs.last?.resultDirectory == skipped.directory, "全部跳过的队列任务仍可打开结果")

        try await waitForLibrary { self.xrayState(for: first.id) == .loaded(false) }
        guard let package = first.pkgURL, let replacement = items.first(where: { $0.id == "800011" })?.pkgURL else {
            throw validationError("缺少刷新测试包")
        }
        try Data(contentsOf: replacement).write(to: package, options: .atomic)
        refresh()
        try await waitForLibrary {
            guard !self.isScanning, let info = self.infoCache[package.path] else { return false }
            return !info.entries.isEmpty && self.xrayState(for: first.id) != .scanning
        }
        check(xrayState(for: first.id) == .loaded(true), "原路径替换素材后刷新 X-Ray 状态")
        check(infoCache[package.path]?.entries.contains { $0.path.contains("materials/xray/") } == true,
              "刷新后详情使用替换后的包条目")
        return failures.isEmpty ? nil : failures.joined(separator: "；")
    }

    private func waitForLibrary(_ ready: () -> Bool) async throws {
        for _ in 0..<200 {
            if ready() { return }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        throw validationError("等待素材状态超时")
    }

    private func requireLibrary(_ condition: Bool, _ label: String, _ checks: inout [String]) throws {
        guard condition else { throw validationError(label) }
        checks.append(label)
    }

    private func validationError(_ message: String) -> NSError {
        NSError(domain: "PKD.DevelopmentValidation", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
}
