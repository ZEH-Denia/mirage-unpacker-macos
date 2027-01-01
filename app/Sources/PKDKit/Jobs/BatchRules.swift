import Foundation
import CryptoKit
import ImageIO

/// 所有条件按交集处理，最后才选择像素面积最大的单图。
public struct BatchRules: Codable, Equatable, Sendable {
    public var only4K: Bool
    public var largestOnly: Bool
    public var excludeAuxiliary: Bool
    public var deduplicate: Bool

    public init(only4K: Bool = false, largestOnly: Bool = false,
                excludeAuxiliary: Bool = false, deduplicate: Bool = false) {
        self.only4K = only4K
        self.largestOnly = largestOnly
        self.excludeAuxiliary = excludeAuxiliary
        self.deduplicate = deduplicate
    }

    /// 只取图像头，避免为判断分辨率而解码整批大图。
    func areaIfIncluded(_ url: URL, isComposite: Bool) throws -> Int64? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let attributes = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = attributes[kCGImagePropertyPixelWidth] as? Int,
              let height = attributes[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0, width <= Int.max / height else {
            throw CocoaError(.fileReadCorruptFile)
        }
        if only4K && (max(width, height) < 3840 || min(width, height) < 2160) { return nil }
        if excludeAuxiliary && !isComposite {
            let name = url.deletingPathExtension().lastPathComponent.lowercased()
            let auxiliary = ["mask", "noise", "normalmap", "normal_map", "icon", "遮罩", "蒙版", "噪声", "噪点", "图标"]
            if max(width, height) <= 256 || auxiliary.contains(where: name.contains) { return nil }
        }
        return Int64(width * height)
    }
}

/// 只记录本批已经提交至目标目录的文件。命中时重新比对文件内容，旧记录不能导致漏写。
final class BatchOutputs: @unchecked Sendable {
    let id: UUID
    private let lock = NSLock()
    private var paths: [String: String]

    init(id: UUID = UUID(), paths: [String: String] = [:]) {
        self.id = id
        self.paths = paths
    }

    var snapshot: [String: String] { lock.withLock { paths } }

    func record(_ url: URL, digest: String) {
        lock.withLock { paths[digest] = url.path }
    }

    func matchingFile(for url: URL, digest: String) -> URL? {
        guard let path = lock.withLock({ paths[digest] }) else { return nil }
        let fm = FileManager.default
        guard (try? fm.attributesOfItem(atPath: path)[.type] as? FileAttributeType) == .typeRegular,
              fm.contentsEqual(atPath: path, andPath: url.path) else { return nil }
        return URL(fileURLWithPath: path)
    }

    static func digest(_ url: URL, isCancelled: () -> Bool) throws -> String {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var hash = SHA256()
        while let data = try file.read(upToCount: 1 << 20), !data.isEmpty {
            if isCancelled() { throw CancellationError() }
            hash.update(data: data)
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

public enum BatchRetryPolicy {
    /// 仅重试一次中断或临时不可用。空间、权限、输入和输出校验错误需要用户介入。
    public static func shouldRetry(_ report: ExtractReport, retries: Int) -> Bool {
        guard retries == 0, case .failed(let failure) = report.verdict,
              failure == .crashed || failure == .missingDoneSentinel else { return false }
        let reason = (report.stderrTail + report.warnings).joined(separator: " ").lowercased()
        let permanent = ["permission denied", "access denied", "operation not permitted", "read-only",
                         "not enough space", "no space left", "disk full", "no such file",
                         "bad cpu type", "not supported", "library not loaded", "dyld",
                         "corrupt", "invalid", "outofmemory", "unauthorizedaccess", "unhandled exception"]
        guard !permanent.contains(where: reason.contains) else { return false }
        if failure == .missingDoneSentinel { return report.outputFileCount > 0 }
        return [9, 15, 75, 137, 143].contains(report.exitCode)
            || (report.exitCode == 1 && report.outputFileCount > 0 && reason.isEmpty)
            || ["temporarily unavailable", "resource busy", "timed out", "interrupted"].contains(where: reason.contains)
    }
}
