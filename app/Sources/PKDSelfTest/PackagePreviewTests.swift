import Foundation
import ImageIO
import PKDKit
import UniformTypeIdentifiers

private struct PreviewTestError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

private func requirePreview(_ condition: Bool, _ message: String) throws {
    if !condition { throw PreviewTestError(message) }
}

/// 向合成包内放入两张已知的 PNG 和两帧动画。只使用此次测试解出的纹理。
private func makeLayerPreviewFixture(normal: URL, xray: URL, output: URL) throws {
    let gif = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(gif, UTType.gif.identifier as CFString, 2, nil) else {
        throw PreviewTestError("无法创建 GIF 测试输出")
    }
    for url in [normal, xray] {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let frame = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: 16
              ] as CFDictionary) else { throw PreviewTestError("测试 PNG 读取失败") }
        CGImageDestinationAddImage(destination, frame, [
            kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.1]
        ] as CFDictionary)
    }
    try requirePreview(CGImageDestinationFinalize(destination), "GIF 写入失败")
    let scene = """
    {"general":{"orthogonalprojection":{"width":100,"height":80}},"objects":[
    {"name":"normal","image":"models/layer.json","origin":"25 40 0","size":"50 80",
    "effects":[{"file":"effects/xray/effect.json","passes":[{"textures":[null,"alternate"]}]}]},
    {"image":"models/layer.json","origin":"75 40 0","size":"50 80"}]}
    """
    let entries: [(String, Data)] = [
        ("scene.json", Data(scene.utf8)),
        ("models/layer.json", Data(#"{"material":"materials/layer.json"}"#.utf8)),
        ("materials/layer.json", Data(#"{"passes":[{"shader":"genericimage4","textures":["normal"]}]}"#.utf8)),
        ("materials/normal.png", try Data(contentsOf: normal)),
        ("materials/alternate.png", try Data(contentsOf: xray)),
        ("materials/animation.gif", gif as Data)
    ]
    var header = Data()
    var payload = Data()
    func appendInt(_ integer: Int) {
        withUnsafeBytes(of: Int32(integer).littleEndian) { header.append(contentsOf: $0) }
    }
    func appendName(_ name: String) {
        appendInt(name.utf8.count)
        header.append(contentsOf: name.utf8)
    }
    appendName("PKGV0005")
    appendInt(entries.count)
    for (name, data) in entries {
        appendName(name)
        appendInt(payload.count)
        appendInt(data.count)
        payload.append(data)
    }
    header.append(payload)
    try header.write(to: output)
}

@MainActor
func runPackagePreviewTests() async throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("pkd-preview-tests-\(UUID().uuidString)")
    let library = root.appendingPathComponent("library")
    let destination = root.appendingPathComponent("outputs")
    let stage = root.appendingPathComponent("stage")
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }
    for dir in [library, destination, stage] { try fm.createDirectory(at: dir, withIntermediateDirectories: false) }
    let pkg = library.appendingPathComponent("scene.pkg")
    var repo = URL(fileURLWithPath: #filePath)
    for _ in 0..<4 { repo.deleteLastPathComponent() }
    try fm.copyItem(at: repo.appendingPathComponent("tools/testdata/test_scene.pkg"), to: pkg)
    let initial = try Data(contentsOf: pkg)
    let engine = try RepkgLocator.locate().get().url
    let item = LibraryScanner().makeItem(folder: library)

    @MainActor func run() async throws {
        let preview = try await PackagePreview.open(item: item, engineURL: engine, temporaryBase: stage)
        try requirePreview(preview.originals.count == 4, "包内清单不完整")
        guard let quad = preview.images.first(where: { $0.image?.width == 64 }),
              let dxt = preview.images.first(where: { $0.image?.width == 16 }),
              let original = preview.originals.first(where: { $0.path == "materials/test_quad.tex" }),
              let readme = preview.originals.first(where: { $0.path == "readme.txt" }),
              let normal = quad.image?.url, let alternate = dxt.image?.url else {
            throw PreviewTestError("未能解析两张 TEX 的尺寸或原始文件清单")
        }
        try requirePreview(quad.image?.height == 64 && normal.pathExtension == "png", "纹理格式或高度错误")
        try requirePreview(try fm.contentsOfDirectory(atPath: destination.path).isEmpty, "预览不应写入输出目录")
        let saved = try await preview.save(ids: [quad.id, original.id, readme.id], to: destination)
        let png = saved.appendingPathComponent("图片/materials/test_quad.png")
        let tex = saved.appendingPathComponent("原始文件/materials/test_quad.tex")
        try requirePreview(try Data(contentsOf: png) == Data(contentsOf: normal), "图片与预览源不一致")
        let raw = try Data(contentsOf: tex)
        try requirePreview(!raw.isEmpty && initial.range(of: raw) != nil, "原始 TEX 必须无损")
        try requirePreview(try Data(contentsOf: saved.appendingPathComponent("原始文件/readme.txt")) ==
                           Data("RePKG synthetic test package\n".utf8), "无法单独保存非图片文件")
        try requirePreview(!fm.fileExists(atPath: saved.appendingPathComponent("图片/" + dxt.path).path), "不应保存未选文件")
        let next = try await preview.save(ids: [quad.id], to: destination)
        try requirePreview(saved != next && fm.fileExists(atPath: tex.path), "重复导出不能覆盖旧文件")
        try requirePreview(try Data(contentsOf: pkg) == initial, "原始包被修改")
        let cancel = Task { @MainActor in try await preview.save(ids: [quad.id], to: destination) }
        cancel.cancel()
        do {
            _ = try await cancel.value
            throw PreviewTestError("已取消的选取任务仍写入文件")
        } catch is CancellationError {}

        let scene = root.appendingPathComponent("scene")
        try fm.createDirectory(at: scene, withIntermediateDirectories: true)
        try makeLayerPreviewFixture(normal: normal, xray: alternate, output: scene.appendingPathComponent("scene.pkg"))
        let composite = try await PackagePreview.open(item: LibraryScanner().makeItem(folder: scene),
                                                      engineURL: engine, temporaryBase: stage)
        try requirePreview(composite.images.contains { $0.role == "场景整图" }, "缺少可合成场景的实际整图")
        try requirePreview(composite.images.contains { $0.frames == 2 && $0.path.hasSuffix(".gif") }, "遗漏动画帧")
        try requirePreview(composite.pairs.first?.normal.lastPathComponent == "normal.png" &&
                           composite.pairs.first?.xray.lastPathComponent == "alternate.png", "X-Ray 图层配对错误")

        // Compare actual saved files with queued exports, not just the size shown in the preview.
        let qualityFolder = root.appendingPathComponent("quality")
        try fm.createDirectory(at: qualityFolder, withIntermediateDirectories: true)
        let sceneItem = LibraryScanner().makeItem(folder: scene)
        let suite = "pkd.package-preview.size.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else { throw PreviewTestError("缺少隔离设置") }
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsStore(defaults: defaults)
        let jobs = JobQueue(engineURL: engine, log: LogSink(logDirectory: root.appendingPathComponent("logs")), temporaryBase: stage)
        for quality in SceneRenderQuality.allCases {
            let panel = try await PackagePreview.open(item: sceneItem, engineURL: engine, quality: quality, temporaryBase: stage)
            guard let whole = panel.images.first(where: { $0.role == "场景整图" }) else {
                throw PreviewTestError("预览缺少整图")
            }
            let saved = try await panel.save(ids: [whole.id], to: qualityFolder)
            let output = saved.appendingPathComponent("图片").appendingPathComponent(whole.path)
            jobs.sceneQuality = quality
            let batchRoot = qualityFolder.appendingPathComponent(quality.rawValue)
            let created = jobs.enqueue(items: [sceneItem], settings: settings, imageExportDestination: batchRoot, sceneImageContent: .complete)
            guard let job = created.first else { throw PreviewTestError("整图入队失败") }
            for _ in 0..<400 where jobs.activeCount > 0 { try await Task.sleep(nanoseconds: 50_000_000) }
            guard let result = job.exportedImages, let name = result.sceneFilename else {
                jobs.terminateAllChildren()
                throw PreviewTestError("未找到队列整图")
            }
            let expected = quality == .high ? (400, 320) : (100, 80)
            try requirePreview(whole.image?.width == expected.0 && whole.image?.height == expected.1, "\(quality.title) 尺寸不符合预期")
            try requirePreview(try Data(contentsOf: output) == Data(contentsOf: result.directory.appendingPathComponent(name)),
                               "\(quality.title) 预览勾选保存与队列输出不一致")
        }

        try Data("changed".utf8).write(to: pkg, options: .atomic)
        var rejected = false
        do { _ = try await preview.save(ids: [original.id], to: destination) } catch { rejected = true }
        try requirePreview(rejected, "预览后原包被替换，仍保存了不匹配的内容")
        try requirePreview(try fm.contentsOfDirectory(atPath: destination.path).count == 2, "取消或失败时残留临时产物")
    }
    try await run()
    let cache = TemporaryOutputs.root(base: stage)
    for _ in 0..<100 {
        if try fm.contentsOfDirectory(atPath: cache.path).isEmpty { return }
        try await Task.sleep(nanoseconds: 20_000_000)
    }
    throw PreviewTestError("关闭预览后没有释放自己的临时目录")
}
