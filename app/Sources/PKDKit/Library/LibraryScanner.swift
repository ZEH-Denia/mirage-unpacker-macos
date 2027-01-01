import Foundation
import CryptoKit

// FileManager is thread-safe; each scan uses it synchronously from one detached task.
public struct LibraryScanner: @unchecked Sendable {
    public static let defaultRoot = URL(fileURLWithPath: NSHomeDirectory())
        .appendingPathComponent("Library/Application Support/Mirage/Workshop/content/431960")

    private let fileManager: FileManager

    private let scopeByLibrary: Bool

    public init(fileManager: FileManager = .default, scopeByLibrary: Bool = false) {
        self.scopeByLibrary = scopeByLibrary
        self.fileManager = fileManager
    }

    /// 扫描素材库根目录（只取一层子目录，与 repkg 的目录模式一致）。
    public func scan(root: URL) -> [WallpaperItem] {
        scan(root: root, typeFilter: .all)
    }

    public func scan(root: URL, typeFilter: LibraryTypeFilter) -> [WallpaperItem] {
        let keys: [URLResourceKey] = [.isDirectoryKey]
        guard let children = try? fileManager.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else {
            return []
        }

        let prefix = scopeByLibrary ? Self.libraryPrefix(for: root) : ""
        var items: [WallpaperItem] = []
        for folder in children {
            if Task.isCancelled { return [] }
            guard (try? folder.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true else {
                continue
            }
            let (project, issue) = readProject(in: folder)
            guard typeFilter.matches(type: project?.type ?? "") else { continue }
            items.append(makeItem(folder: folder, project: project, projectIssue: issue, prefix: prefix))
        }

        return items.sorted {
            $0.title.localizedStandardCompare($1.title) == .orderedAscending
        }
    }

    public func makeItem(folder: URL) -> WallpaperItem {
        let (project, issue) = readProject(in: folder)
        let prefix = scopeByLibrary ? Self.libraryPrefix(for: folder.deletingLastPathComponent()) : ""
        return makeItem(folder: folder, project: project, projectIssue: issue, prefix: prefix)
    }

    /// 旧版默认素材库的数字 ID 与已生成的文件夹名保持兼容。自定义库按规范路径区分，
    /// 每次扫描只解析一次根路径。缓存和输出目录不携带用户的绝对路径。
    static func libraryPrefix(for root: URL) -> String {
        let path = root.standardizedFileURL.resolvingSymlinksInPath().path
        guard path != defaultRoot.standardizedFileURL.resolvingSymlinksInPath().path else { return "" }
        let digest = SHA256.hash(data: Data(path.precomposedStringWithCanonicalMapping.utf8))
        return "lib-" + digest.prefix(10).map { String(format: "%02x", $0) }.joined() + "-"
    }

    private func readProject(in folder: URL) -> (ProjectJSON?, ProjectIssue?) {
        let projectURL = folder.appendingPathComponent("project.json")
        guard let data = try? Data(contentsOf: projectURL) else { return (nil, .missing) }
        do {
            return (try ProjectJSON.decode(data), nil)
        } catch {
            return (nil, .unreadable("project.json 解析失败"))
        }
    }

    private func makeItem(folder: URL, project: ProjectJSON?, projectIssue: ProjectIssue?, prefix: String) -> WallpaperItem {
        let id = folder.lastPathComponent
        let title = project?.title ?? id
        let type = project?.type ?? ""
        var issue = projectIssue

        // 优先 scene.pkg，否则目录内第一个 *.pkg
        let pkgURL = findPackage(in: folder)
        if issue == nil, pkgURL == nil {
            issue = .noPackage
        }
        if issue == nil, type == "video" {
            issue = .unsupportedType(type)
        }

        let previewURL = resolvePreview(in: folder, declared: project?.preview)
        if issue == nil, previewURL == nil, let declared = project?.preview {
            issue = .previewMissing(declared)
        }

        let pkgSize = pkgURL
            .flatMap { try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize }
            .map(Int64.init) ?? 0

        return WallpaperItem(
            id: prefix + id,
            workshopID: id,
            folderURL: folder,
            title: title,
            type: type,
            previewURL: previewURL,
            pkgURL: pkgURL,
            contentRating: project?.contentRating ?? "",
            tags: project?.tags ?? [],
            pkgSize: pkgSize,
            issue: issue
        )
    }

    private func findPackage(in folder: URL) -> URL? {
        let scenePkg = folder.appendingPathComponent("scene.pkg")
        if fileManager.fileExists(atPath: scenePkg.path) {
            return scenePkg
        }

        let contents = (try? fileManager.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )) ?? []

        return contents
            .lazy.filter { $0.pathExtension.lowercased() == "pkg" }
            .min { $0.lastPathComponent < $1.lastPathComponent }
    }

    private func resolvePreview(in folder: URL, declared: String?) -> URL? {
        if let declared, !declared.isEmpty {
            let url = folder.appendingPathComponent(declared)
            if fileManager.fileExists(atPath: url.path) {
                return url
            }
        }

        for name in ["preview.jpg", "preview.jpeg", "preview.png", "preview.gif", "preview.webp"] {
            let url = folder.appendingPathComponent(name)
            if fileManager.fileExists(atPath: url.path) {
                return url
            }
        }
        return nil
    }
}
