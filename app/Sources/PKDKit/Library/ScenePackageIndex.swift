import Foundation
import Darwin

/// A bounded, read-only shortcut for ordinary PKGV animation banks. No decompression,
/// alternate encodings, escaping names or non-contiguous offsets. A rejected index
/// leaves both the normal RePKG reader and its validation in charge.
struct ScenePackageIndex: Sendable {
    private enum Invalid: Error { case unsupported }
    private let payload: UInt64
    private let offsets: [String: UInt64]
    let identity: PackageInfoCache.Fingerprint
    let info: PkgInfo

    init(package: URL, identity: PackageInfoCache.Fingerprint) throws {
        guard package.isFileURL, (16...Int64(Int32.max)).contains(identity.size) else { throw Invalid.unsupported }
        let file = try Self.open(package, identity: identity)
        defer { try? file.close() }
        var header = Data()
        var cursor = 0
        // Reading a growing page at a time avoids mapping mutable files or copying
        // the (possibly hundreds of MB) binary payload into process memory.
        func require(_ count: Int) throws {
            let end = cursor + count
            guard end <= 4 * 1024 * 1024, end <= identity.size else { throw Invalid.unsupported }
            while end > header.count {
                guard let chunk = try file.read(upToCount: 32_768), !chunk.isEmpty else { throw Invalid.unsupported }
                header.append(chunk)
            }
        }
        func integer() throws -> Int {
            try require(4)
            defer { cursor += 4 }
            let raw = header.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: cursor, as: Int32.self) }
            let value = Int(Int32(littleEndian: raw))
            guard value >= 0 else { throw Invalid.unsupported }
            return value
        }
        func string(limit: Int) throws -> String {
            let count = try integer()
            guard (1...limit).contains(count) else { throw Invalid.unsupported }
            try require(count)
            defer { cursor += count }
            guard let text = String(bytes: header[cursor..<(cursor + count)], encoding: .utf8) else { throw Invalid.unsupported }
            return text
        }
        let magic = try string(limit: 8)
        guard ["PKGV0005", "PKGV0023", "PKGV0024", "PKGV0025"].contains(magic) else { throw Invalid.unsupported }
        let count = try integer()
        guard (3...4096).contains(count) else { throw Invalid.unsupported }

        var entries: [PkgEntryInfo] = []
        var index = [String: UInt64]()
        var names = Set<String>()
        var position = 0
        var sidecarBytes = 0
        for _ in 0..<count {
            try Task.checkCancellation()
            let name = try string(limit: 1024)
            let start = try integer(), length = try integer()
            let components = name.split(separator: "/", omittingEmptySubsequences: false)
            guard start == position, length <= Int(identity.size) - position,
                  !name.contains("\\"), !name.contains(":"), name.rangeOfCharacter(from: .controlCharacters) == nil,
                  components.count <= 32, components.allSatisfy({ !$0.isEmpty && !$0.hasPrefix(".") && $0.utf8.count <= 255 }),
                  names.insert(name.lowercased()).inserted else { throw Invalid.unsupported }
            // Include everything the scene resolver can read. A package with other
            // image formats or nonstandard dependencies takes the complete route.
            switch (name as NSString).pathExtension.lowercased() {
            case "tex", "ogg", "mp3", "wav", "ttf", "otf": break
            case "json", "frag", "vert", "mdl":
                sidecarBytes += length
            default:
                guard PreviewComparison.referenceNames.contains(name) else { throw Invalid.unsupported }
                sidecarBytes += length
            }
            guard sidecarBytes <= 64 * 1024 * 1024 else { throw Invalid.unsupported }
            entries.append(PkgEntryInfo(path: name, size: Int64(length)))
            index[name] = UInt64(start)
            position += length
        }
        // A file cannot also be an ancestor of another entry.
        for name in names {
            var parent = (name as NSString).deletingLastPathComponent
            while !parent.isEmpty {
                guard !names.contains(parent) else { throw Invalid.unsupported }
                parent = (parent as NSString).deletingLastPathComponent
            }
        }
        let info = PkgInfo(packagePath: package.path, entries: entries)
        guard cursor + position == Int(identity.size), StaticSceneExtraction.candidate(info),
              PackageInfoCache.fingerprint(for: package) == identity else { throw Invalid.unsupported }
        self.identity = identity
        self.info = info
        offsets = index
        payload = UInt64(cursor)
    }

    private static func open(_ package: URL, identity: PackageInfoCache.Fingerprint) throws -> FileHandle {
        let descriptor = Darwin.open(package.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard descriptor >= 0 else { throw Invalid.unsupported }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var st = stat()
        guard fstat(descriptor, &st) == 0, st.st_mode & S_IFMT == S_IFREG,
              st.st_dev == identity.device, st.st_ino == identity.inode, st.st_size == identity.size,
              st.st_mtimespec.tv_sec == identity.modifiedAt.seconds,
              st.st_mtimespec.tv_nsec == identity.modifiedAt.nanoseconds,
              st.st_ctimespec.tv_sec == identity.changedAt.seconds,
              st.st_ctimespec.tv_nsec == identity.changedAt.nanoseconds else {
            try? handle.close()
            throw Invalid.unsupported
        }
        return handle
    }

    /// Copy only selected, validated ranges into the owner's private workspace.
    /// Texture names are generated by the caller; no package-supplied path is used
    /// as a destination without the same canonical containment check as rendering.
    func materialize(in root: URL, textureOrder: [URL: Int]? = nil, relativeTo raw: URL? = nil) throws -> Int {
        let package = URL(fileURLWithPath: info.packagePath)
        let handle = try Self.open(package, identity: identity)
        defer { try? handle.close() }
        let fm = FileManager.default
        var written = 0
        for entry in info.entries {
            try Task.checkCancellation()
            let target: URL
            if let textureOrder, let raw {
                guard entry.path.lowercased().hasSuffix(".tex"),
                      let local = safePackageRelativeURL(entry.path, in: raw)?.resolvingSymlinksInPath(),
                      let index = textureOrder[local] else { continue }
                target = root.appendingPathComponent("\(index).tex")
            } else {
                let ext = (entry.path as NSString).pathExtension.lowercased()
                if ["tex", "ogg", "mp3", "wav", "ttf", "otf"].contains(ext) { continue }
                guard let local = safePackageRelativeURL(entry.path, in: root) else { throw Invalid.unsupported }
                target = local
                try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            }
            guard let start = offsets[entry.path] else { throw Invalid.unsupported }
            try handle.seek(toOffset: payload + start)
            let descriptor = Darwin.open(target.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard descriptor >= 0 else { throw Invalid.unsupported }
            let out = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
            defer { try? out.close() }
            var remaining = entry.size
            while remaining > 0 {
                try Task.checkCancellation()
                // FileHandle can keep bridged NSData alive through the following
                // render on a worker thread. Release each chunk before reading more.
                let consumed = try autoreleasepool { () throws -> Int64 in
                    guard let chunk = try handle.read(upToCount: Int(min(remaining, 1_048_576))), !chunk.isEmpty else {
                        throw Invalid.unsupported
                    }
                    try out.write(contentsOf: chunk)
                    return Int64(chunk.count)
                }
                remaining -= consumed
            }
            written += 1
        }
        guard PackageInfoCache.fingerprint(for: package) == identity,
              textureOrder == nil || written == textureOrder?.count else { throw Invalid.unsupported }
        return written
    }
}
