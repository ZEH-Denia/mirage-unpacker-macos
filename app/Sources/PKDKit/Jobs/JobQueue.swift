import Foundation
import Combine

/// 解包任务队列。默认串行：repkg 单线程解码，单条目可达 857MB，并行只增内存不减时间。
@MainActor
public final class JobQueue: ObservableObject {
    @Published public private(set) var jobs: [ExtractJob] = []
    @Published public private(set) var activeCount = 0

    public var concurrency: Int = 1 {
        didSet {
            if concurrency < 1 { concurrency = 1 }
            pump()
        }
    }

    public var engineURL: URL?
    public var onFinished: ((ExtractJob) -> Void)?
    /// Overridable only for isolated tests; production uses the user's temp dir.
    public var temporaryBase: URL?

    public let log: LogSink
    /// 本实例标识；用于区分同 PID 的旧实例临时目录。
    public let instanceID = UUID()
    private var temporaryLeases: [UUID: TemporaryOutputs.Lease] = [:]
    private var ticker: Timer?
    private enum PreviewResult { case rendered(ScenePreviewReport), notNeeded, failed(String) }
    private var previewTasks: [UUID: Task<PreviewResult, Never>] = [:]

    public init(engineURL: URL?, log: LogSink, temporaryBase: URL? = nil) {
        self.engineURL = engineURL
        self.log = log
        self.temporaryBase = temporaryBase
    }

    private var temporaryRoot: URL {
        TemporaryOutputs.root(base: temporaryBase ?? FileManager.default.temporaryDirectory)
    }

    // MARK: - 队列操作

    @discardableResult
    public func enqueue(items: [WallpaperItem],
                        settings: SettingsStore,
                        imageExportDestination: URL? = nil) -> [ExtractJob] {
        var created: [ExtractJob] = []

        for item in items where item.isExtractable {
            guard var request = settings.makeRequest(for: item) else { continue }

            if let destination = imageExportDestination {
                // 仅导出图片：解包到 PKD-temp 下的带 owner 锁的临时目录。
                // 锁在进程存活期间持有；SIGKILL 后由内核释放，启动 janitor 只清理
                // 陈旧且无锁的目录（详见 TemporaryOutputs）。
                let lease = TemporaryOutputs.makeLease(
                    root: temporaryRoot,
                    jobID: UUID(),
                    instanceID: instanceID
                )
                if let lease {
                    request.outputDirectory = lease.directory
                } else {
                    // 隔离根创建失败时保留旧的兜底路径；该目录没有 owner 标记，
                    // janitor 不会扫描/删除它。
                    let fallback = temporaryRoot
                        .appendingPathComponent("PKD-extract-\(UUID().uuidString)", isDirectory: true)
                    try? FileManager.default.createDirectory(at: fallback, withIntermediateDirectories: true)
                    request.outputDirectory = fallback
                }

                let job = ExtractJob(item: item, request: request)
                job.temporaryOutput = request.outputDirectory
                job.imageExportDestination = destination
                job.imageConflictPolicy = settings.imageConflictPolicy
                if let lease { temporaryLeases[job.id] = lease }
                jobs.append(job)
                created.append(job)
            } else {
                let job = ExtractJob(item: item, request: request)
                jobs.append(job)
                created.append(job)
            }
        }

        pump()
        return created
    }

    public func cancel(_ jobID: UUID) {
        guard let job = jobs.first(where: { $0.id == jobID }), !job.state.isTerminal else { return }
        objectWillChange.send()
        if job.state == .queued {
            job.state = .cancelled
            job.endedAt = Date()
            if let lease = temporaryLeases.removeValue(forKey: jobID) {
                lease.release()
            } else if let temp = job.temporaryOutput {
                try? FileManager.default.removeItem(at: temp)
            }
            pump()
            return
        }
        job.state = .cancelling
        previewTasks[jobID]?.cancel()
        let session = job.session
        Task {
            await session?.cancel()
        }
    }

    public func cancelAll() {
        for job in jobs where !job.state.isTerminal {
            cancel(job.id)
        }
    }

    public func retry(_ jobID: UUID) {
        guard let job = jobs.first(where: { $0.id == jobID }) else { return }
        job.state = .queued
        job.progress = ExtractProgress()
        job.report = nil
        job.warnings = []
        job.endedAt = nil
        pump()
    }

    public func retryAllFailed() {
        for job in jobs {
            if case .failed = job.state { retry(job.id) }
        }
    }

    public func removeFinished() {
        jobs.removeAll { $0.state.isTerminal }
    }

    public var failedCount: Int {
        jobs.filter { if case .failed = $0.state { return true } else { return false } }.count
    }

    // MARK: - 调度

    private func pump() {
        while activeCount < concurrency,
              let next = jobs.first(where: { $0.state == .queued }) {
            run(next)
        }
    }

    private func run(_ job: ExtractJob) {
        activeCount += 1
        job.state = .inspecting
        job.startedAt = Date()
        startTicker()

        Task { [weak self] in
            guard let self else { return }
            await self.execute(job)
            self.activeCount -= 1
            self.stopTickerIfIdle()
            self.pump()
        }
    }

    private func execute(_ job: ExtractJob) async {
        defer {
            if let lease = temporaryLeases.removeValue(forKey: job.id) {
                lease.release()
            } else if let temp = job.temporaryOutput {
                try? FileManager.default.removeItem(at: temp)
            }
        }

        guard let engineURL else {
            job.state = .failed("未找到 repkg 引擎")
            job.endedAt = Date()
            log.append(jobID: job.id, text: "错误：未找到 repkg 引擎", kind: .stderr)
            return
        }

        let logSink = log
        let jobID = job.id
        let box = job.progressBox

        logSink.append(jobID: jobID, text: "", kind: .marker)
        logSink.append(
            jobID: jobID,
            text: "=== \(job.item.title)  [\(job.item.id)]  \(job.item.sizeText) ===",
            kind: .marker
        )

        // 磁盘预检（不足只警告，不中止）
        let estimate = DiskSpace.estimateOutputBytes(
            pkgSize: job.item.pkgSize,
            convertsTextures: job.request.convertTextures
        )
        if let available = DiskSpace.availableBytes(at: job.request.outputDirectory), available < estimate {
            let text = "警告：预计需要 \(ByteCountFormatter.string(fromByteCount: estimate, countStyle: .file))，"
                + "剩余 \(ByteCountFormatter.string(fromByteCount: available, countStyle: .file))"
            job.warnings.append(text)
            logSink.append(jobID: jobID, text: text, kind: .warning)
        }

        let session = RepkgSession(executable: engineURL)
        job.session = session

        var expected: PkgInfo?
        if let pkg = job.item.pkgURL {
            switch await session.info(for: pkg) {
            case .success(let info):
                expected = info
                if job.imageExportDestination != nil {
                    let assessment = ExportAssessment(info: info)
                    logSink.append(jobID: jobID, text: "导出前分析：\(assessment.title) · \(assessment.explanation)", kind: .marker)
                }
                logSink.append(
                    jobID: jobID,
                    text: "包内 \(info.entries.count) 个条目，"
                        + ByteCountFormatter.string(fromByteCount: info.totalBytes, countStyle: .file),
                    kind: .stdout
                )
            case .failure(let error):
                logSink.append(jobID: jobID, text: "读取包信息失败：\(error.message)", kind: .warning)
            }
        }
        let needsSceneCheck = job.imageExportDestination != nil && (expected.map {
            let assessment = ExportAssessment(info: $0)
            return assessment.hasSceneDescription || [.model, .layered].contains(assessment.kind)
        } ?? true)
        var extractionRequest = job.request
        if needsSceneCheck {
            extractionRequest.flatten = false
            extractionRequest.convertTextures = true
            logSink.append(jobID: jobID, text: "将检查场景引用，按图层结构决定是否生成静态预览", kind: .marker)
        }

        guard job.state != .cancelling else {
            finishCancellation(job, message: "读取包信息阶段已取消")
            return
        }

        job.state = .running

        var attempt = 0
        while true {
            let report = await session.extract(
                extractionRequest,
                expected: expected,
                verifySkippedEntries: attempt > 0,
                onEvent: { event in
                    logSink.append(jobID: jobID, text: JobQueue.describe(event), kind: JobQueue.kind(for: event))
                },
                onProgress: { progress in
                    box.update(progress)
                }
            )

            if job.state == .cancelling {
                job.progress = box.latest
                finishCancellation(job, message: "解包已取消")
                return
            }

            // 崩溃类失败自动重试一次
            if attempt == 0, case .failed(let failure) = report.verdict,
               failure == .crashed || failure == .missingDoneSentinel {
                attempt += 1
                logSink.append(jobID: jobID, text: "首次失败（\(report.failureMessage)），自动重试一次…", kind: .warning)
                continue
            }

            job.report = report
            job.progress = box.latest
            job.warnings.append(contentsOf: report.warnings)
            var previewIncomplete = false
            var xrayWarnings: [String] = []

            if report.verdict.isSuccess, needsSceneCheck {
                logSink.append(jobID: jobID, text: "正在渲染实验性静态预览…", kind: .marker)
                let workDirectory = job.request.outputDirectory
                let task = Task.detached(priority: .userInitiated) { () -> PreviewResult in
                    do {
                        let outcome = try ExperimentalPuppetPreview.renderDetailed(in: workDirectory)
                        return outcome.rendered ? .rendered(outcome.report) : .notNeeded
                    } catch {
                        return .failed(error.localizedDescription)
                    }
                }
                previewTasks[jobID] = task
                let result = await task.value
                previewTasks[jobID] = nil
                if job.state == .cancelling {
                    finishCancellation(job, message: "场景预览已取消")
                    return
                }
                let warning: String?
                switch result {
                case .rendered(let report):
                    warning = "场景预览为实验性静态姿态（\(report.summary)）；脚本、时钟、粒子与动画未包含"
                case .notNeeded: warning = nil
                case .failed(let error): warning = "实验性场景预览未完成：\(error)；已保留可导出的素材"
                }
                if let warning {
                    previewIncomplete = true
                    job.warnings.append(warning)
                    logSink.append(jobID: jobID, text: warning, kind: .warning)
                }
            }

            // 渲染使用场景 JSON 中的原始纹理文件名，完成后再分离和重命名 X-Ray 图片。
            if report.verdict.isSuccess {
                let layers = XRayAnalyzer.analyze(outputDirectory: job.request.outputDirectory)
                let summary = XRayLabeler.label(layers, in: job.request.outputDirectory)
                job.xray = summary
                if !layers.isEmpty {
                    logSink.append(
                        jobID: jobID,
                        text: "X-Ray 图层已分离：\(summary.shortDescription ?? "已识别 \(layers.count) 处")",
                        kind: .marker
                    )
                    if job.imageExportDestination == nil {
                        xrayWarnings = summary.warnings
                        if extractionRequest.convertTextures, !extractionRequest.flatten {
                            xrayWarnings += summary.missingTextureWarnings
                        }
                        job.warnings.append(contentsOf: xrayWarnings)
                        for warning in xrayWarnings {
                            logSink.append(jobID: jobID, text: warning, kind: .warning)
                        }
                    }
                }
            }

            if report.verdict.isSuccess, let destination = job.imageExportDestination {
                let folderName = OutputLayout.folderName(for: job.item)
                let result = ImageExporter.export(
                    from: job.request.outputDirectory,
                    to: destination,
                    folderName: folderName,
                    xray: job.xray,
                    conflictPolicy: job.imageConflictPolicy
                )
                job.exportedImages = result

                if result.isEmpty {
                    let warning = result.failures.isEmpty
                        ? "未找到可导出的图片"
                        : "图片导出失败：\(result.failures.joined(separator: "；"))"
                    job.warnings.append(warning)
                    logSink.append(jobID: jobID, text: "警告：\(warning)", kind: .warning)
                } else {
                    logSink.append(
                        jobID: jobID,
                        text: "新增 \(result.files.count) 张，跳过 \(result.skippedFiles.count) 张 → \(folderName)/：\(result.summary)",
                        kind: .marker
                    )
                    if !result.failures.isEmpty {
                        let warning = "部分图片导出失败：\(result.failures.joined(separator: "；"))"
                        job.warnings.append(warning)
                        logSink.append(jobID: jobID, text: "警告：\(warning)", kind: .warning)
                    }
                }
            }

            switch report.verdict {
            case .success:
                if previewIncomplete || !xrayWarnings.isEmpty {
                    job.state = .partial(warningCount: max(1, job.warnings.count))
                } else if job.imageExportDestination != nil && (job.exportedImages?.isEmpty ?? true) {
                    job.state = .partial(warningCount: max(1, job.warnings.count))
                } else if job.imageExportDestination != nil,
                          let exported = job.exportedImages,
                          !exported.failures.isEmpty {
                    job.state = .partial(warningCount: max(1, job.warnings.count))
                } else {
                    job.state = .succeeded
                }
            case .partialSuccess:
                job.state = .partial(warningCount: max(
                    report.warnings.count + report.missingEntries.count,
                    job.warnings.count
                ))
            case .cancelled:
                job.state = .cancelled
            case .failed:
                job.state = .failed(report.failureMessage)
            }

            job.endedAt = Date()
            logSink.append(
                jobID: jobID,
                text: "结束：\(job.state.label) · 产物 \(report.outputFileCount) 个文件 · \(job.durationText)",
                kind: report.verdict.isSuccess ? .marker : .stderr
            )
            logSink.close(jobID: jobID)
            onFinished?(job)
            return
        }
    }

    private func finishCancellation(_ job: ExtractJob, message: String) {
        job.state = .cancelled
        job.report = nil
        job.endedAt = Date()
        log.append(jobID: job.id, text: message, kind: .marker)
        log.close(jobID: job.id)
        onFinished?(job)
    }

    nonisolated private static func describe(_ event: RepkgEvent) -> String {
        switch event {
        case .packageStarted(let path): return "解包：\(path)"
        case .entryExtracting(let path): return "  + \(path)"
        case .entrySkipped(let path): return "  = 跳过已存在：\(path)"
        case .fileCopied(let path): return "  > 复制：\(path)"
        case .textureReading(let name): return "  ~ 转换纹理：\(name)"
        case .projectJSONWarning(let message): return "警告：project.json — \(message)"
        case .textureWarning(let kind): return "警告：纹理\(kind == .read ? "读取" : "写入")失败"
        case .unrecognizedExtension(let ext): return "警告：无法识别的扩展名 \(ext)"
        case .fatal(let signal):
            switch signal {
            case .inputNotFound: return "错误：输入文件不存在"
            case .inputPathDoesNotExist: return "错误：输入路径不存在"
            case .unsafePackageEntryPath: return "安全拒绝：包内路径越界，未继续解包"
            }
        case .terminating: return "收到中断信号，正在停止…"
        case .done: return "完成标记"
        case .continuation(let text): return "  \(text)"
        case .unparsed(let text): return text
        }
    }

    nonisolated private static func kind(for event: RepkgEvent) -> LogSink.Kind {
        switch event {
        case .textureWarning, .projectJSONWarning, .unrecognizedExtension, .fatal:
            return .warning
        case .packageStarted, .done, .terminating:
            return .marker
        default:
            return .stdout
        }
    }

    // MARK: - 进度节流

    private func startTicker() {
        guard ticker == nil else { return }
        ticker = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.tick()
            }
        }
    }

    private func tick() {
        for job in jobs where job.state.isRunning {
            if let progress = job.progressBox.takeIfChanged() {
                job.progress = progress
            }
        }
    }

    private func stopTickerIfIdle() {
        guard activeCount == 0 else { return }
        ticker?.invalidate()
        ticker = nil
    }

    /// 启动时清理本 app 专属临时根中陈旧且无锁的目录。
    /// 只处理 `TemporaryOutputs.root()` 下的带有效 owner 标记目录；
    /// 未知 owner、近期目录、活跃实例持有 flock 的目录一律保留。
    public func cleanupAbandonedTemporaryOutputs() {
        _ = TemporaryOutputs.cleanupAbandoned(
            root: temporaryRoot,
            currentInstanceID: instanceID
        )
    }

    /// 退出时同步终止所有子进程（否则残留 repkg 会继续写 GB 级文件）。
    public func terminateAllChildren() {
        for job in jobs where job.state.isRunning {
            job.session?.cancelImmediately()
        }
    }
}
