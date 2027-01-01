import Foundation
import Combine

public enum JobState: Equatable, Sendable {
    case queued
    case inspecting
    case running
    case cancelling
    case succeeded
    case partial(warningCount: Int)
    case failed(String)
    case cancelled

    public var isTerminal: Bool {
        switch self {
        case .queued, .inspecting, .running, .cancelling: return false
        case .succeeded, .partial, .failed, .cancelled: return true
        }
    }

    public var canCancel: Bool {
        switch self {
        case .queued, .inspecting, .running: return true
        default: return false
        }
    }

    public var canRetry: Bool {
        switch self {
        case .failed, .partial: return true
        default: return false
        }
    }

    public var isRunning: Bool {
        switch self {
        case .inspecting, .running, .cancelling: return true
        default: return false
        }
    }

    public var label: String {
        switch self {
        case .queued: return "排队中"
        case .inspecting: return "读取包结构"
        case .running: return "解包中"
        case .cancelling: return "正在停止…"
        case .succeeded: return "成功"
        case .partial(let count): return "部分成功（\(count) 条警告）"
        case .failed(let message): return "失败：\(message)"
        case .cancelled: return "已取消"
        }
    }
}

/// 进度回调来自 IO 线程，先写进这个盒子，再由主线程 10Hz 拉取。
final class ProgressBox: @unchecked Sendable {
    private let lock = NSLock()
    private var storage = ExtractProgress()
    private var dirty = false

    func update(_ progress: ExtractProgress) {
        lock.lock()
        storage = progress
        dirty = true
        lock.unlock()
    }

    /// 仅在变化时返回，避免无意义的 UI 刷新
    func takeIfChanged() -> ExtractProgress? {
        lock.lock()
        defer { lock.unlock() }
        guard dirty else { return nil }
        dirty = false
        return storage
    }

    var latest: ExtractProgress {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }
}

@MainActor
public final class ExtractJob: ObservableObject, Identifiable {
    public let id = UUID()
    /// 一次用户提交的标识，区别于用于内容去重的可选分组。
    public internal(set) var batchID = UUID()
    public internal(set) var missingScene = false
    public let item: WallpaperItem
    public internal(set) var request: ExtractRequest
    /// 任务入队时用户选定的根目录。不能用后来修改的设置校验本次结果。
    public internal(set) var capturedOutputRoot: URL?
    var targetKey = ""
    var previousImageNames: Set<String> = []
    var canonicalRoot = ""
    var packageModified: Date?
    var batchOutputs: BatchOutputs?
    var isResumed = false
    public internal(set) var batchRules = BatchRules()
    public internal(set) var cleanStaticLayers = true
    @Published public internal(set) var previewComparison: PreviewComparison?
    public internal(set) var sceneQuality: SceneRenderQuality = .high
    @Published public internal(set) var sceneReport: ScenePreviewReport?
    @Published public internal(set) var automaticRetryCount = 0

    @Published public var state: JobState = .queued
    @Published public var progress = ExtractProgress()
    @Published public var report: ExtractReport?
    @Published public var warnings: [String] = []
    /// 解包后识别出的 X-Ray 图层（正常层 / X-Ray 层各是哪张图）
    @Published public var xray = XRayLabelSummary()
    /// 「仅导出图片」模式：非空表示解包产物是临时的，导出后要删除
    public var temporaryOutput: URL?
    /// 「仅导出图片」模式的图片目标目录
    public var imageExportDestination: URL?
    @Published public var exportedImages: ImageExportResult?
    public var imageConflictPolicy: ImageConflictPolicy = .keepBoth
    public internal(set) var sceneImageContent: SceneImageContent = .both
    public var startedAt: Date?
    public var endedAt: Date?
    public var session: RepkgSession?

    let progressBox = ProgressBox()

    public init(item: WallpaperItem, request: ExtractRequest) {
        self.item = item
        self.request = request
    }

    public var outputDirectory: URL { request.outputDirectory }

    public var imageExportDirectory: URL? {
        imageExportDestination.map { OutputLayout.outputDirectory(for: item, root: $0, sceneImages: sceneImageContent) }
    }

    public var resultDirectory: URL? {
        guard state.isTerminal, report?.verdict.isSuccess == true else { return nil }
        guard imageExportDestination != nil else { return outputDirectory }
        guard let exportedImages, !exportedImages.isEmpty else { return nil }
        return exportedImages.directory
    }

    /// 有助于补救的重试才向用户展示。确定不支持的包没有必要再执行一次。
    public var canRetry: Bool {
        guard state.canRetry else { return false }
        if case .failed(let failure) = report?.verdict {
            switch failure {
            case .invalidArguments, .unrecognizedInput, .unsafePackageEntryPath, .emptyOutput: return false
            default: return true
            }
        }
        if let output = exportedImages {
            let sourceIssues = Set(xray.warnings + xray.missingTextureWarnings)
            if output.failures.contains(where: { !sourceIssues.contains($0) }) { return true }
            if missingScene || (output.isEmpty && output.failures.isEmpty) { return false }
            if case .partial = state, report?.missingEntries.isEmpty != false,
               (!sourceIssues.isEmpty || report?.verdict == .partialSuccess) { return false }
        }
        return true
    }

    public var durationText: String {
        guard let start = startedAt else { return "—" }
        let end = endedAt ?? Date()
        let seconds = Int(end.timeIntervalSince(start))
        if seconds < 60 { return "\(seconds) 秒" }
        return "\(seconds / 60) 分 \(seconds % 60) 秒"
    }
}
