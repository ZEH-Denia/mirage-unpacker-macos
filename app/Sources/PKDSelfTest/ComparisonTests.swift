import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import PKDKit

/// 生成已知内容的本地参考图，判定方向与范围均可复现，无需素材库或联网。
@MainActor
func runComparisonTests() async throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("pkd-compare-\(UUID().uuidString)", isDirectory: true)
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }

    func problem(_ message: String) -> NSError {
        NSError(domain: "PKD.ComparisonTests", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
    func require(_ value: Bool, _ message: String) throws {
        if !value { throw problem(message) }
    }
    func image(_ width: Int = 160, _ height: Int = 96, reverse: Bool = false, plain: Bool = false,
               bars: Bool = false, transparent: Bool = false, patch: Bool = false) throws -> CGImage {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height,
                                      bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw problem("无法创建测试画面")
        }
        let band = width / 5
        for column in 0..<5 {
            if plain || ((column % 2 == 0) != reverse) {
                context.setFillColor(red: 0.9, green: 0.75, blue: 0.2, alpha: 1)
            } else {
                context.setFillColor(red: 0.12, green: 0.18, blue: 0.65, alpha: 1)
            }
            let end = column == 4 ? width : band * (column + 1)
            context.fill(CGRect(x: column * band, y: 0, width: end - column * band, height: height))
        }
        if bars {
            context.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
            for y in [0, height - 12] { context.fill(CGRect(x: 0, y: y, width: width, height: 12)) }
        }
        if patch {
            context.setFillColor(red: 0.02, green: 0.03, blue: 0.05, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: 20, height: 12))
        }
        if transparent { context.clear(CGRect(x: 0, y: 0, width: band, height: height)) }
        guard let result = context.makeImage() else { throw problem("测试图片生成失败") }
        return result
    }
    func store(_ filename: String, _ images: [CGImage]) throws -> URL {
        let file = root.appendingPathComponent(filename)
        let type: UTType = images.count > 1 ? .gif : .png
        guard let dest = CGImageDestinationCreateWithURL(file as CFURL, type.identifier as CFString, images.count, nil)
        else { throw problem("无法创建图片文件") }
        for frame in images {
            let properties: [CFString: Any] = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.15]]
            CGImageDestinationAddImage(dest, frame, images.count > 1 ? properties as CFDictionary : nil)
        }
        try require(CGImageDestinationFinalize(dest), "无法保存测试图片")
        return file
    }

    let base = try image()
    let changed = try image(reverse: true)
    let result = try store("scene.png", [base])
    let reference = try store("preview.png", [image(80, 48)])
    func compare(_ preview: URL?) -> PreviewComparison {
        PreviewComparison.compare(exported: result, preview: preview)
    }
    let identical = compare(result)
    try require(identical.status == .similar && identical.meanAbsoluteError == 0, "相同图片平均差值应为零")
    let resized = compare(reference)
    try require(resized.status == .similar && (resized.meanAbsoluteError ?? 1) < 0.04, "缩小的相同内容应识别为接近")
    let localized = compare(try store("detail.png", [image(patch: true)]))
    try require(localized.status == .review && (localized.meanAbsoluteError ?? 1) < 0.03,
                "整体均值变化很小时也应提醒显著的局部差异")
    let different = compare(try store("different.png", [changed]))
    try require(different.status == .different && (different.meanAbsoluteError ?? 0) > 0.3, "明显色彩和构图差异应可见")
    guard let crop = base.cropping(to: CGRect(x: 32, y: 0, width: 96, height: 96)) else {
        throw problem("无法生成裁切测试数据")
    }
    let cropped = compare(try store("square.png", [crop]))
    try require(cropped.centerCropped && cropped.status == .review && (cropped.meanAbsoluteError ?? 1) < 0.04,
                "同一中心区域应对齐，裁切结果不能判定整图一致")
    let portrait = compare(try store("portrait.png", [image(30, 160)]))
    try require(portrait.status == .review && portrait.meanAbsoluteError == nil, "不同比例不应强行拉伸")
    let gif = compare(try store("preview.gif", [changed, base]))
    try require(gif.usesFirstFrame && gif.status == .review && (gif.meanAbsoluteError ?? 0) > 0.3,
                "动态预览只看首帧，不能据此判错")
    try require(compare(try store("tiny.png", [image(20, 12)])).status == .review, "低分辨率需人工确认")
    try require(compare(try store("solid.png", [image(plain: true)])).status == .review, "纯色无法检验构图")
    try require(compare(try store("bars.png", [image(bars: true)])).status == .review, "黑边需人工确认")
    try require(compare(try store("alpha.png", [image(transparent: true)])).status == .review, "透明图层需人工确认")
    let corrupt = root.appendingPathComponent("bad.png")
    try Data("not-image-data".utf8).write(to: corrupt)
    try require(compare(nil).status == .unavailable && compare(corrupt).status == .unavailable, "缺少有效预览不能误报")
    try require(PreviewComparison.compare(exported: nil, preview: reference).status == .unavailable,
                "没有整图不能用散件替代")
    let item = LibraryScanner().makeItem(folder: root)
    try require(PreviewComparison.reference(for: item)?.lastPathComponent == "preview.png", "优先使用项目自带预览")
    let archive = root.appendingPathComponent("archive")
    try fm.createDirectory(at: archive, withIntermediateDirectories: false)
    let bare = LibraryScanner().makeItem(folder: archive)
    try require(PreviewComparison.reference(for: bare, in: root)?.lastPathComponent == "preview.png", "查找包内预览")
    let data = try JSONEncoder().encode(cropped)
    let restored = try JSONDecoder().decode(PreviewComparison.self, from: data)
    try require(restored == cropped && !String(decoding: data, as: UTF8.self).contains(root.path),
                "对比结果应可回读并避免保存绝对路径")
}
