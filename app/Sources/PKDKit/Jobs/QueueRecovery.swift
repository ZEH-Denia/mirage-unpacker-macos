import Foundation

/// 只保留逻辑任务和入队时的设置，不持久化进程、临时租约、图片数据或运行时目录。
struct QueueCheckpoint: Codable {
    var version = 1
    var entries: [Entry] = []
    var outputIndex: [String: [String: String]] = [:]

    struct Entry: Codable {
        let id: String
        let workshopID: String
        let title: String
        let package: String
        let packageSize: Int64
        let packageModified: Date?
        let root: String
        let canonicalRoot: String
        let content: SceneImageContent?
        let policy: ImageConflictPolicy
        let quality: SceneRenderQuality
        let cleanStaticLayers: Bool?
        let rules: BatchRules
        let batchID: UUID?
        let overwrite: Bool
        let convert: Bool
        let copyProject: Bool
        let flatten: Bool
        let extensions: [String]?
        let wasRunning: Bool
        // 可选字段保证先前格式的未完成任务仍能解码。
        let previousImageNames: Set<String>?

        @MainActor
        init?(_ job: ExtractJob) {
            guard let rootURL = job.capturedOutputRoot else { return nil }
            id = job.item.id
            workshopID = job.item.workshopID
            title = job.item.title
            package = job.request.input.path
            packageSize = job.item.pkgSize
            packageModified = job.packageModified
            root = rootURL.path
            canonicalRoot = job.canonicalRoot
            content = job.imageExportDestination != nil ? job.sceneImageContent : nil
            policy = job.imageConflictPolicy
            quality = job.sceneQuality
            cleanStaticLayers = job.cleanStaticLayers
            rules = job.batchRules
            batchID = job.batchOutputs?.id
            overwrite = job.request.overwrite
            convert = job.request.convertTextures
            copyProject = job.request.copyProjectFiles
            flatten = job.request.flatten
            extensions = job.request.onlyExtensions
            wasRunning = job.isResumed || job.state.isRunning
            previousImageNames = job.previousImageNames.isEmpty ? nil : job.previousImageNames
        }

        @MainActor
        func restore(outputs: BatchOutputs?) -> ExtractJob? {
            guard package.hasPrefix("/"), root.hasPrefix("/"), root != "/",
                  !id.isEmpty, !id.contains("/"), !id.contains("\0"), id != ".", id != ".." else { return nil }
            let pkg = URL(fileURLWithPath: package)
            let destination = URL(fileURLWithPath: root, isDirectory: true)
            guard let info = try? pkg.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]),
                  info.isRegularFile == true, info.fileSize.map(Int64.init) == packageSize,
                  packageModified == nil || packageModified == info.contentModificationDate,
                  destination.standardizedFileURL.resolvingSymlinksInPath().path == canonicalRoot,
                  (try? destination.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else {
                return nil
            }
            let item = WallpaperItem(id: id, workshopID: workshopID, folderURL: pkg.deletingLastPathComponent(),
                                     title: title, type: "scene", previewURL: nil, pkgURL: pkg,
                                     contentRating: "", tags: [], pkgSize: packageSize, issue: nil)
            let output = OutputLayout.outputDirectory(for: item, root: destination, sceneImages: content ?? .both)
            guard output.deletingLastPathComponent().standardizedFileURL.resolvingSymlinksInPath().path == canonicalRoot,
                  (try? output.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true else { return nil }
            let request = ExtractRequest(input: pkg, outputDirectory: output, overwrite: overwrite,
                                         convertTextures: convert, copyProjectFiles: copyProject,
                                         flatten: flatten, onlyExtensions: extensions)
            let job = ExtractJob(item: item, request: request)
            job.capturedOutputRoot = destination
            job.packageModified = packageModified
            job.canonicalRoot = canonicalRoot
            job.targetKey = URL(fileURLWithPath: canonicalRoot).appendingPathComponent(output.lastPathComponent).path.lowercased()
            job.sceneQuality = quality
            job.cleanStaticLayers = cleanStaticLayers ?? false
            job.batchRules = rules
            job.batchOutputs = outputs
            job.isResumed = wasRunning
            job.previousImageNames = previousImageNames ?? []
            if let content {
                job.imageExportDestination = destination
                job.sceneImageContent = content
                job.imageConflictPolicy = policy
            }
            return job
        }
    }

    @MainActor
    mutating func append(_ job: ExtractJob) {
        guard job.state.canCancel, let entry = Entry(job) else { return }
        entries.append(entry)
        if let outputs = job.batchOutputs {
            outputIndex[outputs.id.uuidString] = outputs.snapshot
        }
    }
}

/// 后台串行写入；退出时等待最后一次原子更新，避免旧快照覆盖新状态。
final class CheckpointWriter: @unchecked Sendable {
    private let file: URL
    private let queue = DispatchQueue(label: "pkd.queue-recovery", qos: .utility)
    private let lock = NSLock()
    private var generation = 0

    init(file: URL) { self.file = file }

    func save(_ checkpoint: QueueCheckpoint, wait: Bool, report: @escaping @Sendable (String?) -> Void) {
        let revision = lock.withLock { generation += 1; return generation }
        let write: @Sendable () -> Void = { [self] in
            guard lock.withLock({ generation == revision }) else { return }
            do {
                let fm = FileManager.default
                if checkpoint.entries.isEmpty {
                    if fm.fileExists(atPath: file.path) { try fm.removeItem(at: file) }
                } else {
                    try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try JSONEncoder().encode(checkpoint).write(to: file, options: .atomic)
                }
                report(nil)
            } catch {
                report("无法保存队列进度：\(error.localizedDescription)")
            }
        }
        if wait { queue.sync(execute: write) }
        else { queue.async(execute: write) }
    }
}
