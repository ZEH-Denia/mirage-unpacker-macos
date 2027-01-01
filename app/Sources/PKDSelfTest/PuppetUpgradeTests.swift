import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import PKDKit

/// 两个矩形在 PNG 中左右相邻，在 UV 网格中次序相反。骨骼模型把子骨排在父骨之前。
private struct PuppetFixture {
    var data = Data()

    mutating func little<T: FixedWidthInteger>(_ x: T) {
        withUnsafeBytes(of: x.littleEndian) { data.append(contentsOf: $0) }
    }
    mutating func word(_ x: Int) { little(UInt32(x)) }
    mutating func floats(_ values: [Float]) { for f in values { little(f.bitPattern) } }
    mutating func string(_ s: String) { data.append(contentsOf: s.utf8); data.append(0) }
    mutating func section(_ name: String, _ block: (inout Self) -> Void) {
        var body = Self()
        block(&body)
        string(name)
        word(data.count + 4 + body.data.count)
        data.append(body.data)
    }

    static func model(version: Int, flags: Int, extra: Bool = false, skeleton: Bool = false,
                      cycle: Bool = false, overlap: Bool = false) -> Data {
        var blob = Self()
        blob.string("MDLV00\(version)")
        blob.word(flags); blob.word(1); blob.word(1)
        blob.string("materials/atlas.json")
        blob.word(extra ? 2 : 0)
        if extra { blob.word(1) }
        blob.floats([-32, -16, 0, 32, 16, 0])
        blob.word(flags)
        var vertices = Self()
        for piece in 0..<2 {
            for (x,y) in [(0,0),(1,0),(1,1),(0,1)] {
                vertices.floats([Float(32 * (x + piece - 1)), Float(32 * y - 16), 0])
                if flags & 2 != 0 { vertices.floats([0,0,1]) }
                if flags & 4 != 0 { vertices.floats([1,0,0,1]) }
                if flags & 0x10000 != 0 { vertices.word(0) }
                if flags & 0x800000 != 0 {
                    vertices.word(piece)
                    for _ in 0..<3 { vertices.word(0) }
                }
                if flags & 0x1000000 != 0 { vertices.floats([1,0,0,0]) }
                if flags & (8 | 32) != 0 { vertices.floats([Float(1 - piece + x) / 2, Float(1 - y)]) }
                if flags & 32 != 0 { vertices.floats([0,0]) }
            }
        }
        blob.word(vertices.data.count)
        blob.data.append(vertices.data)
        let triangles: [UInt16] = [0,1,2,0,2,3,4,5,6,4,6,7]
        blob.word(2 * triangles.count)
        for index in triangles { blob.little(index) }
        guard skeleton else { return blob.data }
        blob.little(UInt16(0))
        if version > 21 { blob.word(0) }
        blob.section("MDLS0004") { b in
            b.word(2)
            for bone in 0...1 {
                b.string("bone\(bone)"); b.word(1)
                b.word(bone == 0 ? 1 : (cycle ? 0 : 0xffff_ffff))
                b.word(64)
                b.floats([1,0,0,0, 0,1,0,0, 0,0,1,0, bone == 0 ? 4 : 0,0,0,1])
                b.string("{}")
            }
        }
        blob.section("MDLA0006") { b in
            b.word(2)
            for animation in 0...1 {
                b.word(animation + 1); b.word(0)
                b.string("move\(animation)"); b.string("loop")
                b.floats([30]); b.word(1); b.word(0); b.word(2)
                for bone in 0...1 {
                    b.word(0)
                    if bone != (overlap ? 0 : animation) { b.word(0); continue }
                    b.word(72)
                    b.floats([bone == 0 ? 8 : 0, bone == 1 ? 6 : 0,0, 0,0,0, 1,1,1])
                    b.floats([88,88,0, 0,0,0, 1,1,1])
                }
                b.word(0); b.little(UInt16(0))
                b.floats([0,0,0,0,0,0]); b.data.append(0)
                b.word(0)
            }
        }
        return blob.data
    }
}

@MainActor
func runPuppetUpgradeTests() async throws {
    let fm = FileManager.default
    let base = fm.temporaryDirectory.appendingPathComponent("pkd-puppet-tests-\(UUID().uuidString)", isDirectory: true)
    try fm.createDirectory(at: base, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: base) }
    var checks = 0
    func failure(_ message: String) -> NSError {
        NSError(domain: "PKD.PuppetUpgradeTests", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
    func expect(_ ok: Bool, _ message: String) throws {
        guard ok else { throw failure(message) }
        checks += 1
    }

    let data = PuppetFixture.model(version: 22, flags: 0x01800009, extra: true, skeleton: true)
    let layers: [[String: Any]] = [
        ["animation": ["value": 1], "blend": ["value": 0.5]],
        ["animation": 2, "visible": ["value": true]],
        ["animation": 1, "visible": ["value": false]],
    ]
    guard let (geometry, info) = try PuppetSkinning.pose(data: data, layers: layers) else {
        throw failure("未能解析乱序父链与两条独立轨道")
    }
    try expect(info.appliedAnimations == [1,2], "应只组合可见且独立的通道")
    try expect(geometry.positions.count == 8 && geometry.indices.count == 12, "网格拓扑被改变")
    try expect(geometry.positions[0] == CGPoint(x: -30, y: -10), "首帧的父子位移与半权重")
    try expect(geometry.positions[4] == CGPoint(x: 0, y: -10), "子动画不应移动父骨")
    try expect(geometry.texcoords[0] == CGPoint(x: 0.5, y: 1), "蒙皮不得改变图集 UV")
    let reversed = try PuppetSkinning.pose(data: data, layers: Array(layers.reversed()))
    try expect(reversed?.0.positions == geometry.positions, "独立轨道与声明顺序无关")
    let cycle = PuppetFixture.model(version: 23, flags: 0x0180000f, skeleton: true, cycle: true)
    try expect(try PuppetSkinning.pose(data: cycle, layers: layers) == nil, "循环父链必须拒绝蒙皮")
    let overlap = PuppetFixture.model(version: 22, flags: 0x01800009, skeleton: true, overlap: true)
    let fallback = try PuppetSkinning.pose(data: overlap, layers: layers)
    try expect(fallback?.1.appliedAnimation == nil && fallback?.0.positions.first == CGPoint(x: -32, y: -16),
               "同一骨骼的多条轨道不可猜测优先级")
    let invalid = try PuppetSkinning.pose(data: data, layers: [["animation": Int.max]])
    try expect(invalid?.1.appliedAnimation == nil, "超出 Int32 的动画编号必须安全回退")

    for sub in ["materials","models"] {
        try fm.createDirectory(at: base.appendingPathComponent(sub), withIntermediateDirectories: false)
    }
    func write(_ file: String, _ json: [String: Any]) throws {
        try JSONSerialization.data(withJSONObject: json).write(to: base.appendingPathComponent(file))
    }
    try write("models/atlas.json", ["material":"materials/atlas.json", "puppet":"models/atlas.mdl"])
    try write("materials/atlas.json", ["passes":[["shader":"genericimage4","textures":["atlas"]]]])
    func scene(_ tracks: [[String: Any]]) throws {
        let obj: [String: Any] = ["image":"models/atlas.json", "origin":"32 16 0", "animationlayers":tracks]
        try write("scene.json", ["general":["orthogonalprojection":["width":64,"height":32],"clearcolor":"0 0 0"],"objects":[obj]])
    }

    let atlas = base.appendingPathComponent("materials/atlas.png")
    let model = base.appendingPathComponent("models/atlas.mdl")
    let output = base.appendingPathComponent(ExperimentalPuppetPreview.outputName)
    let format = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
          let context = CGContext(data: nil, width: 16, height: 8, bitsPerComponent: 8, bytesPerRow: 64,
                                  space: space, bitmapInfo: format),
          let writer = CGImageDestinationCreateWithURL(atlas as CFURL, UTType.png.identifier as CFString, 1, nil)
    else { throw failure("无法准备图集") }
    context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
    context.setFillColor(red: 0, green: 0, blue: 1, alpha: 1)
    context.fill(CGRect(x: 8, y: 0, width: 8, height: 8))
    guard let image = context.makeImage() else { throw failure("无法生成图集") }
    CGImageDestinationAddImage(writer, image, nil)
    guard CGImageDestinationFinalize(writer) else { throw failure("无法保存图集") }

    func rgb(_ x: Int, _ y: Int) throws -> [Int] {
        guard let reader = CGImageSourceCreateWithURL(output as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(reader, 0, nil),
              let pixel = image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)),
              let rgb = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                  space: space, bitmapInfo: format),
              let bytes = rgb.data?.assumingMemoryBound(to: UInt8.self) else { throw failure("无法读取输出") }
        rgb.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return (0..<3).map { Int(bytes[$0]) }
    }
    try scene([])
    for (version, flags, extra) in [(21, 0x9, false), (22, 0x0180000f, true), (23, 0x10021, false)] {
        try PuppetFixture.model(version: version, flags: flags, extra: extra).write(to: model)
        let result = try ExperimentalPuppetPreview.renderDetailed(in: base, quality: .original)
        try expect(result.rendered && result.report.drawnLayers == 1, "MDLV \(version) 图集未渲染")
        try expect(try rgb(12, 6) == [0,0,255], "右侧蓝色纹理应还原到左侧")
        try expect(try rgb(54, 6) == [255,0,0], "左侧红色纹理应还原到右侧")
        try expect(try rgb(31, 8) == [0,0,255] && rgb(32, 8) == [255,0,0], "相邻图块应无串色和裂缝")
    }
    try data.write(to: model)
    try scene(layers)
    let posed = try ExperimentalPuppetPreview.renderDetailed(in: base, quality: .original)
    try expect(posed.rendered && posed.report.posedPuppets == 1, "渲染记录未标明蒙皮")
    try expect(try rgb(48, 29) == [0,0,0], "朝上平移后下边应露出背景")
    try expect(try rgb(0, 10) == [0,0,0] && rgb(8, 10) == [0,0,255], "子骨半权重平移未反映在成图")
    print("✅ 骨骼与 UV 图集还原通过（\(checks) 项断言）")
}
