import Foundation
import PKDKit
import CoreGraphics
import ImageIO

private struct TileCheckError: Error, CustomStringConvertible {
    let description: String
    init(_ reason: String) { description = reason }
}

@MainActor
func runTileTests() async throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("pkd-tiles-\(UUID().uuidString)", isDirectory: true)
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }
    var checks = 0
    func expect(_ condition: Bool, _ message: String) throws {
        guard condition else { throw TileCheckError(message) }
        checks += 1
    }
    func fixture(_ name: String) throws -> URL {
        let directory = root.appendingPathComponent(name, isDirectory: true)
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    let format = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
    func canvas(_ width: Int, _ height: Int) throws -> CGContext {
        guard let rgb = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                  bytesPerRow: width * 4, space: rgb, bitmapInfo: format) else {
            throw TileCheckError("无法建立测试画布")
        }
        return ctx
    }
    func tile(_ dir: URL, _ name: String, _ x: Int, _ y: Int, width: Int = 32, height: Int = 24,
              alphaHole: Bool = false, flat: Bool = false, inverted: Bool = false) throws {
        let ctx = try canvas(width, height)
        guard let bytes = ctx.data?.assumingMemoryBound(to: UInt8.self) else { throw TileCheckError(name) }
        for row in 0..<height {
            for column in 0..<width {
                let i = 4 * (row * width + column)
                let px = x * width + column, py = y * height + row
                let red = 12 + px * 192 / (width * 2 - 1)
                let green = 18 + py * 188 / (height * 2 - 1)
                let blue = 24 + (px + py) * 184 / (2 * (width + height) - 2)
                let hole = alphaHole && column == 3 && row == 2
                bytes[i] = hole ? 0 : UInt8(flat ? 40 + x : (inverted ? 255 - red : red))
                bytes[i+1] = hole ? 0 : UInt8(flat ? 40 : (inverted ? 255 - green : green))
                bytes[i+2] = hole ? 0 : UInt8(flat ? 40 : (inverted ? 255 - blue : blue))
                bytes[i+3] = hole ? 0 : 255
            }
        }
        let dest = dir.appendingPathComponent(name + ".png")
        guard let image = ctx.makeImage(),
              let writer = CGImageDestinationCreateWithURL(dest as CFURL, "public.png" as CFString, 1, nil)
        else { throw TileCheckError(name) }
        CGImageDestinationAddImage(writer, image, nil)
        guard CGImageDestinationFinalize(writer) else { throw TileCheckError(name) }
    }

    func refuse(_ folder: URL, _ reason: String) throws {
        let result = try TileStitcher.renderIfConfident(in: folder)
        let target = folder.appendingPathComponent(ExperimentalPuppetPreview.outputName)
        try expect(result == nil && !fm.fileExists(atPath: target.path), reason)
    }

    let grid = try fixture("indexed")
    try tile(grid, "wall_x1_y1", 1, 1)
    try tile(grid, "wall_x0_y1", 0, 1)
    try tile(grid, "wall_x1_y0", 1, 0)
    try tile(grid, "wall_x0_y0", 0, 0)
    guard let result = try TileStitcher.renderIfConfident(in: grid, quality: .original) else {
        throw TileCheckError("未识别完整网格")
    }
    try expect(result.columns == 2 && result.rows == 2 && result.confidence >= 0.8, "网格尺寸与接缝得分")
    try expect(result.report.quality == .original && result.report.tileSummary == result.summary, "拼图报告")
    guard let src = CGImageSourceCreateWithURL(result.url as CFURL, nil),
          let image = CGImageSourceCreateImageAtIndex(src, 0, nil) else { throw TileCheckError("未写出拼图") }
    try expect(image.width == 64 && image.height == 48, "保留切片分辨率")
    let drawn = try canvas(64, 48)
    drawn.draw(image, in: CGRect(x: 0, y: 0, width: 64, height: 48))
    drawn.flush()
    guard let pixels = drawn.data?.assumingMemoryBound(to: UInt8.self) else { throw TileCheckError("无法读回拼图") }
    try withExtendedLifetime(drawn) {
        for (x, y) in [(0, 0), (63, 47), (31, 23), (32, 24), (32, 23), (31, 24)] {
            let k = (y * 64 + x) * 4
            try expect(abs(Int(pixels[k]) - (12 + x * 192 / 63)) <= 1
                       && abs(Int(pixels[k + 1]) - (18 + y * 188 / 47)) <= 1 && pixels[k+3] == 255,
                       "行列朝向或接缝错误 \(x),\(y)")
        }
    }
    let original = try Data(contentsOf: result.url)
    try expect(try TileStitcher.renderIfConfident(in: grid) == nil, "不得重复覆盖已有合成图")
    try expect(try Data(contentsOf: result.url) == original, "原文件应逐字节保留")

    let anon = try fixture("unnamed")
    try tile(anon, "z", 0, 0)
    try tile(anon, "a", 1, 0)
    let horizontal = try TileStitcher.renderIfConfident(in: anon)
    try expect(horizontal?.columns == 2 && horizontal?.rows == 1 && horizontal?.report.quality == .high,
               "内容匹配应独立于文件排序")
    let vertical = try fixture("vertical")
    try tile(vertical, "r2_c1", 0, 1)
    try tile(vertical, "r1_c1", 0, 0)
    try expect(try TileStitcher.renderIfConfident(in: vertical)?.rows == 2, "竖向切片")
    let wide = try fixture("wide")
    try tile(wide, "left", 0, 0, width: 900)
    try tile(wide, "right", 1, 0, width: 900)
    try expect(try TileStitcher.renderIfConfident(in: wide, quality: .quick)?.report.outputWidth == 1600,
               "快速档限制分辨率")

    let isolated = try fixture("single")
    try tile(isolated, "only", 0, 0)
    try refuse(isolated, "单张纹理")
    let sparse = try fixture("sparse")
    try tile(sparse, "a", 0, 0)
    try tile(sparse, "b", 1, 0)
    try tile(sparse, "c", 0, 1)
    try refuse(sparse, "L 形缺块")
    let gap = try fixture("gap")
    try tile(gap, "tile_x0_y0", 0, 0)
    try tile(gap, "tile_x2_y0", 1, 0)
    try refuse(gap, "名称存在缺号")
    let swapped = try fixture("swapped")
    try tile(swapped, "tile_x1_y0", 0, 0)
    try tile(swapped, "tile_x0_y0", 1, 0)
    try refuse(swapped, "方向与命名不符")
    let alpha = try fixture("transparent")
    try tile(alpha, "a", 0, 0)
    try tile(alpha, "b", 1, 0, alphaHole: true)
    try refuse(alpha, "内部透明像素")
    let size = try fixture("mismatch")
    try tile(size, "a", 0, 0)
    try tile(size, "b", 1, 0, width: 30)
    try refuse(size, "尺寸不同")
    let plain = try fixture("plain")
    try tile(plain, "a", 0, 0, flat: true)
    try tile(plain, "b", 1, 0, flat: true)
    try refuse(plain, "纯色相似不构成拼接依据")
    let stray = try fixture("stray")
    try tile(stray, "a", 0, 0)
    try tile(stray, "b", 1, 0)
    try tile(stray, "c", 0, 1, inverted: true)
    try refuse(stray, "孤立纹理不得被舍弃")
    let copies = try fixture("copies")
    try tile(copies, "a", 0, 0)
    try tile(copies, "b", 0, 0)
    try refuse(copies, "重复图片")
    let layout = try fixture("layout")
    try tile(layout, "a", 0, 0)
    try tile(layout, "b", 1, 0)
    try Data(#"{"objects":[{"image":"a","origin":"0 0 0"}]}"#.utf8).write(to: layout.appendingPathComponent("scene.json"))
    try refuse(layout, "不得覆盖已有场景布局")
    let auxiliary = try fixture("auxiliary")
    try tile(auxiliary, "main", 0, 0)
    try tile(auxiliary, "mask_1", 1, 0)
    try refuse(auxiliary, "不能将效果遮罩视为拼图")
    let effect = try fixture("effect")
    try tile(effect, "a", 0, 0)
    try tile(effect, "b", 1, 0)
    try Data(#"{"objects":[{"image":"a","effects":[{"file":"xray"}]}]}"#.utf8).write(to: effect.appendingPathComponent("scene.json"))
    try refuse(effect, "不能忽略已有的图层特效")
    let cancel = Task { @MainActor in try TileStitcher.renderIfConfident(in: isolated) }
    cancel.cancel()
    do {
        _ = try await cancel.value
        throw TileCheckError("应响应取消")
    } catch is CancellationError {
        checks += 1
    }
    print("Tile tests passed (\(checks))")
}
