import Foundation
import Combine
import AppKit
import SwiftUI
import PKDKit
import UniformTypeIdentifiers

@MainActor
final class AppModel: ObservableObject {
    /// 检查器的两个页面：详情与日志共用一个右栏
    enum InspectorTab: String, Hashable {
        case detail, logs
        var title: String { self == .detail ? "详情" : "日志" }
    }

    enum EngineStatus: Equatable {
        case unknown
        case ok(String)
        case missing([String])
        case broken(String)
    }

    enum LibraryFilter: String, CaseIterable, Identifiable {
        case all
        case favorites
        case recent
        case local

        var id: String { rawValue }

        var label: String {
            switch self {
            case .all: return "全部壁纸"
            case .favorites: return "收藏"
            case .recent: return "最近使用"
            case .local: return "本地壁纸"
            }
        }
    }

    enum ExportFilter: String, CaseIterable, Identifiable {
        case any, pending, exported
        var id: String { rawValue }
        var title: String {
            switch self {
            case .any: return "全部状态"
            case .pending: return "未导出"
            case .exported: return "已导出"
            }
        }
    }

    struct ConfirmRequest: Identifiable {
        let id = UUID()
        let items: [WallpaperItem]
        let sceneImageContent: SceneImageContent
        var actionTitle: String {
            items.count > 1 ? "导出 \(items.count) 张壁纸" : sceneImageContent.title
        }
        let diskChecks: [DiskSpace.Check]
    }

    enum FirstRunStep {
        case fileAccess, setup, ready
    }

    @Published private(set) var firstRunStep: FirstRunStep
    @Published var firstRunChoices: SettingsStore.FirstRunChoices
    var isReady: Bool { firstRunStep == .ready }

    // MARK: - 状态

    @Published var items: [WallpaperItem] = [] {
        didSet {
            filteredItemsCache = nil
            sortedLibraryItemsCache = nil
            libraryItemPositions = nil
            subtitleCache.removeAll(keepingCapacity: true)
        }
    }
    @Published var selection: Set<String> = [] {
        didSet { visibleSelectionCache = nil }
    }
    @Published var searchFocusRequest: UInt64 = 0
    @Published var searchText: String = "" {
        didSet {
            if oldValue != searchText { filteredItemsCache = nil }
        }
    }
    /// 当前导航位置。筛选档位本身就是导航的一档，不再与页签分离。
    @Published var nav: NavItem = .library(.all) {
        didSet {
            guard nav != oldValue else { return }
            closePreview()
            isDetailSheetPresented = false
            filteredItemsCache = nil
            // 离开素材库时清掉多选：否则工具栏的「解包所选」会在队列页仍然亮着
            if !nav.isLibrary {
                selection = []
                isMultiSelecting = false
            }
        }
    }
    /// 检查器当前页
    @Published var inspectorTab: InspectorTab = .detail
    /// ⇧ 区间选择的锚点
    @Published var selectionAnchor: String?
    @Published var isMultiSelecting = false
    /// 窄窗放不下检查器时，用这个弹详情
    @Published var isDetailSheetPresented = false
    /// The gallery and inspector only use small summaries. Bound the recent raw
    /// indexes independently of the number of packages in the library.
    private struct PackageSummary: Sendable {
        let hasXRay: Bool
        let assessment: ExportAssessment
        init(_ info: PkgInfo) {
            hasXRay = info.entries.contains { $0.path.lowercased().contains("xray") }
            assessment = ExportAssessment(info: info)
        }
    }
    private var packageSummaries: [String: PackageSummary] = [:]
    private(set) var infoCache: [String: PkgInfo] = [:]
    private var recentInfoKeys: [String] = []
    private var retainedEntryCount = 0
    @Published var engineStatus: EngineStatus = .unknown
    @Published var isScanning = false
    @Published private(set) var thumbnailRevision: UInt64 = 0
    private var scanRevision: UInt64 = 0
    private struct ScanResult: Sendable {
        let sections: [LibraryCatalog.Section]
        let items: [WallpaperItem]
        let sourceIDs: [String: String]
        let sorted: [WallpaperItem]
        let locale: Locale
    }
    private var scanTask: Task<ScanResult, Never>?
    private var displayedRoots: [URL] = []
    @Published private(set) var librarySections: [LibraryCatalog.Section] = []
    @Published private(set) var additionalLibraries: [URL] = []
    @Published private(set) var libraryFocus: String?
    @Published var studioPanel: StudioPanel?
    @Published private(set) var previewItem: WallpaperItem?
    private var previewOrder: [String] = []
    private var previewIndex = 0
    var importedCount: Int { importedItems.count }
    @Published var libraryError: String?
    @Published var preferencesError: String?
    private var needsSourceBackup = false
    private var needsRulesBackup = false
    @Published var batch = ExportPreferences()
    private var sourcesFile: URL { supportBase.appendingPathComponent("libraries.json") }
    private var preferencesFile: URL { supportBase.appendingPathComponent("export-preferences.json") }
    private var sourceIDs: [String: String] = [:]
    private var duplicateIDs: Set<String>?
    private var batchResults: [UUID: [URL]] = [:]
    @Published private(set) var exportFeedback: String?
    private var clearFeedback: Task<Void, Never>?

    private func reportBatch(_ id: UUID) {
        let jobs = queue.jobs.filter { $0.batchID == id }
        guard !jobs.isEmpty else { return }
        let completed = jobs.filter { $0.state == .succeeded && $0.exportedImages?.isEmpty == false }.count
        let attention = jobs.filter { $0.state.canRetry }.count
        if attention > 0 {
            exportFeedback = "\(attention) 项需处理，请查看导出队列"
        } else if jobs.contains(where: { $0.state == .cancelled }) {
            exportFeedback = completed == 0 ? "导出已取消" : "已导出 \(completed) 张，其余已取消"
        } else if completed == 0 {
            exportFeedback = "未新增图片，请查看导出队列"
        } else {
            exportFeedback = "已导出 \(completed) 张壁纸"
        }
        clearFeedback?.cancel()
        clearFeedback = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            if !Task.isCancelled { self?.exportFeedback = nil }
        }
    }
    var revealBatch: ([URL]) -> Void = { NSWorkspace.shared.activateFileViewerSelecting($0) }
    weak var libraryWindow: NSWindow?
    /// 侧栏可见性（@State 在本工具链不可用，状态一律放这里）
    @Published var columnVisibility: NavigationSplitViewVisibility = .all
    /// 日志检查器是否展开
    @Published var isInspectorPresented: Bool = false
    @Published var pendingConfirm: ConfirmRequest?
    @Published var alertMessage: String?
    @Published var exportGallery: ExportGalleryRequest?
    @Published var isImporting = false
    @Published var isDropTargeted = false
    private var importedItems: [WallpaperItem] = []
    private(set) lazy var collections = LibraryCollections(fileURL: historyBase.appendingPathComponent("collections.json"), legacyLibraryRoot: DevelopmentEnvironment.root == nil ? settings.libraryRoot : nil)

    // MARK: 素材库查询

    /// 排序偏好写进 defaults，下次启动沿用
    @Published var sort: LibrarySort = AppModel.loadSort() {
        didSet {
            guard sort != oldValue else { return }
            UserDefaults.standard.set(sort.rawValue, forKey: Self.sortKey)
            filteredItemsCache = nil
            sortedLibraryItemsCache = nil
        }
    }

    @Published var exportFilter: ExportFilter = .any {
        didSet { filteredItemsCache = nil }
    }

    @Published var onlyXRay = false {
        didSet { filteredItemsCache = nil }
    }

    /// 卡片、详情和筛选共用预读结果。
    @Published private(set) var xrayStatus: [String: XRayStatus] = [:]

    private static let sortKey = "pkd.library.sort"

    private static func loadSort() -> LibrarySort {
        LibrarySort(rawValue: UserDefaults.standard.string(forKey: sortKey) ?? "") ?? .titleAsc
    }

    // 存储清理
    @Published var storageItems: [StorageItem] = []
    @Published var storageSelection: Set<String> = []
    @Published var isScanningStorage = false
    /// 输出根范围告警（例如根被设成家目录 / 图片目录时给出）
    @Published var storageRootWarnings: [String] = []
    /// 确认面板对应的清理计划；非空时界面必须显示完整路径清单
    @Published var pendingStoragePlan: CleanupPlan?
    @Published var storageResultMessage: String?

    let settings: SettingsStore
    private let supportBase: URL
    private var historyBase: URL {
        DevelopmentEnvironment.root?.appendingPathComponent("History") ?? supportBase
    }
    private(set) lazy var history = HistoryStore(fileURL: historyBase.appendingPathComponent("history.json"), legacyLibraryRoot: DevelopmentEnvironment.root == nil ? settings.libraryRoot : nil)
    private(set) lazy var log = LogSink(logDirectory: DevelopmentEnvironment.root?.appendingPathComponent("Logs"))
    private(set) lazy var queue = JobQueue(engineURL: nil, log: log)
    /// 产物归属记录（应用私有，0600，不进入 Git）
    private(set) lazy var ownershipStore = OutputOwnershipStore(
        fileURL: supportBase.appendingPathComponent(OutputOwnershipStore.defaultFileName)
    )
    /// 清理审计日志（只含目录路径/大小/结果，不含任何图片内容）
    private(set) lazy var cleanupAudit = CleanupAuditLog(
        fileURL: supportBase.appendingPathComponent("CleanupAudit/cleanup-audit.jsonl")
    )
    /// 本次导出目标目录的「导出前是否已存在」快照：只有导出前不存在的目录才登记为 owned，
    /// 已存在的目录只登记 legacy 身份绑定（避免把用户预存目录接管为可清理产物）。
    private var pendingExportTargets: [UUID: (url: URL, eligibility: ExportEligibility)] = [:]
    /// 日志检查器的控制器放在这里，菜单栏「清空日志」才能拿到它
    let logController = LogController()

    private var filteredItemsCache: [WallpaperItem]? {
        didSet {
            visiblePositions = nil
            visibleSelectionCache = nil
        }
    }
    private var visiblePositions: [String: Int]?
    private var visibleSelectionCache: (visible: [WallpaperItem], exportable: [WallpaperItem])?
    private var subtitleCache: [String: String] = [:]
    private var sortedLibraryItemsCache: (locale: Locale, items: [WallpaperItem])?
    private var libraryItemPositions: [String: Int]?
    let packageInfoCache = PackageInfoCache(directory: DevelopmentEnvironment.root?.appendingPathComponent("Cache"))

    // MARK: - 窗口布局

    enum WindowLayout: String {
        case wide, medium, narrow
    }

    /// 由窗口宽度推导的布局档位，驱动工具栏降级与页面自适应
    @Published private(set) var layout: WindowLayout = .wide

    /// 窗口窄到放不下右侧检查器：此时详情改用弹出面板
    @Published private(set) var compactDetailMode = false

    /// 自动折叠前的用户意图，用于放大后恢复
    private var savedInspectorIntent = false
    private var autoCollapsedInspector = false
    private var savedColumnVisibility: NavigationSplitViewVisibility = .all
    private var autoCollapsedSidebar = false

    /// 供 AppDelegate 在退出时取用
    static weak var current: AppModel?

    private var cancellables: Set<AnyCancellable> = []
    private var prefetchTask: Task<Void, Never>?
    private var prefetchIDs: [String] = []
    private var infoLoadTasks: [String: Task<Void, Never>] = [:]

    init(defaults: UserDefaults = .standard) {
        let developmentRoot = DevelopmentEnvironment.root
        let testsFirstRun = DevelopmentEnvironment.testsFirstRun
        let settings: SettingsStore
        if let root = developmentRoot, testsFirstRun {
            guard let defaults = UserDefaults(suiteName: "pkd.development.first-run.\(root.lastPathComponent)") else {
                preconditionFailure("首次引导测试需要隔离的设置")
            }
            settings = SettingsStore(defaults: defaults)
        } else {
            settings = SettingsStore(defaults: defaults)
        }
        self.settings = settings
        let supportBase = developmentRoot ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/PKD", isDirectory: true)
        self.supportBase = supportBase
        let needsGuide: Bool
        if testsFirstRun {
            needsGuide = !settings.hasCompletedFirstRun
        } else if developmentRoot != nil {
            needsGuide = false
        } else {
            let hasUseHistory = ["history.json", "collections.json"].contains {
                FileManager.default.fileExists(atPath: supportBase.appendingPathComponent($0).path)
            }
            needsGuide = settings.needsFirstRunGuide(hasUseHistory: hasUseHistory)
        }
        firstRunStep = needsGuide ? .fileAccess : .ready

        if let root = developmentRoot, !testsFirstRun || needsGuide {
            settings.libraryRoot = root.appendingPathComponent("Library")
            settings.outputRoot = root.appendingPathComponent("Extracted")
            settings.imageExportRoot = root.appendingPathComponent("Images")
            settings.openFinderWhenDone = false
        }
        firstRunChoices = SettingsStore.FirstRunChoices(settings: settings)
        AppModel.current = self
        if isReady { startApplication() }
    }

    func agreeToFileAccess() {
        guard firstRunStep == .fileAccess else { return }
        firstRunStep = .setup
    }

    func returnToFileAccess() {
        guard firstRunStep == .setup else { return }
        firstRunStep = .fileAccess
    }

    func completeFirstRun() {
        guard firstRunStep == .setup else { return }
        settings.completeFirstRun(with: firstRunChoices)
        firstRunStep = .ready
        startApplication()
    }

    private func startApplication() {
        // Only lifecycle wiring: remove abandoned PKD-temp directories from a
        // previous crashed/KILLed instance. Unknown/recent/active dirs are kept.
        #if PKD_OFFSCREEN_TEST
        queue.temporaryBase = FileManager.default.homeDirectoryForCurrentUser
        #endif
        queue.cleanupAbandonedTemporaryOutputs()
        do {
            additionalLibraries = try LibraryCatalog.load(from: sourcesFile)
        } catch {
            needsSourceBackup = true
            libraryError = "附加素材库列表无法读取。重新添加时会保留原配置的副本。"
        }
        do { batch = try ExportPreferences.load(from: preferencesFile) }
        catch {
            needsRulesBackup = true
            preferencesError = "未能读取合成画质，已使用默认设置。保存时会保留原配置副本。"
        }
        // Imported filter preferences must never silently remove a requested image.
        queue.batchRules = BatchRules()
        queue.sceneQuality = batch.quality
        queue.cleanStaticLayers = batch.cleanStaticLayers
        queue.configureRecovery(at: supportBase.appendingPathComponent("interrupted-jobs.json"))
        if queue.recoveryCount > 0 || queue.recoveryError != nil { nav = .queue }

        queue.concurrency = max(1, settings.maxConcurrentJobs)
        queue.onStarted = { [weak self] job in
            self?.rememberExportTarget(for: job)
        }
        queue.onFinished = { [weak self] job in
            self?.handleFinished(job)
        }
        queue.onBatchFinished = { [weak self] id in
            guard let self else { return }
            self.reportBatch(id)
            guard let results = self.batchResults.removeValue(forKey: id),
                  self.settings.openFinderWhenDone, !results.isEmpty else { return }
            self.revealBatch(results)
        }

        collections.objectWillChange.sink { [weak self] _ in
            guard let self else { return }
            self.objectWillChange.send()
            if self.filter == .favorites || self.filter == .recent {
                self.filteredItemsCache = nil
            }
        }.store(in: &cancellables)

        // 把嵌套对象的变更转发给本对象，视图只需观察 AppModel
        history.objectWillChange
            .sink { [weak self] _ in
                guard let self else { return }
                self.objectWillChange.send()
                if self.exportFilter != .any {
                    self.filteredItemsCache = nil
                }
            }
            .store(in: &cancellables)

        for publisher in [settings.objectWillChange.eraseToAnyPublisher(),
                          queue.objectWillChange.eraseToAnyPublisher(),
                          logController.objectWillChange.eraseToAnyPublisher()] {
            publisher
                .sink { [weak self] _ in
                    self?.objectWillChange.send()
                }
                .store(in: &cancellables)
        }

        observeMemoryBudget()
        bootstrapEngine()
        refresh()
        if !DevelopmentEnvironment.isDevelopment { runSmokeExtractionIfRequested() }
        runDevelopmentScenarioIfRequested()

        // 冒烟钩子：pkd.debug.tab=storage/queue/extracted/... 时直接落到对应导航
        let debugDefaults = UserDefaults.standard
        let debugTab = ProcessInfo.processInfo.environment["PKD_SMOKE_TAB"]
            ?? debugDefaults.string(forKey: "pkd.debug.tab")
        switch debugTab {
        case "storage":
            nav = .storage
            refreshStorage()
        case "queue":
            nav = .queue
        case "extracted":
            exportFilter = .exported
        case "notExtracted":
            exportFilter = .pending
        default:
            break
        }
        // 冒烟钩子：pkd.debug.fakeLogs=1 时灌入 300 行日志，用于检查滚动条外观
        if debugDefaults.bool(forKey: "pkd.debug.fakeLogs") {
            for index in 0..<300 {
                log.append(jobID: nil, text: "测试日志行 \(index) — Lorem ipsum dolor sit amet, consectetur adipiscing elit.", kind: .stdout)
            }
        }

        // 冒烟钩子：pkd.debug.stress=1 时每 0.8s 轮换导航，用于验证切换是否卡顿
        if debugDefaults.bool(forKey: "pkd.debug.stress") {
            Task { [weak self] in
                var index = 0
                let destinations: [NavItem] = [.library(.all), .library(.favorites), .queue, .storage]
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 800_000_000)
                    guard let self else { return }
                    self.nav = destinations[index % destinations.count]
                    index += 1
                }
            }
        }

        // 冒烟钩子：pkd.debug.sheet=1 时选中首项并弹出详情面板（窄窗兜底验证）
        if debugDefaults.bool(forKey: "pkd.debug.sheet") {
            Task { [weak self] in
                for _ in 0..<30 {
                    try? await Task.sleep(nanoseconds: 500_000_000)
                    guard let self else { return }
                    if let item = self.items.first(where: { $0.isExtractable }) {
                        self.selection = [item.id]
                        self.isDetailSheetPresented = true
                        return
                    }
                }
            }
        }

        // 冒烟钩子：pkd.debug.inspectorTab=logs 时检查器直接停在日志页
        if debugDefaults.string(forKey: "pkd.debug.inspectorTab") == "logs" {
            inspectorTab = .logs
        }

        // 冒烟钩子：PKD_SMOKE_INSPECTOR=1 展开日志检查器；PKD_SMOKE_SELECT=1 选中首项
        if ProcessInfo.processInfo.environment["PKD_SMOKE_INSPECTOR"] != nil
            || debugDefaults.bool(forKey: "pkd.debug.inspector") {
            isInspectorPresented = true
        }
        if ProcessInfo.processInfo.environment["PKD_SMOKE_SELECT"] != nil
            || debugDefaults.bool(forKey: "pkd.debug.select") {
            Task { [weak self] in
                // 素材库是异步扫描的，固定延时可能早于 items 就绪；
                // 轮询等待，最多 15 秒，供截图回归稳定选中首项。
                for _ in 0..<30 {
                    try? await Task.sleep(nanoseconds: 500_000_000)
                    guard let self else { return }
                    if let item = self.items.first(where: { $0.isExtractable }) {
                        self.selection = [item.id]
                        return
                    }
                }
            }
        }
    }

    /// 冒烟测试钩子：`PKD_SMOKE_PKG=<pkg 绝对路径>` 启动时自动解包该包。
    /// 仅用于无 UI 自动化权限时的端到端验证，不影响正常使用。
    ///
    /// 数据安全：仅导出图片模式必须提供隔离的图片目录
    /// （`PKD_SMOKE_IMAGE_ROOT` 或 `PKD_DEVELOPMENT_ROOT`），否则拒绝执行，
    /// 避免自动化把测试产物写进正式用户的默认图片目录。
    private func runSmokeExtractionIfRequested() {
        let environment = ProcessInfo.processInfo.environment
        guard let path = environment[TestEnvironmentIsolation.pkgKey], !path.isEmpty else {
            return
        }

        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard let self else { return }

            let originalImageRoot = self.settings.imageExportRoot
            defer {
                self.settings.imageExportRoot = originalImageRoot
            }

            let decision = TestEnvironmentIsolation.decision(
                exportImagesOnly: true,
                environment: environment,
                developmentRoot: DevelopmentEnvironment.root,
                configuredImageRoot: originalImageRoot
            )
            switch decision {
            case .refused(let reason):
                let message = "冒烟导出已拒绝：\(reason)"
                self.log.append(jobID: nil, text: message, kind: .warning)
                self.alertMessage = message
                return
            case .allowed(let isolatedImageRoot):
                if let isolatedImageRoot {
                    self.settings.imageExportRoot = isolatedImageRoot
                }
            }

            guard let item = self.items.first(where: { $0.pkgURL?.path == path }) else {
                self.alertMessage = "冒烟测试：素材库中未找到 \(path)"
                return
            }

            self.settings.confirmBeforeStart = false
            self.selection = [item.id]
            self.performExtraction([item])
        }
    }

    /// 可重复的占位场景验收入口，不接受用户素材路径。
    private func runDevelopmentScenarioIfRequested() {
        if runLibraryDevelopmentScenarioIfRequested() { return }
        guard let root = DevelopmentEnvironment.root,
              ProcessInfo.processInfo.environment["PKD_DEVELOPMENT_SCENARIO"] == "layers" else { return }
        Task {
            for _ in 0..<300 {
                if !isScanning && queue.engineURL != nil { break }
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            guard let item = items.first(where: { $0.id == "800011" }) else { return }
            settings.imageConflictPolicy = .overwrite
            performExtraction([item])
            for _ in 0..<600 {
                if queue.activeCount == 0 { break }
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            guard let job = queue.jobs.last, let result = job.exportedImages else { return }
            exportGallery = ExportGalleryRequest(title: item.title, directory: result.directory)
            let hasPreview = (try? ExportedImage.scan(directory: result.directory))?.contains(where: \.isScenePreview) == true
            let report: [String: Any] = ["state": job.state.label, "files": result.files, "skipped": result.skippedFiles,
                                       "hasPreview": hasPreview]
            if let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]) {
                try? data.write(to: root.appendingPathComponent("layers-validation.json"), options: .atomic)
            }
        }
    }

    // MARK: - 派生数据

    /// 兼容旧调用点的读写入口：筛选就是 `.library(filter)` 这一档导航
    var filter: LibraryFilter {
        get {
            if case .library(let filter) = nav { return filter }
            return .all
        }
        set { nav = .library(newValue) }
    }

    var filteredItems: [WallpaperItem] {
        if let cached = filteredItemsCache { return cached }

        let filter = self.filter
        let searchText = self.searchText
        // Plain workshop numbers and CJK keywords have no case variants. Restrict
        // literal matching to ordinary text; use the locale-aware path for other scripts,
        // accents, width variants, composed emoji and all alphabetic queries.
        let literalQuery = !searchText.isEmpty && searchText.unicodeScalars.allSatisfy {
            $0.value == 32 || (48...57).contains($0.value) || (0x4E00...0x9FFF).contains($0.value)
        }
        func containsQuery(_ value: String) -> Bool {
            if literalQuery, value.unicodeScalars.allSatisfy({
                ($0.value >= 32 && $0.value < 127) || (0x4E00...0x9FFF).contains($0.value)
            }) { return value.range(of: searchText, options: .literal) != nil }
            return value.localizedCaseInsensitiveContains(searchText)
        }
        let onlyXRay = self.onlyXRay
        let exportFilter = self.exportFilter
        let exportedEntries = exportFilter == .any ? nil : history.entries
        let favorites = filter == .favorites ? collections.favoriteIDs : nil
        let visits = filter == .recent ? collections.visits : nil
        var candidates = filter == .recent ? items : sortedLibraryItems
        if let focus = libraryFocus { candidates = candidates.filter { sourceIDs[$0.id] == focus } }
        if let duplicateIDs { candidates = candidates.filter { duplicateIDs.contains($0.id) } }
        if filter == .all, exportFilter == .any, !onlyXRay, searchText.isEmpty {
            filteredItemsCache = candidates
            return candidates
        }

        let result = candidates.filter { item in
            if onlyXRay, !XRayFilter.hasXRay.matches(xrayState(for: item.id)) { return false }
            if !searchText.isEmpty {
                let matches = containsQuery(item.title)
                    || (literalQuery ? item.workshopID.range(of: searchText, options: .literal) != nil
                                     : item.workshopID.contains(searchText))
                    || (item.id.hasPrefix("local-") && containsQuery(item.folderURL.lastPathComponent))
                if !matches { return false }
            }
            if exportFilter != .any {
                let exported = exportedEntries?[item.id] != nil
                if exported != (exportFilter == .exported) { return false }
            }
            switch filter {
            case .all: return true
            case .favorites: return favorites?.contains(item.id) == true
            case .recent: return visits?[item.id] != nil
            case .local: return item.id.hasPrefix("local-")
            }
        }

        let sorted: [WallpaperItem]
        if let visits {
            sorted = result.sorted {
                let lhs = visits[$0.id] ?? .distantPast, rhs = visits[$1.id] ?? .distantPast
                return lhs == rhs ? $0.id < $1.id : lhs > rhs
            }
        } else {
            sorted = result
        }
        filteredItemsCache = sorted
        return sorted
    }

    private var sortedLibraryItems: [WallpaperItem] {
        let locale = Locale.current
        if let cached = sortedLibraryItemsCache, cached.locale == locale { return cached.items }
        let sorted = sort.apply(to: items)
        sortedLibraryItemsCache = (locale, sorted)
        return sorted
    }

    /// 某个素材的 X-Ray 状态，未记录即「尚未读取」
    func xrayState(for id: String) -> XRayStatus {
        xrayStatus[id] ?? .unknown
    }

    func libraryItem(withID id: String) -> WallpaperItem? {
        if libraryItemPositions == nil {
            libraryItemPositions = Dictionary(
                items.enumerated().lazy.map { ($0.element.id, $0.offset) },
                uniquingKeysWith: { first, _ in first }
            )
        }
        return libraryItemPositions?[id].map { items[$0] }
    }

    // Share a single index across grid key events, range selection and the inspector.
    // A filter or order change invalidates it, queue progress and hover do not.
    func visibleIndex(of id: String) -> Int? {
        if visiblePositions == nil {
            visiblePositions = Dictionary(filteredItems.enumerated().lazy.map { ($0.element.id, $0.offset) },
                                          uniquingKeysWith: { first, _ in first })
        }
        return visiblePositions?[id]
    }

    private var visibleSelection: (visible: [WallpaperItem], exportable: [WallpaperItem]) {
        guard nav.isLibrary, !selection.isEmpty else { return ([], []) }
        if let cache = visibleSelectionCache { return cache }
        let rows = filteredItems
        let matches: [WallpaperItem]
        if selection.count <= 32 {
            matches = selection.compactMap { visibleIndex(of: $0) }.sorted().map { rows[$0] }
        } else {
            let ids = selection
            matches = rows.filter { ids.contains($0.id) }
        }
        let result = (matches, matches.filter(\.isExtractable))
        visibleSelectionCache = result
        return result
    }

    var hiddenSelectionCount: Int { selection.count - visibleSelection.visible.count }

    func clearHiddenSelection() {
        selection = Set(visibleSelection.visible.map(\.id))
        if let anchor = selectionAnchor, !selection.contains(anchor) {
            selectionAnchor = selection.count == 1 ? selection.first : nil
        }
    }

    var visibleExportSelection: [WallpaperItem] {
        visibleSelection.exportable
    }

    /// Count exactly what an export click can enqueue. Changing the content,
    /// quality or destination creates a distinct request.
    func unscheduled(_ items: [WallpaperItem], content: SceneImageContent) -> [WallpaperItem] {
        guard !items.isEmpty else { return [] }
        guard !queue.jobs.isEmpty else { return items }
        let root = settings.imageExportRoot.standardizedFileURL
        var pending = Set<URL>()
        for job in queue.jobs where !job.state.isTerminal &&
            job.sceneImageContent == content && job.sceneQuality == batch.quality &&
            job.cleanStaticLayers == batch.cleanStaticLayers &&
            job.imageConflictPolicy == settings.imageConflictPolicy &&
            job.batchRules == BatchRules() &&
            job.imageExportDestination?.standardizedFileURL == root {
            pending.insert(job.request.input.standardizedFileURL)
        }
        guard !pending.isEmpty else { return items }
        return items.filter { item in
            guard let package = item.pkgURL else { return false }
            return !pending.contains(package.standardizedFileURL)
        }
    }

    var extractableSelection: [WallpaperItem] {
        unscheduled(visibleExportSelection, content: settings.sceneImageContent.exportChoice)
    }

    /// A context click outside the selection applies only to that wallpaper.
    /// A click inside it uses the same filtered, deduplicated batch as the toolbar.
    func contextExportTargets(for item: WallpaperItem) -> [WallpaperItem] {
        guard nav.isLibrary, item.isExtractable else { return [] }
        if selection.contains(item.id) { return extractableSelection }
        return unscheduled([item], content: settings.sceneImageContent.exportChoice)
    }

    func contextExportTitle(for item: WallpaperItem) -> String {
        guard item.isExtractable else { return "无法导出此壁纸" }
        let count = contextExportTargets(for: item).count
        guard count > 0 else { return "已在导出队列中" }
        if selection.contains(item.id), selection.count > 1 {
            return "导出所选 \(count) 张壁纸"
        }
        return settings.sceneImageContent.exportChoice.actionTitle
    }

    var focusedItem: WallpaperItem? {
        let selected = visibleSelection.visible
        return selected.count == 1 ? selected[0] : nil
    }

    /// 「队列」页签角标：未结束的任务数（排队中 + 进行中）
    var queueBadgeCount: Int {
        queue.jobs.filter { !$0.state.isTerminal }.count + queue.recoveryCount
    }

    // MARK: - 窗口布局与面板折叠

    /// 按导航位置分派刷新：存储页重新统计，其余重扫素材库
    func refreshCurrentContext() {
        switch nav {
        case .storage:
            refreshStorage()
        case .queue, .library:
            refresh()
        }
    }

    func selectWallpaper(_ id: String, extend: Bool, range: Bool, fromGrid: Bool) {
        let results = filteredItems
        guard let to = visibleIndex(of: id) else { return }
        if !extend, range, let anchor = selectionAnchor,
           let from = visibleIndex(of: anchor) {
            selection = Set(results[min(from, to)...max(from, to)].map(\.id))
            return
        }
        if extend || (fromGrid && isMultiSelecting) {
            if selection.remove(id) == nil { selection.insert(id) }
        } else {
            selection = [id]
        }
        selectionAnchor = id
    }

    func moveGridFocus(from current: String, to next: String, extending: Bool) {
        // While explicitly checking a batch, arrows move focus. Return toggles a check.
        guard !isMultiSelecting || extending else { return }
        if extending && selectionAnchor == nil { selectionAnchor = current }
        selectWallpaper(next, extend: false, range: extending, fromGrid: false)
    }

    func selectAllInCurrentContext() {
        if case .storage = nav {
            selectAllStorage(nil)
        } else {
            selection = Set(filteredItems.filter(\.isExtractable).map(\.id))
            selectionAnchor = nil
        }
    }

    /// 窗口宽度变化时调用。只在跨断点时写状态，避免每帧刷新整棵视图树。
    func noteWindowWidth(_ width: CGFloat) {
        let next: WindowLayout
        if width >= PKD.Breakpoint.tabIcons {
            next = .wide
        } else if width >= PKD.Breakpoint.tabMenu {
            next = .medium
        } else {
            next = .narrow
        }
        if next != layout {
            layout = next
        }

        // 窄窗放不下三栏：详情改用弹出面板（只在跨断点时写状态，避免拖动时每帧刷新）
        let compact = width <= PKD.Breakpoint.inspectorCollapse
        if compact != compactDetailMode {
            compactDetailMode = compact
            if !compact, isDetailSheetPresented {
                isDetailSheetPresented = false
                setInspectorPresented(true)
            }
        }

        // 检查器：窄了自动收起，宽回来按用户原意恢复
        if width <= PKD.Breakpoint.inspectorCollapse,
           !autoCollapsedInspector,
           isInspectorPresented {
            savedInspectorIntent = isInspectorPresented
            autoCollapsedInspector = true
            isInspectorPresented = false
        } else if width >= PKD.Breakpoint.inspectorRestore, autoCollapsedInspector {
            autoCollapsedInspector = false
            isInspectorPresented = savedInspectorIntent
        }

        // 侧栏：再窄才收
        if width <= PKD.Breakpoint.sidebarCollapse,
           !autoCollapsedSidebar,
           columnVisibility != .detailOnly {
            savedColumnVisibility = columnVisibility
            autoCollapsedSidebar = true
            columnVisibility = .detailOnly
        } else if width >= PKD.Breakpoint.sidebarRestore, autoCollapsedSidebar {
            autoCollapsedSidebar = false
            columnVisibility = savedColumnVisibility
        }
    }

    /// 用户主动切换检查器：清掉自动折叠标记，避免放大时被「恢复」覆盖
    func toggleInspector() {
        if compactDetailMode {
            autoCollapsedInspector = false
            if isDetailSheetPresented {
                isDetailSheetPresented = false
            } else if let item = focusedItem {
                markVisited(item)
                isDetailSheetPresented = true
            }
            return
        }

        if !isInspectorPresented, let item = focusedItem { markVisited(item) }
        setInspectorPresented(!isInspectorPresented)
    }

    func setInspectorPresented(_ value: Bool) {
        guard value != isInspectorPresented else { return }
        autoCollapsedInspector = false
        isInspectorPresented = value
    }

    func setColumnVisibility(_ value: NavigationSplitViewVisibility) {
        guard value != columnVisibility else { return }
        autoCollapsedSidebar = false
        columnVisibility = value
    }

    // MARK: - 素材库

    func itemSubtitle(_ item: WallpaperItem) -> String {
        if let text = subtitleCache[item.id] { return text }
        let text: String
        if librarySections.count > 1, let source = sourceIDs[item.id],
           let section = librarySections.first(where: { $0.id == source }) {
            text = "\(section.title) · \(item.sizeText)"
        } else {
            text = item.sizeText
        }
        subtitleCache[item.id] = text
        return text
    }

    var xrayNotice: String? {
        guard onlyXRay else { return nil }
        switch engineStatus {
        case .missing, .broken: return "无法检查 X-Ray，请在设置中查看引擎状态。"
        case .unknown, .ok:
            if isScanning || xrayStatus.values.contains(where: XRayFilter.pending.matches) {
                return "正在检查 X-Ray，结果会陆续显示。"
            }
            if xrayStatus.values.contains(where: XRayFilter.failed.matches) {
                return "部分壁纸未能检查，刷新后可重试。"
            }
        }
        return nil
    }

    var libraryEmptyMessage: String {
        if isScanning { return "正在扫描素材库…" }
        if onlyXRay { return xrayNotice ?? "当前范围没有含 X-Ray 的壁纸。" }
        if !searchText.isEmpty { return "没有匹配的壁纸，请换个关键词。" }
        if exportFilter != .any { return "没有符合此导出状态的壁纸。" }
        if filter == .favorites { return "还没有收藏。右键点击壁纸，选择「收藏」。" }
        if filter == .recent { return "预览或导出过的壁纸会显示在这里。" }
        if offlineLibraryCount > 0 { return "有素材库暂时无法读取，请检查连接或更换位置。" }
        return "打开壁纸包，或拖入包含壁纸的文件夹。"
    }

    func clearLibraryFilters() {
        onlyXRay = false
        exportFilter = .any
        searchText = ""
    }

    func openLibraryManagement() {
        guard isReady, pendingConfirm == nil, exportGallery == nil, studioPanel == nil else { return }
        closePreview()
        // A user-initiated Settings action must present its sheet in the library.
        if let window = libraryWindow {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
        }
        studioPanel = .libraries
    }

    var workspaceTitle: String {
        nav.isLibrary && filteringSource ? sourceSummary : nav.title
    }

    var sourceSummary: String {
        if duplicateIDs != nil { return "重复素材" }
        if let libraryFocus { return librarySections.first { $0.id == libraryFocus }?.title ?? "素材库" }
        return librarySections.count > 1 ? "全部素材库" : "素材库"
    }

    var offlineLibraryCount: Int { librarySections.filter { $0.issue != nil }.count }
    var filteringSource: Bool { libraryFocus != nil || duplicateIDs != nil }

    func navigateLibrary(_ filter: LibraryFilter) {
        guard nav != .library(filter) || filteringSource || previewItem != nil else { return }
        closePreview()
        showLibrary()
        nav = .library(filter)
    }

    func showLibrary(_ source: String? = nil, duplicates: Set<String>? = nil) {
        closePreview()
        libraryFocus = source
        duplicateIDs = duplicates
        filteredItemsCache = nil
        selection.removeAll()
        selectionAnchor = nil
        clearLibraryFilters()
        nav = .library(.all)
        studioPanel = nil
    }

    func updateLibraries(_ roots: [URL], primaryRoot: URL? = nil) {
        guard !DevelopmentEnvironment.isDevelopment else { return }
        let primary = (primaryRoot ?? settings.libraryRoot).standardizedFileURL.path
        let next = LibraryCatalog.uniqueRoots(roots).filter { $0.path != primary }
        do {
            if needsSourceBackup {
                try FileManager.default.copyItem(at: sourcesFile, to: sourcesFile.appendingPathExtension(UUID().uuidString + ".bak"))
                needsSourceBackup = false
            }
            try LibraryCatalog.save(next, to: sourcesFile)
            if let primaryRoot { settings.libraryRoot = primaryRoot }
            additionalLibraries = next
            libraryError = nil
            refresh()
        } catch { libraryError = "无法保存素材库配置，原有位置未改变。" }
    }

    func openPreview(_ item: WallpaperItem?) {
        guard isReady, studioPanel == nil, exportGallery == nil, pendingConfirm == nil,
              let item, item.isExtractable else { return }
        guard previewItem == nil else { return }
        isDetailSheetPresented = false
        // Freeze navigation before recording the visit, particularly in Recents.
        previewOrder = filteredItems.filter(\.isExtractable).map(\.id)
        if let index = previewOrder.firstIndex(of: item.id) {
            previewIndex = index
        } else {
            previewOrder = [item.id]
            previewIndex = 0
        }
        previewItem = item
        markVisited(item)
    }

    private func previewNeighbor(_ offset: Int) -> (Int, WallpaperItem)? {
        guard previewItem != nil, offset == -1 || offset == 1 else { return nil }
        var index = previewIndex + offset
        while previewOrder.indices.contains(index) {
            if let item = libraryItem(withID: previewOrder[index]), item.isExtractable { return (index, item) }
            index += offset
        }
        return nil
    }

    func canStepPreview(_ offset: Int) -> Bool { previewNeighbor(offset) != nil }

    func stepPreview(_ offset: Int) {
        guard pendingConfirm == nil, studioPanel == nil, exportGallery == nil,
              let (index, item) = previewNeighbor(offset) else { return }
        previewIndex = index
        previewItem = item
        markVisited(item)
    }

    func closePreview() {
        guard let item = previewItem else { return }
        previewItem = nil
        previewOrder.removeAll()
        resumePrefetch()
        if selection.count <= 1, visibleIndex(of: item.id) != nil {
            selection = [item.id]
            selectionAnchor = item.id
        }
    }

    func applyExportPreferences(_ next: ExportPreferences) {
        do {
            if needsRulesBackup {
                try FileManager.default.copyItem(at: preferencesFile, to: preferencesFile.appendingPathExtension(UUID().uuidString + ".bak"))
                needsRulesBackup = false
            }
            try next.save(to: preferencesFile)
            batch = next
            preferencesError = nil
            queue.batchRules = BatchRules()
            queue.sceneQuality = next.quality
            queue.cleanStaticLayers = next.cleanStaticLayers
            if case .rules = studioPanel { studioPanel = nil }
        } catch { preferencesError = "无法写入导出设置，原文件已保留。" }
    }

    /// Importer paths are already canonical. Resolve scanned paths in one background pass,
    /// including for libraries on removable volumes.
    private nonisolated static func packageIDs(for rows: [WallpaperItem]) async -> [String: String] {
        await Task.detached(priority: .utility) {
            var ids: [String: String] = [:]
            for row in rows {
                if let pkg = row.pkgURL {
                    ids[pkg.standardizedFileURL.resolvingSymlinksInPath().path] = row.id
                }
            }
            return ids
        }.value
    }

    func refresh() {
        guard isReady else { return }
        scanRevision &+= 1
        let revision = scanRevision
        scanTask?.cancel()
        isScanning = true
        let root = DevelopmentEnvironment.root?.appendingPathComponent("Library") ?? settings.libraryRoot
        let scoped = DevelopmentEnvironment.root == nil
        let roots = scoped ? LibraryCatalog.uniqueRoots([root] + additionalLibraries) : [root]
        duplicateIDs = nil
        filteredItemsCache = nil
        if displayedRoots != roots {
            libraryFocus = nil
            sourceIDs.removeAll()
            librarySections = []
            items = importedItems
            selection.removeAll()
            selectionAnchor = nil
            pendingConfirm = nil
            displayedRoots = roots
        }
        let order = sort
        let worker = Task.detached(priority: .userInitiated) {
            let sections = LibraryCatalog.scan(roots: roots, scoped: scoped)
            let locale = Locale.current
            var sources: [String: String] = [:]
            var scanned: [WallpaperItem] = []
            for section in sections {
                let id = section.id
                scanned.append(contentsOf: section.items)
                for item in section.items { sources[item.id] = id }
            }
            let sorted = Task.isCancelled ? [] : order.apply(to: scanned)
            return ScanResult(sections: sections, items: scanned, sourceIDs: sources, sorted: sorted, locale: locale)
        }
        scanTask = worker
        Task { [weak self] in
            let scan = await worker.value
            guard let self, self.scanRevision == revision, !worker.isCancelled else { return }
            var combined = scan.items
            if !self.importedItems.isEmpty {
                let ids = await Self.packageIDs(for: scan.items)
                guard self.scanRevision == revision, !worker.isCancelled else { return }
                combined += self.importedItems.filter { ids[$0.pkgURL?.path ?? ""] == nil }
            }
            self.scanTask = nil
            self.librarySections = scan.sections
            self.sourceIDs = scan.sourceIDs
            self.thumbnailRevision &+= 1
            self.prefetchTask?.cancel()
            for task in self.infoLoadTasks.values { task.cancel() }
            self.infoLoadTasks.removeAll()
            self.packageSummaries.removeAll()
            self.dropRawIndexes()
            self.items = combined
            if self.sort == order && combined.count == scan.items.count {
                self.sortedLibraryItemsCache = (scan.locale, scan.sorted)
            }
            self.isScanning = false
            let scannedIDs = Set(combined.map(\.id))
            self.selection = self.selection.filter { scannedIDs.contains($0) }
            // Verify records lazily when opening results. A library refresh must not
            // enumerate every export directory on a potentially offline volume.

            self.prefetchInfo()
        }
    }

    private func observeMemoryBudget() {
        // A one-shot debounce preserves warm caches during brief app switches.
        // Visible views retain their existing pixels even if the cache is trimmed.
        let notifications = NotificationCenter.default
        notifications.publisher(for: NSApplication.didResignActiveNotification)
            .merge(with: notifications.publisher(for: NSApplication.didBecomeActiveNotification))
            .debounce(for: .seconds(30), scheduler: DispatchQueue.main)
            .sink { [weak self] event in
                guard event.name == NSApplication.didResignActiveNotification else { return }
                self?.releaseIdleCaches()
            }
            .store(in: &cancellables)

        let pressure = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        pressure.setEventHandler { [weak self] in self?.releaseIdleCaches() }
        pressure.resume()
        AnyCancellable { pressure.cancel() }.store(in: &cancellables)
    }

    private func releaseIdleCaches() {
        ThumbnailLoader.clearCache()
        PackagePreview.clearStillCache()
        dropRawIndexes()
        subtitleCache.removeAll()
    }

    /// Keep a cursor while viewing a wallpaper. A long-running preview should not
    /// keep a suspended polling loop alive or keep an entire second catalog.
    private func prefetchInfo() {
        prefetchTask?.cancel()
        prefetchTask = nil
        prefetchIDs.removeAll(keepingCapacity: true)
        var statuses: [String: XRayStatus] = [:]
        for item in items {
            guard let key = item.pkgURL?.path else {
                statuses[item.id] = .unavailable
                continue
            }
            if let summary = packageSummaries[key] {
                statuses[item.id] = .loaded(summary.hasXRay)
            } else {
                statuses[item.id] = infoLoadTasks[key] == nil ? .unknown : .scanning
                prefetchIDs.append(item.id)
            }
        }
        prefetchIDs.reverse()
        replaceXRayStatuses(with: statuses)
        resumePrefetch()
    }

    private func resumePrefetch() {
        guard previewItem == nil, prefetchTask == nil, queue.engineURL != nil, !prefetchIDs.isEmpty else { return }
        prefetchTask = Task(priority: .utility) { [weak self] in
            while !Task.isCancelled, let self, self.previewItem == nil, let id = self.prefetchIDs.popLast() {
                guard let item = self.libraryItem(withID: id), let key = item.pkgURL?.path else { continue }
                self.loadInfo(for: item, prefetching: true)
                await self.infoLoadTasks[key]?.value
                guard !Task.isCancelled else { return }
                if self.xrayState(for: id) == .scanning {
                    self.updateXRayStatus(self.packageSummaries[key].map { .loaded($0.hasXRay) } ?? .failed, for: id)
                }
            }
            if !Task.isCancelled {
                self?.prefetchTask = nil
                if self?.prefetchIDs.isEmpty == true { self?.prefetchIDs.removeAll() }
            }
        }
    }

    private func dropRawIndexes() {
        recentInfoKeys.removeAll()
        infoCache.removeAll()
        retainedEntryCount = 0
    }

    private func rememberIndex(_ info: PkgInfo, key: String) {
        // Count entries too: one complex package can dwarf dozens of small ones.
        // Always retain the most recent index even when it alone exceeds the limit.
        while !recentInfoKeys.isEmpty && (recentInfoKeys.count >= 32 || retainedEntryCount + info.entries.count > 4096) {
            let oldest = recentInfoKeys.removeFirst()
            retainedEntryCount -= infoCache.removeValue(forKey: oldest)?.entries.count ?? 0
        }
        recentInfoKeys.append(key)
        infoCache[key] = info
        retainedEntryCount += info.entries.count
    }

    func exportAssessment(for item: WallpaperItem) -> ExportAssessment? {
        guard let key = item.pkgURL?.path else { return nil }
        return packageSummaries[key]?.assessment
    }

    private func updateXRayStatus(_ status: XRayStatus, for id: String) {
        let previous = xrayState(for: id)
        guard previous != status else { return }
        xrayStatus[id] = status
        if XRayFilter.hasXRay.matches(previous) != XRayFilter.hasXRay.matches(status) {
            xrayMembershipDidChange()
        }
    }

    private func replaceXRayStatuses(with statuses: [String: XRayStatus]) {
        let membershipChanged = xrayStatus.contains { id, status in
            status == .loaded(true) && statuses[id] != .loaded(true)
        } || statuses.contains { id, status in
            status == .loaded(true) && xrayStatus[id] != .loaded(true)
        }
        xrayStatus = statuses
        if membershipChanged { xrayMembershipDidChange() }
    }

    private func xrayMembershipDidChange() {
        if onlyXRay { filteredItemsCache = nil }
    }

    func loadInfo(for item: WallpaperItem, prefetching: Bool = false) {
        guard let pkg = item.pkgURL else { return }
        let key = pkg.path
        if let summary = packageSummaries[key] {
            updateXRayStatus(.loaded(summary.hasXRay), for: item.id)
            if prefetching || infoCache[key] != nil { return }
        }
        guard let engineURL = queue.engineURL, infoLoadTasks[key] == nil else { return }
        if packageSummaries[key] == nil { updateXRayStatus(.scanning, for: item.id) }
        infoLoadTasks[key] = Task { [weak self, packageInfoCache] in
            let session = RepkgSession(executable: engineURL, packageInfoCache: packageInfoCache)
            let result = await session.info(for: pkg)
            switch result {
            case .success(let info):
                guard !Task.isCancelled else { return }
                let summary = await Self.summarize(info)
                guard !Task.isCancelled, let self else { return }
                self.infoLoadTasks.removeValue(forKey: key)
                self.rememberIndex(info, key: key)
                if let previous = self.packageSummaries[key], previous.assessment != summary.assessment {
                    self.objectWillChange.send()
                }
                self.packageSummaries[key] = summary
                self.updateXRayStatus(.loaded(summary.hasXRay), for: item.id)
            case .failure:
                guard !Task.isCancelled, let self else { return }
                self.infoLoadTasks.removeValue(forKey: key)
                if self.packageSummaries[key] == nil { self.updateXRayStatus(.failed, for: item.id) }
            }
        }
    }

    nonisolated private static func summarize(_ info: PkgInfo) async -> PackageSummary {
        autoreleasepool { PackageSummary(info) }
    }

    // MARK: - 解包

    var extractionActionTitle: String {
        if previewItem == nil, selection.count > 1 {
            let count = extractableSelection.count
            return count > 0 ? "导出所选 \(count) 张壁纸" : "导出所选壁纸"
        }
        return settings.sceneImageContent.exportChoice.actionTitle
    }

    func requestExtraction() {
        requestExtraction(for: previewItem.map { [$0] } ?? visibleExportSelection)
    }

    func setExportChoice(_ choice: SceneImageContent) {
        guard isReady, pendingConfirm == nil, SceneImageContent.exportChoices.contains(choice) else { return }
        if settings.sceneImageContent != choice { settings.sceneImageContent = choice }
    }

    func canExportSceneImages(for item: WallpaperItem) -> Bool {
        guard item.isExtractable, let pkg = item.pkgURL else { return false }
        return item.type == "scene" || pkg.lastPathComponent.lowercased() == "scene.pkg" ||
            packageSummaries[pkg.path]?.assessment.hasSceneDescription == true
    }

    /// 指定目标解包（详情页底栏用它解包当前单个，不必先改选区）
    func requestExtraction(for items: [WallpaperItem]) {
        guard isReady, pendingConfirm == nil, studioPanel == nil, exportGallery == nil else { return }
        let imageContent = settings.sceneImageContent.exportChoice
        let targets = unscheduled(items.filter(\.isExtractable), content: imageContent)
        guard !targets.isEmpty else {
            if !items.isEmpty { alertMessage = "所选壁纸已在队列中。" }
            return
        }

        let estimate = targets.reduce(Int64(0)) {
            $0 + DiskSpace.estimateOutputBytes(pkgSize: $1.pkgSize, convertsTextures: true)
        }

        if settings.confirmBeforeStart {
            pendingConfirm = ConfirmRequest(
                items: targets,
                sceneImageContent: imageContent,
                diskChecks: DiskSpace.checks(
                    estimate: estimate,
                    work: FileManager.default.temporaryDirectory,
                    destination: settings.imageExportRoot
                )
            )
        } else {
            performExtraction(targets, sceneImageContent: imageContent)
        }
    }

    func performExtraction(_ targets: [WallpaperItem], sceneImageContent: SceneImageContent? = nil) {
        guard isReady else { return }
        let root = settings.imageExportRoot
        let content = (sceneImageContent ?? settings.sceneImageContent).exportChoice
        let fresh = unscheduled(targets, content: content)
        guard !fresh.isEmpty else { return }

        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        } catch {
            alertMessage = "无法保存。请在设置里选择一个可写入的保存文件夹。"
            return
        }

        exportFeedback = nil
        let created = queue.enqueue(
            items: fresh,
            settings: settings,
            imageExportDestination: root,
            sceneImageContent: content
        )
        if created.isEmpty {
            alertMessage = "所选壁纸无法导出，请选择其他壁纸。"
        }
        // 刻意不切换页签：解包时保持当前视图，只在「队列」上显示角标
    }

    /// 每次开工前重新拍下归属快照，包含用户手动重试的任务。
    private func rememberExportTarget(for job: ExtractJob) {
        let target = job.imageExportDirectory ?? job.outputDirectory
        let canonical = StorageScanner.canonicalPath(target)
        let existingRecord = ownershipStore.ownedRecord(forCanonicalPath: canonical)
        let eligibility = OutputOwnershipStore.exportEligibility(directory: target, existingRecord: existingRecord)
        pendingExportTargets[job.id] = (target, eligibility)
    }

    private func handleFinished(_ job: ExtractJob) {
        // 无论成功/失败/取消都消费掉导出前快照，避免字典泄漏。
        let preState = pendingExportTargets.removeValue(forKey: job.id)
        guard let report = job.report, report.verdict.isSuccess else { return }
        if case .cancelled = job.state { return }
        markVisited(job.item)

        guard let recordPath = job.resultDirectory else { return }
        let fileCount = job.exportedImages.map { $0.files.count + $0.skippedFiles.count } ?? report.outputFileCount

        let verdictText: String
        switch job.state {
        case .succeeded: verdictText = job.staticImageNote != nil ? "已合成静态图" : "已导出"
        case .partial(let count): verdictText = "部分完成（\(count)）"
        case .failed(let message): verdictText = "失败：\(message)"
        default: verdictText = job.state.label
        }

        history.record(
            id: job.item.id,
            outputPath: recordPath,
            verdict: verdictText,
            fileCount: fileCount,
            xrayCleanFile: job.xray.cleanFiles.first,
            xrayLayerFile: job.xray.xrayFiles.first
        )
        if let preState, preState.url.standardizedFileURL == recordPath.standardizedFileURL {
            let allowedRoot = job.imageExportDestination ?? job.capturedOutputRoot ?? settings.outputRoot
            let outcome = ownershipStore.recordAfterExport(
                directory: recordPath,
                itemID: job.item.id,
                allowedCanonicalRoots: [StorageScanner.canonicalPath(allowedRoot)],
                eligibility: preState.eligibility
            )
            if case .rejected(let reason) = outcome {
                log.append(jobID: job.id,
                           text: "警告：产物归属未登记（\(reason)），该目录将保持只读",
                           kind: .warning)
            }
        }
        if settings.openFinderWhenDone && !batchResults[job.batchID, default: []].contains(recordPath) {
            batchResults[job.batchID, default: []].append(recordPath)
        }
    }

    // MARK: - 引擎

    private func bootstrapEngine() {
        switch RepkgLocator.locate() {
        case .success(let location):
            queue.engineURL = location.url
            engineStatus = .ok(location.source)

            Task { [weak self] in
                let session = RepkgSession(executable: location.url)
                let version = await session.probeVersion()
                guard let self else { return }
                if let version {
                    self.engineStatus = .ok(version)
                } else {
                    self.engineStatus = .broken("repkg 存在但无法运行：\(location.url.path)")
                }
            }

        case .failure(let error):
            engineStatus = .missing(error.attemptedPaths)
        }
    }

    // MARK: - 辅助

    func openDiagnosticLogs() {
        log.flushFiles()
        NSWorkspace.shared.open(log.logDirectory)
    }

    func revealInFinder(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    func chooseLocalPackages() {
        guard isReady else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [UTType(filenameExtension: "pkg") ?? .data, .folder]
        panel.message = "选择壁纸包或所在文件夹，临时导入后可选择导出。"
        panel.directoryURL = DevelopmentEnvironment.root?.appendingPathComponent("Library")
        if panel.runModal() == .OK { importWallpapers(panel.urls) }
    }

    func importWallpapers(_ urls: [URL]) {
        guard isReady else { return }
        if let root = DevelopmentEnvironment.root?.resolvingSymlinksInPath(), urls.contains(where: { !$0.resolvingSymlinksInPath().path.hasPrefix(root.path + "/") }) {
            alertMessage = "开发副本仅接受占位数据目录中的文件。"
            return
        }
        guard !isImporting else { alertMessage = "正在导入，请稍候再添加。"; return }
        isImporting = true
        Task {
            let result = await Task.detached(priority: .userInitiated) { WallpaperImporter.resolve(urls) }.value
            var selected: Set<String> = []
            var added: [WallpaperItem] = []
            // A scan may have replaced the catalog while resolving the incoming packages.
            var ids: [String: String] = [:]
            if !result.items.isEmpty {
                var revision: UInt64
                repeat {
                    revision = thumbnailRevision
                    ids = await Self.packageIDs(for: items)
                } while revision != thumbnailRevision
                let liveIDs = Set(items.map(\.id))
                ids = ids.filter { liveIDs.contains($0.value) }
            }
            for item in result.items {
                if let root = DevelopmentEnvironment.root?.resolvingSymlinksInPath(), item.pkgURL?.path.hasPrefix(root.path + "/") != true {
                    alertMessage = "开发副本不能导入指向占位目录以外的包。"
                    continue
                }
                if let existing = ids[item.pkgURL?.path ?? ""] {
                    selected.insert(existing)
                } else {
                    added.append(item)
                    selected.insert(item.id)
                }
            }
            if !added.isEmpty {
                importedItems += added
                items += added
            }
            isImporting = false
            if !selected.isEmpty {
                libraryFocus = nil
                duplicateIDs = nil
                filteredItemsCache = nil
                nav = .library(.all)
                searchText = ""
                clearLibraryFilters()
                selection = selected
                selectionAnchor = selected.count == 1 ? selected.first : nil
                if selected.count == 1, let item = items.first(where: { selected.contains($0.id) }) { markVisited(item) }
                prefetchInfo()
            }
            if !result.failures.isEmpty { alertMessage = result.failures.joined(separator: "\n") }
        }
    }

    func removeImported(_ item: WallpaperItem) {
        guard item.id.hasPrefix("local-") else { return }
        importedItems.removeAll { $0.id == item.id }
        if importedItems.isEmpty && filter == .local { navigateLibrary(.all) }
        items.removeAll { $0.id == item.id }
        selection.remove(item.id)
    }

    func showResults(for item: WallpaperItem) {
        markVisited(item)
        guard let entry = history.validatedEntry(for: item.id) else {
            alertMessage = history.entry(for: item.id) == nil ? "暂无导出记录，请先导出。" : "输出目录暂时无法访问，请检查外置盘和文件夹权限后重试。"
            return
        }
        exportGallery = ExportGalleryRequest(title: item.title, directory: URL(fileURLWithPath: entry.outputPath))
    }

    func toggleFavorite(_ item: WallpaperItem) {
        do { try collections.toggleFavorite(item.id) }
        catch { alertMessage = error.localizedDescription }
    }

    func markVisited(_ item: WallpaperItem) {
        do { try collections.recordVisit(item.id) }
        catch { alertMessage = error.localizedDescription }
    }

    func clearRecent() {
        do { try collections.clearRecent() }
        catch { alertMessage = error.localizedDescription }
    }

    func openOutput(for item: WallpaperItem) {
        if let entry = history.entry(for: item.id),
           FileManager.default.fileExists(atPath: entry.outputPath) {
            NSWorkspace.shared.open(URL(fileURLWithPath: entry.outputPath))
            return
        }

        let dir = OutputLayout.outputDirectory(for: item, root: settings.outputRoot)
        if FileManager.default.fileExists(atPath: dir.path) {
            NSWorkspace.shared.open(dir)
        } else {
            alertMessage = history.entry(for: item.id) == nil ? "输出目录不存在，可能尚未解包。" : "输出目录暂时无法访问，请检查外置盘和文件夹权限后重试。"
        }
    }

    // MARK: - 存储清理

    var selectedStorageItems: [StorageItem] {
        storageItems.filter { storageSelection.contains($0.id) && $0.isTrashable }
    }

    /// 可进入清理计划的条目（未知/只读条目永远不在其中）。
    var storageTrashableItems: [StorageItem] {
        storageItems.filter(\.isTrashable)
    }

    /// 可逐项检查的旧产物（有 PKD 成功历史、但缺少新版归属证据）。不参与全选/批量。
    var storageLegacyReviewItems: [StorageItem] {
        storageItems.filter(\.canReviewLegacy)
    }

    var selectedStorageBytes: Int64 {
        selectedStorageItems.reduce(0) { $0 + $1.sizeBytes }
    }

    var storageTotalBytes: Int64 {
        storageItems.reduce(0) { $0 + $1.sizeBytes }
    }

    func storageItems(of kind: StorageItem.Kind) -> [StorageItem] {
        storageItems.filter { $0.kind == kind }
    }

    /// 输出根（规范化路径）。执行清理计划时会再次用于边界校验。
    private func storageRoots() -> [String] {
        [
            StorageScanner.canonicalPath(settings.outputRoot),
            StorageScanner.canonicalPath(settings.imageExportRoot),
            StorageScanner.canonicalPath(FileManager.default.temporaryDirectory),
        ]
    }

    private func storageRootMap() -> [String: String] {
        [
            "extract": StorageScanner.canonicalPath(settings.outputRoot),
            "image": StorageScanner.canonicalPath(settings.imageExportRoot),
        ]
    }

    private func auditItems(_ items: [StorageItem]) -> [CleanupAuditLog.Item] {
        items.map { StorageScanner.auditItem($0) }
    }

    private var storageHistoryPaths: [String] {
        history.entries.values.map(\.outputPath)
    }

    func refreshStorage() {
        guard isReady, !isScanningStorage else { return }
        isScanningStorage = true

        let extractRoot = settings.outputRoot
        let imageRoot = settings.imageExportRoot
        // 输出目录被改过时，旧产物不在当前根目录下，靠历史记录把它们捞出来
        let historyPaths = storageHistoryPaths
        let ownership = ownershipStore.snapshot(legacyPaths: historyPaths)

        Task { [weak self] in
            let scanned = await Task.detached(priority: .userInitiated) {
                StorageScanner.scanDetailed(
                    extractRoot: extractRoot,
                    imageRoot: imageRoot,
                    historyPaths: historyPaths,
                    ownership: ownership
                )
            }.value

            guard let self else { return }
            self.storageItems = scanned.items
            self.storageRootWarnings = scanned.rootWarnings
            // 只保留仍然可清理的选中项；未知/只读条目不会被带入确认流程
            self.storageSelection = self.storageSelection.filter { id in
                scanned.items.first(where: { $0.id == id })?.isTrashable == true
            }
            self.isScanningStorage = false
        }
    }

    /// 生成清理计划并展示待清理的文件夹、数量和总大小。
    func requestTrashSelection() {
        let items = selectedStorageItems
        guard !items.isEmpty else { return }

        let plan = StorageScanner.makePlan(items: items, roots: storageRoots())
        cleanupAudit.record(.request,
                            planID: plan.id,
                            items: auditItems(plan.items),
                            roots: storageRootMap(),
                            note: "mode=\(plan.mode.rawValue)" + (plan.rejections.isEmpty ? "" : " rejected=\(plan.rejections.count)"))

        guard !plan.items.isEmpty else {
            pendingStoragePlan = nil
            storageResultMessage = "所选文件夹已变化或无法安全清理。请刷新后再试。"
            refreshStorage()
            return
        }
        pendingStoragePlan = plan
    }

    /// 旧产物逐项检查：用户主动选中单个旧目录后，生成独立的清理计划并复用确认面板。
    ///
    /// 旧产物没有新版归属证据，因此：不登记 owned / 不写标记 / 不进入普通全选或批量计划；
    /// 这里只做「扫描快照 → 计划」的再次校验，执行时还会再核对一次。
    func requestLegacyCleanup(_ itemID: String) {
        guard let item = storageItems.first(where: { $0.id == itemID }),
              item.canReviewLegacy else {
            storageResultMessage = "该目录已不可逐项检查（状态可能已变化），请重新扫描"
            refreshStorage()
            return
        }
        let plan = StorageScanner.makeLegacyPlan(item: item,
                                                 roots: storageRoots(),
                                                 ownership: ownershipStore.snapshot(legacyPaths: storageHistoryPaths))
        cleanupAudit.record(.request,
                            planID: plan.id,
                            items: auditItems(plan.items),
                            roots: storageRootMap(),
                            note: "mode=\(plan.mode.rawValue)" + (plan.rejections.isEmpty ? "" : " rejected=\(plan.rejections.count)"))
        guard !plan.items.isEmpty else {
            pendingStoragePlan = nil
            storageResultMessage = "这个文件夹已变化或无法安全清理。请刷新后再试。"
            refreshStorage()
            return
        }
        pendingStoragePlan = plan
    }

    /// 用户在确认面板取消（含直接关闭面板）。
    func cancelStorageTrash() {
        if let plan = pendingStoragePlan {
            cleanupAudit.record(.cancelled,
                                planID: plan.id,
                                items: auditItems(plan.items),
                                roots: storageRootMap(),
                                note: "mode=\(plan.mode.rawValue)")
            storageResultMessage = "已取消，未移动任何文件"
        }
        pendingStoragePlan = nil
    }

    /// 面板关闭回调：计划还在就说明是取消，而不是确认。
    func storagePlanDismissed() {
        if pendingStoragePlan != nil {
            cancelStorageTrash()
        }
    }

    /// 用户确认后执行：再次校验确认前快照（防替换/符号链接/状态变化），逐项移入废纸篓并记审计日志。
    func performTrashSelection() {
        guard let plan = pendingStoragePlan else { return }
        pendingStoragePlan = nil

        cleanupAudit.record(.confirmed,
                            planID: plan.id,
                            items: auditItems(plan.items),
                            roots: storageRootMap(),
                            note: "mode=\(plan.mode.rawValue)")

        let outcome = StorageScanner.execute(plan: plan,
                                              audit: cleanupAudit,
                                              currentRoots: storageRoots(),
                                              ownership: ownershipStore.snapshot(legacyPaths: storageHistoryPaths))

        let trashedPaths = Set(outcome.trashed.map {
            $0.identity?.canonicalPath ?? StorageScanner.canonicalPath($0.url)
        })
        // 目录没了，历史记录里的「已解包」标记也要跟着失效
        let staleIDs = history.entries
            .filter { trashedPaths.contains(StorageScanner.canonicalPath(URL(fileURLWithPath: $0.value.outputPath))) }
            .map { $0.key }
        for id in staleIDs { history.remove(id: id) }
        ownershipStore.forget(canonicalPaths: Array(trashedPaths))

        storageSelection = []
        refreshStorage()

        var lines: [String] = ["已移入废纸篓 \(outcome.trashed.count) 项"]
        if plan.mode == .legacyReview { lines[0] = "已把旧产物移入废纸篓 \(outcome.trashed.count) 项" }
        if !outcome.skipped.isEmpty {
            lines.append("跳过 \(outcome.skipped.count) 项（确认前后状态变化或已不存在）")
        }
        if !outcome.failed.isEmpty {
            lines.append("有 \(outcome.failed.count) 项未能移入废纸篓，可以刷新后再试。")
        }
        storageResultMessage = lines.joined(separator: "\n")
    }

    func selectAllStorage(_ kind: StorageItem.Kind?) {
        let targets = kind.map { storageItems(of: $0).filter(\.isTrashable) } ?? storageTrashableItems
        storageSelection = Set(targets.map { $0.id })
    }
}
