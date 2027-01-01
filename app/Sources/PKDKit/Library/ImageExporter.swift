import Foundation
import ImageIO

public enum SceneImageContent: String, CaseIterable, Sendable, Codable {
    case complete, parts, both

    public var title: String {
        switch self {
        case .complete: return "只导出一张整图"
        case .parts: return "只导出散件"
        case .both: return "导出全部散件和一张整图"
        }
    }

    public var actionTitle: String {
        switch self {
        case .complete: return "导出一张整图"
        case .parts: return "导出场景散件"
        case .both: return "导出整图和全部散件"
        }
    }
}

public enum ImageConflictPolicy: String, CaseIterable, Sendable, Codable {
    case keepBoth, skip, overwrite
    public var title: String {
        switch self {
        case .keepBoth: return "保留两份"
        case .skip: return "跳过已有图片"
        case .overwrite: return "覆盖已有图片"
        }
    }
}

public struct ImageExportResult: Sendable, Equatable {
    /// 该壁纸专属的子目录（root/<壁纸名_id>）
    public var directory: URL
    /// 实际写入的文件名（按「正常层 → X-Ray 层」顺序）
    public var files: [String] = []
    /// 未能复制的图片及原因。
    public var failures: [String] = []
    public var skippedFiles: [String] = []
    public internal(set) var sceneFilename: String?

    public internal(set) var filteredCount = 0
    public internal(set) var duplicateCount = 0
    public var isEmpty: Bool { files.isEmpty && skippedFiles.isEmpty }

    public var summary: String {
        var parts = files.isEmpty ? [] : [files.joined(separator: "、")]
        if !skippedFiles.isEmpty { parts.append("跳过 \(skippedFiles.count) 张已有图片") }
        if filteredCount > 0 { parts.append("筛除 \(filteredCount) 张") }
        if duplicateCount > 0 { parts.append("去重 \(duplicateCount) 张") }
        return parts.isEmpty ? "未找到可导出的图片" : parts.joined(separator: "；")
    }
}

/// 把解包产物里的图片挑出来，复制到「以壁纸命名的子文件夹」里。
///
/// 目录结构：
/// ```
/// <导出根目录>/
/// └── 鸣潮_3608924541/        ← 壁纸名 + workshopID，保证同名壁纸不混在一起
///     ├── 正常.jpg
///     └── X-Ray.jpg
/// ```
/// 没有 X-Ray 的壁纸会保留原文件名（如 `贴图.png`）。
/// 重复导出按指定规则处理；API 默认覆盖以兼容既有调用，界面默认保留两份。
public enum ImageExporter {
    // 复制仍可并行；只锁定目标改名、提交和失败回滚这段不能被正常退出打断的操作。
    private static let commitLock = NSLock()

    static func waitForPendingCommits() {
        commitLock.lock()
        commitLock.unlock()
    }

    static let imageExtensions: Set<String> = ["jpg", "jpeg", "png", "gif", "webp", "apng", "heic", "heif", "tif", "tiff", "bmp", "avif"]

    /// 没有布局信息时，仅当原包明确只有一个静态图片来源，才可无损直出。
    /// 不能用解包后幸存的单个文件掩盖其他纹理丢失、动画、遮罩或场景解析失败。
    static func soleStill(in directory: URL, expected: PkgInfo?, quality: SceneRenderQuality) -> (URL, ScenePreviewReport)? {
        guard let expected, !expected.entries.isEmpty else { return nil }
        let paths = expected.entries.map { $0.path.replacingOccurrences(of: "\\", with: "/").lowercased() }
        let candidates = paths.filter { path in
            let ext = (path as NSString).pathExtension
            return ext == "tex" || imageExtensions.contains(ext)
        }
        guard candidates.count == 1, let only = candidates.first,
              !paths.contains(where: {
                  $0.hasSuffix(".json") || $0.hasSuffix(".mdl") || $0.hasSuffix(".js") ||
                  $0.hasPrefix("effects/") || $0.hasPrefix("particles/") ||
                  ["mp4", "m4v", "mov", "webm"].contains(($0 as NSString).pathExtension)
              }),
              !only.contains("mask"), !only.contains("noise"), !only.contains("遮罩"),
              let files = try? ExportedImage.scan(directory: directory), files.count == 1,
              let file = files.first, file.width > 0, file.height > 0,
              let src = CGImageSourceCreateWithURL(file.url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(src) == 1 else { return nil }
        var details = ScenePreviewReport()
        details.quality = quality
        details.originalPassthrough = true
        details.outputWidth = file.width
        details.outputHeight = file.height
        return (file.url, details)
    }

    public static func export(from workDirectory: URL,
                              to root: URL,
                              folderName: String,
                              xray: XRayLabelSummary,
                              conflictPolicy: ImageConflictPolicy = .overwrite,
                              sceneImageContent: SceneImageContent = .both,
                              sceneImage: URL? = nil,
                              sceneImageTitle: String? = nil,
                              rules: BatchRules = BatchRules(),
                              fileManager: FileManager = .default) -> ImageExportResult {
        let prepared = prepare(from: workDirectory, xray: xray, sceneImageContent: sceneImageContent,
                               sceneImage: sceneImage, sceneImageTitle: sceneImageTitle, rules: rules, fileManager: fileManager)
        return write(prepared, to: root, folderName: folderName, conflictPolicy: conflictPolicy, fileManager: fileManager,
                     deduplication: rules.deduplicate ? BatchOutputs() : nil)
    }

    struct PreparedExport: Sendable {
        fileprivate var sources: [Source]
        fileprivate var failures: [String]
        fileprivate var filteredCount: Int
    }

    static func prepare(from workDirectory: URL,
                        xray: XRayLabelSummary,
                        sceneImageContent: SceneImageContent,
                        sceneImage: URL?,
                        sceneImageTitle: String?,
                        rules: BatchRules = BatchRules(),
                        fileManager: FileManager = .default,
                        isCancelled: () -> Bool = { false }) -> PreparedExport {
        var sources: [Source] = []
        var failures: [String] = []
        if sceneImageContent != .parts, let sceneImage {
            let title = OutputLayout.sanitize(sceneImageTitle ?? "")
            let name = title.isEmpty ? sceneImage.deletingPathExtension().lastPathComponent : title
            sources.append(Source(url: sceneImage, role: name, isScenePreview: true))
        }
        if sceneImageContent != .complete {
            failures = xray.warnings + xray.missingTextureWarnings
            sources += collectSources(in: workDirectory, xray: xray, includeAll: sceneImageContent == .both, fileManager: fileManager,
                                      failures: &failures, isCancelled: isCancelled)
        }
        var filteredCount = 0
        if rules.only4K || rules.largestOnly || rules.excludeAuxiliary {
            var retained: [Source] = []
            var largest: Int64 = 0
            for source in sources {
                if isCancelled() { break }
                do {
                    guard let area = try rules.areaIfIncluded(source.url, isComposite: source.isScenePreview) else {
                        filteredCount += 1
                        continue
                    }
                    if rules.largestOnly {
                        // 同尺寸时保留原排序靠前的图，合成整图排在散件之前。
                        if area <= largest { filteredCount += 1; continue }
                        largest = area
                        filteredCount += retained.count
                        retained.removeAll(keepingCapacity: true)
                    }
                    retained.append(source)
                } catch {
                    failures.append("无法读取图片尺寸：\(source.url.lastPathComponent)")
                }
            }
            sources = retained
        }
        return PreparedExport(sources: sources, failures: failures, filteredCount: filteredCount)
    }

    static func write(_ prepared: PreparedExport,
                      to root: URL,
                      folderName: String,
                      conflictPolicy: ImageConflictPolicy,
                      fileManager: FileManager = .default,
                      previousNames: Set<String> = [],
                      resumed: Bool = false,
                      deduplication: BatchOutputs? = nil,
                      isCancelled: () -> Bool = { false }) -> ImageExportResult {
        let directory = root.appendingPathComponent(folderName, isDirectory: true)
        var result = ImageExportResult(directory: directory, failures: prepared.failures)
        result.filteredCount = prepared.filteredCount
        guard !isCancelled(), !prepared.sources.isEmpty else { return result }

        var created = false
        var caseSensitive = false
        let foldingLocale = Locale(identifier: "en_US_POSIX")
        func reservationKey(_ name: String) -> String {
            caseSensitive ? name : name.folding(options: .caseInsensitive, locale: foldingLocale)
        }
        var reservedNames: Set<String> = []
        var firstUnreservedSuffix: [NameRun: Int] = [:]
        // 重试时仅复用上次实际完成、逻辑类型相同且内容未改变的文件。
        var reused = false
        func conflictsOnDisk(_ name: String, for source: Source) -> Bool {
            let target = directory.appendingPathComponent(name)
            guard let attributes = try? fileManager.attributesOfItem(atPath: target.path) else { return false }
            if resumed || previousNames.contains(name),
               attributes[.type] as? FileAttributeType == .typeRegular,
               ExportedImage.scenePreviewStatus(at: target) == source.isScenePreview,
               fileManager.contentsEqual(atPath: source.url.path, andPath: target.path) {
                reused = true
                return false
            }
            if conflictPolicy == .keepBoth { return true }
            guard attributes[.type] as? FileAttributeType == .typeRegular,
                  let isScenePreview = ExportedImage.scenePreviewStatus(at: target) else { return false }
            return isScenePreview != source.isScenePreview
        }
        for source in prepared.sources {
            if isCancelled() { break }
            var digest: String?
            if let deduplication {
                do {
                    let key = try BatchOutputs.digest(source.url, isCancelled: isCancelled)
                    if let existing = deduplication.matchingFile(for: source.url, digest: key) {
                        if existing.deletingLastPathComponent().standardizedFileURL.path == directory.standardizedFileURL.path,
                           previousNames.contains(existing.lastPathComponent) || resumed,
                           !reservedNames.contains(reservationKey(existing.lastPathComponent)) {
                            reservedNames.insert(reservationKey(existing.lastPathComponent))
                            result.skippedFiles.append(existing.lastPathComponent)
                        } else {
                            result.duplicateCount += 1
                        }
                        continue
                    }
                    digest = key
                } catch is CancellationError {
                    break
                } catch {
                    result.failures.append("无法校验图片内容：\(source.url.lastPathComponent)")
                    continue
                }
            }
            // 筛选后没有产物的任务不创建空目录。
            if !created {
                do {
                    try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
                    created = true
                    caseSensitive = (try? directory.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]))?
                        .volumeSupportsCaseSensitiveNames ?? false
                } catch {
                    result.failures.append("无法创建导出目录：\(error.localizedDescription)")
                    return result
                }
            }
            reused = false
            let ext = source.url.pathExtension.lowercased()
            let baseName = "\(source.role).\(ext)"
            func name(for suffix: Int) -> String {
                suffix == 1 ? baseName : "\(source.role) (\(suffix)).\(ext)"
            }

            var suffix = 1
            var fileName: String
            // 跳过本批已预留的连续名称，磁盘上的同名文件仍需重新检查。
            while true {
                if isCancelled() { return result }
                let run = NameRun(baseName: baseName, start: suffix)
                suffix = firstUnreservedSuffix[run] ?? suffix
                fileName = name(for: suffix)
                while reservedNames.contains(reservationKey(fileName)) {
                    if isCancelled() { return result }
                    suffix += 1
                    fileName = name(for: suffix)
                }
                if !conflictsOnDisk(fileName, for: source) {
                    firstUnreservedSuffix[run] = suffix + 1
                    break
                }
                firstUnreservedSuffix[run] = suffix
                suffix += 1
            }
            reservedNames.insert(reservationKey(fileName))
            if reused {
                if let digest { deduplication?.record(directory.appendingPathComponent(fileName), digest: digest) }
                result.skippedFiles.append(fileName)
                continue
            }
            let target = directory.appendingPathComponent(fileName)
            let existing = try? fileManager.attributesOfItem(atPath: target.path)
            if let existing, conflictPolicy != .keepBoth {
                guard existing[.type] as? FileAttributeType == .typeRegular else {
                    result.failures.append("\(conflictPolicy.title)遇到非普通图片文件：\(fileName)")
                    continue
                }
                if conflictPolicy == .skip {
                    if let digest, fileManager.contentsEqual(atPath: source.url.path, andPath: target.path) {
                        deduplication?.record(target, digest: digest)
                    }
                    result.skippedFiles.append(fileName)
                    continue
                }
            }
            // 临时盘与目标盘可能不同。跳过项不占空间，覆盖时仍要为原子替换预留副本。
            if let size = try? source.url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
               let free = DiskSpace.availableBytes(at: directory), Int64(size) > free {
                result.failures.append("图片目标盘空间不足，未写入 \(fileName)")
                continue
            }
            if isCancelled() { break }
            let staging = directory.appendingPathComponent(".pkd-export-\(UUID().uuidString)")

            do {
                try fileManager.copyItem(at: source.url, to: staging)
                if isCancelled() {
                    try fileManager.removeItem(at: staging)
                    break
                }
                if source.isScenePreview { ExportedImage.markScenePreview(at: staging) }
            } catch {
                result.failures.append("\(source.url.lastPathComponent)：\(error.localizedDescription)")
                continue
            }

            commitLock.lock()
            defer { commitLock.unlock() }
            // 等待锁时可能已收到退出或取消请求，此时旧目标仍完整。
            if isCancelled() {
                try? fileManager.removeItem(at: staging)
                break
            }
            var backup: URL?
            do {
                if conflictPolicy == .overwrite, existing != nil {
                    let backupURL = directory.appendingPathComponent(".pkd-backup-\(UUID().uuidString)")
                    try fileManager.moveItem(at: target, to: backupURL)
                    backup = backupURL
                    // 复制期间目标可能已被替换。将移走的非普通文件恢复原位。
                    let attributes = try fileManager.attributesOfItem(atPath: backupURL.path)
                    guard attributes[.type] as? FileAttributeType == .typeRegular else {
                        throw CocoaError(.fileWriteFileExists)
                    }
                }
                try fileManager.moveItem(at: staging, to: target)
                if let backup { try? fileManager.removeItem(at: backup) }
                if source.isScenePreview { result.sceneFilename = target.lastPathComponent }
                result.files.append(target.lastPathComponent)
                if let digest { deduplication?.record(target, digest: digest) }
            } catch {
                result.failures.append("无法写入 \(target.lastPathComponent)：\(error.localizedDescription)")
                if let backup {
                    do {
                        try fileManager.moveItem(at: backup, to: target)
                    } catch {
                        result.failures.append("无法恢复 \(fileName)：\(error.localizedDescription)。备份保留于 \(backup.path)")
                    }
                }
                try? fileManager.removeItem(at: staging)
            }
        }

        return result
    }

    private struct NameRun: Hashable {
        let baseName: String
        let start: Int
    }

    fileprivate struct Source: Sendable {
        let url: URL
        let role: String
        var isScenePreview = false
    }

    private static func collectSources(in workDirectory: URL,
                                       xray: XRayLabelSummary,
                                       includeAll: Bool,
                                       fileManager: FileManager,
                                       failures: inout [String],
                                       isCancelled: () -> Bool) -> [Source] {
        // 正常层、X-Ray 层先按角色命名。双模式随后补齐普通纹理和遮罩。
        var labeled: [Source] = []
        var includedPaths = Set<String>()
        if !xray.cleanFiles.isEmpty || !xray.xrayFiles.isEmpty {
            let materials = safePackageRelativeURL("materials", in: workDirectory)
            for (paths, role) in [(xray.cleanFiles, "正常"), (xray.xrayFiles, "X-Ray")] {
                for path in paths {
                    if isCancelled() { return [] }
                    let url = if let rootPath = xray.packageRootPaths[path] {
                        safePackageRelativeURL(rootPath, in: workDirectory)
                    } else {
                        materials.flatMap { safePackageRelativeURL(path, in: $0) }
                    }
                    guard let url,
                          let attributes = try? fileManager.attributesOfItem(atPath: url.path),
                          attributes[.type] as? FileAttributeType == .typeRegular else {
                        failures.append("未找到\(role)层纹理：\(path)")
                        continue
                    }
                    if includeAll && !imageExtensions.contains(url.pathExtension.lowercased()) { continue }
                    guard includedPaths.insert(StorageScanner.canonicalPath(url)).inserted else { continue }
                    labeled.append(Source(url: url, role: role))
                }
            }
            if !includeAll && !labeled.isEmpty { return labeled }
        }

        // 每个独立图层都保留。只按来源路径排除已列出的图层，不按像素去重。
        let enumerator = fileManager.enumerator(
            at: workDirectory,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        )

        var sources: [Source] = []
        let root = StorageScanner.canonicalPath(workDirectory)
        while let url = enumerator?.nextObject() as? URL {
            if isCancelled() { return [] }
            let ext = url.pathExtension.lowercased()
            guard imageExtensions.contains(ext) else { continue }
            let path = StorageScanner.canonicalPath(url)
            guard path.hasPrefix(root + "/"), !includedPaths.contains(path),
                  path != root + "/" + ExperimentalPuppetPreview.outputName else { continue }
            let isPreviewName = url.lastPathComponent.lowercased() == "preview.jpg"
            if isPreviewName, StorageScanner.canonicalPath(url.deletingLastPathComponent()) == root { continue }
            guard (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { continue }

            // 子目录中的同名素材平铺后也不能被结果相册误认成项目封面。
            let role = isPreviewName ? "preview（素材）" : url.deletingPathExtension().lastPathComponent
            sources.append(Source(url: url, role: role))
        }

        return labeled + sources.sorted { $0.url.path < $1.url.path }
    }
}
