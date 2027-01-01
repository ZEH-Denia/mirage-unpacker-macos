import AppKit
import Combine
import ImageIO
import PKDKit
import SwiftUI
import UniformTypeIdentifiers
import WebKit

struct ReferencePane<Fallback: View>: View {
    @EnvironmentObject private var appearance: AppearanceSettings
    @EnvironmentObject private var accessibility: AccessibilitySettings
    @State private var unavailable = false
    let surface: ReferenceLibraryView.Surface
    var galleryRequest: ExportGalleryRequest?
    var closeGallery: () -> Void = {}
    @ViewBuilder let fallback: () -> Fallback

    var body: some View {
        if !unavailable, let url = ReferenceLibraryView.entryURL(appearance: appearance, accessibility: accessibility) {
            ReferenceLibraryView(indexURL: url, surface: surface, galleryRequest: galleryRequest,
                                 closeGallery: closeGallery, onFailure: { unavailable = true })
                .ignoresSafeArea(edges: surface == .gallery ? [] : .top)
                .frame(width: surface == .settings ? 640 : nil)
                .frame(minWidth: surface == .gallery ? 800 : 620,
                       minHeight: surface == .gallery ? 560 : 500,
                       idealHeight: surface == .settings ? 650 : nil, alignment: .top)
                .toolbarBackground(.hidden, for: .windowToolbar)
        } else {
            fallback()
        }
    }
}

/// Hosts the bundled workspace, with file access kept on the Swift side.
struct ReferenceLibraryView: NSViewRepresentable {
    enum Surface: String {
        case workspace, settings, firstRun, gallery
    }

    static func entryURL(appearance: AppearanceSettings, accessibility: AccessibilitySettings) -> URL? {
        guard appearance.glassMode == .native, !accessibility.reduceTransparency,
              !accessibility.increaseContrast else { return nil }
        return Bundle.main.url(forResource: "index", withExtension: "html", subdirectory: "ReferencePreview")
    }

    static func selectAll(in window: NSWindow?) -> Bool {
        var view = window?.firstResponder as? NSView
        while let responder = view {
            if let webView = responder as? WKWebView {
                webView.evaluateJavaScript("window.pkdSelectAll?.();")
                return true
            }
            view = responder.superview
        }
        return false
    }

    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var appearance: AppearanceSettings
    @EnvironmentObject private var accessibility: AccessibilitySettings
    @Environment(\.colorScheme) private var colorScheme
    let indexURL: URL
    var surface: Surface = .workspace
    var galleryRequest: ExportGalleryRequest?
    var openSettings: () -> Void = {}
    var closeGallery: () -> Void = {}
    var onFailure: () -> Void = {}

    func makeCoordinator() -> Coordinator {
        Coordinator(model: model, appearance: appearance, accessibility: accessibility,
                    indexURL: indexURL, surface: surface, galleryRequest: galleryRequest)
    }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.userContentController.add(context.coordinator, name: "pkd")
        configuration.userContentController.addUserScript(WKUserScript(
            source: """
                window.pkdSurface = '\(surface.rawValue)';
                window.addEventListener("error", event => {
                    if (event instanceof ErrorEvent || event.target instanceof HTMLScriptElement) {
                        window.webkit.messageHandlers.pkd.postMessage({action: "rendererFailure"});
                    }
                }, true);
                """,
            injectionTime: .atDocumentStart, forMainFrameOnly: true
        ))
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        context.coordinator.webView = webView
        webView.loadFileURL(indexURL, allowingReadAccessTo: indexURL.deletingLastPathComponent())
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        context.coordinator.openSettings = openSettings
        context.coordinator.closeGallery = closeGallery
        context.coordinator.onFailure = onFailure
        context.coordinator.dark = colorScheme == .dark
        webView.underPageBackgroundColor = colorScheme == .dark
            ? NSColor(srgbRed: 0.082, green: 0.102, blue: 0.133, alpha: 1)
            : NSColor(srgbRed: 0.961, green: 0.965, blue: 0.973, alpha: 1)
        context.coordinator.schedulePublish()
    }

    static func dismantleNSView(_ webView: WKWebView, coordinator: Coordinator) {
        coordinator.stop()
        webView.stopLoading()
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "pkd")
        webView.navigationDelegate = nil
        coordinator.webView = nil
    }

    @MainActor
    final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
        weak var webView: WKWebView?
        var openSettings: () -> Void = {}
        var closeGallery: () -> Void = {}
        var onFailure: () -> Void = {}
        var dark = false

        private let model: AppModel
        private let appearance: AppearanceSettings
        private let accessibility: AccessibilitySettings
        private let indexURL: URL
        private let surface: Surface
        private let gallery: ReferenceResults?
        private let thumbnailRoot: URL?
        private let thumbnailCache = NSCache<NSURL, NSString>()
        private var thumbnailWaiters: [URL: Set<String>] = [:]
        private var queuedThumbnails: [URL] = []
        private var scheduledThumbnails: Set<URL> = []
        private var activeThumbnailLoads = 0
        private var failedThumbnails: Set<URL> = []
        private var pendingThumbnails: [Thumbnail] = []
        private var thumbnailFlushScheduled = false
        private var thumbnailRevision: UInt64 = 0
        private var observers: Set<AnyCancellable> = []
        private var jobObservers: Set<AnyCancellable> = []
        private var observedJobIDs: [UUID] = []
        private var ready = false
        private var publishScheduled = false
        private var logRefresh: Timer?
        private var previousState: Snapshot?
        private var libraryRowsDirty = true
        private var libraryRows: [Item] = []
        private var visibleLibraryIDs: Set<String> = []
        private var sentLibraryRows = false
        private var previousPreferences: SurfaceSnapshot<ReferencePreferencesSnapshot>?
        private var previousGallery: SurfaceSnapshot<ReferenceResultsSnapshot>?
        private var recoveringContentProcess = false
        private var observedExport: ExportRequest?
        private var exportReceipt: ExportReceipt?

        init(model: AppModel, appearance: AppearanceSettings, accessibility: AccessibilitySettings,
             indexURL: URL, surface: Surface, galleryRequest: ExportGalleryRequest?) {
            self.model = model
            self.appearance = appearance
            self.accessibility = accessibility
            self.indexURL = indexURL
            self.surface = surface
            self.gallery = galleryRequest.map { ReferenceResults(request: $0) }
            self.thumbnailRoot = DevelopmentEnvironment.root?.resolvingSymlinksInPath()
            super.init()
            thumbnailCache.totalCostLimit = 24 * 1024 * 1024
            thumbnailCache.countLimit = 240
            for changes in [
                model.objectWillChange, model.queue.objectWillChange,
                model.history.objectWillChange, model.collections.objectWillChange,
                model.settings.objectWillChange, appearance.objectWillChange, accessibility.objectWillChange,
                model.logController.objectWillChange,
            ] {
                changes.sink { [weak self] _ in self?.schedulePublish() }.store(in: &observers)
            }
            if surface == .workspace {
                Publishers.MergeMany([
                    model.$items.map { _ in () }.eraseToAnyPublisher(),
                    model.$libraryFocus.map { _ in () }.eraseToAnyPublisher(),
                    model.$nav.removeDuplicates().map { _ in () }.eraseToAnyPublisher(),
                    model.$searchText.removeDuplicates().map { _ in () }.eraseToAnyPublisher(),
                    model.$sort.removeDuplicates().map { _ in () }.eraseToAnyPublisher(),
                    model.$exportFilter.removeDuplicates().map { _ in () }.eraseToAnyPublisher(),
                    model.$onlyXRay.removeDuplicates().map { _ in () }.eraseToAnyPublisher(),
                    model.$xrayMembershipRevision.removeDuplicates().map { _ in () }.eraseToAnyPublisher(),
                    model.history.objectWillChange.eraseToAnyPublisher(),
                    model.collections.objectWillChange.eraseToAnyPublisher(),
                ]).sink { [weak self] _ in self?.libraryRowsDirty = true }.store(in: &observers)
            }
            gallery?.objectWillChange.sink { [weak self] _ in self?.schedulePublish() }.store(in: &observers)
            if surface == .settings {
                LoginItemSettings.shared.objectWillChange.sink { [weak self] _ in
                    self?.schedulePublish()
                }.store(in: &observers)
                NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
                    .sink { [weak self] _ in self?.schedulePublish() }.store(in: &observers)
            }
        }

        func schedulePublish() {
            guard ready && !publishScheduled else { return }
            publishScheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.publishScheduled = false
                self.publish()
            }
        }

        func stop() {
            logRefresh?.invalidate()
            logRefresh = nil
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            let matchesIndex = navigationAction.request.url?.standardizedFileURL == indexURL.standardizedFileURL
            decisionHandler(matchesIndex && navigationAction.targetFrame?.isMainFrame == true ? .allow : .cancel)
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            guard !recoveringContentProcess else {
                onFailure()
                return
            }
            recoveringContentProcess = true
            ready = false
            pendingThumbnails.removeAll()
            webView.loadFileURL(indexURL, allowingReadAccessTo: indexURL.deletingLastPathComponent())
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            onFailure()
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            onFailure()
        }

        func userContentController(_ userContentController: WKUserContentController,
                                   didReceive message: WKScriptMessage) {
            guard message.name == "pkd", message.webView === webView, message.frameInfo.isMainFrame,
                  let payload = message.body as? [String: Any],
                  let action = payload["action"] as? String else { return }
            if action == "ready" {
                ready = true
                previousState = nil
                sentLibraryRows = false
                previousPreferences = nil
                previousGallery = nil
                schedulePublish()
                return
            }
            if action == "rendererFailure" {
                onFailure()
                return
            }
            guard ready else { return }
            if surface == .workspace, action == "thumbnail" {
                loadThumbnail(payload)
                return
            }
            defer { schedulePublish() }
            switch surface {
            case .settings, .firstRun:
                _ = ReferencePreferences.handle(action: action, payload: payload, model: model, appearance: appearance)
                return
            case .gallery:
                if action == "galleryClose" { closeGallery() }
                else { _ = gallery?.handle(action: action, payload: payload, presenter: webView?.window) }
                return
            case .workspace:
                break
            }

            if ReferenceOperations.handle(action: action, payload: payload, model: model) { return }
            if ReferenceInspector.handle(action: action, payload: payload, model: model) { return }

            switch action {
            case "search":
                if let value = payload["value"] as? String { model.searchText = String(value.prefix(1024)) }
            case "select":
                select(payload)
            case "toggleMultiSelect":
                if model.nav.isLibrary { model.isMultiSelecting.toggle() }
            case "selectAll":
                model.selectAllInCurrentContext()
            case "clearHiddenSelection":
                model.clearHiddenSelection()
            case "clearRecent":
                model.clearRecent()
            case "filter":
                if let value = payload["value"] as? String, let filter = AppModel.LibraryFilter(rawValue: value) {
                    model.nav = .library(filter)
                }
            case "sort":
                if let value = payload["value"] as? String, let sort = LibrarySort(rawValue: value) {
                    model.sort = sort
                }
            case "exportFilter":
                if let value = payload["value"] as? String, let filter = AppModel.ExportFilter(rawValue: value) {
                    model.exportFilter = filter
                }
            case "resetFilters":
                model.clearLibraryFilters()
            case "presentation":
                appearance.showThumbnails.toggle()
            case "xray":
                if let value = payload["value"] as? Bool { model.onlyXRay = value }
            case "refresh":
                model.refreshCurrentContext()
            case "libraries":
                model.openLibraryManagement()
            case "showAllSources":
                model.showLibrary()
            case "chooseExportContent":
                guard model.nav.isLibrary, let raw = payload["value"] as? String,
                      let choice = SceneImageContent(rawValue: raw) else { return }
                model.setExportChoice(choice)
            case "exportRules":
                model.studioPanel = .rules
            case "previewPackage":
                guard model.nav.isLibrary else { return }
                if model.isMultiSelecting && payload["doubleClick"] as? Bool == true { return }
                model.openPreview(payload["id"] != nil ? requestedItem(payload) : model.focusedItem)
            case "import":
                model.chooseLocalPackages()
            case "queue":
                model.nav = .queue
            case "storage":
                model.nav = .storage
            case "settings":
                openSettings()
            case "favorite":
                if let item = requestedItem(payload) { model.toggleFavorite(item) }
            case "removeImported":
                if let item = requestedItem(payload), item.id.hasPrefix("local-") { model.removeImported(item) }
            case "reveal":
                if let item = requestedItem(payload) { model.revealInFinder(item.pkgURL ?? item.folderURL) }
            case "openOutputRoot":
                ReferencePreferences.openImageFolder(model)
            case "density":
                appearance.density = appearance.density == .standard ? .compact : .standard
            case "details":
                model.toggleInspector()
            case "closeDetails":
                model.isDetailSheetPresented = false
            case "sidebar":
                model.setColumnVisibility(model.columnVisibility == .detailOnly ? .all : .detailOnly)
            case "dismissNotice":
                model.alertMessage = nil
            case "export", "exportItem":
                if payload["doubleClick"] as? Bool == true { return }
                startExport(payload, singleItem: action == "exportItem")
            case "results":
                if let item = requestedItem(payload) { model.showResults(for: item) }
            case "openOutput":
                if let item = requestedItem(payload) { model.openOutput(for: item) }
            case "cancelExport":
                model.pendingConfirm = nil
            case "confirmExport":
                if let request = model.pendingConfirm {
                    model.pendingConfirm = nil
                    model.performExtraction(request.items,
                                            sceneImageContent: request.sceneImageContent)
                }
            default:
                return
            }
            schedulePublish()
        }

        private func requestedItem(_ payload: [String: Any]) -> WallpaperItem? {
            guard let id = payload["id"] as? String else { return model.focusedItem }
            return model.filteredItems.first { $0.id == id }
        }

        private func select(_ payload: [String: Any]) {
            guard let id = payload["id"] as? String else { return }
            if model.isMultiSelecting, (payload["clickCount"] as? Int ?? 0) > 1 { return }
            model.selectWallpaper(id, extend: payload["extend"] as? Bool == true,
                                  range: payload["range"] as? Bool == true, fromGrid: payload["fromGrid"] as? Bool == true)
        }

        private func startExport(_ payload: [String: Any], singleItem: Bool) {
            guard observedExport == nil, model.pendingConfirm == nil else { return }
            let targets = singleItem ? requestedItem(payload).map { [$0] } ?? [] : model.extractableSelection
            let requestID = (payload["requestID"] as? String).map { String($0.prefix(80)) }
            guard !targets.isEmpty else {
                if let requestID { exportReceipt = ExportReceipt(requestID: requestID, outcome: "rejected", jobIDs: []) }
                return
            }
            if singleItem, payload["select"] as? Bool == true, let item = targets.first {
                model.selection = [item.id]
                model.selectionAnchor = item.id
                model.markVisited(item)
            }

            let previousJobs = Set(model.queue.jobs.map(\.id))
            model.requestExtraction(for: targets)
            if let requestID {
                observedExport = ExportRequest(requestID: requestID, previousJobs: previousJobs,
                                               confirmationID: model.pendingConfirm?.id)
            }
        }

        private func resolveExportReceipt() {
            guard let request = observedExport else { return }
            if let confirmationID = request.confirmationID, model.pendingConfirm?.id == confirmationID { return }
            let created = model.queue.jobs.filter { !request.previousJobs.contains($0.id) }.map { $0.id.uuidString }
            let outcome = !created.isEmpty ? "submitted" :
                request.confirmationID != nil && model.alertMessage == nil ? "cancelled" : "rejected"
            exportReceipt = ExportReceipt(requestID: request.requestID, outcome: outcome, jobIDs: created)
            observedExport = nil
        }

        private func publish() {
            guard let webView, ready else { return }
            switch surface {
            case .settings, .firstRun:
                let state = surfaceSnapshot(ReferencePreferences.snapshot(model: model, appearance: appearance))
                guard state != previousPreferences else { return }
                previousPreferences = state
                send(state, to: webView)
                return
            case .gallery:
                guard let gallery else { return }
                let state = surfaceSnapshot(gallery.snapshot)
                guard state != previousGallery else { return }
                previousGallery = state
                send(state, to: webView)
                return
            case .workspace:
                break
            }
            if thumbnailRevision != model.thumbnailRevision {
                thumbnailRevision = model.thumbnailRevision
                thumbnailCache.removeAllObjects()
                failedThumbnails.removeAll()
                pendingThumbnails.removeAll()
                queuedThumbnails.removeAll()
                scheduledThumbnails.removeAll()
                thumbnailWaiters.removeAll()
                libraryRowsDirty = true
            }
            let jobs = model.queue.jobs
            let jobIDs = jobs.map(\.id)
            if observedJobIDs != jobIDs {
                observedJobIDs = jobIDs
                jobObservers.removeAll()
                for job in jobs {
                    job.objectWillChange.sink { [weak self] _ in self?.schedulePublish() }.store(in: &jobObservers)
                }
            }
            resolveExportReceipt()
            let inLibrary = model.nav.isLibrary
            if inLibrary && ReferenceInspector.logsAreVisible(model: model) {
                if logRefresh == nil {
                    logRefresh = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
                        Task { @MainActor in self?.schedulePublish() }
                    }
                }
            } else {
                stop()
            }
            var updatedRows: [Item]?
            if inLibrary {
                if libraryRowsDirty {
                    let rows = model.filteredItems.map(itemState)
                    if rows != libraryRows {
                        libraryRows = rows
                        visibleLibraryIDs = Set(rows.map(\.id))
                        updatedRows = rows
                    }
                    libraryRowsDirty = false
                }
                if !sentLibraryRows { updatedRows = libraryRows }
            }
            let route = inLibrary ? "library" : model.nav.id
            let visible = inLibrary ? model.visibleExportSelection : []
            let count = model.unscheduled(visible, content: model.settings.sceneImageContent.exportChoice).count
            let state = Snapshot(
                route: route,
                sourceSummary: model.sourceSummary, filteringSource: model.filteringSource,
                offlineLibraries: model.offlineLibraryCount, exportContent: model.settings.sceneImageContent.exportChoice.rawValue,
                selected: model.selection.intersection(visibleLibraryIDs).sorted(),
                exportCount: count, alreadyQueued: visible.count - count, exportFilter: model.exportFilter.rawValue,
                searchRevision: model.searchRevision,
                emptyMessage: inLibrary && libraryRows.isEmpty ? model.libraryEmptyMessage : "",
                xrayNotice: inLibrary && !libraryRows.isEmpty ? model.xrayNotice : nil,
                multiSelecting: inLibrary && model.isMultiSelecting,
                focused: model.focusedItem.map(itemState),
                query: model.searchText, filter: model.filter.rawValue, sort: model.sort.rawValue,
                sorts: LibrarySort.allCases.map { Choice(id: $0.rawValue, label: $0.label, count: nil) },
                filters: AppModel.LibraryFilter.allCases.map {
                    Choice(id: $0.rawValue, label: $0.label, count: model.badgeCount(for: .library($0)))
                },
                xray: model.onlyXRay,
                inspector: model.isInspectorPresented,
                inspectorState: inLibrary ? ReferenceInspector.snapshot(model: model) : nil,
                compactDetail: model.isDetailSheetPresented,
                sidebar: model.columnVisibility != .detailOnly,
                compactGrid: appearance.density == .compact,
                operations: inLibrary ? nil : ReferenceOperations.snapshot(model),
                scanning: model.isScanning, thumbnailRevision: thumbnailRevision, busy: model.isImporting,
                jobs: jobs.map { TaskState(id: $0.id.uuidString, title: $0.item.title,
                                           state: $0.outputSummary == nil ? stateName($0.state) : "filtered", label: $0.staticImageNote == nil ? ($0.outputSummary ?? $0.state.label) : "已合成静态图") },
                canExport: count > 0 && model.pendingConfirm == nil,
                pendingConfirmation: model.pendingConfirm != nil, exportReceipt: exportReceipt,
                confirmation: model.pendingConfirm.map {
                    Confirmation(title: $0.actionTitle, message: model.exportConfirmationMessage($0),
                                 action: "开始导出")
                },
                notice: model.alertMessage,
                dark: dark, reducedMotion: appearance.reducesMotion(system: accessibility.reduceMotion),
                accent: appearance.accent.rawValue, fontScale: appearance.fontScale.rawValue,
                highContrast: accessibility.increaseContrast,
                reduceTransparency: accessibility.reduceTransparency || appearance.effectiveGlassMode == .off,
                showThumbnails: appearance.showThumbnails, dropping: model.isDropTargeted,
                hiddenSelection: inLibrary ? model.selection.subtracting(visibleLibraryIDs).count : 0,
                queueCount: model.queueBadgeCount
            )
            guard updatedRows != nil || state != previousState else { return }
            previousState = state
            if updatedRows != nil { sentLibraryRows = true }
            send(WorkspaceUpdate(state: state, items: updatedRows), to: webView)
        }

        private func surfaceSnapshot<T: Encodable & Equatable>(_ value: T) -> SurfaceSnapshot<T> {
            SurfaceSnapshot(value: value, dark: dark,
                            reducedMotion: appearance.reducesMotion(system: accessibility.reduceMotion),
                            accent: appearance.accent.rawValue, fontScale: appearance.fontScale.rawValue)
        }

        private func send(_ state: some Encodable, to webView: WKWebView, method: String = "pkdReceive") {
            guard let data = try? JSONEncoder().encode(state),
                  let json = String(data: data, encoding: .utf8) else { return }
            webView.evaluateJavaScript("window.\(method)?.(\(json));")
        }

        private func itemState(_ item: WallpaperItem) -> Item {
            let entry = model.history.entry(for: item.id)
            return Item(id: item.id, title: item.title, kind: item.typeLabel, subtitle: model.itemSubtitle(item),
                        sizeText: item.sizeText,
                        xray: XRayFilter.hasXRay.matches(model.xrayState(for: item.id)),
                        favorite: model.collections.favoriteIDs.contains(item.id),
                        hasResult: entry != nil, canExtract: item.isExtractable,
                        resultLabel: entry?.verdict)
        }

        private func stateName(_ state: JobState) -> String {
            switch state {
            case .queued: return "queued"
            case .inspecting: return "inspecting"
            case .running: return "running"
            case .cancelling: return "cancelling"
            case .succeeded: return "succeeded"
            case .partial: return "partial"
            case .failed: return "failed"
            case .cancelled: return "cancelled"
            }
        }

        private func loadThumbnail(_ payload: [String: Any]) {
            guard let id = payload["id"] as? String else { return }
            let focused = model.focusedItem
            let isVisibleDetail = payload["inspector"] as? Bool == true && focused?.id == id
                && (model.isInspectorPresented || model.isDetailSheetPresented)
            guard model.nav.isLibrary, appearance.showThumbnails || isVisibleDetail,
                  let item = isVisibleDetail ? focused : model.libraryItem(withID: id),
                  let source = item.previewURL, source.isFileURL else {
                sendThumbnail(id: id, data: nil)
                return
            }
            let url = source.resolvingSymlinksInPath()
            if let thumbnailRoot, !url.path.hasPrefix(thumbnailRoot.path + "/") {
                sendThumbnail(id: id, data: nil)
                return
            }
            if let cached = thumbnailCache.object(forKey: url as NSURL) {
                sendThumbnail(id: id, data: cached as String)
                return
            }
            guard !failedThumbnails.contains(url) else {
                sendThumbnail(id: id, data: nil)
                return
            }
            thumbnailWaiters[url, default: []].insert(id)
            if scheduledThumbnails.insert(url).inserted {
                queuedThumbnails.append(url)
                startThumbnailLoads()
            }
        }

        private func sendThumbnail(id: String, data: String?) {
            guard ready else { return }
            pendingThumbnails.append(Thumbnail(revision: thumbnailRevision, id: id, data: data))
            guard !thumbnailFlushScheduled else { return }
            thumbnailFlushScheduled = true
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(12)) { [weak self] in
                guard let self else { return }
                self.thumbnailFlushScheduled = false
                let thumbnails = self.pendingThumbnails
                self.pendingThumbnails.removeAll(keepingCapacity: true)
                guard let webView = self.webView, self.ready, !thumbnails.isEmpty else { return }
                self.send(thumbnails, to: webView, method: "pkdThumbnails")
            }
        }

        private func startThumbnailLoads() {
            while activeThumbnailLoads < 2 && !queuedThumbnails.isEmpty {
                let url = queuedThumbnails.removeFirst()
                activeThumbnailLoads += 1
                let revision = thumbnailRevision
                let load = Task.detached(priority: .utility) { Self.jpegDataURI(url: url) }
                Task { [weak self] in
                    let data = await load.value
                    guard let self else { return }
                    self.activeThumbnailLoads -= 1
                    guard revision == self.thumbnailRevision else {
                        self.startThumbnailLoads()
                        return
                    }
                    self.scheduledThumbnails.remove(url)
                    let recipients = self.thumbnailWaiters.removeValue(forKey: url) ?? []
                    if let data {
                        self.thumbnailCache.setObject(data as NSString, forKey: url as NSURL, cost: data.utf8.count)
                        for id in recipients { self.sendThumbnail(id: id, data: data) }
                    } else {
                        self.failedThumbnails.insert(url)
                        for id in recipients { self.sendThumbnail(id: id, data: nil) }
                    }
                    self.startThumbnailLoads()
                }
            }
        }

        private nonisolated static func jpegDataURI(url: URL) -> String? {
            guard let image = ThumbnailLoader.thumbnail(for: url, maxPixel: 480) else { return nil }
            let data = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)
            else { return nil }
            CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.82] as CFDictionary)
            guard CGImageDestinationFinalize(destination) else { return nil }
            return "data:image/jpeg;base64," + data.base64EncodedString()
        }
    }
}

private struct Choice: Encodable, Equatable {
    let id: String
    let label: String
    let count: Int?
}

private struct Item: Encodable, Equatable {
    let id: String
    let title: String
    let kind: String
    let subtitle: String
    let sizeText: String
    let xray: Bool
    let favorite: Bool
    let hasResult: Bool
    let canExtract: Bool
    let resultLabel: String?
}

private struct Thumbnail: Encodable {
    let revision: UInt64
    let id: String
    let data: String?
}

private struct SurfaceSnapshot<Value: Encodable & Equatable>: Encodable, Equatable {
    let value: Value
    let dark: Bool
    let reducedMotion: Bool
    let accent: String
    let fontScale: String
}

private struct Confirmation: Encodable, Equatable {
    let title: String
    let message: String
    let action: String
}

private struct TaskState: Encodable, Equatable {
    let id: String
    let title: String
    let state: String
    let label: String
}

private struct ExportRequest {
    let requestID: String
    let previousJobs: Set<UUID>
    let confirmationID: UUID?
}

private struct ExportReceipt: Encodable, Equatable {
    let requestID: String
    let outcome: String
    let jobIDs: [String]
}

private struct WorkspaceUpdate: Encodable {
    let state: Snapshot
    let items: [Item]?
}

private struct Snapshot: Encodable, Equatable {
    let route: String
    let sourceSummary: String
    let filteringSource: Bool
    let offlineLibraries: Int
    let exportContent: String
    let selected: [String]
    let exportCount: Int
    let alreadyQueued: Int
    let exportFilter: String
    let searchRevision: UInt64
    let emptyMessage: String
    let xrayNotice: String?
    let multiSelecting: Bool
    let focused: Item?
    let query: String
    let filter: String
    let sort: String
    let sorts: [Choice]
    let filters: [Choice]
    let xray: Bool
    let inspector: Bool
    let inspectorState: ReferenceInspectorSnapshot?
    let compactDetail: Bool
    let sidebar: Bool
    let compactGrid: Bool
    let operations: ReferenceOperationsSnapshot?
    let scanning: Bool
    let thumbnailRevision: UInt64
    let busy: Bool
    let jobs: [TaskState]
    let canExport: Bool
    let pendingConfirmation: Bool
    let exportReceipt: ExportReceipt?
    let confirmation: Confirmation?
    let notice: String?
    let dark: Bool
    let reducedMotion: Bool
    let accent: String
    let fontScale: String
    let highContrast: Bool
    let reduceTransparency: Bool
    let showThumbnails: Bool
    let dropping: Bool
    let hiddenSelection: Int
    let queueCount: Int
}
