import Foundation
import PKDKit

struct ReferenceOperationsSnapshot: Encodable, Equatable {
    let route: String
    let queue: ReferenceQueueSnapshot?
    let storage: ReferenceStorageSnapshot?
}

struct ReferenceQueueSnapshot: Encodable, Equatable {
    struct Job: Encodable, Equatable {
        let id: String
        let title: String
        let size: String
        let state: String
        let status: String
        let duration: String
        let isRunning: Bool
        let canCancel: Bool
        let canRetry: Bool
        let isTerminal: Bool
        let fraction: Double?
        let phase: String?
        let details: [String]
        let note: String?
        let hasResults: Bool
        let exportTitle: String?
    }

    let summary: String
    let isPaused: Bool
    let recoveryCount: Int
    let recoveryError: String?
    let canRetryFailed: Bool
    let canRemoveFinished: Bool
    let jobs: [Job]
}

struct ReferenceStorageSnapshot: Encodable, Equatable {
    struct Section: Encodable, Equatable {
        let id: String
        let title: String
        let size: String
        let items: [Item]
    }

    struct Item: Encodable, Equatable {
        let id: String
        let name: String
        let size: String
        let details: String
        let ownership: String
        let ownershipLabel: String
        let canClean: Bool
        let canReviewLegacy: Bool
        let selected: Bool
        let note: String?
    }

    struct Plan: Encodable, Equatable {
        struct Row: Encodable, Equatable {
            let id: String
            let path: String
            let details: String

            init(_ row: StorageCleanupSummary.Row) {
                id = row.id
                path = row.path
                details = row.meta
            }
        }

        let id: String
        let headline: String
        let safetyNote: String
        let isLegacyReview: Bool
        let accepted: [Row]
        let rejected: [Row]

        init(_ plan: CleanupPlan) {
            let summary = StorageCleanupSummary.make(plan: plan)
            id = plan.id.uuidString
            headline = summary.headline
            safetyNote = summary.safetyNote
            isLegacyReview = summary.isLegacyReview
            accepted = summary.rows.map(Row.init)
            rejected = summary.rejectedRows.map(Row.init)
        }
    }

    let summary: String
    let isScanning: Bool
    let canSelect: Bool
    let allSelected: Bool
    let canCleanSelection: Bool
    let warnings: [String]
    let sections: [Section]
    let plan: Plan?
    let result: String?
}

@MainActor
enum ReferenceOperations {
    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "MM-dd HH:mm"
        return formatter
    }()

    static func snapshot(_ model: AppModel) -> ReferenceOperationsSnapshot {
        switch model.nav {
        case .library:
            return ReferenceOperationsSnapshot(route: "library", queue: nil, storage: nil)
        case .queue:
            return ReferenceOperationsSnapshot(route: "queue", queue: queueSnapshot(model), storage: nil)
        case .storage:
            return ReferenceOperationsSnapshot(route: "storage", queue: nil, storage: storageSnapshot(model))
        }
    }

    static func handle(action: String, payload: [String: Any], model: AppModel) -> Bool {
        if action.hasPrefix("operationQueue") {
            guard model.nav == .queue else { return true }
            handleQueue(action, payload: payload, model: model)
            return true
        }
        if action.hasPrefix("operationStorage") {
            // Leaving this screen may close its confirmation. Only the exact visible plan can be cancelled.
            if action == "operationStorageCancelPlan" {
                if matchingPlan(payload, model: model) != nil { model.cancelStorageTrash() }
                return true
            }
            guard model.nav == .storage else { return true }
            handleStorage(action, payload: payload, model: model)
            return true
        }
        return false
    }

    private static func queueSnapshot(_ model: AppModel) -> ReferenceQueueSnapshot {
        let summary = QueueSummary(states: model.queue.jobs.map(\.state))
        return ReferenceQueueSnapshot(
            summary: summary.total == 0 ? "共 0 个任务" : "共 \(summary.total) 项 · \(summary.description)",
            isPaused: model.queue.isPaused,
            recoveryCount: model.queue.recoveryCount,
            recoveryError: model.queue.recoveryError,
            canRetryFailed: model.queue.failedCount > 0,
            canRemoveFinished: model.queue.jobs.contains { $0.state.isTerminal },
            jobs: model.queue.jobs.map { queueJob($0, model: model) }
        )
    }

    private static func queueJob(_ job: ExtractJob, model: AppModel) -> ReferenceQueueSnapshot.Job {
        let state: String
        let status: String
        let note: String?
        switch job.state {
        case .queued: (state, status, note) = ("queued", job.state.label, nil)
        case .inspecting: (state, status, note) = ("inspecting", "准备中", nil)
        case .running: (state, status, note) = ("running", job.imageExportDestination == nil ? "解包中" : "导出中", nil)
        case .cancelling: (state, status, note) = ("cancelling", job.state.label, nil)
        case .succeeded:
            (state, status, note) = ("succeeded", job.outputSummary ?? job.state.label, job.outputSummary != nil ? nil : job.warnings.first)
        case .partial:
            let explanation = job.staticImageNote
            let missing = job.warnings.first { $0.contains("未生成整图") }
            (state, status, note) = ("partial", explanation == nil ? "部分完成" : "已合成静态图",
                                     missing ?? explanation ?? (job.resultDirectory == nil ? "部分内容未能保存。" : "部分内容未能保存，可以查看已保存的结果。"))
        case .failed:
            (state, status, note) = ("failed", "失败", job.imageExportDestination == nil ? "解包失败，可以重试。" : "无法导出图片，可以重试。")
        case .cancelled: (state, status, note) = ("cancelled", job.state.label, nil)
        }

        var details: [String] = []
        if !job.state.isRunning, let report = job.report {
            if job.imageExportDestination == nil {
                details.append("\(report.outputFileCount) 个文件")
            } else {
                let count = job.exportedImages.map { $0.files.count + $0.skippedFiles.count } ?? 0
                details.append("\(count) 张可用图片")
            }
            if report.entriesSkipped > 0 { details.append("跳过 \(report.entriesSkipped)") }
            if !report.missingEntries.isEmpty { details.append("缺失 \(report.missingEntries.count)") }
        }
        details += job.exportDetails
        if !job.xray.isEmpty { details.append("已分离 X-Ray 图片") }
        if let result = job.exportedImages, !result.isEmpty {
            details.append("新增 \(result.files.count) 张 · 跳过 \(result.skippedFiles.count) 张")
        }
        let hasResults = job.resultDirectory != nil
        let exportTitle = hasResults && job.imageExportDestination == nil && model.canExportSceneImages(for: job.item)
            ? model.settings.sceneImageContent.actionTitle : nil

        return ReferenceQueueSnapshot.Job(id: job.id.uuidString, title: job.item.title, size: job.item.sizeText,
                                          state: state, status: status, duration: job.durationText,
                                          isRunning: job.state.isRunning, canCancel: job.state.canCancel,
                                          canRetry: job.state.canRetry, isTerminal: job.state.isTerminal,
                                          fraction: job.state.isRunning ? job.progress.fraction : nil,
                                          phase: job.state.isRunning ? job.progress.phaseText : nil, details: details,
                                          note: note, hasResults: hasResults, exportTitle: exportTitle)
    }

    private static func handleQueue(_ action: String, payload: [String: Any], model: AppModel) {
        switch action {
        case "operationQueuePause":
            if model.queue.isPaused { model.queue.resume() } else { model.queue.pause() }
        case "operationQueueRestore":
            model.queue.restoreInterrupted()
        case "operationQueueDiscard":
            model.queue.discardInterrupted()
        case "operationQueueRetryFailed":
            model.queue.retryAllFailed()
        case "operationQueueClearFinished":
            model.queue.removeFinished()
        default:
            guard let token = payload["id"] as? String, let id = UUID(uuidString: token),
                  let job = model.queue.jobs.first(where: { $0.id == id }) else { return }
            switch action {
            case "operationQueueCancel" where job.state.canCancel:
                model.queue.cancel(job.id)
            case "operationQueueRetry":
                if job.state.canRetry { model.queue.retry(job.id) }
            case "operationQueuePictures":
                if let directory = job.resultDirectory {
                    model.exportGallery = ExportGalleryRequest(title: job.item.title, directory: directory)
                }
            case "operationQueueReveal":
                if let directory = job.resultDirectory { model.revealInFinder(directory) }
            case "operationQueueExport":
                if job.resultDirectory != nil, job.imageExportDestination == nil, model.canExportSceneImages(for: job.item) {
                    model.requestExtraction(for: [job.item])
                }
            default:
                break
            }
        }
    }

    private static func storageSnapshot(_ model: AppModel) -> ReferenceStorageSnapshot {
        var summary = StorageCleanupSummary.headerLine(items: model.storageItems, selection: model.storageSelection)
        let legacyCount = model.storageLegacyReviewItems.count
        if legacyCount > 0 { summary += " · 旧产物可逐项检查 \(legacyCount) 项" }
        let sections: [ReferenceStorageSnapshot.Section] = StorageItem.Kind.allCases.compactMap { kind in
            let items = model.storageItems(of: kind)
            guard !items.isEmpty else { return nil }
            let size = ByteCountFormatter.string(fromByteCount: items.reduce(0) { $0 + $1.sizeBytes }, countStyle: .file)
            return ReferenceStorageSnapshot.Section(id: kind.rawValue, title: kind.sectionTitle, size: size,
                                                    items: items.map { storageItem($0, selection: model.storageSelection) })
        }
        return ReferenceStorageSnapshot(
            summary: summary,
            isScanning: model.isScanningStorage,
            canSelect: !model.storageTrashableItems.isEmpty,
            allSelected: StorageCleanupSummary.allTrashableSelected(model.storageSelection, items: model.storageItems),
            canCleanSelection: !model.selectedStorageItems.isEmpty,
            warnings: model.storageRootWarnings,
            sections: sections,
            plan: model.pendingStoragePlan.map(ReferenceStorageSnapshot.Plan.init),
            result: model.storageResultMessage
        )
    }

    private static func storageItem(_ item: StorageItem, selection: Set<String>) -> ReferenceStorageSnapshot.Item {
        let details = "\(item.fileCount) 个文件"
            + (item.modified.map { " · " + dateFormatter.string(from: $0) } ?? "")
            + (item.isTrashable ? "" : " · 只读")
        let note = item.note == nil || item.isTrashable ? nil
            : item.canReviewLegacy ? "请确认文件夹内容后再清理。" : "该文件夹无法通过 PKD 清理。"
        return ReferenceStorageSnapshot.Item(id: item.id, name: item.displayName, size: item.sizeText, details: details,
                                            ownership: item.ownership.rawValue, ownershipLabel: item.ownership.label,
                                            canClean: item.isTrashable, canReviewLegacy: item.canReviewLegacy,
                                            selected: item.isTrashable && selection.contains(item.id), note: note)
    }

    private static func matchingPlan(_ payload: [String: Any], model: AppModel) -> CleanupPlan? {
        guard let token = payload["plan"] as? String, let id = UUID(uuidString: token),
              let current = model.pendingStoragePlan, current.id == id else { return nil }
        return current
    }

    private static func handleStorage(_ action: String, payload: [String: Any], model: AppModel) {
        let itemID = payload["id"] as? String
        switch action {
        case "operationStorageRefresh":
            if model.pendingStoragePlan == nil, !model.isScanningStorage { model.refreshStorage() }
        case "operationStorageToggleAll":
            guard model.pendingStoragePlan == nil else { return }
            if StorageCleanupSummary.allTrashableSelected(model.storageSelection, items: model.storageItems) {
                model.storageSelection = []
            } else {
                model.selectAllStorage(nil)
            }
        case "operationStorageSelect":
            guard model.pendingStoragePlan == nil, let itemID,
                  model.storageItems.contains(where: { $0.id == itemID && $0.isTrashable }),
                  let selected = payload["selected"] as? Bool else { return }
            if selected { model.storageSelection.insert(itemID) }
            else { model.storageSelection.remove(itemID) }
        case "operationStorageReviewSelection":
            if model.pendingStoragePlan == nil { model.requestTrashSelection() }
        case "operationStorageReviewLegacy":
            if model.pendingStoragePlan == nil, let itemID { model.requestLegacyCleanup(itemID) }
        case "operationStorageReviewItem":
            guard model.pendingStoragePlan == nil, let itemID,
                  model.storageItems.contains(where: { $0.id == itemID && $0.isTrashable }) else { return }
            model.storageSelection = [itemID]
            model.requestTrashSelection()
        case "operationStorageReveal":
            if let item = model.storageItems.first(where: { $0.id == itemID }) { model.revealInFinder(item.url) }
        case "operationStorageRevealPlanItem":
            if let item = matchingPlan(payload, model: model)?.items.first(where: { $0.id == itemID }) {
                model.revealInFinder(item.url)
            }
        case "operationStorageConfirmPlan":
            if let plan = matchingPlan(payload, model: model), !plan.isEmpty { model.performTrashSelection() }
        case "operationStorageDismissResult":
            model.storageResultMessage = nil
        default:
            break
        }
    }
}
