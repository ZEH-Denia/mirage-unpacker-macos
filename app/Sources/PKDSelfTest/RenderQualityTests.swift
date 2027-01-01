import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import PKDKit

/// 合成图独立构造，无需下载真实壁纸。像素坐标从 PNG 左上角开始。
@MainActor
func runRenderQualityTests() async throws {
    let fm = FileManager.default
    let base = fm.temporaryDirectory.appendingPathComponent("pkd-quality-\(UUID().uuidString)", isDirectory: true)
    try fm.createDirectory(at: base, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: base) }
    let output = base.appendingPathComponent(ExperimentalPuppetPreview.outputName)
    func fail(_ message: String) -> NSError {
        NSError(domain: "PKD.RenderQualityTests", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
    var count = 0
    func verify(_ correct: Bool, _ reason: String) throws {
        guard correct else { throw fail(reason) }
        count += 1
    }
    func json(_ file: String, _ value: [String: Any]) throws {
        try JSONSerialization.data(withJSONObject: value).write(to: base.appendingPathComponent(file))
    }
    func scene(_ width: Int, _ height: Int, _ objects: [[String: Any]]) throws {
        try json("scene.json", ["general": ["orthogonalprojection": ["width": width, "height": height],
                                             "clearcolor": "0 0 0"], "objects": objects])
    }
    func read(_ url: URL) throws -> CGImage {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let bitmap = CGImageSourceCreateImageAtIndex(source, 0, nil) else { throw fail("PNG 解码失败") }
        return bitmap
    }
    func pixel(_ image: CGImage, _ x: Int, _ y: Int, _ expected: [Int], _ note: String) throws {
        guard let one = image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)),
              let rgb = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                      space: rgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                                      | CGBitmapInfo.byteOrder32Big.rawValue) else { throw fail("像素读取失败") }
        context.draw(one, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        guard let bytes = context.data?.assumingMemoryBound(to: UInt8.self) else { throw fail("无像素数据") }
        let values = (0..<4).map { Int(bytes[$0]) }
        try verify(expected.indices.allSatisfy { abs(values[$0] - expected[$0]) < 4 },
                   "\(note) 期望 \(expected)，得到 \(values)")
    }

    let solid: [String: Any] = ["image": "models/util/solidlayer.json", "origin": "2500 5 0",
                                "size": "5000 10", "color": "1 0 0", "alpha": 1]
    try scene(5000, 10, [solid])
    for (quality, width, height) in [(SceneRenderQuality.quick, 1600, 3), (.high, 4096, 8), (.original, 5000, 10)] {
        let outcome = try ExperimentalPuppetPreview.renderDetailed(in: base, quality: quality)
        let image = try read(output)
        try verify(outcome.rendered && image.width == width && image.height == height, "\(quality.title) 尺寸错误")
        try verify(outcome.report.outputWidth == width && outcome.report.outputHeight == height
                   && outcome.report.quality == quality, "报告尺寸与图片不一致")
        try pixel(image, width / 2, 1, [255, 0, 0], "输出色彩")
    }

    // 每带 1023 行，第二带只有 7 行。覆盖上下方向、带界线和透明叠加。
    try scene(4100, 1030, [
        ["image": "models/util/solidlayer.json", "origin": "2050 515 0", "size": "4100 1030", "color": "0 0 1"],
        ["image": "models/util/solidlayer.json", "origin": "2050 515 0", "size": "4100 1030",
         "alpha": 0.5, "color": "0 1 0", "effects": [["name": "test"]]],
        ["image": "models/util/solidlayer.json", "origin": "2050 103 0", "size": "4100 206", "color": "1 0 0"],
        ["text": "隐藏", "visible": false], ["text": "不支持的文本对象"],
    ])
    let report = try ExperimentalPuppetPreview.renderDetailed(in: base, quality: .original).report
    try verify(report.renderedBands == 2 && report.drawnLayers == 3, "分块不可重复统计图层")
    try verify(report.ignoredEffects == 1 && report.undrawnObjects == 1 && report.hiddenLayers == 1, "缺少未还原内容")
    let large = try read(output)
    try verify(large.width == 4100 && large.height == 1030, "大图画布被缩放")
    try pixel(large, 20, 2, [0, 128, 127], "上端叠加")
    for y in [1022, 1023, 1029] { try pixel(large, 100, y, [255, 0, 0], "分块坐标 \(y)") }

    // 超过总像素限制必须显式失败，已有结果保留。
    try scene(16_384, 16_384, [solid])
    let saved = try Data(contentsOf: output)
    var refused = false
    do { _ = try ExperimentalPuppetPreview.renderDetailed(in: base, quality: .original) }
    catch { refused = true }
    let retained = try Data(contentsOf: output)
    try verify(refused && retained == saved, "超大画布不可覆盖旧图")

    try fm.createDirectory(at: base.appendingPathComponent("materials"), withIntermediateDirectories: false)
    try fm.createDirectory(at: base.appendingPathComponent("models"), withIntermediateDirectories: false)
    let red = base.appendingPathComponent("materials/red.png")
    let blue = base.appendingPathComponent("materials/blue.png")
    for (name, color) in [(red, "1 0 0"), (blue, "0 0 1")] {
        try scene(64, 64, [["image": "models/util/solidlayer.json", "origin": "32 32 0",
                            "size": "64 64", "color": color]])
        _ = try ExperimentalPuppetPreview.renderDetailed(in: base, quality: .original)
        try fm.copyItem(at: output, to: name)
    }
    try json("models/top.json", ["material": "materials/top.json"])
    for (blend, expected) in [("multiply", [0, 0, 0]), ("screen", [255, 0, 255])] {
        try json("materials/top.json", ["passes": [["shader": "genericimage", "blending": blend, "textures": ["blue"]]]])
        try scene(64, 64, [
            ["image": "models/util/solidlayer.json", "origin": "32 32 0", "size": "64 64", "color": "1 0 0"],
            ["image": "models/top.json", "origin": "32 32 0", "size": "64 64"],
        ])
        let result = try ExperimentalPuppetPreview.renderDetailed(in: base, quality: .original)
        try verify(result.report.blendedLayers == 1, "混合图层未计入报告")
        try pixel(read(output), 32, 32, expected, blend)
    }

    var settings = XRayComposition()
    settings.center = CGPoint(x: 0.25, y: 0.125)
    settings.radius = 0.1
    for mode in XRayDisplayMode.allCases {
        settings.mode = mode
        let file = base.appendingPathComponent("\(mode.rawValue).png")
        try settings.save(normalURL: red, xrayURL: blue, to: file)
        let image = try read(file)
        try verify(image.width == 64 && image.height == 64, "X-Ray 合成尺寸错误")
        switch mode {
        case .split:
            try pixel(image, 15, 30, [0, 0, 255], "滑块左侧")
            try pixel(image, 45, 30, [255, 0, 0], "滑块右侧")
        case .spotlight:
            try pixel(image, 16, 8, [0, 0, 255], "跟随圆心")
            try pixel(image, 16, 56, [255, 0, 0], "跟随掩膜方向")
        case .overlay: try pixel(image, 16, 16, [127, 0, 128], "半透明叠加")
        case .normal: try pixel(image, 16, 16, [255, 0, 0], "正常图")
        case .xray: try pixel(image, 16, 16, [0, 0, 255], "X-Ray 层")
        }
    }
    refused = false
    do { try settings.save(normalURL: red, xrayURL: blue, to: red) }
    catch { refused = true }
    try verify(refused, "合成导出不得覆盖已有文件")
    try pixel(read(red), 32, 32, [255, 0, 0], "保留原图")
    try verify(!fm.contentsOfDirectory(atPath: base.path).contains { $0.hasPrefix(".pkd-") }, "不应遗留暂存文件")
    print("✅ 渲染质量与 X-Ray 合成通过（\(count) 项断言）")
}
