import Foundation
import CryptoKit

/// Primary and additional roots are independent. Removing a bookmark never modifies its contents.
public struct LibraryCatalog: Sendable {
    public struct Section: Identifiable, Sendable {
        public let root: URL
        public let items: [WallpaperItem]
        public let issue: String?
        public var id: String { root.path }
        public var title: String {
            if root == LibraryScanner.defaultRoot { return "Mirage" }
            if root.lastPathComponent == "431960" { return "Wallpaper Engine · \(root.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().lastPathComponent)" }
            return root.lastPathComponent
        }
    }

    public static let steamRoot = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
        "Library/Application Support/Steam/steamapps/workshop/content/431960", isDirectory: true)
    public static func uniqueRoots(_ roots: [URL]) -> [URL] {
        var known = Set<String>()
        return roots.filter { $0.isFileURL && $0.standardizedFileURL.path != "/" }
            .map { $0.standardizedFileURL }.filter { known.insert($0.path).inserted }
    }

    public static func save(_ roots: [URL], to file: URL) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(uniqueRoots(roots)).write(to: file, options: .atomic)
    }

    public static func load(from file: URL) throws -> [URL] {
        do { return uniqueRoots(try JSONDecoder().decode([URL].self, from: Data(contentsOf: file))) }
        catch CocoaError.fileReadNoSuchFile { return [] }
    }

    /// Scan each chosen location once. A flat archive may contain loose packages.
    public static func scan(roots: [URL], scoped: Bool = true) -> [Section] {
        let fm = FileManager.default
        var locations = Set<String>(), ids = Set<String>(), packages = Set<String>()
        var result: [Section] = []
        for root in uniqueRoots(roots) {
            if Task.isCancelled { break }
            let canonical = root.resolvingSymlinksInPath().path
            guard locations.insert(canonical).inserted else {
                result.append(.init(root: root, items: [], issue: "已通过另一位置载入"))
                continue
            }
            do {
                let children = try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isRegularFileKey],
                                                          options: [.skipsHiddenFiles, .skipsPackageDescendants])
                let scanner = LibraryScanner(scopeByLibrary: scoped)
                let local = scoped && canonical != LibraryScanner.defaultRoot.resolvingSymlinksInPath().path
                var items = scanner.scan(root: root, typeFilter: local ? .all : .scene).filter {
                    $0.type == "scene" || ($0.type.isEmpty && $0.pkgURL != nil)
                }
                if local {
                    let loose = children.filter { $0.pathExtension.lowercased() == "pkg" }
                    // A persistent archive is not a temporary drag-and-drop import.
                    for entry in WallpaperImporter.resolve(loose).items {
                        items.append(WallpaperItem(id: "archive-" + entry.id.dropFirst(6),
                                                   workshopID: entry.pkgURL?.lastPathComponent ?? entry.title,
                                                   folderURL: entry.folderURL, title: entry.title, type: entry.type,
                                                   previewURL: entry.previewURL, pkgURL: entry.pkgURL,
                                                   contentRating: entry.contentRating, tags: entry.tags,
                                                   pkgSize: entry.pkgSize, issue: entry.issue))
                    }
                }
                items = items.filter {
                    guard !ids.contains($0.id) else { return false }
                    if let path = $0.pkgURL?.standardizedFileURL.resolvingSymlinksInPath().path,
                       !packages.insert(path).inserted { return false }
                    ids.insert($0.id)
                    return true
                }
                result.append(.init(root: root, items: items, issue: nil))
            } catch {
                let missing = (error as? CocoaError)?.code == .fileReadNoSuchFile
                result.append(.init(root: root, items: [], issue: missing ? "离线或目录不存在" : "无法读取，请检查访问权限"))
            }
        }
        return result
    }

    public struct DuplicateScan: Sendable {
        public let groups: [[String]]
        public let unreadable: Int
        public var ids: Set<String> { Set(groups.joined()) }
    }

    /// Read only equal-size candidates, in bounded chunks. Reject a file that changed during hashing.
    public static func duplicates(in items: [WallpaperItem]) throws -> DuplicateScan {
        let groups = Dictionary(grouping: items.filter { $0.pkgURL != nil && $0.pkgSize > 0 }, by: \.pkgSize)
        var matches: [[String]] = []
        var unreadable = 0
        for candidates in groups.values where candidates.count > 1 {
            var hashes: [Data: [String]] = [:]
            for item in candidates {
                try Task.checkCancellation()
                guard let url = item.pkgURL else { continue }
                do {
                    let before = try FileManager.default.attributesOfItem(atPath: url.path)
                    guard before[.type] as? FileAttributeType == .typeRegular else { unreadable += 1; continue }
                    let file = try FileHandle(forReadingFrom: url)
                    defer { try? file.close() }
                    var digest = SHA256()
                    var size: Int64 = 0
                    while let data = try file.read(upToCount: 1_048_576), !data.isEmpty {
                        try Task.checkCancellation()
                        digest.update(data: data)
                        size += Int64(data.count)
                    }
                    let after = try FileManager.default.attributesOfItem(atPath: url.path)
                    guard size == item.pkgSize, before[.modificationDate] as? Date == after[.modificationDate] as? Date,
                          before[.systemFileNumber] as? NSNumber == after[.systemFileNumber] as? NSNumber
                    else { unreadable += 1; continue }
                    hashes[Data(digest.finalize()), default: []].append(item.id)
                } catch is CancellationError { throw CancellationError() }
                catch { unreadable += 1 }
            }
            matches += hashes.values.filter { $0.count > 1 }.map { $0.sorted() }
        }
        return DuplicateScan(groups: matches.sorted { $0[0] < $1[0] }, unreadable: unreadable)
    }
}
