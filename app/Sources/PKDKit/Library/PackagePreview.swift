import Foundation
import ImageIO

/// 只读预览使用自己的工作区，不改名、不登记历史，也不在正式输出根中写文件。
public final class PackagePreview: @unchecked Sendable {
    public struct Asset: Identifiable, Sendable {
        public enum Kind: String, Sendable { case image, original }
        public let kind: Kind
        public let path: String
        public let bytes: Int64
        public let image: ExportedImage?
        public let frames: Int
        public let role: String
        public var id: String { kind.rawValue + ":" + path }
        public var detail: String {
            if let image { return image.detail + (frames > 1 ? " · \(frames) 帧" : "") }
            let ext = (path as NSString).pathExtension.uppercased()
            return (ext.isEmpty ? "原始文件" : ext) + " · " + ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
        }
    }

    public struct Pair: Identifiable, Sendable {
        public let id = UUID()
        public let name: String
        public let normal: URL
        public let xray: URL
    }

    /// The app can shed its compressed PNG cache without invalidating open previews.
    public static func clearStillCache() { StaticSceneExtraction.clearCache() }

    public enum Purpose: Sendable { case allAssets, display }
    /// Display-only scenes never supply truncated animation files to the asset picker.
    public let deferredAssets: Bool
    public let images: [Asset]
    public let originals: [Asset]
    public let pairs: [Pair]
    public let layerCount: Int
    public let sceneSummary: String
    public let warnings: [String]
    public let comparison: PreviewComparison
    public let referenceURL: URL?
    public let sceneURL: URL?

    // 构造后不再修改，预览与每次原文件提取使用不同租约。保存任务完成前持有该实例。
    private let lease: TemporaryOutputs.Lease
    private let engine: URL
    private let package: URL
    private let fingerprint: PackageInfoCache.Fingerprint
    private let info: PkgInfo
    private let title: String

    private init(lease: TemporaryOutputs.Lease, engine: URL, package: URL,
                 fingerprint: PackageInfoCache.Fingerprint, info: PkgInfo, title: String,
                 images: [Asset], pairs: [Pair], layerCount: Int, summary: String, warnings: [String],
                 comparison: PreviewComparison, referenceURL: URL?, sceneURL: URL?, deferredAssets: Bool) {
        self.deferredAssets = deferredAssets
        self.lease = lease
        self.engine = engine
        self.package = package
        self.fingerprint = fingerprint
        self.info = info
        self.title = title
        self.images = images
        self.pairs = pairs
        self.layerCount = layerCount
        self.sceneSummary = summary
        self.warnings = warnings
        self.comparison = comparison
        self.referenceURL = referenceURL
        self.sceneURL = sceneURL
        self.originals = info.entries.map {
            Asset(kind: .original, path: $0.path, bytes: $0.size, image: nil, frames: 0, role: "包内原件")
        }
    }

    deinit {
        let cleanup = lease
        DispatchQueue.global(qos: .utility).async { cleanup.release() }
    }

    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    public static func open(item: WallpaperItem, engineURL: URL?, cleanStaticLayers: Bool = true,
                            quality: SceneRenderQuality = .high,
                            temporaryBase: URL = FileManager.default.temporaryDirectory,
                            purpose: Purpose = .allAssets, packageInfoCache: PackageInfoCache? = nil,
                            onStage: @escaping @Sendable (String) -> Void = { _ in }) async throws -> PackagePreview {
        try Task.checkCancellation()
        guard let engineURL else { throw Failure("找不到内置解包引擎，请检查应用是否完整。") }
        guard let package = item.pkgURL, let identity = PackageInfoCache.fingerprint(for: package) else {
            throw Failure("壁纸包不可用，请检查素材库是否在线。")
        }
        let temp = try makeLease(root: TemporaryOutputs.root(base: temporaryBase))
        var handedOff = false
        defer { if !handedOff { temp.release() } }
        let work = temp.directory.appendingPathComponent("preview", isDirectory: true)
        let session = RepkgSession(executable: engineURL,
                                   packageInfoCache: packageInfoCache ?? PackageInfoCache(directory: temp.directory.appendingPathComponent("index")))
        let result = try await withTaskCancellationHandler {
            onStage("读取包内目录…")
            let info: PkgInfo
            let index = purpose == .display ? try? ScenePackageIndex(package: package, identity: identity) : nil
            if let index {
                info = index.info
            } else {
                try Task.checkCancellation()
                switch await session.info(for: package) {
                case .failure(let error): throw Failure(error.message)
                case .success(let value): info = value
                }
            }
            try Task.checkCancellation()
            guard !info.entries.isEmpty else { throw Failure("这个包中没有可预览的条目。") }
            guard Set(info.entries.map(\.path)).count == info.entries.count else {
                throw Failure("包内有重复路径，无法准确选取文件。")
            }
            try checkSpace(at: work, bytes: DiskSpace.estimateOutputBytes(pkgSize: identity.size, convertsTextures: true))
            var request = ExtractRequest(input: package, outputDirectory: work, copyProjectFiles: false)
            request.allowAnimationOverlap = purpose == .allAssets
            let prepared: StaticSceneExtraction?
            if purpose == .display {
                prepared = try? await StaticSceneExtraction.prepare(session: session, request: request, info: info,
                                                                   quality: quality, clean: cleanStaticLayers,
                                                                   index: index, stage: onStage)
            } else {
                prepared = nil
            }
            try Task.checkCancellation()
            let report: ExtractReport
            if let prepared {
                report = prepared.report
            } else {
                onStage("正在解码纹理…")
                let ticks = PreviewProgress(onStage: onStage)
                report = await session.extract(request, expected: info, onProgress: { ticks.update($0) })
            }
            try Task.checkCancellation()
            guard report.verdict.isSuccess else { throw Failure(report.failureMessage) }
            guard identity == PackageInfoCache.fingerprint(for: package) else { throw Failure("壁纸包已变化，请重新预览。") }
            let root = work.standardizedFileURL.resolvingSymlinksInPath()
            let renderedURL = root.appendingPathComponent(ExperimentalPuppetPreview.outputName)
            if let prepared {
                let image = try ExportedImage.renderedStill(renderedURL, report: prepared.scene)
                let asset = Asset(kind: .image, path: renderedURL.lastPathComponent, bytes: image.bytes,
                                  image: image, frames: 1, role: "场景整图")
                let reference = PreviewComparison.reference(for: item, in: root)
                if reference != nil { onStage("对比自带预览与整图…") }
                let comparison = PreviewComparison.compare(exported: renderedURL, preview: reference)
                try Task.checkCancellation()
                return PackagePreview(lease: temp, engine: engineURL, package: package, fingerprint: identity,
                                      info: info, title: item.title, images: [asset], pairs: prepared.pairs, layerCount: prepared.layerCount,
                                      summary: prepared.scene.summary, warnings: report.warnings,
                                      comparison: comparison, referenceURL: reference, sceneURL: renderedURL,
                                      deferredAssets: true)
            }
            var warnings = report.warnings
            onStage("正在检查场景…")
            let layers = XRayAnalyzer.analyze(outputDirectory: work)
            var sceneURL: URL?
            var summary = "未找到可合成的场景图层"
            if let (still, details) = ImageExporter.soleStill(in: root, expected: report.verdict == .success ? info : nil,
                                                               quality: quality) {
                sceneURL = still
                summary = details.summary
            } else if !FileManager.default.fileExists(atPath: renderedURL.path) {
                onStage("合成静态场景…")
                do {
                    let outcome = try ExperimentalPuppetPreview.renderDetailed(in: root, flattenSingleLayerAlpha: true, quality: quality, cleanStaticLayers: cleanStaticLayers)
                    if outcome.rendered {
                        sceneURL = renderedURL
                        summary = outcome.report.summary
                        if purpose == .display, layers.isEmpty, warnings.isEmpty, report.verdict == .success,
                           PreviewComparison.reference(for: item) != nil {
                            StaticSceneExtraction.remember(file: renderedURL, input: package, source: identity,
                                engine: PackageInfoCache.fingerprint(for: engineURL), clean: cleanStaticLayers,
                                report: outcome.report)
                        }
                    } else if let original = outcome.originalImage {
                        sceneURL = original.resolvingSymlinksInPath()
                        summary = outcome.report.summary
                    }
                } catch {
                    try Task.checkCancellation()
                    summary = "整图不可用，仍可查看素材"
                    if FileManager.default.fileExists(atPath: root.appendingPathComponent("scene.json").path) { warnings.append(error.localizedDescription) }
                }
            }
            try Task.checkCancellation()
            onStage("读取图片尺寸与 X-Ray 图层…")
            let files = try ExportedImage.scan(directory: root, includeProjectPreview: true)
            // Foundation may enumerate /private/var while returning /var for the same root.
            let prefix = StorageScanner.canonicalPath(root) + "/"
            let relative = try files.map { file -> (ExportedImage, String) in
                let path = StorageScanner.canonicalPath(file.url)
                guard path.hasPrefix(prefix) else { throw Failure("无法确定预览文件的位置") }
                return (file, String(path.dropFirst(prefix.count)))
            }
            let scenePath = sceneURL.map(StorageScanner.canonicalPath)
            let paths = Dictionary(relative.map { ($0.1, $0.0.url) }, uniquingKeysWith: { first, _ in first })
            let pairs = matchPairs(layers: layers, paths: paths)
            let normals = Set(pairs.map(\.normal))
            let xrays = Set(pairs.map(\.xray))
            var images = [Asset]()
            for (file, path) in relative {
                try Task.checkCancellation()
                let frames = frameCount(file.url)
                let role: String
                if scenePath == prefix + path { role = "场景整图" }
                else if xrays.contains(file.url) { role = "X-Ray 层" }
                else if normals.contains(file.url) { role = "正常层" }
                else if frames > 1 { role = "动画纹理" }
                else { role = "素材图片" }
                let asset = Asset(kind: .image, path: path, bytes: file.bytes, image: file, frames: frames, role: role)
                if scenePath == prefix + path { images.insert(asset, at: 0) } else { images.append(asset) }
            }
            if !layers.isEmpty && pairs.isEmpty { warnings.append("发现 X-Ray 效果，无法匹配完整的图片对。") }
            try Task.checkCancellation()
            let referenceURL = PreviewComparison.reference(for: item, in: root)
            if sceneURL != nil && referenceURL != nil { onStage("对比自带预览与整图…") }
            let comparison = PreviewComparison.compare(exported: sceneURL, preview: referenceURL)
            try Task.checkCancellation()
            return PackagePreview(lease: temp, engine: engineURL, package: package, fingerprint: identity, info: info,
                                  title: item.title, images: images, pairs: pairs, layerCount: layers.count,
                                  summary: summary, warnings: warnings,
                                  comparison: comparison, referenceURL: referenceURL, sceneURL: sceneURL,
                                  deferredAssets: false)
        } onCancel: { session.cancelImmediately() }
        handedOff = true
        return result
    }

    private static func makeLease(root: URL) throws -> TemporaryOutputs.Lease {
        guard let lease = TemporaryOutputs.makeLease(root: root, jobID: UUID(), instanceID: UUID()) else {
            throw Failure("无法创建预览临时目录。")
        }
        return lease
    }

    private static func checkSpace(at directory: URL, bytes: Int64) throws {
        guard let space = DiskSpace.availableBytes(at: directory), space < bytes else { return }
        throw Failure("磁盘可用空间不足，预计需要 \(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))。")
    }

    private static func frameCount(_ url: URL) -> Int {
        guard ["gif", "webp", "png"].contains(url.pathExtension.lowercased()),
              let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return 1 }
        return CGImageSourceGetCount(source)
    }

    /// Resolve the original encoding before saving an X-Ray source from a
    /// transient, lossless preview. Both leases must describe the same package.
    public func originalFile(for displayed: URL, in full: PackagePreview) throws -> URL {
        guard deferredAssets, !full.deferredAssets, fingerprint == full.fingerprint,
              package == full.package, PackageInfoCache.fingerprint(for: package) == fingerprint,
              pairs.contains(where: { $0.normal == displayed || $0.xray == displayed })
        else { throw Failure("壁纸包已变化，请重新预览。") }
        let prefix = StorageScanner.canonicalPath(lease.directory.appendingPathComponent("preview")) + "/"
        let source = StorageScanner.canonicalPath(displayed)
        guard source.hasPrefix(prefix),
              let url = full.images.first(where: { $0.path == String(source.dropFirst(prefix.count)) })?.image?.url
        else { throw Failure("无法确认图层原件，请重新预览。") }
        return url
    }

    static func matchPairs(layers: [XRayLayer], paths: [String: URL]) -> [Pair] {
        func match(_ name: String) -> URL? {
            let path = name.replacingOccurrences(of: "\\", with: "/")
            for prefix in path.hasPrefix("materials/") ? [""] : ["", "materials/"] {
                let base = prefix + path
                if let file = paths[base] { return file }
                let stem = base.lowercased().hasSuffix(".tex") ? String(base.dropLast(4)) : base
                for ext in ["png", "jpg", "jpeg", "webp", "gif"] {
                    if let file = paths[stem + "." + ext] { return file }
                }
            }
            return nil
        }
        var pairs = [Pair]()
        for layer in layers {
            guard let name = layer.baseTexture, let base = match(name) else { continue }
            for texture in layer.xrayTextures {
                guard let overlay = match(texture), overlay != base else { continue }
                pairs.append(Pair(name: layer.objectName, normal: base, xray: overlay))
            }
        }
        return pairs
    }
}

extension PackagePreview {
    /// 在大文件内部也响应取消，已经写入的片段仅存在于本次暂存目录。
    private func copyLargeFile(_ source: URL, to target: URL, bytes: Int64) throws {
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        try Data().write(to: target, options: .withoutOverwriting)
        let output = try FileHandle(forWritingTo: target)
        defer { try? output.close() }
        var written: Int64 = 0
        while let data = try input.read(upToCount: 1024 * 1024), !data.isEmpty {
            try Task.checkCancellation()
            try output.write(contentsOf: data)
            written += Int64(data.count)
        }
        guard written == bytes else { throw Failure("文件长度变化，保存已中止。") }
        try output.synchronize()
    }

    /// 先在目标卷的独立目录准备整批，全部成功后一次性改名提交。取消或失败不改动已有结果。
    public func save(ids: Set<String>, to destination: URL) async throws -> URL {
        try Task.checkCancellation()
        defer { withExtendedLifetime(self) {} }
        let selected = (images + originals).filter { ids.contains($0.id) }
        guard !selected.isEmpty, selected.count == ids.count else { throw Failure("请选择本次预览中的文件。") }
        let fm = FileManager.default
        let directory = destination.standardizedFileURL.resolvingSymlinksInPath()
        guard try directory.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else {
            throw Failure("请选择一个文件夹作为保存位置。")
        }
        let tempRoot = lease.directory.deletingLastPathComponent()
        guard !StoragePathSafety.isSameOrAncestor(StorageScanner.canonicalPath(tempRoot), of: StorageScanner.canonicalPath(directory)) else {
            throw Failure("保存位置不能是预览缓存目录。")
        }

        // 保留原始二进制内容，尤其是 TEX。仅当用户选中原文件时才进行无转换的独立读取。
        var rawLease: TemporaryOutputs.Lease?
        defer { rawLease?.release() }
        var rawRoot: URL?
        if selected.contains(where: { $0.kind == .original }) {
            guard PackageInfoCache.fingerprint(for: package) == fingerprint else { throw Failure("壁纸包已变化，请重新预览。") }
            let scratch = try Self.makeLease(root: tempRoot)
            rawLease = scratch
            let raw = scratch.directory.appendingPathComponent("original", isDirectory: true)
            try Self.checkSpace(at: raw, bytes: DiskSpace.estimateOutputBytes(pkgSize: fingerprint.size, convertsTextures: false))
            let session = RepkgSession(executable: engine)
            let request = ExtractRequest(input: package, outputDirectory: raw, convertTextures: false, copyProjectFiles: false)
            let report = await withTaskCancellationHandler {
                await session.extract(request, expected: info)
            } onCancel: { session.cancelImmediately() }
            try Task.checkCancellation()
            guard report.verdict.isSuccess else { throw Failure(report.failureMessage) }
            guard PackageInfoCache.fingerprint(for: package) == fingerprint else { throw Failure("壁纸包已变化，请重新预览。") }
            rawRoot = raw
        }

        let requestedBytes = selected.reduce(Int64(0)) { total, asset in
            total + min(max(0, asset.bytes), Int64.max - total)
        }
        try Self.checkSpace(at: directory, bytes: requestedBytes)
        let staging = directory.appendingPathComponent(".pkd-preview-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: false)
        var published = false
        defer { if !published { try? fm.removeItem(at: staging) } }
        let converted = lease.directory.appendingPathComponent("preview", isDirectory: true)
        for asset in selected {
            try Task.checkCancellation()
            let sourceRoot = asset.kind == .image ? converted : rawRoot
            let folder = asset.kind == .image ? "图片" : "原始文件"
            guard let sourceRoot, let source = safePackageRelativeURL(asset.path, in: sourceRoot),
                  let attributes = try? fm.attributesOfItem(atPath: source.path),
                  attributes[.type] as? FileAttributeType == .typeRegular,
                  (attributes[.size] as? NSNumber)?.int64Value == asset.bytes else {
                throw Failure("找不到完整的文件：\(asset.path)")
            }
            // Resolve every parent while it exists, including /var aliases on macOS.
            let components = ([folder] + asset.path.replacingOccurrences(of: "\\", with: "/").components(separatedBy: "/"))
            var parent = staging
            for component in components.dropLast() {
                guard let next = safePackageRelativeURL(component, in: parent) else { throw Failure("无法创建保存位置") }
                if !fm.fileExists(atPath: next.path) { try fm.createDirectory(at: next, withIntermediateDirectories: false) }
                guard (try fm.attributesOfItem(atPath: next.path))[.type] as? FileAttributeType == .typeDirectory else {
                    throw Failure("选中的文件和文件夹名称冲突")
                }
                parent = next
            }
            guard let name = components.last, let target = safePackageRelativeURL(name, in: parent) else {
                throw Failure("无法创建输出文件")
            }
            if asset.bytes < 16 * 1024 * 1024 {
                try fm.copyItem(at: source, to: target)
            } else {
                try copyLargeFile(source, to: target, bytes: asset.bytes)
            }
        }

        var base = OutputLayout.sanitize(title)
        while base.utf8.count > 210 { base.removeLast() }
        if base.isEmpty { base = "壁纸" }
        for index in 1...10_000 {
            try Task.checkCancellation()
            let name = base + "（选取）" + (index == 1 ? "" : " (\(index))")
            let target = directory.appendingPathComponent(name, isDirectory: true)
            if fm.fileExists(atPath: target.path) { continue }
            do {
                try fm.moveItem(at: staging, to: target)
                published = true
                return target
            } catch CocoaError.fileWriteFileExists { continue }
        }
        throw Failure("同名文件夹过多，请选择其他保存位置。")
    }
}

/// Coalesce bursts before dispatching updates to SwiftUI. The count is for reading
/// entries only; rendering is a separate phase.
private final class PreviewProgress: @unchecked Sendable {
    private let lock = NSLock()
    private var lastUpdate: TimeInterval = 0
    private var lastCount = 0
    private let onStage: @Sendable (String) -> Void

    init(onStage: @escaping @Sendable (String) -> Void) { self.onStage = onStage }

    func update(_ progress: ExtractProgress) {
        guard let total = progress.entriesTotal, total > 0, progress.entriesDone > 0 else { return }
        let now = ProcessInfo.processInfo.systemUptime
        lock.lock()
        guard now - lastUpdate >= 0.2, progress.entriesDone != lastCount else { lock.unlock(); return }
        lastUpdate = now
        lastCount = progress.entriesDone
        lock.unlock()
        onStage("解码纹理 · \(min(progress.entriesDone, total))/\(total) 项")
    }
}
