import Foundation
import ImageIO
import PKDKit

private struct BatchTestFailure: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

private final class CommitBarrierFileManager: FileManager, @unchecked Sendable {
    let backupCreated = DispatchSemaphore(value: 0)
    let allowCommit = DispatchSemaphore(value: 0)

    override func moveItem(at srcURL: URL, to dstURL: URL) throws {
        try super.moveItem(at: srcURL, to: dstURL)
        if dstURL.lastPathComponent.hasPrefix(".pkd-backup-") {
            backupCreated.signal()
            _ = allowCommit.wait(timeout: .now() + 3)
        }
    }
}

@MainActor
func runBatchTests() async throws {
    let fm = FileManager.default
    let base = fm.temporaryDirectory.appendingPathComponent("batch-\(UUID().uuidString)", isDirectory: true)
    let sources = base.appendingPathComponent("sources")
    let root = base.appendingPathComponent("images")
    let checkpoint = base.appendingPathComponent("recovery.json")
    let suite = "test.batch.\(UUID().uuidString)"
    guard let defaults = UserDefaults(suiteName: suite) else { throw BatchTestFailure("无法创建隔离设置") }
    defer {
        try? fm.removeItem(at: base)
        defaults.removePersistentDomain(forName: suite)
    }
    try fm.createDirectory(at: sources, withIntermediateDirectories: true)
    try fm.createDirectory(at: root, withIntermediateDirectories: true)

    func expect(_ condition: Bool, _ description: String) throws {
        if !condition { throw BatchTestFailure(description) }
    }
    func image(_ name: String, _ width: Int, _ height: Int) throws {
        guard let buffer = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                     space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue),
              let frame = buffer.makeImage(),
              let writer = CGImageDestinationCreateWithURL(sources.appendingPathComponent(name) as CFURL,
                                                          "public.png" as CFString, 1, nil) else { throw BatchTestFailure(name) }
        CGImageDestinationAddImage(writer, frame, nil)
        try expect(CGImageDestinationFinalize(writer), name)
    }
    func export(_ name: String, _ rules: BatchRules) -> ImageExportResult {
        ImageExporter.export(from: sources, to: root, folderName: name, xray: XRayLabelSummary(), rules: rules)
    }
    try image("main.png", 2160, 3840)
    try image("tiny.png", 64, 64)
    try image("dust_noise.png", 512, 512)
    try image("mask-01.png", 1024, 512)
    try image("extra.png", 768, 512)
    try fm.copyItem(at: sources.appendingPathComponent("main.png"), to: sources.appendingPathComponent("other.png"))
    let four = export("portrait", BatchRules(only4K: true, deduplicate: true))
    try expect(four.files == ["main.png"] && four.filteredCount == 4 && four.duplicateCount == 1, "纵向 4K 与实际内容去重")
    let auxiliary = export("auxiliary", BatchRules(excludeAuxiliary: true))
    try expect(Set(auxiliary.files) == Set(["extra.png", "main.png", "other.png"]), "辅助图过滤")
    let largest = export("largest", BatchRules(only4K: true, largestOnly: true, excludeAuxiliary: true))
    try expect(largest.files == ["main.png"] && largest.filteredCount == 5, "主图选择与稳定排序")
    try expect(export("unfiltered", BatchRules()).files.count == 6, "默认规则必须保留所有文件")

    func failure(_ kind: ExtractReport.Failure, _ reason: String = "") -> ExtractReport {
        ExtractReport(verdict: .failed(kind), entriesExtracted: 0, entriesSkipped: 0, warnings: [],
                      missingEntries: [], stderrTail: [reason], exitCode: 1, duration: 0, outputFileCount: 1)
    }
    try expect(BatchRetryPolicy.shouldRetry(failure(.crashed), retries: 0)
               && !BatchRetryPolicy.shouldRetry(failure(.crashed), retries: 1), "中断重试必须有上限")
    try expect(!BatchRetryPolicy.shouldRetry(failure(.invalidArguments), retries: 0)
               && !BatchRetryPolicy.shouldRetry(failure(.crashed, "Disk full"), retries: 0), "永久性失败不重试")

    let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
    let pkg = base.appendingPathComponent("test.pkg")
    try fm.copyItem(at: repo.appendingPathComponent("tools/testdata/test_scene.pkg"), to: pkg)
    let size = Int64(try pkg.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
    let engine = repo.appendingPathComponent("tools/bin/repkg")
    let settings = SettingsStore(defaults: defaults)
    settings.outputRoot = base.appendingPathComponent("extracted")
    try fm.createDirectory(at: settings.outputRoot, withIntermediateDirectories: true)
    let items = ["one", "two"].map {
        WallpaperItem(id: $0, folderURL: base, title: $0, type: "scene", previewURL: nil, pkgURL: pkg,
                      contentRating: "", tags: [], pkgSize: size, issue: nil)
    }
    @MainActor func queue() -> JobQueue {
        let log = LogSink(logDirectory: base.appendingPathComponent("logs"))
        let q = JobQueue(engineURL: engine, log: log, temporaryBase: base)
        q.configureRecovery(at: checkpoint)
        return q
    }
    @MainActor func waitIdle(_ q: JobQueue) async throws {
        for _ in 0..<400 {
            if q.activeCount == 0 { return }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        q.cancelAll()
        throw BatchTestFailure("队列超时")
    }
    // An enqueue is a user action, not a deduplication group. Observe completion
    // after per-item callbacks, even if the last item is cancelled before launch.
    let lifecycle = JobQueue(engineURL: nil, log: LogSink(logDirectory: base.appendingPathComponent("lifecycle")), temporaryBase: base)
    var settlements: [UUID] = []
    var finishes: [UUID] = []
    lifecycle.onFinished = { finishes.append($0.batchID) }
    lifecycle.onBatchFinished = { settlements.append($0) }
    lifecycle.pause()
    let cancelled = lifecycle.enqueue(items: items, settings: settings)
    let other = lifecycle.enqueue(items: [items[0]], settings: settings)[0]
    let firstBatch = cancelled[0].batchID
    try expect(cancelled.allSatisfy { $0.batchID == firstBatch } && firstBatch != other.batchID, "批次不可混淆")
    lifecycle.cancel(cancelled[0].id)
    try expect(settlements.isEmpty, "首个取消不能提前通知")
    lifecycle.cancel(cancelled[1].id)
    lifecycle.cancelAll()
    try expect(settlements == [firstBatch, other.batchID] && finishes.isEmpty, "取消和取消全部每批只结算一次")
    lifecycle.resume()
    let errors = lifecycle.enqueue(items: items, settings: settings)
    try await waitIdle(lifecycle)
    let failedBatch = errors[0].batchID
    try expect(settlements.last == failedBatch && finishes == [failedBatch, failedBatch] && lifecycle.retryableFailedCount == 2, "整批失败也要结算")
    lifecycle.engineURL = engine
    lifecycle.retryAllFailed()
    let retryBatch = errors[0].batchID
    try await waitIdle(lifecycle)
    try expect(retryBatch != failedBatch && errors.allSatisfy { $0.batchID == retryBatch && !$0.canRetry } &&
               settlements == [firstBatch, other.batchID, failedBatch, retryBatch], "批量重试使用一个新批次")
    let first = queue()
    first.pause()
    first.batchRules = BatchRules(deduplicate: true)
    first.sceneQuality = .quick
    first.concurrency = 2
    let jobs = first.enqueue(items: items, settings: settings, imageExportDestination: root, sceneImageContent: .parts)
    first.batchRules = BatchRules()
    first.sceneQuality = .high
    try expect(jobs.count == 2 && jobs.allSatisfy { $0.state == .queued && $0.temporaryOutput == nil }, "暂停时不能开工")
    first.onFinished = { [weak first] _ in first?.pause() }
    first.resume()
    try await waitIdle(first)
    first.flushRecovery()
    try expect(jobs[0].exportedImages?.files.count == 2 && jobs[1].state == .queued, "暂停后保留下一项")
    let restarted = queue()
    try expect(restarted.jobs.isEmpty && restarted.recoveryCount == 1, "启动时等待用户确认，已完成项不重放")
    var recoveredBatches: [UUID] = []
    restarted.onBatchFinished = { recoveredBatches.append($0) }
    restarted.restoreInterrupted()
    try await waitIdle(restarted)
    restarted.flushRecovery()
    guard let recovered = restarted.jobs.first else { throw BatchTestFailure(restarted.recoveryError ?? "未恢复任务") }
    try expect(recoveredBatches == [recovered.batchID], "恢复后每批只结算一次")
    try expect(recovered.item.id == "two" && recovered.sceneQuality == .quick && recovered.batchRules.deduplicate,
               "还原入队时的规则和画质")
    try expect(recovered.state == .succeeded && recovered.exportedImages?.duplicateCount == 2,
               "跨重启跨任务去重")
    try expect(!fm.fileExists(atPath: checkpoint.path), "完成后清空断点")
    // 正常退出必须等待“已有文件移至备份”与“新文件就位”之间的短提交区结束。
    let manager = CommitBarrierFileManager()
    let oneSource = base.appendingPathComponent("one-source")
    let commitFolder = root.appendingPathComponent("commit")
    try fm.createDirectory(at: oneSource, withIntermediateDirectories: true)
    try fm.createDirectory(at: commitFolder, withIntermediateDirectories: true)
    let target = commitFolder.appendingPathComponent("tiny.png")
    let replacement = oneSource.appendingPathComponent("tiny.png")
    try fm.copyItem(at: sources.appendingPathComponent("tiny.png"), to: replacement)
    try Data("original".utf8).write(to: target)
    let worker = Task.detached {
        ImageExporter.export(from: oneSource, to: root, folderName: "commit", xray: XRayLabelSummary(),
                             conflictPolicy: .overwrite, fileManager: manager)
    }
    let exposed = await withCheckedContinuation { continuation in
        DispatchQueue.global().async {
            continuation.resume(returning: manager.backupCreated.wait(timeout: .now() + 3) == .success)
        }
    }
    let quitting = queue()
    DispatchQueue.global().asyncAfter(deadline: .now() + 0.15) { manager.allowCommit.signal() }
    quitting.terminateAllChildren()
    let targetReadyAtExit = fm.contentsEqual(atPath: target.path, andPath: replacement.path)
    let completed = await worker.value
    try expect(exposed && targetReadyAtExit && completed.files == ["tiny.png"], "正常退出应等待覆盖提交或回滚")

    // 部分成功后，重试尚在排队时退出。重启只能再写入缺失的那一张。
    let retry = queue()
    let retryRoot = base.appendingPathComponent("retry")
    try fm.createDirectory(at: retryRoot, withIntermediateDirectories: true)
    settings.imageConflictPolicy = .keepBoth
    let pending = retry.enqueue(items: [items[0]], settings: settings, imageExportDestination: retryRoot,
                                sceneImageContent: .parts)[0]
    try await waitIdle(retry)
    guard var previous = pending.exportedImages, previous.files.count == 2 else {
        throw BatchTestFailure("无法准备部分完成重试")
    }
    let missing = previous.files.removeLast()
    try fm.removeItem(at: previous.directory.appendingPathComponent(missing))
    pending.exportedImages = previous
    pending.state = .partial(warningCount: 1)
    retry.pause()
    retry.retry(pending.id)
    retry.terminateAllChildren()
    let next = queue()
    next.restoreInterrupted()
    try await waitIdle(next)
    next.flushRecovery()
    let recoveredImages = next.jobs.first?.exportedImages
    try expect(recoveredImages?.files == [missing] && recoveredImages?.skippedFiles == previous.files,
               "排队重试恢复时不可重复写入已成功的图片")

    let empty = queue()
    empty.batchRules = BatchRules(only4K: true)
    let skipped = empty.enqueue(items: [items[0]], settings: settings, imageExportDestination: root, sceneImageContent: .parts)[0]
    try await waitIdle(empty)
    empty.flushRecovery()
    try expect(skipped.state == .succeeded && skipped.exportedImages?.filteredCount == 2 && skipped.resultDirectory == nil,
               "主动筛空不当成失败或创建新产物")
    empty.pause()
    empty.enqueue(items: items, settings: settings, imageExportDestination: root)
    empty.flushRecovery()
    try fm.removeItem(at: pkg)
    let unavailable = queue()
    unavailable.restoreInterrupted()
    try expect(unavailable.jobs.isEmpty && unavailable.recoveryCount == 2 && unavailable.recoveryError != nil,
               "离线包保留断点，不自动执行")
    unavailable.discardInterrupted()
    try expect(!fm.fileExists(atPath: checkpoint.path), "手动放弃断点")
    print("Batch tests passed")
}
