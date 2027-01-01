import Foundation
import CoreGraphics
import ImageIO

public enum XRayDisplayMode: String, CaseIterable, Identifiable, Sendable {
    case split = "滑块对比"
    case spotlight = "跟随鼠标"
    case overlay = "透明叠加"
    case normal = "正常图"
    case xray = "X-Ray 层"
    public var id: Self { self }
}

public struct XRayFramePair: Sendable {
    public let normal: CGImage
    public let xray: CGImage
    public let normalSize: CGSize
    public let xraySize: CGSize

    public init(normalURL: URL, xrayURL: URL, preview: Bool) throws {
        (normal, normalSize) = try Self.load(normalURL, preview: preview)
        try Task.checkCancellation()
        (xray, xraySize) = try Self.load(xrayURL, preview: preview)
    }

    private enum DecodeError: LocalizedError {
        case invalid(String)
        var errorDescription: String? {
            switch self {
            case .invalid(let file): return "\(file) 无法解码，或超出单边 16384 像素、总计 6710 万像素的比较上限。"
            }
        }
    }

    private static func load(_ url: URL, preview: Bool) throws -> (CGImage, CGSize) {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              (1...16384).contains(width), (1...16384).contains(height),
              width * height <= 67_108_864 else { throw DecodeError.invalid(url.lastPathComponent) }
        let image: CGImage?
        if preview && max(width, height) > 2048 {
            image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: 2048,
            ] as CFDictionary)
        } else {
            image = CGImageSourceCreateImageAtIndex(source, 0, nil)
        }
        guard let image else { throw DecodeError.invalid(url.lastPathComponent) }
        return (image, CGSize(width: width, height: height))
    }

    public func canvas(_ mode: XRayDisplayMode) -> CGSize {
        mode == .xray ? xraySize : normalSize
    }
}

/// 预览与导出共享同一组归一化参数。坐标从左上角开始，叠加时按正常图画布等比居中。
public struct XRayComposition: Sendable {
    public var mode: XRayDisplayMode = .split
    public var split: CGFloat = 0.5
    public var center = CGPoint(x: 0.5, y: 0.5)
    public var radius: CGFloat = 0.24
    public var opacity: CGFloat = 0.5
    public init() {}

    public func spotlight(in size: CGSize) -> CGRect {
        let r = min(size.width, size.height) * radius
        return CGRect(x: center.x * size.width - r, y: center.y * size.height - r, width: 2*r, height: 2*r)
    }

    public func save(normalURL: URL, xrayURL: URL, to destination: URL) throws {
        guard !FileManager.default.fileExists(atPath: destination.path) else {
            throw CocoaError(.fileWriteFileExists)
        }
        let pair = try XRayFramePair(normalURL: normalURL, xrayURL: xrayURL, preview: false)
        let size = pair.canvas(mode)
        let canvas = CGRect(origin: .zero, size: size)
        let scale = min(size.width / pair.xraySize.width, size.height / pair.xraySize.height)
        let overlay = CGRect(x: (size.width - pair.xraySize.width * scale) / 2,
                             y: (size.height - pair.xraySize.height * scale) / 2,
                             width: pair.xraySize.width * scale, height: pair.xraySize.height * scale)
        _ = try BandedPNG.write(width: Int(size.width), height: Int(size.height),
                                to: destination, opaque: false, replaceExisting: false) { context, _ in
            context.interpolationQuality = .high
            if mode != .xray { context.draw(pair.normal, in: canvas) }
            switch mode {
            case .normal: return
            case .xray: break
            case .split:
                context.clip(to: CGRect(x: 0, y: 0, width: size.width * split, height: size.height))
            case .spotlight:
                var region = spotlight(in: size)
                region.origin.y = size.height - region.maxY
                context.addEllipse(in: region)
                context.clip()
            case .overlay: context.setAlpha(opacity)
            }
            context.draw(pair.xray, in: overlay)
        }
    }
}
