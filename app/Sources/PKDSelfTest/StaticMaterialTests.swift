import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import PKDKit

/// 从 scene.json 到最终 PNG 的语义回归，不依赖内置引擎资源或用户壁纸。
@MainActor
func runStaticMaterialTests() async throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("pkd-material-\(UUID().uuidString)", isDirectory: true)
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }
    for directory in ["materials", "models"] {
        try fm.createDirectory(at: root.appendingPathComponent(directory), withIntermediateDirectories: false)
    }
    func problem(_ description: String) -> NSError {
        NSError(domain: "PKD.StaticMaterialTests", code: 1, userInfo: [NSLocalizedDescriptionKey: description])
    }
    func require(_ value: Bool, _ description: String) throws {
        if !value { throw problem(description) }
    }
    func json(_ path: String, _ object: [String: Any]) throws {
        try JSONSerialization.data(withJSONObject: object).write(to: root.appendingPathComponent(path), options: .atomic)
    }
    let rgba = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
    func bitmap(_ width: Int, _ height: Int) throws -> CGContext {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                  bytesPerRow: width * 4, space: space, bitmapInfo: rgba)
        else { throw problem("无法创建材质测试缓冲") }
        return ctx
    }
    func texture(_ name: String, width: Int = 32, height: Int = 16, draw: (CGContext) -> Void) throws {
        let ctx = try bitmap(width, height)
        ctx.clear(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.setBlendMode(.copy)
        draw(ctx)
        let url = root.appendingPathComponent("materials/" + name + ".png")
        guard let image = ctx.makeImage(),
              let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
        else { throw problem("无法生成测试纹理") }
        CGImageDestinationAddImage(dest, image, nil)
        try require(CGImageDestinationFinalize(dest), "PNG 编码失败")
    }
    func fill(_ name: String, _ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ alpha: CGFloat = 1) throws {
        try texture(name) { ctx in
            ctx.setFillColor(red: r, green: g, blue: b, alpha: alpha)
            ctx.fill(CGRect(x: 0, y: 0, width: 32, height: 16))
        }
    }
    try fill("white", 1, 1, 1)
    try fill("red", 1, 0, 0)
    try fill("blue", 0, 0, 1)
    try fill("half", 1, 1, 1, 0.5)
    try texture("weight", width: 16, height: 8) { ctx in
        ctx.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: 16, height: 8))
        ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        ctx.fill(CGRect(x: 8, y: 0, width: 8, height: 8))
    }
    try texture("opacity", width: 16, height: 8) { ctx in
        // 黑色且部分不透明：误用亮度时会全黑，替换而非乘原透明度时会过亮。
        ctx.setFillColor(red: 0, green: 0, blue: 0, alpha: 0.5)
        ctx.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
    }
    try json("models/test.json", ["material": "materials/test.json"])
    func scene(center: Int) throws {
        let object = ["image": "models/test.json", "size": "32 16", "origin": "\(center) 8 0"]
        let general: [String: Any] = ["orthogonalprojection": ["width": 32, "height": 16], "clearcolor": "0 0 0"]
        try json("scene.json", ["general": general, "objects": [object]])
    }
    func layer(_ textures: [String], _ blending: String, flags: [String: Any] = [:]) -> [String: Any] {
        ["shader": "genericimage4", "blending": blending, "textures": textures, "combos": flags]
    }
    func render(_ passes: [[String: Any]]) throws -> CGContext {
        try json("materials/test.json", ["passes": passes])
        let result = try ExperimentalPuppetPreview.renderDetailed(in: root)
        try require(result.rendered, "有遮罩或多层混合时不能直接返回源图")
        let file = root.appendingPathComponent(ExperimentalPuppetPreview.outputName)
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
              let output = CGImageSourceCreateImageAtIndex(source, 0, nil) else { throw problem("场景输出不存在") }
        let ctx = try bitmap(output.width, output.height)
        ctx.draw(output, in: CGRect(x: 0, y: 0, width: output.width, height: output.height))
        return ctx
    }
    func sample(_ bitmap: CGContext, _ x: Int, _ expected: [Int], _ label: String) throws {
        guard let memory = bitmap.data else { throw problem("无法取样") }
        let offset = bitmap.bytesPerRow * (bitmap.height / 2) + (x * bitmap.width / 32) * 4
        let rgb = (0..<3).map { Int(memory.load(fromByteOffset: offset + $0, as: UInt8.self)) }
        try require(zip(rgb, expected).allSatisfy { abs($0.0 - $0.1) <= 5 }, "\(label) 实际 \(rgb)，预期 \(expected)")
    }

    try scene(center: 16)
    let mask = layer(["white", "weight"], "normal", flags: ["MASK": 1])
    let masked = try render([mask])
    try sample(masked, 4, [0, 0, 0], "MASK 黑色区域")
    try sample(masked, 28, [255, 255, 255], "MASK 白色区域按纹理坐标缩放")
    let alpha = try render([layer(["half", "opacity"], "translucent", flags: ["ALPHAMASK": true])])
    try sample(alpha, 4, [64, 64, 64], "半透明原图乘半透明遮罩")
    try sample(alpha, 28, [0, 0, 0], "透明区域")
    try scene(center: 24)
    let shifted = try render([mask])
    try sample(shifted, 19, [0, 0, 0], "移动和裁切后遮罩与图层一起移动")
    try sample(shifted, 29, [255, 255, 255], "移动后保留的右半层")

    try scene(center: 16)
    for (mode, expected) in [("add", [255, 0, 255]), ("overlay", [255, 0, 0]),
                             ("darken", [0, 0, 0]), ("lighten", [255, 0, 255])] {
        let mixed = try render([layer(["red"], "normal"), layer(["blue"], mode)])
        try sample(mixed, 12, expected, "\(mode) 的显式逐层混合顺序")
    }

    let unsupported: [[[String: Any]]] = [
        [layer(["white", "weight"], "normal")],
        [layer(["white", "weight"], "normal", flags: ["MASK": 1, "ALPHAMASK": 1])],
        [layer(["white"], "normal", flags: ["MASK": 1])],
        [layer(["white", "weight", "blue"], "normal", flags: ["MASK": 1])],
        [layer(["white"], "normal"), layer(["blue"], "unknown")],
        [layer(["white"], "normal"), ["shader": "genericimage", "textures": ["blue"], "blending": "add", "target": "offscreen"]]
    ]
    for passes in unsupported {
        try json("materials/test.json", ["passes": passes])
        var rejected = false
        do { _ = try ExperimentalPuppetPreview.renderDetailed(in: root) }
        catch { rejected = true }
        try require(rejected, "语义不明的材质必须回退")
    }
}
