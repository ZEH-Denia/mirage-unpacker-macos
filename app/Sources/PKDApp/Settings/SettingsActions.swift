import AppKit
import Foundation
import PKDKit

/// Folder access is shared by onboarding, Settings and the main window commands.
@MainActor
enum SettingsActions {
    enum Folder {
        case library, images
        var title: String { self == .library ? "主素材库" : "保存位置" }
    }

    static func folderName(_ url: URL, type: Folder) -> String {
        if type == .library {
            if url.standardizedFileURL.path == LibraryScanner.defaultRoot.standardizedFileURL.path { return "Mirage" }
            if url.standardizedFileURL.path == LibraryCatalog.steamRoot.standardizedFileURL.path { return "Steam" }
        }
        return FileManager.default.displayName(atPath: url.path)
    }

    static func exportProblem(in model: AppModel) -> String? {
        switch model.engineStatus {
        case .missing: return "未找到解包引擎。请检查应用是否完整，或重新安装。"
        case .broken: return "解包引擎无法运行。请查看高级设置中的诊断日志。"
        case .ok, .unknown: return model.preferencesError
        }
    }

    static func chooseImageFolder(_ model: AppModel) {
        if let picked = chooseFolder(.images, current: model.settings.imageExportRoot) {
            model.settings.imageExportRoot = picked
        }
    }

    static func openImageFolder(_ model: AppModel) {
        let url = model.settings.imageExportRoot
        guard allowed(url) else { return }
        do {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            if NSWorkspace.shared.open(url) { return }
        } catch { /* Same recovery below if the folder couldn't be created. */ }
        let alert = NSAlert()
        alert.messageText = "无法打开保存位置"
        alert.informativeText = "请检查外置盘和访问权限，或选择其他文件夹。"
        alert.addButton(withTitle: "好")
        alert.runModal()
    }

    static func chooseFolder(_ type: Folder, current: URL) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.prompt = "选择\(type.title)"
        panel.directoryURL = allowed(current) ? current : DevelopmentEnvironment.root
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        guard allowed(url) else {
            let alert = NSAlert()
            alert.messageText = "请选择预览数据目录中的文件夹"
            alert.addButton(withTitle: "好")
            alert.runModal()
            return nil
        }
        return url
    }

    private static func allowed(_ url: URL) -> Bool {
        guard url.isFileURL else { return false }
        guard let root = DevelopmentEnvironment.root else { return true }
        let base = StorageScanner.canonicalPath(root)
        return !base.isEmpty && StorageScanner.canonicalPath(url.resolvingSymlinksInPath()).hasPrefix(base + "/")
    }
}
