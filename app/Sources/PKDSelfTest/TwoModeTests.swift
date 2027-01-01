import Foundation
import ImageIO
import PKDKit

private struct ModeFailure: Error, CustomStringConvertible {
    let description: String
    init(_ message: String) { description = message }
}

/// Actual RePKG + JobQueue, with only synthetic fixtures. Include an opaque JPEG so that
/// the original-passthrough code path is exercised independently from the renderer.
@MainActor
func runTwoModeTests() async throws {
    var checks = 0
    func require(_ ok: Bool, _ message: String) throws {
        guard ok else { throw ModeFailure(message) }
        checks += 1
    }
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("two-modes-\(UUID().uuidString)")
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    let suite = "pkd.two-modes.\(UUID().uuidString)"
    guard let defaults = UserDefaults(suiteName: suite) else { throw ModeFailure("无法创建隔离偏好") }
    defer { defaults.removePersistentDomain(forName: suite); try? fm.removeItem(at: root) }
    let engine = try RepkgLocator.locate().get().url
    let settings = SettingsStore(defaults: defaults)
    settings.outputRoot = root.appendingPathComponent("full")
    settings.openFinderWhenDone = false
    settings.convertTextures = false
    let queue = JobQueue(engineURL: engine, log: LogSink(logDirectory: root.appendingPathComponent("logs")), temporaryBase: root)
    let data = NSMutableData()
    guard let ctx = CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 256,
                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
          let writer = CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil) else {
        throw ModeFailure("无法创建样本")
    }
    ctx.setFillColor(red: 0.3, green: 0.4, blue: 0.8, alpha: 1)
    ctx.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
    guard let pixels = ctx.makeImage() else { throw ModeFailure("无法创建测试图片") }
    CGImageDestinationAddImage(writer, pixels, nil)
    guard CGImageDestinationFinalize(writer) else { throw ModeFailure("无法保存测试图片") }
    let original = data as Data
    typealias File = (String, Data)
    let plain: [File] = [("materials/hero.jpg", original)]
    let model: [File] = [
        ("models/hero.json", Data(#"{"material":"materials/hero.json"}"#.utf8)),
        ("materials/hero.json", Data(#"{"passes":[{"shader":"genericimage4","blending":"normal","textures":["hero"]}]}"#.utf8))
    ]
    func scene(_ body: String) -> File {
        ("scene.json", Data("{\"general\":{\"orthogonalprojection\":{\"width\":64,\"height\":64}},\"objects\":[\(body)]}".utf8))
    }
    let hero = #"{"image":"models/hero.json","origin":"32 32 0","size":"64 64"}"#
    func write(_ name: String, _ entries: [File]) throws -> WallpaperItem {
        let dir = root.appendingPathComponent(name)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let package = dir.appendingPathComponent("scene.pkg")
        var header = Data(), content = Data()
        func number(_ n: Int) { withUnsafeBytes(of: Int32(n).littleEndian) { header.append(contentsOf: $0) } }
        func string(_ s: String) { number(s.utf8.count); header.append(contentsOf: s.utf8) }
        string("PKGV0005")
        number(entries.count)
        for (path, payload) in entries {
            string(path); number(content.count); number(payload.count); content.append(payload)
        }
        header.append(content)
        try header.write(to: package)
        return WallpaperItem(id: name, folderURL: dir, title: "hero", type: "scene", previewURL: nil,
                             pkgURL: package, contentRating: "", tags: [], pkgSize: Int64(header.count), issue: nil)
    }

    @MainActor func run(_ item: WallpaperItem, _ mode: SceneImageContent) async throws -> ExtractJob {
        guard let job = queue.enqueue(items: [item], settings: settings, imageExportDestination: root.appendingPathComponent("exports"),
                                      sceneImageContent: mode).first else { throw ModeFailure("无法入队") }
        for _ in 0..<400 where !job.state.isTerminal { try await Task.sleep(nanoseconds: 50_000_000) }
        guard job.state.isTerminal else { queue.cancelAll(); throw ModeFailure("测试超时") }
        return job
    }

    for item in [try write("sole", plain), try write("single", plain + model + [scene(hero)])] {
        for mode in [SceneImageContent.complete, .both] {
            let job = try await run(item, mode)
            guard let result = job.exportedImages, let directory = job.resultDirectory else {
                throw ModeFailure("单图导出失败 \(job.state.label)")
            }
            let files = try ExportedImage.scan(directory: directory)
            try require(files.count == (mode == .both ? 2 : 1), "单图原件应另存，不能吞掉整图或散件")
            try require(files.filter(\.isScenePreview).map { $0.url.lastPathComponent } == [result.sceneFilename ?? ""], "整图标记必须唯一")
            try require(try files.allSatisfy { try Data(contentsOf: $0.url) == original },
                        "单张静态原图必须无损直出 \(item.id) / \(mode) · \(result.files) · \(job.sceneReport?.summary ?? "")")
        }
    }

    let effect = #"{"image":"models/hero.json","origin":"32 32 0","size":"64 64","effects":[{"file":"effects/xray/effect.json","passes":[{"textures":[null,"alt"]}]}]}"#
    let parts: [File] = [("materials/alt.jpg", original), ("materials/masks/fade_mask.jpg", original),
                         ("materials/nested/preview.jpg", original), ("materials/nested/other.jpg", original)]
    let multi = try write("xray", plain + parts + model + [scene(effect + "," + hero)])
    for mode in [SceneImageContent.complete, .both] {
        let job = try await run(multi, mode)
        guard let result = job.exportedImages, let directory = job.resultDirectory else { throw ModeFailure("缺少 X-Ray 场景输出") }
        try require(result.failures.isEmpty && result.sceneFilename == "hero.png", "多图层应另有一张整图")
        let names = Set(result.files)
        let expected: Set<String> = mode == .complete ? ["hero.png"] :
            ["hero.png", "正常.jpg", "X-Ray.jpg", "fade_mask.jpg", "other.jpg", "preview（素材）.jpg"]
        try require(names == expected, "散件应包含遮罩及未配对图片，并避免重复保存配对图：\(names)")
        try require(try fm.contentsOfDirectory(atPath: directory.path).count == expected.count, "写盘数量须与队列一致")
    }

    let missing = #"{"image":"models/unavailable.json","origin":"32 32 0","size":"64 64"}"#
    for item in [try write("missing", plain + [scene(missing)]),
                 try write("loose", plain + [("materials/unrelated.jpg", original)])] {
        let one = try await run(item, .complete)
        guard case .failed = one.state else { throw ModeFailure("不可将残留散件冒充整图") }
        try require(one.resultDirectory == nil, "整图失败不能留下散件")
        let both = try await run(item, .both)
        guard case .partial = both.state, let result = both.exportedImages else { throw ModeFailure("缺整图应保留散件并标注部分完成") }
        try require(result.sceneFilename == nil && result.files.count == (item.id == "loose" ? 2 : 1), "回退时应保留全部散件")
        try require(both.warnings.contains { $0.contains("未生成整图") } && !one.canRetry && !both.canRetry,
                    "明确提示缺少整图，不对缺少布局的场景建议无效重试")
    }
    print("✅ 两种导出模式通过（\(checks) 项断言）")
}
