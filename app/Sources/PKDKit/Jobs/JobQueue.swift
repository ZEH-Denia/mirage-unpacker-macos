import Foundation
import Combine

/// 解包任务队列。默认串行：repkg 单线程解码，单条目可达 857MB，并行只增内存不减时间。
@MainActor
public final class JobQueue: ObservableObject {
    @Published public private(set) var jobs: [ExtractJob] = []
    @Published public private(set) var activeCount = 0

    public var batchRules = BatchRules()
    public var cleanStaticLayers = true
    public var sceneQuality: SceneRenderQuality = .high
    @Published public private(set) var isPaused = false
    @Published public private(set) var recoveryCount = 0
    @Published public private(set) var recoveryError: String?
    private var interrupted = QueueCheckpoint()
    private var writer: CheckpointWriter?
    private var activeBatches: Set<UUID> = []
    private var changingMany = false
    private var terminating = false

    public var concurrency: Int = 1 {
        didSet {
            if concurrency < 1 { concurrency = 1 }
            pump()
        }
    }

    public var engineURL: URL?
    public var onStarted: ((ExtractJob) -> Void)?
    public var onFinished: ((ExtractJob) -> Void)?
    /// 每次提交只结算一次。先处理最后一个任务的 onFinished，再通知整批收尾。
    public var onBatchFinished: ((UUID) -> Void)?
    private var pendingCounts: [UUID: Int] = [:]

    private func track(_ job: ExtractJob, in batch: UUID) {
        job.batchID = batch
        pendingCounts[batch, default: 0] += 1
    }

    private func settle(_ batch: UUID) {
        guard let count = pendingCounts[batch] else { return }
        if count > 1 {
            pendingCounts[batch] = count - 1
        } else {
            pendingCounts.removeValue(forKey: batch)
            if pendingCounts.isEmpty && isPaused { isPaused = false }
            if !terminating { onBatchFinished?(batch) }
        }
    }

    public var canPause: Bool { jobs.contains { $0.state == .queued } }
    public var retryableFailedCount: Int {
        jobs.filter { if case .failed = $0.state { return $0.canRetry }; return false }.count
    }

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
    private enum PreviewResult { case rendered(ScenePreviewReport), notNeeded(originalImage: URL?, report: ScenePreviewReport), failed(String) }
    private var staticTasks: [UUID: Task<StaticSceneExtraction?, Never>] = [:]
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

    // MARK: - 任务级暂停和恢复

    public func pause() {
        isPaused = true
        flushRecovery()
    }

    public func resume() {
        isPaused = false
        pump()
        saveRecovery()
    }

    /// 读取不代表授权执行。只有用户显式恢复后才提交到当前队列。
    public func configureRecovery(at file: URL) {
        guard writer == nil else { return }
        do {
            if FileManager.default.fileExists(atPath: file.path) {
                let saved = try JSONDecoder().decode(QueueCheckpoint.self, from: Data(contentsOf: file))
                guard saved.version == 1 else { throw CocoaError(.fileReadUnknown) }
                interrupted = saved
                recoveryCount = saved.entries.count
            }
            writer = CheckpointWriter(file: file)
        } catch {
            // 保留无法识别的旧记录，不用新任务覆盖。
            recoveryError = "无法读取队列进度，原文件已保留：\(error.localizedDescription)"
        }
    }

    public func restoreInterrupted() {
        guard !interrupted.entries.isEmpty else { return }
        let batchID = UUID()
        var remaining = QueueCheckpoint()
        var groups: [UUID: BatchOutputs] = [:]
        for job in jobs {
            if let group = job.batchOutputs { groups[group.id] = group }
        }
        for entry in interrupted.entries {
            var group: BatchOutputs?
            if let id = entry.batchID {
                group = groups[id] ?? BatchOutputs(id: id, paths: interrupted.outputIndex[id.uuidString] ?? [:])
                groups[id] = group
            }
            if let job = entry.restore(outputs: group) {
                track(job, in: batchID)
                jobs.append(job)
            } else {
                remaining.entries.append(entry)
                if let group { remaining.outputIndex[group.id.uuidString] = group.snapshot }
            }
        }
        interrupted = remaining
        recoveryCount = remaining.entries.count
        recoveryError = recoveryCount == 0 ? nil : "\(recoveryCount) 个任务的原文件已改变或目录不可用，接回原设备后可再次恢复。"
        pump()
        saveRecovery()
    }

    public func discardInterrupted() {
        interrupted = QueueCheckpoint()
        recoveryCount = 0
        recoveryError = nil
        flushRecovery()
    }

    public func flushRecovery() { saveRecovery(wait: true) }

    private func saveRecovery(wait: Bool = false) {
        guard let writer, !changingMany, !terminating else { return }
        var snapshot = interrupted
        for job in jobs {
            snapshot.append(job)
            if let batch = job.batchOutputs, snapshot.outputIndex[batch.id.uuidString] != nil {
                snapshot.outputIndex[batch.id.uuidString] = batch.snapshot
            }
        }
        writer.save(snapshot, wait: wait) { [weak self] issue in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let issue { self.recoveryError = issue }
                else if self.recoveryError?.hasPrefix("无法保存队列进度") == true { self.recoveryError = nil }
            }
        }
    }

    // MARK: - 队列操作

    @discardableResult
    public func enqueue(items: [WallpaperItem],
                        settings: SettingsStore,
                        imageExportDestination: URL? = nil,
                        sceneImageContent: SceneImageContent? = nil) -> [ExtractJob] {
        let batchID = UUID()
        var created: [ExtractJob] = []
        let root = imageExportDestination ?? settings.outputRoot
        let canonicalRoot = root.standardizedFileURL.resolvingSymlinksInPath()
        let batch = imageExportDestination != nil && batchRules.deduplicate ? BatchOutputs() : nil

        for item in items where item.isExtractable {
            guard let request = settings.makeRequest(for: item) else { continue }
            let job = ExtractJob(item: item, request: request)

            if let destination = imageExportDestination {
                job.imageExportDestination = destination
                job.imageConflictPolicy = settings.imageConflictPolicy
                job.sceneImageContent = sceneImageContent ?? settings.sceneImageContent
            }
            job.sceneQuality = sceneQuality
            job.cleanStaticLayers = cleanStaticLayers
            job.batchRules = batchRules
            job.batchOutputs = batch
            job.canonicalRoot = canonicalRoot.path
            if writer != nil {
                job.packageModified = try? request.input.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            }
            job.capturedOutputRoot = root
            let folder = (job.imageExportDirectory ?? job.outputDirectory).lastPathComponent
            job.targetKey = canonicalRoot.appendingPathComponent(folder).path.lowercased()
            track(job, in: batchID)
            jobs.append(job)
            created.append(job)
        }

        pump()
        saveRecovery()
        return created
    }

    public func cancel(_ jobID: UUID) {
        guard let job = jobs.first(where: { $0.id == jobID }), job.state.canCancel else { return }
        objectWillChange.send()
        defer { saveRecovery() }
        if job.state == .queued {
            job.state = .cancelled
            job.endedAt = Date()
            temporaryLeases.removeValue(forKey: jobID)?.release()
            settle(job.batchID)
            pump()
            return
        }
        job.state = .cancelling
        staticTasks[jobID]?.cancel()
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
        changingMany = true
        defer {
            changingMany = false
            saveRecovery()
        }
        for job in jobs where !job.state.isTerminal {
            cancel(job.id)
        }
    }

    public func retry(_ jobID: UUID) {
        guard let job = jobs.first(where: { $0.id == jobID }), job.canRetry else { return }
        retry(job, batchID: UUID())
    }

    private func retry(_ job: ExtractJob, batchID: UUID) {
        track(job, in: batchID)
        job.missingScene = false
        job.progress = ExtractProgress()
        job.progressBox.update(job.progress)
        job.report = nil
        job.sceneReport = nil
        job.previewComparison = nil
        job.automaticRetryCount = 0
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
        saveRecovery()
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
        let batchID = UUID()
        changingMany = true
        defer {
            changingMany = false
            pump()
            saveRecovery()
        }
        for job in jobs {
            if case .failed = job.state, job.canRetry { retry(job, batchID: batchID) }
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
        guard !changingMany, !isPaused, !terminating else { return }
        while activeCount < concurrency,
              let next = jobs.first(where: { job in
                  guard job.state == .queued && !activeTargets.contains(job.targetKey) else { return false }
                  // 开启内容去重的批次按入队顺序写入，确保首份保存成功之后才跳过重复项。
                  return job.batchOutputs.map { !activeBatches.contains($0.id) } ?? true
              }) {
            run(next)
        }
    }

    private func run(_ job: ExtractJob) {
        // 从归属快照到完成登记，全程独占同一目标；其他目录仍可并行。
        activeTargets.insert(job.targetKey)
        if let batch = job.batchOutputs { activeBatches.insert(batch.id) }
        activeCount += 1
        if job.imageExportDestination != nil { prepareTemporaryOutput(for: job) }
        job.state = .inspecting
        job.startedAt = Date()
        let batchID = job.batchID
        onStarted?(job)
        startTicker()

        Task { [weak self] in
            guard let self else { return }
            await self.execute(job)
            self.onFinished?(job)
            self.activeTargets.remove(job.targetKey)
            if let batch = job.batchOutputs { self.activeBatches.remove(batch.id) }
            self.activeCount -= 1
            self.settle(batchID)
            self.stopTickerIfIdle()
            self.pump()
            self.saveRecovery()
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
        let needsSceneCheck = imageExport && job.sceneImageContent != .parts
        var extractionRequest = job.request
        if imageExport {
            extractionRequest.copyProjectFiles = false
            extractionRequest.flatten = false
            extractionRequest.convertTextures = true
            extractionRequest.allowAnimationOverlap = concurrency == 1 && job.sceneImageContent != .complete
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
            var prepared: StaticSceneExtraction?
            if attempt == 0, imageExport, job.sceneImageContent == .complete, !job.isResumed,
               let expected {
                let source = extractionRequest
                let quality = job.sceneQuality
                let clean = job.cleanStaticLayers
                let task = Task.detached(priority: .userInitiated) {
                    try? await StaticSceneExtraction.prepare(session: session, request: source, info: expected,
                                                            quality: quality, clean: clean) { status in
                        logSink.append(jobID: jobID, text: status, kind: .marker)
                    }
                }
                staticTasks[jobID] = task
                prepared = await task.value
                staticTasks[jobID] = nil
                guard job.state != .cancelling else {
                    finishCancellation(job, message: "已取消静态场景导出")
                    return
                }
            }

            let report: ExtractReport
            if let prepared {
                report = prepared.report
            } else {
                report = await session.extract(
                    extractionRequest,
                    expected: expected,
                    verifySkippedEntries: attempt > 0 || job.isResumed,
                    onEvent: { event in
                        logSink.append(jobID: jobID, text: JobQueue.describe(event), kind: JobQueue.kind(for: event))
                    },
                    onProgress: { progress in
                        box.update(progress)
                    }
                )
            }

            if job.state == .cancelling {
                job.progress = box.latest
                finishCancellation(job, message: "解包已取消")
                return
            }

            if BatchRetryPolicy.shouldRetry(report, retries: attempt) {
                attempt += 1
                job.automaticRetryCount = attempt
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

            if let prepared {
                job.sceneReport = prepared.scene
                sceneImage = work.appendingPathComponent(ExperimentalPuppetPreview.outputName)
                logSink.append(jobID: jobID, text: "已合成静态图：\(prepared.scene.summary)", kind: .marker)
            } else if report.verdict.isSuccess, needsSceneCheck {
                logSink.append(jobID: jobID, text: "正在渲染实验性静态预览…", kind: .marker)
                let workDirectory = job.request.outputDirectory
                let quality = job.sceneQuality
                let clean = job.cleanStaticLayers
                let knownContents = report.verdict == .success ? expected : nil
                let task = Task.detached(priority: .userInitiated) { () -> PreviewResult in
                    if let (still, details) = ImageExporter.soleStill(in: workDirectory, expected: knownContents, quality: quality) {
                        return .notNeeded(originalImage: still, report: details)
                    }
                    do {
                        let outcome = try ExperimentalPuppetPreview.renderDetailed(in: workDirectory, flattenSingleLayerAlpha: true, quality: quality, cleanStaticLayers: clean)
                        return outcome.rendered ? .rendered(outcome.report) : .notNeeded(originalImage: outcome.originalImage, report: outcome.report)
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
                    job.sceneReport = report
                    sceneImage = workDirectory.appendingPathComponent(ExperimentalPuppetPreview.outputName)
                    // 只请求静态图时，不播放脚本或粒子是正常行为，不代表有文件写入失败。
                    warning = nil
                    logSink.append(jobID: jobID, text: "已合成静态图：\(report.summary)", kind: .marker)
                case .notNeeded(let originalImage, let report):
                    job.sceneReport = report
                    sceneImage = originalImage
                    if originalImage == nil {
                        sceneImageFailure = "场景预览未完成：缺少可合成的图层或布局，未生成整图。"
                    }
                    warning = sceneImageFailure
                case .failed(let error):
                    sceneImageFailure = "无法生成场景整图：\(error)"
                    warning = job.sceneImageContent == .complete
                        ? sceneImageFailure
                        : "场景预览未完成：\(error)；未生成整图，保留可用散件。"
                }
                if let warning {
                    job.missingScene = true
                    previewIncomplete = true
                    job.warnings.append(warning)
                    logSink.append(jobID: jobID, text: warning, kind: .warning)
                }
            }

            // 渲染使用场景 JSON 中的原始纹理文件名，完成后再分离和重命名 X-Ray 图片。
            if report.verdict.isSuccess, job.sceneImageContent != .complete {
                let task = Task.detached(priority: .userInitiated) {
                    let layers = XRayAnalyzer.analyze(outputDirectory: work)
                    return XRayLabeler.label(layers, in: work, renameFiles: !imageExport)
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
                let rules = job.batchRules
                let task = Task.detached(priority: .userInitiated) {
                    ImageExporter.prepare(from: workDirectory, xray: xray, sceneImageContent: content,
                                          sceneImage: image, sceneImageTitle: title, rules: rules, isCancelled: { Task.isCancelled })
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
                let resumed = job.isResumed
                let outputs = job.batchOutputs
                let writer = Task.detached(priority: .userInitiated) {
                    ImageExporter.write(prepared, to: directory.deletingLastPathComponent(),
                                        folderName: folderName, conflictPolicy: policy,
                                        previousNames: previous, resumed: resumed,
                                        deduplication: outputs, isCancelled: { Task.isCancelled })
                }
                imageWriteTasks[jobID] = writer
                let result = await writer.value
                imageWriteTasks[jobID] = nil
                job.exportedImages = result
                if content == .both, result.sceneFilename != nil, result.files.count + result.skippedFiles.count == 1,
                   result.failures.isEmpty && result.filteredCount == 0 && result.duplicateCount == 0 {
                    job.warnings.append("已保存整图。包内没有其他可导出的图片散件。")
                }
                if job.state != .cancelling, let name = result.sceneFilename {
                    let file = result.directory.appendingPathComponent(name)
                    let item = job.item
                    job.previewComparison = await Task.detached(priority: .utility) {
                        PreviewComparison.compare(exported: file, preview: PreviewComparison.reference(for: item, in: work))
                    }.value
                    if let comparison = job.previewComparison {
                        logSink.append(jobID: jobID, text: comparison.summary + " · " + comparison.detail, kind: .marker)
                    }
                }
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

                if result.isEmpty, result.filteredCount + result.duplicateCount > 0,
                   result.failures.isEmpty, report.verdict == .success, sceneImageFailure == nil {
                    let message = "按批处理规则未新增图片：\(result.summary)"
                    job.warnings.append(message)
                    job.state = .succeeded
                    job.endedAt = Date()
                    logSink.append(jobID: jobID, text: message, kind: .marker)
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
        flushRecovery()
        terminating = true
        for job in jobs where job.state.isRunning {
            staticTasks[job.id]?.cancel()
            previewTasks[job.id]?.cancel()
            xrayTasks[job.id]?.cancel()
            imagePreparationTasks[job.id]?.cancel()
            imageWriteTasks[job.id]?.cancel()
            job.session?.cancelImmediately()
        }
        ImageExporter.waitForPendingCommits()
    }
}
