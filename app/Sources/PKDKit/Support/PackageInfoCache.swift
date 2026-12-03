import CryptoKit
import Darwin
import Foundation

/// Disk cache for expensive `repkg info` results.
/// Entries are keyed by package path and validated against the file identity and metadata.
public struct PackageInfoCache: Sendable {
    struct Fingerprint: Codable, Equatable, Sendable {
        struct Timestamp: Codable, Equatable, Sendable {
            let seconds: Int
            let nanoseconds: Int

            init(_ timestamp: timespec) {
                seconds = timestamp.tv_sec
                nanoseconds = timestamp.tv_nsec
            }
        }

        let size: Int64
        let modifiedAt: Timestamp
        let changedAt: Timestamp
        let device: Int32
        let inode: UInt64
    }

    private struct Record: Codable {
        let packagePath: String
        let fingerprint: Fingerprint
        let info: PkgInfo
    }

    private let directory: URL

    public init(directory: URL? = nil) {
        self.directory = directory ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Caches/com.zeh.pkd/PackageInfo", isDirectory: true)
    }

    public func load(for package: URL) async -> PkgInfo? {
        await Task.detached(priority: .utility) {
            loadSynchronously(for: package.standardizedFileURL)
        }.value
    }

    public func store(_ info: PkgInfo, for package: URL) async {
        guard let fingerprint = Self.fingerprint(for: package) else { return }
        await store(info, for: package, fingerprint: fingerprint)
    }

    func store(_ info: PkgInfo, for package: URL, fingerprint: Fingerprint) async {
        await Task.detached(priority: .utility) {
            storeSynchronously(info, for: package.standardizedFileURL, fingerprint: fingerprint)
        }.value
    }

    private func loadSynchronously(for package: URL) -> PkgInfo? {
        guard let data = try? Data(contentsOf: cacheURL(for: package)),
              let record = try? JSONDecoder().decode(Record.self, from: data),
              record.packagePath == package.path,
              record.fingerprint == Self.fingerprint(for: package) else {
            return nil
        }
        return record.info
    }

    private func storeSynchronously(_ info: PkgInfo, for package: URL, fingerprint: Fingerprint) {
        guard fingerprint == Self.fingerprint(for: package) else { return }

        do {
            try FileManager.default.createDirectory(
                at: directory,
                withIntermediateDirectories: true
            )
            let record = Record(packagePath: package.path, fingerprint: fingerprint, info: info)
            try JSONEncoder().encode(record).write(to: cacheURL(for: package), options: .atomic)
        } catch {
            // A cache write failure must never fail package inspection or extraction.
        }
    }

    static func fingerprint(for package: URL) -> Fingerprint? {
        var metadata = stat()
        guard stat(package.path, &metadata) == 0, metadata.st_mode & S_IFMT == S_IFREG else { return nil }
        return Fingerprint(size: metadata.st_size,
                           modifiedAt: .init(metadata.st_mtimespec),
                           changedAt: .init(metadata.st_ctimespec),
                           device: metadata.st_dev, inode: metadata.st_ino)
    }

    private func cacheURL(for package: URL) -> URL {
        let digest = SHA256.hash(data: Data(package.path.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
        return directory.appendingPathComponent(digest).appendingPathExtension("json")
    }
}
