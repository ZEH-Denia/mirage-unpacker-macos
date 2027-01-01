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

    private static func load(_ url: URL, maxPixel: Int, forGrid: Bool) -> CGImage? {
        guard maxPixel > 0, !Task.isCancelled else { return nil }
        let sizeKey = forGrid ? "grid" : String(maxPixel)
        let key = "\(url.path)|\(sizeKey)|\(modificationStamp(of: url))" as NSString
        if let cached = cache.value(for: key, minimumRequest: maxPixel) {
            return cached
        }

        guard !Task.isCancelled, let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else {
            return nil
        }

        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
        ]

        guard !Task.isCancelled, let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }

        cache.store(image, for: key, requestedPixels: maxPixel)
        return image
    }

    private static func modificationStamp(of url: URL) -> String {
        let url = URL(fileURLWithPath: url.path)
        let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
        let time = values?.contentModificationDate?.timeIntervalSince1970 ?? 0
        let size = values?.fileSize ?? 0
        return "\(time.bitPattern):\(size)"
    }
}

final class ThumbnailCache: @unchecked Sendable {
    private let cache = NSCache<NSString, CGImageBox>()

    init() {
        cache.totalCostLimit = 64 * 1024 * 1024
        cache.countLimit = 256
    }

    func value(for key: NSString, minimumRequest: Int) -> CGImage? {
        guard let box = cache.object(forKey: key), box.requestedPixels >= minimumRequest else { return nil }
        return box.image
    }

    func store(_ image: CGImage, for key: NSString, requestedPixels: Int) {
        let cost = image.bytesPerRow * image.height
        cache.setObject(CGImageBox(image: image, requestedPixels: requestedPixels), forKey: key, cost: cost)
    }
}

final class CGImageBox {
    let image: CGImage
    let requestedPixels: Int
    init(image: CGImage, requestedPixels: Int) {
        self.image = image
        self.requestedPixels = requestedPixels
    }
}
