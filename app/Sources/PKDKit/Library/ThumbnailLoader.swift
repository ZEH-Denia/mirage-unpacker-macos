import Foundation
import ImageIO
import CoreGraphics

/// 缩略图加载：**必须**在解码阶段降采样。
///
/// 素材库里出现过 8000×4500 的 preview，整图解码一次约 130MB；
/// `CGImageSourceCreateThumbnailAtIndex` 让 JPEG 走 DCT 缩放，内存峰值≈缩略图大小。
public enum ThumbnailLoader {
    private static let cache = ThumbnailCache()

    public static func thumbnail(for url: URL, maxPixel: Int = 320) -> CGImage? {
        load(url, maxPixel: maxPixel, forGrid: false)
    }

    /// Grid cards can use a larger raster when the same window shrinks. Keep one
    /// size per source instead of competing in the cache with every resize step.
    /// The public bounded thumbnail API above still guarantees its upper limit.
    public static func gridThumbnail(for url: URL, maxPixel: Int) -> CGImage? {
        load(url, maxPixel: maxPixel, forGrid: true)
    }

    /// A poster may be used before the package opens. Enforce the original
    /// source-size limit, even on cache hits, without opening the GIF twice.
    public static func previewArtwork(for url: URL) -> CGImage? {
        load(url, maxPixel: 1280, forGrid: false, requireSafeSource: true)
    }

    public static func clearCache() {
        cache.removeAll()
    }

    private static func load(_ url: URL, maxPixel: Int, forGrid: Bool, requireSafeSource: Bool = false) -> CGImage? {
        guard maxPixel > 0, !Task.isCancelled else { return nil }
        let key = "\(url.path)|\(modificationStamp(of: url))" as NSString
        if let cached = cache.value(for: key, maxPixel: maxPixel, forGrid: forGrid, requireSafeSource: requireSafeSource) {
            return cached
        }

        return autoreleasepool {
            guard !Task.isCancelled,
                  let source = CGImageSourceCreateWithURL(url as CFURL,
                        [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
            let width = properties?[kCGImagePropertyPixelWidth] as? Int ?? 0
            let height = properties?[kCGImagePropertyPixelHeight] as? Int ?? 0
            let safeSource = (1...16_384).contains(width) && (1...16_384).contains(height)
                && width * height <= 134_000_000
            guard !requireSafeSource || safeSource, !Task.isCancelled else { return nil }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixel,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
            ]
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
                  !Task.isCancelled else { return nil }
            let native = width > 0 && height > 0 && max(width, height) <= max(image.width, image.height)
            cache.store(image, for: key, requestedPixels: maxPixel, native: native, safeSource: safeSource)
            return image
        }
    }

    private static func modificationStamp(of url: URL) -> String {
        let url = URL(fileURLWithPath: url.path)
        let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
        let time = values?.contentModificationDate?.timeIntervalSince1970 ?? 0
        let size = values?.fileSize ?? 0
        return "\(time.bitPattern):\(size)"
    }
}

private final class ThumbnailCache: @unchecked Sendable {
    private final class Entry {
        let image: CGImage
        let requestedPixels: Int
        let native: Bool
        let safeSource: Bool

        init(image: CGImage, requestedPixels: Int, native: Bool, safeSource: Bool) {
            self.image = image
            self.requestedPixels = requestedPixels
            self.native = native
            self.safeSource = safeSource
        }
    }

    // One hot raster per file version. Visible cells keep their own reference.
    // This budget controls off-screen reuse, not the pixels shown on Retina displays.
    private let cache = NSCache<NSString, Entry>()

    init() {
        cache.totalCostLimit = 24 * 1024 * 1024
        cache.countLimit = 128
    }

    func value(for key: NSString, maxPixel: Int, forGrid: Bool, requireSafeSource: Bool) -> CGImage? {
        guard let entry = cache.object(forKey: key), !requireSafeSource || entry.safeSource,
              entry.native || entry.requestedPixels >= maxPixel else { return nil }
        let longestSide = max(entry.image.width, entry.image.height)
        guard longestSide <= maxPixel || (forGrid && longestSide <= 1280) else { return nil }
        return entry.image
    }

    func store(_ image: CGImage, for key: NSString, requestedPixels: Int, native: Bool, safeSource: Bool) {
        let entry = Entry(image: image, requestedPixels: requestedPixels, native: native, safeSource: safeSource)
        cache.setObject(entry, forKey: key, cost: image.bytesPerRow * image.height)
    }

    func removeAll() { cache.removeAllObjects() }
}
