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
    public var onStarted: ((ExtractJob) -> Void)?
    public var onFinished: ((ExtractJob) -> Void)?
    /// Overridable only for isolated tests; production uses the user's temp dir.
    public var temporaryBase: URL?

    public let log: LogSink
    /// 本实例标识；用于区分同 PID 的旧实例临时目录。
    public let instanceID = UUID()
    private var temporaryLeases: [UUID: TemporaryOutputs.Lease] = [:]
    private var activeTargets: Set<String> = []
    private var xrayTasks: [UUID: Task<XRayLabelSummary, Never>] = [:]
    private var imageWriteTasks: [UUID: Task<ImageExportResult, Never>] = [:]
    private var ticker: Timer?
    private enum PreviewResult { case rendered(ScenePreviewReport), notNeeded(originalImage: URL?), failed(String) }
    private var previewTasks: [UUID: Task<PreviewResult, Never>] = [:]
    private var imagePreparationTasks: [UUID: Task<ImageExporter.PreparedExport, Never>] = [:]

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
                        imageExportDestination: URL? = nil,
                        sceneImageContent: SceneImageContent? = nil) -> [ExtractJob] {
        var created: [ExtractJob] = []
        let root = imageExportDestination ?? settings.outputRoot
        let canonicalRoot = root.standardizedFileURL.resolvingSymlinksInPath()

        for item in items where item.isExtractable {
            guard let request = settings.makeRequest(for: item) else { continue }
            let job = ExtractJob(item: item, request: request)

            if let destination = imageExportDestination {
                job.imageExportDestination = destination
                job.imageConflictPolicy = settings.imageConflictPolicy
                job.sceneImageContent = sceneImageContent ?? settings.sceneImageContent
            }
            job.capturedOutputRoot = root
            let folder = (job.imageExportDirectory ?? job.outputDirectory).lastPathComponent
            job.targetKey = canonicalRoot.appendingPathComponent(folder).path.lowercased()
            jobs.append(job)
            created.append(job)
        }

        pump()
        return created
    }

    public func cancel(_ jobID: UUID) {
        guard let job = jobs.first(where: { $0.id == jobID }), job.state.canCancel else { return }
        objectWillChange.send()
        if job.state == .queued {
            job.state = .cancelled
            job.endedAt = Date()
            temporaryLeases.removeValue(forKey: jobID)?.release()
            pump()
            return
        }
        job.state = .cancelling
        previewTasks[jobID]?.cancel()
        xrayTasks[jobID]?.cancel()
        imagePreparationTasks[jobID]?.cancel()
        imageWriteTasks[jobID]?.cancel()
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
        guard let job = jobs.first(where: { $0.id == jobID }), job.state.isTerminal else { return }
        job.progress = ExtractProgress()
        job.progressBox.update(job.progress)
        job.report = nil
        job.warnings = []
        job.xray = XRayLabelSummary()
        if let previous = job.exportedImages {
            job.previousImageNames.formUnion(previous.files)
            job.previousImageNames.formUnion(previous.skippedFiles)
        }
        job.exportedImages = nil
        job.endedAt = nil
        job.startedAt = nil
        job.temporaryOutput = nil
        job.state = .queued
        pump()
    }

    private func prepareTemporaryOutput(for job: ExtractJob) {
        job.temporaryOutput = nil
        // 每次尝试都分配新目录。启动清理只处理带归属标记且可获取锁的目录。
        guard let lease = TemporaryOutputs.makeLease(root: temporaryRoot, jobID: UUID(), instanceID: instanceID) else { return }
        temporaryLeases[job.id] = lease
        job.temporaryOutput = lease.directory
        // 标记与锁不能出现在解包结果里，也不能被计作有效产物。
        job.request.outputDirectory = lease.directory.appendingPathComponent("payload", isDirectory: true)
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
              let next = jobs.first(where: { $0.state == .queued && !activeTargets.contains($0.targetKey) }) {
            run(next)
        }
    }

    private func run(_ job: ExtractJob) {
        // 从归属快照到完成登记，全程独占同一目标；其他目录仍可并行。
        activeTargets.insert(job.targetKey)
        activeCount += 1
        if job.imageExportDestination != nil { prepareTemporaryOutput(for: job) }
        job.state = .inspecting
        job.startedAt = Date()
        onStarted?(job)
        startTicker()

        Task { [weak self] in
            guard let self else { return }
            await self.execute(job)
            self.onFinished?(job)
            self.activeTargets.remove(job.targetKey)
            self.activeCount -= 1
            self.stopTickerIfIdle()
            self.pump()
        }
    }

    private func execute(_ job: ExtractJob) async {
        defer {
            temporaryLeases.removeValue(forKey: job.id)?.release()
            job.session = nil
            log.close(jobID: job.id)
        }

        guard job.state != .cancelling else {
            finishCancellation(job, message: "启动解包前已取消")
            return
        }
        guard job.imageExportDestination == nil || temporaryLeases[job.id] != nil else {
            job.state = .failed("无法创建受保护的临时解包目录")
            job.endedAt = Date()
            log.append(jobID: job.id, text: job.state.label, kind: .stderr)
            return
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

        // 估算值仅作预警，复制前按单文件实际大小复核。
        let imageExport = job.imageExportDestination != nil
        let estimate = DiskSpace.estimateOutputBytes(
            pkgSize: job.item.pkgSize,
            convertsTextures: imageExport || job.request.convertTextures
        )
        let work = job.request.outputDirectory
        let destination = job.imageExportDestination
        let checks = await Task.detached {
            DiskSpace.checks(estimate: estimate, work: work, destination: destination)
        }.value
        guard job.state != .cancelling else {
            finishCancellation(job, message: "磁盘预检时已取消")
            return
        }
        for check in checks {
            guard let available = check.available, available < check.required else { continue }
            let text = "警告：\(check.label)预计需要 \(ByteCountFormatter.string(fromByteCount: check.required, countStyle: .file))，"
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
        let mayContainScene = expected.map {
            let assessment = ExportAssessment(info: $0)
            return assessment.hasSceneDescription || [.model, .layered].contains(assessment.kind)
        } ?? true
        let needsSceneCheck = imageExport && job.sceneImageContent != .parts &&
            (job.sceneImageContent == .complete || mayContainScene)
        var extractionRequest = job.request
        if imageExport {
            extractionRequest.copyProjectFiles = false
            extractionRequest.flatten = false
            extractionRequest.convertTextures = true
        }
        if needsSceneCheck {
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
            var sceneImage: URL?
            var sceneImageFailure: String?
            var xrayWarnings: [String] = []

            if report.verdict.isSuccess, needsSceneCheck {
                logSink.append(jobID: jobID, text: "正在渲染实验性静态预览…", kind: .marker)
                let workDirectory = job.request.outputDirectory
                let task = Task.detached(priority: .userInitiated) { () -> PreviewResult in
                    do {
                        let outcome = try ExperimentalPuppetPreview.renderDetailed(in: workDirectory, flattenSingleLayerAlpha: true)
                        return outcome.rendered ? .rendered(outcome.report) : .notNeeded(originalImage: outcome.originalImage)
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
                    sceneImage = workDirectory.appendingPathComponent(ExperimentalPuppetPreview.outputName)
                    warning = "场景预览为实验性静态姿态（\(report.summary)）；脚本、时钟、粒子与动画未包含"
                case .notNeeded(let originalImage):
                    if job.sceneImageContent == .complete { sceneImage = originalImage }
                    warning = nil
                case .failed(let error):
                    sceneImageFailure = "无法生成场景整图：\(error)"
                    warning = job.sceneImageContent == .complete
                        ? sceneImageFailure
                        : "实验性场景预览未完成：\(error)；已保留可导出的素材"
                }
                if let warning {
                    previewIncomplete = true
                    job.warnings.append(warning)
                    logSink.append(jobID: jobID, text: warning, kind: .warning)
                }
            }

            // 渲染使用场景 JSON 中的原始纹理文件名，完成后再分离和重命名 X-Ray 图片。
            if report.verdict.isSuccess, job.sceneImageContent != .complete {
                let task = Task.detached(priority: .userInitiated) {
                    let layers = XRayAnalyzer.analyze(outputDirectory: work)
                    return XRayLabeler.label(layers, in: work)
                }
                xrayTasks[jobID] = task
                let summary = await task.value
                xrayTasks[jobID] = nil
                if job.state == .cancelling {
                    finishCancellation(job, message: "分离 X-Ray 时已取消")
                    return
                }
                job.xray = summary
                if !summary.layers.isEmpty {
                    logSink.append(
                        jobID: jobID,
                        text: "X-Ray 图层已分离：\(summary.shortDescription ?? "已识别 \(summary.layers.count) 处")",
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

            var exportFailure: String?
            if report.verdict.isSuccess, let directory = job.imageExportDirectory {
                let workDirectory = job.request.outputDirectory
                let xray = job.xray
                let content = job.sceneImageContent
                let image = sceneImage
                let title = job.item.title
                let task = Task.detached(priority: .userInitiated) {
                    ImageExporter.prepare(from: workDirectory, xray: xray, sceneImageContent: content,
                                          sceneImage: image, sceneImageTitle: title, isCancelled: { Task.isCancelled })
                }
                imagePreparationTasks[jobID] = task
                let prepared = await task.value
                imagePreparationTasks[jobID] = nil
                if job.state == .cancelling {
                    finishCancellation(job, message: "整理待导出图片时已取消")
                    return
                }

                let folderName = directory.lastPathComponent
                let policy = job.imageConflictPolicy
                let previous = job.previousImageNames
                let writer = Task.detached(priority: .userInitiated) {
                    ImageExporter.write(prepared, to: directory.deletingLastPathComponent(),
                                        folderName: folderName, conflictPolicy: policy,
                                        previousNames: previous, isCancelled: { Task.isCancelled })
                }
                imageWriteTasks[jobID] = writer
                let result = await writer.value
                imageWriteTasks[jobID] = nil
                job.exportedImages = result
                if job.state == .cancelling {
                    if result.files.isEmpty {
                        finishCancellation(job, message: "写入图片时已取消")
                        return
                    }
                    // 已提交的图片不能回滚或遗失归属。保留结果并允许重试尚未完成的部分。
                    let message = "已停止导出，保留已写入的 \(result.files.count) 张图片"
                    job.warnings.append(message)
                    job.state = .partial(warningCount: job.warnings.count)
                    job.endedAt = Date()
                    logSink.append(jobID: jobID, text: message, kind: .warning)
                    return
                }

                if result.isEmpty {
                    let warning: String
                    if !result.failures.isEmpty {
                        warning = "图片导出失败：\(result.failures.joined(separator: "；"))"
                    } else if job.sceneImageContent == .complete {
                        warning = sceneImageFailure ?? "未找到可导出的场景整图"
                    } else {
                        warning = "未找到可导出的图片"
                    }
                    exportFailure = warning
                    if !job.warnings.contains(warning) {
                        job.warnings.append(warning)
                        logSink.append(jobID: jobID, text: "警告：\(warning)", kind: .warning)
                    }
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
            case .success, .partialSuccess:
                if let exportFailure {
                    job.state = .failed(exportFailure)
                } else if case .partialSuccess = report.verdict {
                    job.state = .partial(warningCount: max(
                        report.warnings.count + report.missingEntries.count,
                        job.warnings.count
                    ))
                } else if previewIncomplete || !xrayWarnings.isEmpty {
                    job.state = .partial(warningCount: max(1, job.warnings.count))
                } else if job.imageExportDestination != nil,
                          let exported = job.exportedImages,
                          !exported.failures.isEmpty {
                    job.state = .partial(warningCount: max(1, job.warnings.count))
                } else {
                    job.state = .succeeded
                }
            case .cancelled:
                job.state = .cancelled
            case .failed:
                job.state = .failed(report.failureMessage)
            }

            job.endedAt = Date()
            logSink.append(
                jobID: jobID,
                text: "结束：\(job.state.label) · 解包文件 \(report.outputFileCount) 个 · \(job.durationText)",
                kind: report.verdict.isSuccess && exportFailure == nil ? .marker : .stderr
            )
            return
        }
    }

    private func finishCancellation(_ job: ExtractJob, message: String) {
        job.state = .cancelled
        job.report = nil
        job.endedAt = Date()
        log.append(jobID: job.id, text: message, kind: .marker)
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
            previewTasks[job.id]?.cancel()
            xrayTasks[job.id]?.cancel()
            imagePreparationTasks[job.id]?.cancel()
            imageWriteTasks[job.id]?.cancel()
            job.session?.cancelImmediately()
        }
    }
}
