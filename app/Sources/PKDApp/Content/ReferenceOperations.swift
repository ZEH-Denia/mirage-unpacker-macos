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
        let result: String?
        let details: [String]
        let note: String?
        let hasResults: Bool
        let exportTitle: String?
    }

    let summary: String
    let isPaused: Bool
    let canPause: Bool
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
            canPause: model.queue.canPause,
            recoveryCount: model.queue.recoveryCount,
            recoveryError: model.queue.recoveryError,
            canRetryFailed: model.queue.retryableFailedCount > 0,
            canRemoveFinished: model.queue.jobs.contains { $0.state.isTerminal },
            jobs: model.queue.jobs.map { queueJob($0, model: model) }
        )
    }

    private static func queueJob(_ job: ExtractJob, model: AppModel) -> ReferenceQueueSnapshot.Job {
        let state: String
        switch job.state {
        case .queued: state = "queued"
        case .inspecting: state = "inspecting"
        case .running: state = "running"
        case .cancelling: state = "cancelling"
        case .succeeded: state = "succeeded"
        case .partial: state = "partial"
        case .failed: state = "failed"
        case .cancelled: state = "cancelled"
        }
        let hasResults = job.resultDirectory != nil
        let exportTitle = hasResults && job.imageExportDestination == nil && model.canExportSceneImages(for: job.item)
            ? model.settings.sceneImageContent.actionTitle : nil

        return ReferenceQueueSnapshot.Job(id: job.id.uuidString, title: job.item.title, size: job.item.sizeText,
                                          state: state, status: job.queueStatus, duration: job.startedAt == nil ? "" : job.durationText,
                                          isRunning: job.state.isRunning, canCancel: job.state.canCancel,
                                          canRetry: job.canRetry, isTerminal: job.state.isTerminal,
                                          fraction: job.state.isRunning ? job.progress.fraction : nil,
                                          phase: job.state.isRunning ? job.progress.phaseText : nil,
                                          result: job.resultSummary, details: job.exportDetails,
                                          note: job.queueNote, hasResults: hasResults, exportTitle: exportTitle)
    }

    private static func handleQueue(_ action: String, payload: [String: Any], model: AppModel) {
        switch action {
        case "operationQueuePause":
            if model.queue.isPaused { model.queue.resume() } else if model.queue.canPause { model.queue.pause() }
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
                if job.canRetry { model.queue.retry(job.id) }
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
        if legacyCount > 0 { summary += " · 旧记录需单独确认 \(legacyCount) 项" }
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
            + (item.canReviewLegacy ? " · 需单独确认" : "")
        let note = item.isTrashable || item.canReviewLegacy ? nil : "仅供查看，无法通过 PKD 清理。"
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
