import Foundation
import CoreGraphics
import ImageIO
import AVFoundation

/// 单个本地纹理的静态代表帧。保持原始像素，不创建播放器、导出音轨或解析外部素材引用。
public enum StaticTextureFrame {
    public enum Failure: LocalizedError {
        case invalidFile, unsupported, oversized, unavailable, timeout

        public var errorDescription: String? {
            switch self {
            case .invalidFile: return "纹理必须是可读取的本地普通文件"
            case .unsupported: return "不支持此纹理容器或视频轨道"
            case .oversized: return "纹理尺寸超过单边 8192 或总像素 33554432 的限制"
            case .unavailable: return "没有可解码的纹理首帧"
            case .timeout: return "读取视频纹理首帧超时"
            }
        }
    }

    private static func validate(_ width: Int, _ height: Int) throws {
        guard (1...8192).contains(width), (1...8192).contains(height),
              width * height <= 33_554_432 else { throw Failure.oversized }
    }

    /// 给同步场景渲染器的入口。调用方在后台渲染任务中执行。
    public static func firstFrame(at url: URL) throws -> CGImage {
        try Task.checkCancellation()
        guard url.isFileURL, ["", "localhost"].contains(url.host?.lowercased() ?? ""),
              let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              attributes[.type] as? FileAttributeType == .typeRegular,
              (attributes[.size] as? NSNumber)?.int64Value ?? 0 > 0 else { throw Failure.invalidFile }
        let path = URL(fileURLWithPath: url.path)
        switch path.pathExtension.lowercased() {
        case "mp4", "mov", "m4v":
            // 禁止播放列表和外部引用，避免仅靠扩展名选择解析器。
            let file = try FileHandle(forReadingFrom: path)
            defer { try? file.close() }
            guard let header = try file.read(upToCount: 8), header.count == 8,
                  ["ftyp", "moov", "wide", "mdat", "free", "skip"].contains(String(decoding: header.suffix(4), as: UTF8.self))
            else { throw Failure.unsupported }
            return try videoFrame(path)
        case "gif", "webp", "png", "apng", "jpg", "jpeg":
            guard let source = CGImageSourceCreateWithURL(path as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
                  CGImageSourceGetCount(source) > 0,
                  let metadata = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let width = metadata[kCGImagePropertyPixelWidth] as? Int,
                  let height = metadata[kCGImagePropertyPixelHeight] as? Int else { throw Failure.unavailable }
            try validate(width, height)
            try Task.checkCancellation()
            guard let first = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
            else { throw Failure.unavailable }
            try validate(first.width, first.height)
            return first
        default:
            throw Failure.unsupported
        }
    }

    // AVFoundation 的元数据和画面请求都是异步的。同步渲染任务在后台等待完成信号，
    // 定期检查取消和超时。
    private final class Pending: @unchecked Sendable {
        private let lock = NSLock()
        private var result: Result<CGImage, Error>?
        private let done = DispatchSemaphore(value: 0)
        func finish(_ value: Result<CGImage, Error>) {
            lock.withLock { result = value }
            done.signal()
        }
        func wait() throws -> CGImage {
            let deadline = DispatchTime.now() + .seconds(20)
            while done.wait(timeout: .now() + .milliseconds(50)) == .timedOut {
                try Task.checkCancellation()
                if DispatchTime.now() >= deadline { throw Failure.timeout }
            }
            try Task.checkCancellation()
            guard let result = lock.withLock({ self.result }) else { throw Failure.unavailable }
            return try result.get()
        }
    }

    private static func videoFrame(_ url: URL) throws -> CGImage {
        let pending = Pending()
        let task = Task.detached(priority: .userInitiated) {
            do { pending.finish(.success(try await decodeVideo(url))) }
            catch { pending.finish(.failure(error)) }
        }
        defer { task.cancel() }
        return try pending.wait()
    }

    private static func decodeVideo(_ url: URL) async throws -> CGImage {
        let asset = AVURLAsset(url: url, options: [
            AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidAll.rawValue,
            AVURLAssetShouldSupportAliasDataReferencesKey: false,
        ])
        let tracks = try await asset.loadTracks(withMediaType: .video)
        guard tracks.count == 1, let track = tracks.first else { throw Failure.unsupported }
        let (naturalSize, formats, transform, range) = try await track.load(.naturalSize, .formatDescriptions, .preferredTransform, .timeRange)
        guard !formats.isEmpty else { throw Failure.unsupported }
        for format in formats {
            let size = CMVideoFormatDescriptionGetDimensions(format)
            try validate(Int(size.width), Int(size.height))
        }
        let displayed = CGRect(origin: .zero, size: naturalSize).applying(transform).standardized
        for size in [naturalSize, displayed.size] {
            guard (1...8192).contains(size.width), (1...8192).contains(size.height) else { throw Failure.oversized }
            try validate(Int(ceil(size.width)), Int(ceil(size.height)))
        }
        try Task.checkCancellation()
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = displayed.size
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let start = range.start.isNumeric && range.start > .zero ? range.start : .zero
        return try await withTaskCancellationHandler {
            let frame: CGImage
            do {
                frame = try await generator.image(at: start).image
            } catch {
                // 部分容器的轨道开头含空编辑段，无法精确命中时再向后寻找可解码的帧。
                try Task.checkCancellation()
                generator.requestedTimeToleranceAfter = .positiveInfinity
                frame = try await generator.image(at: start).image
            }
            try Task.checkCancellation()
            try validate(frame.width, frame.height)
            return frame
        } onCancel: {
            generator.cancelAllCGImageGeneration()
        }
    }
}
