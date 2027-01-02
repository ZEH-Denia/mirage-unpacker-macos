import Foundation
import ImageIO
import Darwin

public struct ExportedImage: Identifiable, Sendable, Equatable {
    private static let scenePreviewAttribute = "com.zeh.pkd.scene-preview"
    public let url: URL
    public let width: Int
    public let height: Int
    public let bytes: Int64
    public let isScenePreview: Bool
    private let modifiedAt: Date
    public var id: URL { url }
    public var role: String {
        let name = url.deletingPathExtension().lastPathComponent
        if isScenePreview { return "整图" }
        if name == "正常" || name.hasPrefix("正常 (") || name.contains("[正常]") { return "正常层" }
        if name == "X-Ray" || name.hasPrefix("X-Ray (") || name.contains("[X-Ray]") { return "X-Ray 层" }
        if name.lowercased().contains("mask") { return "疑似效果遮罩" }
        return "素材图片"
    }
    public var detail: String {
        "\(width) × \(height) · \(url.pathExtension.uppercased()) · \(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))"
    }
    static func markScenePreview(at url: URL) {
        url.withUnsafeFileSystemRepresentation { path in
            guard let path else { return }
            _ = setxattr(path, scenePreviewAttribute, nil, 0, 0, XATTR_NOFOLLOW)
        }
    }

    static func scenePreviewStatus(at url: URL) -> Bool? {
        if isLegacyScenePreview(url) { return true }
        return url.withUnsafeFileSystemRepresentation { path in
            guard let path else { return nil }
            if getxattr(path, scenePreviewAttribute, nil, 0, 0, XATTR_NOFOLLOW) >= 0 { return true }
            return errno == ENOATTR ? false : nil
        }
    }

    private static func isLegacyScenePreview(_ url: URL) -> Bool {
        let name = url.deletingPathExtension().lastPathComponent
        let base = "场景预览-实验"
        if name == base { return true }
        guard name.hasPrefix(base + " ("), name.hasSuffix(")") else { return false }
        let suffix = name.dropFirst(base.count + 2).dropLast()
        guard !suffix.isEmpty, suffix.allSatisfy({ $0.isASCII && $0.isNumber }), let index = Int(suffix) else { return false }
        return index >= 2
    }

    /// A fresh single-frame render already carries the actual canvas dimensions.
    /// No need to enumerate the lease or reopen the PNG to recover them.
    static func renderedStill(_ url: URL, report: ScenePreviewReport) throws -> ExportedImage {
        let file = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey,
                                                    .contentModificationDateKey])
        guard file.isRegularFile == true, file.isSymbolicLink != true, let size = file.fileSize, size > 0,
              report.outputWidth > 0, report.outputHeight > 0 else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return ExportedImage(url: url, width: report.outputWidth, height: report.outputHeight,
                             bytes: Int64(size), isScenePreview: true, modifiedAt: file.contentModificationDate ?? .distantPast)
    }

    /// Read metadata only; image pixels are decoded lazily by the gallery.
    public static func scan(directory: URL, includeProjectPreview: Bool = false) throws -> [ExportedImage] {
        let fm = FileManager.default
        let root = directory.standardizedFileURL.resolvingSymlinksInPath()
        let values = try root.resourceValues(forKeys: [.isDirectoryKey])
        guard values.isDirectory == true else { throw CocoaError(.fileReadUnsupportedScheme) }
        guard let enumerator = fm.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey], options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        let extensions = ImageExporter.imageExtensions
        var images: [ExportedImage] = []
        for case let url as URL in enumerator {
            try Task.checkCancellation()
            guard extensions.contains(url.pathExtension.lowercased()),
                  url.resolvingSymlinksInPath().path.hasPrefix(root.path + "/"),
                  let info = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]), info.isRegularFile == true,
                  let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
                  let metadata = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let width = metadata[kCGImagePropertyPixelWidth] as? Int,
                  let height = metadata[kCGImagePropertyPixelHeight] as? Int else { continue }
            let isScenePreview = scenePreviewStatus(at: url) == true
            if !includeProjectPreview && !isScenePreview && url.lastPathComponent.lowercased() == "preview.jpg",
               StorageScanner.canonicalPath(url.deletingLastPathComponent()) == StorageScanner.canonicalPath(root) { continue }
            images.append(ExportedImage(url: url, width: width, height: height, bytes: Int64(info.fileSize ?? 0),
                                        isScenePreview: isScenePreview,
                                        modifiedAt: info.contentModificationDate ?? .distantPast))
        }
        return images.sorted {
            let lhsPreview = $0.isScenePreview
            let rhsPreview = $1.isScenePreview
            if lhsPreview != rhsPreview { return lhsPreview }
            if lhsPreview && $0.modifiedAt != $1.modifiedAt { return $0.modifiedAt > $1.modifiedAt }
            return $0.url.path.localizedStandardCompare($1.url.path) == .orderedAscending
        }
    }
}
