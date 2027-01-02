import Foundation
import CoreGraphics
import ImageIO

/// 比较两份文件的可见外观，结果只作检查线索，不能决定渲染成功与否。
/// 不存储用户文件路径或原图。导出和预览共用同一套判定。
public struct PreviewComparison: Codable, Equatable, Sendable {
    public enum Status: String, Codable, Sendable {
        case similar, different, review, unavailable
    }

    public struct Dimensions: Codable, Equatable, Sendable {
        public let width: Int
        public let height: Int

        public var label: String { "\(width) × \(height)" }
        var ratio: Double { Double(width) / Double(height) }
        var shortSide: Int { min(width, height) }
    }

    public let status: Status
    public let summary: String
    public let detail: String
    public let exportedSize: Dimensions?
    public let previewSize: Dimensions?
    /// sRGB 缩略图每通道的平均绝对误差，0 表示采样值相同，1 为最大差值。
    public let meanAbsoluteError: Double?
    public let usesFirstFrame: Bool
    /// 只指比较时采用居中裁切假设，不修改导出图，也不推断作者实际采用的裁切方式。
    public let centerCropped: Bool

    static let referenceNames = ["preview.jpg", "preview.jpeg", "preview.png", "preview.gif", "preview.webp"]

    /// 限定在当前作品目录内。部分归档把预览放在包内，恢复的任务也可能没有 previewURL。
    public static func reference(for item: WallpaperItem, in decodedDirectory: URL? = nil) -> URL? {
        for folder in [item.folderURL, decodedDirectory].compactMap({ $0 }) {
            let parent = StorageScanner.canonicalPath(folder)
            guard !parent.isEmpty, parent != "/" else { continue }
            var files = referenceNames.map { folder.appendingPathComponent($0) }
            if folder == item.folderURL, let declared = item.previewURL { files.insert(declared, at: 0) }
            for file in files {
                guard file.isFileURL,
                      StorageScanner.canonicalPath(file).hasPrefix(parent + "/"),
                      (try? file.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { continue }
                return file
            }
        }
        return nil
    }

    /// 包含本地文件读取和小图解码，由后台任务调用。
    public static func compare(exported: URL?, preview: URL?) -> PreviewComparison {
        guard let exported else { return unavailable("没有可比较的整图") }
        guard let preview else { return unavailable("壁纸未提供预览图") }
        guard !Task.isCancelled else { return unavailable("已取消对比") }
        guard let source = Frame(url: preview) else { return unavailable("无法读取自带预览图") }
        guard !Task.isCancelled else { return unavailable("已取消对比") }
        guard let result = Frame(url: exported) else { return unavailable("无法读取整图") }
        let animated = source.animated || result.animated
        let ratio = result.size.ratio / source.size.ratio
        let retained = min(ratio, 1 / ratio)
        var notes: [String] = []
        var cropped = false
        if animated { notes.append("动态内容仅对比首帧，时间点可能不同。") }
        func report(_ status: Status, _ summary: String, error: Double? = nil) -> PreviewComparison {
            PreviewComparison(status: status, summary: summary, detail: notes.joined(),
                              exportedSize: result.size, previewSize: source.size,
                              meanAbsoluteError: error, usesFirstFrame: animated, centerCropped: cropped)
        }

        guard min(source.size.shortSide, result.size.shortSide) >= 24 else {
            notes.append("至少一张图片的短边低于 24 像素，无法可靠比较细节。")
            return report(.review, "分辨率过低，请目视检查")
        }
        guard retained >= 0.5, min(source.size.ratio, 1 / source.size.ratio) >= 0.15 else {
            notes.append("宽高比不适合直接比较。没有拉伸或强行裁掉大部分画面。")
            return report(.review, "画幅差异较大，请目视检查")
        }
        cropped = retained < 0.98
        if cropped {
            notes.append("两图比例不同。仅对比整图中心约 \(Int((retained * 100).rounded()))% 的面积，作者的实际取景可能不同。")
        }

        let edge = min(128, max(source.size.width, source.size.height), max(result.size.width, result.size.height))
        let width = max(1, Int((Double(edge) * min(1, source.size.ratio)).rounded()))
        let height = max(1, Int((Double(edge) / max(1, source.size.ratio)).rounded()))
        guard let a = result.samples(width: width, height: height, crop: cropped),
              let b = source.samples(width: width, height: height, crop: false) else {
            return unavailable("无法生成对比缩略图")
        }
        let measurement = Measurement(a, b, width: width, height: height)
        let error = measurement.meanError
        let value = String(format: "%.1f", error * 255)
        notes.append("按 \(width) × \(height) 采样，RGB 通道平均差值为 \(value)/255，越小越接近。")
        if measurement.hasTransparency {
            notes.append("图片包含透明区域，背景色会改变外观。")
            return report(.review, "有透明区域，请目视检查", error: error)
        }
        if measurement.lowDetail {
            notes.append("画面明暗层次很少，无法可靠判断构图是否一致。")
            return report(.review, "画面细节不足，请目视检查", error: error)
        }
        if measurement.hasBars {
            notes.append("检测到连续深色边缘，可能有留黑或不同取景。")
            return report(.review, "可能存在黑边，请目视检查", error: error)
        }
        if animated || cropped {
            return report(.review, animated ? "动态首帧，仅供参考" : "已按中心裁切对比，仅供参考", error: error)
        }
        // 同时要求颜色与空间结构提供一致证据，避免将少量文字、压缩噪声或曝光变化判成异常。
        if error <= 0.065 && measurement.correlation >= 0.80 {
            if measurement.localDifference {
                notes.append("整体外观接近，但有局部区域变化明显。可检查前景、文字或角标。")
                return report(.review, "局部有差异，建议并排查看", error: error)
            }
            return report(.similar, "整图与自带预览接近", error: error)
        }
        if error >= 0.20 && measurement.correlation < 0.45 {
            notes.append("自带预览也可能是海报或其他帧，建议检查图层和构图。")
            return report(.different, "整图与自带预览差异较大", error: error)
        }
        return report(.review, "画面有差异，建议并排查看", error: error)
    }

    private static func unavailable(_ why: String) -> PreviewComparison {
        PreviewComparison(status: .unavailable, summary: why, detail: "未进行自动对比。",
                          exportedSize: nil, previewSize: nil, meanAbsoluteError: nil,
                          usesFirstFrame: false, centerCropped: false)
    }

    private struct Frame {
        let image: CGImage
        let size: Dimensions
        let animated: Bool

        init?(url: URL) {
            guard url.isFileURL,
                  (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true,
                  let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
                  let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let w = properties[kCGImagePropertyPixelWidth] as? Int, w > 0,
                  let h = properties[kCGImagePropertyPixelHeight] as? Int, h > 0,
                  let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceShouldCacheImmediately: true,
                    kCGImageSourceThumbnailMaxPixelSize: 512
                  ] as CFDictionary) else { return nil }
            let rotated = (5...8).contains(properties[kCGImagePropertyOrientation] as? Int ?? 1)
            size = Dimensions(width: rotated ? h : w, height: rotated ? w : h)
            animated = CGImageSourceGetCount(source) > 1
            image = thumbnail
        }

        func samples(width: Int, height: Int, crop: Bool) -> [UInt8]? {
            guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
            var pixels = [UInt8](repeating: 0, count: 4 * width * height)
            let drawn = pixels.withUnsafeMutableBytes { bytes -> Bool in
                guard let context = CGContext(data: bytes.baseAddress, width: width, height: height,
                    bitsPerComponent: 8, bytesPerRow: width * 4, space: colorSpace,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)
                else { return false }
                var rect = CGRect(x: 0, y: 0, width: width, height: height)
                if crop {
                    let scale = max(rect.width / CGFloat(image.width), rect.height / CGFloat(image.height))
                    let w = CGFloat(image.width) * scale
                    let h = CGFloat(image.height) * scale
                    rect = CGRect(x: (rect.width - w) / 2, y: (rect.height - h) / 2, width: w, height: h)
                }
                context.interpolationQuality = .high
                context.setBlendMode(.copy)
                context.draw(image, in: rect)
                return true
            }
            return drawn ? pixels : nil
        }
    }

    private struct Measurement {
        let meanError: Double
        let correlation: Double
        let lowDetail: Bool
        let hasTransparency: Bool
        let hasBars: Bool
        let localDifference: Bool

        init(_ a: [UInt8], _ b: [UInt8], width: Int, height: Int) {
            let count = Double(width * height)
            // 8 × 8 分区避免整图平均值掩盖局部图层变化。
            var regionError = [Double](repeating: 0, count: 64)
            var regionPixels = [Int](repeating: 0, count: 64)
            var total = 0.0, x = 0.0, y = 0.0, xx = 0.0, yy = 0.0, xy = 0.0, transparent = 0.0
            for i in stride(from: 0, to: a.count, by: 4) {
                let alphaA = Double(255 - a[i + 3]) * 0.5
                let alphaB = Double(255 - b[i + 3]) * 0.5
                if a[i + 3] < 245 || b[i + 3] < 245 { transparent += 1 }
                let index = i / 4
                let region = (index / width * 8 / height) * 8 + (index % width) * 8 / width
                regionPixels[region] += 1
                for channel in 0..<3 {
                    let first = Double(a[i + channel]) + alphaA
                    let second = Double(b[i + channel]) + alphaB
                    let difference = abs(first - second)
                    total += difference
                    regionError[region] += difference
                }
                let p = 0.2126 * Double(a[i]) + 0.7152 * Double(a[i + 1]) + 0.0722 * Double(a[i + 2]) + alphaA
                let q = 0.2126 * Double(b[i]) + 0.7152 * Double(b[i + 1]) + 0.0722 * Double(b[i + 2]) + alphaB
                x += p; y += q; xx += p * p; yy += q * q; xy += p * q
            }
            let varianceX = max(0, xx / count - (x / count) * (x / count))
            let varianceY = max(0, yy / count - (y / count) * (y / count))
            let deviation = sqrt(varianceX * varianceY)
            lowDetail = min(varianceX, varianceY) < 100
            correlation = deviation == 0 ? 0 : (xy / count - (x / count) * (y / count)) / deviation
            meanError = total / (count * 3 * 255)
            hasTransparency = transparent / count > 0.02
            localDifference = regionError.indices.contains {
                regionError[$0] > Double(regionPixels[$0]) * 3 * 255 * 0.26
            }
            hasBars = Self.blackBorder(a, width, height) || Self.blackBorder(b, width, height)
        }

        private static func blackBorder(_ pixels: [UInt8], _ width: Int, _ height: Int) -> Bool {
            func dark(_ x: Int, _ y: Int) -> Bool {
                let i = 4 * (y * width + x)
                return max(pixels[i], pixels[i + 1], pixels[i + 2]) < 12
            }
            let rows = max(2, height / 20)
            let columns = max(2, width / 20)
            let horizontal = (0..<rows).allSatisfy { y in
                (0..<width).allSatisfy { x in dark(x, y) && dark(x, height - y - 1) }
            }
            let vertical = (0..<columns).allSatisfy { x in
                (0..<height).allSatisfy { y in dark(x, y) && dark(width - x - 1, y) }
            }
            return horizontal || vertical
        }
    }
}
