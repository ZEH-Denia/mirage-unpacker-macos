import Foundation

public enum DiskSpace {
    public struct Check: Sendable {
        public let label: String
        public let required: Int64
        public let available: Int64?
    }

    /// 图片模式在提交前会同时保留解包内容和导出的副本。
    public static func checks(estimate: Int64, work: URL, destination: URL? = nil) -> [Check] {
        let available = availableBytes(at: work)
        guard let destination else { return [Check(label: "输出盘", required: estimate, available: available)] }
        let sourceVolume = try? existingParent(of: work).resourceValues(forKeys: [.volumeURLKey]).volume
        let targetVolume = try? existingParent(of: destination).resourceValues(forKeys: [.volumeURLKey]).volume
        if let sourceVolume, sourceVolume == targetVolume {
            return [Check(label: "临时文件和图片所在卷", required: min(estimate, Int64.max / 2) * 2, available: available)]
        }
        return [
            Check(label: "临时盘", required: estimate, available: available),
            Check(label: "图片目标盘", required: estimate, available: availableBytes(at: destination))
        ]
    }

    private static func existingParent(of url: URL) -> URL {
        var current = url
        while !FileManager.default.fileExists(atPath: current.path) {
            let parent = current.deletingLastPathComponent()
            guard parent.path != current.path else { break }
            current = parent
        }
        return current
    }

    /// 目标卷可用空间（字节）。
    public static func availableBytes(at url: URL) -> Int64? {
        let probe = existingParent(of: url)
        let values = try? probe.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        if let capacity = values?.volumeAvailableCapacityForImportantUsage {
            return Int64(capacity)
        }

        let fallback = try? probe.resourceValues(forKeys: [.volumeAvailableCapacityKey])
        return fallback?.volumeAvailableCapacity.map(Int64.init)
    }

    /// 产物大小估算。实测 40MB 包 → 65MB 产物（1.6×），转换纹理时取 3× 留余量。
    public static func estimateOutputBytes(pkgSize: Int64, convertsTextures: Bool) -> Int64 {
        let size = max(0, pkgSize)
        if convertsTextures { return size > Int64.max / 3 ? Int64.max : size * 3 }
        return size + min(size / 10, Int64.max - size)
    }
}
