import Foundation

/// Fast path for static images in packages containing banks of alternate animations.
/// Operates in a private sibling of a fresh temporary destination. Only a successfully
/// rendered scene is promoted. All other cases can still use the complete package.
struct StaticSceneExtraction: Sendable {
    let report: ExtractReport
    let scene: ScenePreviewReport
    var pairs: [PackagePreview.Pair] = []
    var layerCount = 0

    static func candidate(_ info: PkgInfo) -> Bool {
        guard info.entries.contains(where: { $0.path == "scene.json" }) else { return false }
        let textures = info.entries.lazy.filter { $0.path.lowercased().hasSuffix(".tex") }
        return textures.prefix(8).count == 8 || textures.contains { $0.size >= 8 * 1024 * 1024 }
    }

    static func prepare(session: RepkgSession, request: ExtractRequest, info: PkgInfo,
                        quality: SceneRenderQuality, clean: Bool, index: ScenePackageIndex? = nil,
                        stage: @escaping @Sendable (String) -> Void = { _ in }) async throws -> Self? {
        let fm = FileManager.default
        let output = request.outputDirectory
        try Task.checkCancellation()
        guard !fm.fileExists(atPath: output.path),
              let sourceID = PackageInfoCache.fingerprint(for: request.input) else { return nil }
        let engineID = PackageInfoCache.fingerprint(for: session.executable)
        if let cached = cachedImage(for: request.input, source: sourceID, engine: engineID,
                                    quality: quality, clean: clean) {
            stage("正在读取已合成的整图…")
            let scratch = output.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
            try fm.createDirectory(at: scratch, withIntermediateDirectories: false)
            defer { try? fm.removeItem(at: scratch) }
            try cached.bytes.write(to: scratch.appendingPathComponent(ExperimentalPuppetPreview.outputName),
                                   options: .withoutOverwriting)
            try Task.checkCancellation()
            guard PackageInfoCache.fingerprint(for: request.input) == sourceID else { return nil }
            try fm.moveItem(at: scratch, to: output)
            let report = ExtractReport(verdict: .success, entriesExtracted: 0, entriesSkipped: 0,
                                       warnings: [], missingEntries: [], stderrTail: [], exitCode: 0,
                                       duration: 0, outputFileCount: 1)
            return Self(report: report, scene: cached.report)
        }
        guard candidate(info) else { return nil }
        let scratch = output.deletingLastPathComponent()
            .appendingPathComponent("static-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: scratch, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: scratch) }
        let raw = scratch.appendingPathComponent("raw", isDirectory: true)
        let input = scratch.appendingPathComponent("textures", isDirectory: true)
        let converted = scratch.appendingPathComponent("decoded", isDirectory: true)
        try Task.checkCancellation()
        stage("正在分析场景图层…")
        let start = ProcessInfo.processInfo.systemUptime
        let archive = index ?? (try? ScenePackageIndex(package: request.input, identity: sourceID))
        let extracted: Int
        if let archive {
            guard archive.identity == sourceID, archive.info.entries == info.entries else { return nil }
            try fm.createDirectory(at: raw, withIntermediateDirectories: false)
            extracted = try archive.materialize(in: raw)
        } else {
            try Task.checkCancellation()
            let rawRequest = ExtractRequest(input: request.input, outputDirectory: raw,
                                            convertTextures: false, copyProjectFiles: false)
            let report = await session.extract(rawRequest, expected: info)
            guard report.verdict == .success, report.entriesSkipped == 0 else { return nil }
            extracted = report.entriesExtracted
        }
        try Task.checkCancellation()
        guard !fm.fileExists(atPath: raw.appendingPathComponent(ExperimentalPuppetPreview.outputName).path) else { return nil }
        let layers = XRayAnalyzer.analyze(outputDirectory: raw)
        // Only accelerate X-Ray when both stills are unambiguous local TEX inputs.
        // Do not substitute an animation's first frame for the user's source file.
        var pairInputs = Set<URL>()
        if !layers.isEmpty {
            guard archive != nil, info.totalBytes >= 8 * 1024 * 1024 else { return nil }
            for layer in layers {
                guard let normal = layer.baseTexture else { return nil }
                for name in [normal] + layer.xrayTextures {
                    let path = name.hasPrefix("materials/") ? name : "materials/" + name
                    let tex = path.hasSuffix(".tex") ? path : path + ".tex"
                    guard let file = safePackageRelativeURL(tex, in: raw) else { return nil }
                    pairInputs.insert(file.resolvingSymlinksInPath())
                }
            }
        }

        var textures = try ExperimentalPuppetPreview.requiredTextures(in: raw, quality: quality,
                                                                      cleanStaticLayers: clean)
        textures.formUnion(pairInputs)
        let all = info.entries.filter { $0.path.lowercased().hasSuffix(".tex") }
        // With little to skip, use the full route so the package browser can reuse it.
        guard !textures.isEmpty, textures.count * 2 <= all.count ||
                (archive != nil && info.totalBytes >= 8 * 1024 * 1024) else { return nil }
        let ordered = textures.sorted { $0.path < $1.path }
        try fm.createDirectory(at: input, withIntermediateDirectories: false)
        if let archive {
            let order = Dictionary(uniqueKeysWithValues: ordered.enumerated().map { ($0.element, $0.offset) })
            _ = try archive.materialize(in: input, textureOrder: order, relativeTo: raw)
        } else {
            let sourceFiles = Set(all.compactMap { safePackageRelativeURL($0.path, in: raw)?.resolvingSymlinksInPath() })
            guard textures.isSubset(of: sourceFiles), sourceFiles.count == all.count else { return nil }
            for (index, file) in ordered.enumerated() {
                try Task.checkCancellation()
                guard try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { return nil }
                try fm.moveItem(at: file, to: input.appendingPathComponent("\(index).tex"))
            }
        }

        stage("正在解码 \(ordered.count) 个场景纹理…")
        var decode = ExtractRequest(input: input, outputDirectory: converted, copyProjectFiles: false)
        decode.staticTextureDirectory = true
        let decoded = await session.extract(decode, expected: nil)
        try Task.checkCancellation()
        guard decoded.verdict == .success else { return nil }
        // Do not let a partial conversion or a colliding source name change the image.
        let files = try fm.contentsOfDirectory(at: converted, includingPropertiesForKeys: [.isRegularFileKey])
        let groups = Dictionary(grouping: files, by: { $0.deletingPathExtension().lastPathComponent })
        var pairFiles = [String: URL]()
        for (index, file) in ordered.enumerated() {
            let stem = file.deletingPathExtension()
            guard let outputs = groups[String(index)], outputs.count == 2,
                  outputs.contains(where: { $0.pathExtension == "tex-json" }),
                  outputs.contains(where: { ImageExporter.imageExtensions.contains($0.pathExtension.lowercased()) })
            else { return nil }
            for result in outputs {
                guard try result.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { return nil }
                let destination = stem.appendingPathExtension(result.pathExtension)
                guard !fm.fileExists(atPath: destination.path) else { return nil }
                if pairInputs.contains(file), result.pathExtension != "tex-json" {
                    guard ["png", "jpg", "jpeg", "webp"].contains(result.pathExtension.lowercased()) else { return nil }
                    let prefix = raw.resolvingSymlinksInPath().path + "/"
                    guard destination.path.hasPrefix(prefix) else { return nil }
                    pairFiles[String(destination.path.dropFirst(prefix.count))] = destination
                }
                try fm.moveItem(at: result, to: destination)
            }
        }

        try Task.checkCancellation()
        stage("正在合成静态场景…")
        let outcome = try ExperimentalPuppetPreview.renderDetailed(in: raw, flattenSingleLayerAlpha: true,
                                                                   quality: quality, cleanStaticLayers: clean)
        try Task.checkCancellation()
        guard outcome.rendered, PackageInfoCache.fingerprint(for: request.input) == sourceID else { return nil }
        // Retain only the still, embedded artwork and any matched X-Ray pair.
        // Full assets always use a separate extraction.
        let ready = scratch.appendingPathComponent("ready", isDirectory: true)
        try fm.createDirectory(at: ready, withIntermediateDirectories: false)
        let sceneName = ExperimentalPuppetPreview.outputName
        try fm.moveItem(at: raw.appendingPathComponent(sceneName), to: ready.appendingPathComponent(sceneName))
        var kept = 1
        var paths = [String: URL]()
        for (name, source) in pairFiles {
            guard let target = safePackageRelativeURL(name, in: ready),
                  let published = safePackageRelativeURL(name, in: output) else { return nil }
            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.moveItem(at: source, to: target)
            paths[name] = published
            kept += 1
        }
        let pairs = PackagePreview.matchPairs(layers: layers, paths: paths)
        guard layers.isEmpty || !pairs.isEmpty else { return nil }
        for name in PreviewComparison.referenceNames {
            let preview = raw.appendingPathComponent(name)
            if (try? preview.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true {
                try fm.moveItem(at: preview, to: ready.appendingPathComponent(name))
                kept += 1
                break
            }
        }
        try Task.checkCancellation()
        try fm.moveItem(at: ready, to: output)
        if kept == 1 {
            // A still-only cache hit must not discard an embedded reference.
            remember(file: output.appendingPathComponent(ExperimentalPuppetPreview.outputName),
                     input: request.input, source: sourceID, engine: engineID, clean: clean, report: outcome.report)
        }
        let report = ExtractReport(verdict: .success,
                                   entriesExtracted: extracted + (archive == nil ? 0 : ordered.count),
                                   entriesSkipped: 0, warnings: [], missingEntries: [], stderrTail: [], exitCode: 0,
                                   duration: ProcessInfo.processInfo.systemUptime - start, outputFileCount: kept)
        return Self(report: report, scene: outcome.report, pairs: pairs, layerCount: layers.count)
    }

    /// Keep only compressed, finished PNGs. Never retain a lease, an animation bank
    /// or a temporary folder. NSCache also evicts entries under memory pressure.
    private final class Still: NSObject {
        let source: PackageInfoCache.Fingerprint
        let engine: PackageInfoCache.Fingerprint
        let clean: Bool
        let report: ScenePreviewReport
        let bytes: Data
        init(source: PackageInfoCache.Fingerprint, engine: PackageInfoCache.Fingerprint,
             clean: Bool, report: ScenePreviewReport, bytes: Data) {
            self.source = source
            self.engine = engine
            self.clean = clean
            self.report = report
            self.bytes = bytes
        }
    }

    private static let cache: NSCache<NSString, Still> = {
        let cache = NSCache<NSString, Still>()
        cache.countLimit = 5
        cache.totalCostLimit = 64 * 1024 * 1024
        return cache
    }()

    static func clearCache() { cache.removeAllObjects() }

    private static func cachedImage(for input: URL, source: PackageInfoCache.Fingerprint,
                                    engine: PackageInfoCache.Fingerprint?, quality: SceneRenderQuality,
                                    clean: Bool) -> Still? {
        guard let engine, let image = cache.object(forKey: input.standardizedFileURL.path as NSString),
              image.source == source, image.engine == engine,
              image.report.quality == quality, image.clean == clean else { return nil }
        return image
    }

    static func remember(file: URL, input: URL, source: PackageInfoCache.Fingerprint,
                         engine: PackageInfoCache.Fingerprint?, clean: Bool, report: ScenePreviewReport) {
        guard !Task.isCancelled, let engine,
              let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              size > 0, size <= 24 * 1024 * 1024,
              let bytes = try? Data(contentsOf: file), bytes.count == size, !Task.isCancelled else { return }
        let image = Still(source: source, engine: engine, clean: clean, report: report, bytes: bytes)
        cache.setObject(image, forKey: input.standardizedFileURL.path as NSString, cost: size)
    }
}
