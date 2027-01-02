import Foundation
import AppKit
import PKDKit
import SwiftUI

// Test production views, commands and the real unpacker without activating any windows.
@main
struct NativeUITests {
    struct Assertion: Error { let detail: String }
    @MainActor static func main() async {
        do { try await test() }
        catch { print("❌ \(error)"); exit(1) }
    }

    @MainActor static func test() async throws {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        guard CommandLine.arguments.count == 3,
              StorageScanner.canonicalPath(home) == StorageScanner.canonicalPath(URL(fileURLWithPath: CommandLine.arguments[1])),
              fm.fileExists(atPath: home.appendingPathComponent(".pkd-test").path) else {
            throw Assertion(detail: "requires isolated test home")
        }
        NSApplication.shared.setActivationPolicy(.prohibited)
        let pkg = URL(fileURLWithPath: CommandLine.arguments[2])
        let a = home.appendingPathComponent("A"), b = home.appendingPathComponent("B")
        for root in [a,b] {
            let folder = root.appendingPathComponent("123")
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            try fm.copyItem(at: pkg, to: folder.appendingPathComponent("scene.pkg"))
            try Data("{\"type\":\"scene\",\"title\":\"\(root.lastPathComponent)\"}".utf8)
                .write(to: folder.appendingPathComponent("project.json"))
        }
        let suite = "app.native-ui." + UUID().uuidString
        guard let defaults = UserDefaults(suiteName: suite) else { throw Assertion(detail: "isolated defaults") }
        defer { defaults.removePersistentDomain(forName: suite) }
        let app = AppModel(defaults: defaults)
        guard app.firstRunStep == .fileAccess else { throw Assertion(detail: "fresh isolated defaults") }
        app.agreeToFileAccess()
        app.firstRunChoices.libraryRoot = a
        defer { app.queue.terminateAllChildren(); app.history.flush() }
        let appearance = AppearanceSettings(defaults: defaults)
        let accessibility = AccessibilitySettings()
        var checks = 0
        func expect(_ value: Bool, _ detail: String) throws {
            guard value else { throw Assertion(detail: detail) }
            checks += 1
        }
        func wait(_ detail: String, _ predicate: () async throws -> Bool) async throws {
            for _ in 0..<100 {
                if try await predicate() { checks += 1; return }
                try await Task.sleep(nanoseconds:70_000_000)
            }
            print("Queue status", app.queue.jobs.map { $0.state.label })
            throw Assertion(detail: detail)
        }
        @MainActor func render<V: View>(_ view: V, width: CGFloat, height: CGFloat, name: String) async throws {
            let host = NSHostingController(rootView: view.environmentObject(app)
                .environmentObject(appearance).environmentObject(accessibility))
            let size = NSSize(width: width, height: height)
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                                  styleMask: [.titled, .resizable, .closable, .fullSizeContentView],
                                  backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.titleVisibility = .hidden
            window.toolbarStyle = .unified
            window.contentViewController = host
            window.setContentSize(size)
            defer { window.contentViewController = nil; window.close() }
            try await Task.sleep(nanoseconds: 150_000_000)
            host.view.layoutSubtreeIfNeeded()
            try expect(!window.isVisible && !window.isKeyWindow &&
                       host.view.bounds.width > 0 && host.view.bounds.height > 0, "offscreen layout \(name)")
        }

        @MainActor func testExportButton(_ items: [WallpaperItem]) async throws -> CGFloat {
            let host = NSHostingView(rootView: NativeExportButton(items: items).environmentObject(app))
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 240, height: 60),
                                  styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            defer { window.contentView = nil; window.close() }
            try await Task.sleep(nanoseconds: 100_000_000)
            host.layoutSubtreeIfNeeded()
            func menu(in view: NSView) -> NSPopUpButton? {
                if let button = view as? NSPopUpButton { return button }
                for child in view.subviews {
                    if let result = menu(in: child) { return result }
                }
                return nil
            }
            guard let arrow = menu(in: host) else { throw Assertion(detail: "missing export pull-down") }
            try expect(arrow.bounds.width >= 32 && arrow.bounds.height >= 30, "disclosure fills export segment")
            for dy in [-10.0, 0.0, 10.0] {
                let point = arrow.convert(NSPoint(x: arrow.bounds.midX, y: arrow.bounds.midY + dy), to: host)
                let hit = host.hitTest(host.convert(point, to: host.superview))
                try expect(hit === arrow || hit?.isDescendant(of: arrow) == true, "disclosure edge hit \(dy)")
            }
            let choices = arrow.itemArray.dropFirst()
            try expect(choices.map(\.title) == SceneImageContent.exportChoices.map(\.title), "two pull-down choices")
            if items.isEmpty {
                arrow.menu?.performActionForItem(at: 2)
                try expect(app.settings.sceneImageContent == .both && app.pendingConfirm == nil, "menu changes mode only")
                arrow.menu?.performActionForItem(at: 1)
                try expect(app.settings.sceneImageContent == .complete, "menu restores complete")
            }
            return host.fittingSize.width
        }

        // A 900 pt window with a sidebar used to push Export into the overflow menu.
        let layouts: [(CGFloat, Bool, LibraryToolbarLayout)] = [
            (640.0, true, LibraryToolbarLayout.compact), (850.0 - 196, false, .compact),
            (900.0 - 196, false, .text), (900.0 - 248, false, .compact),
            (975.0 - 196, false, .standard), (1120.0 - 196, false, .wide),
            (1120.0 - 248, false, .standard), (1120.0, true, .wide)
        ]
        for (span, hidden, expected) in layouts {
            try expect(LibraryToolbarLayout(columnWidth: span, sidebarHidden: hidden) == expected,
                       "toolbar presentation at \(span) points, hidden=\(hidden)")
        }
        try expect(SceneImageContent.exportChoices == [.complete, .both], "two export choices")
        try expect(SceneImageContent.parts.exportChoice == .both, "migrate previous parts-only mode")
        try await render(FirstRunGuide(model: app), width: 820, height: 620, name: "setup")
        app.firstRunChoices.sceneImageContent = .both
        app.completeFirstRun()
        try expect(app.isReady && app.settings.sceneImageContent == .both, "onboarding")
        try expect(!app.settings.openFinderWhenDone, "Finder opt-in only")
        app.setExportChoice(.complete)
        for pane in [SettingsView.Pane.general, .appearance, .advanced] {
            try await render(SettingsView(initialTab: pane), width: 560, height: 448, name: pane.title)
        }
        appearance.showThumbnails = false
        try expect(!AppearanceSettings(defaults: defaults).showThumbnails, "list saved")
        appearance.showThumbnails = true
        try expect(AppearanceSettings(defaults: defaults).showThumbnails, "grid saved")
        appearance.motionMode = .reduced
        try expect(appearance.reducesMotion(system: false), "reduced motion")
        appearance.motionMode = .system
        try expect(appearance.reducesMotion(system: true), "system motion always wins")
        appearance.thumbnailSize = 480
        try expect(appearance.thumbnailSize == 380, "largest preset")
        appearance.density = .standard
        let grid = WallpaperGridLayout(width: 900, target: appearance.thumbnailSize, compact: false, list: false)
        try expect(grid.columnCount == 3 && grid.tileWidth > 280, "three columns")
        try expect(grid.destination(from: 2, count: 5, key: .downArrow) == 4, "incomplete row")
        try expect(grid.destination(from: 1, count: 5, key: .upArrow) == nil, "first row")
        let small = WallpaperGridLayout(width: 590, target: 254, compact: false, list: false)
        try expect(small.columnCount == 2, "narrow grid")
        let list = WallpaperGridLayout(width: 900, target: 254, compact: false, list: true)
        try expect(list.columnCount == 1 && list.destination(from: 0, count: 2, key: .downArrow) == 1, "list keys")
        app.settings.libraryRoot = b
        app.refresh()
        try await wait("latest library") { !app.isScanning && app.items.map(\.title) == ["B"] }
        app.updateLibraries([a])
        try await wait("multiple sources") { !app.isScanning && app.items.count == 2 }
        try await render(RootView(), width: 1120, height: 750, name: "workspace")
        try await render(RootView(), width: 900, height: 650, name: "text controls")
        try await render(RootView(), width: 640, height: 520, name: "compact")
        app.noteWindowWidth(640)
        try expect(app.compactDetailMode && app.columnVisibility == .detailOnly, "narrow layout")
        app.noteWindowWidth(790)
        try expect(app.columnVisibility == .detailOnly, "prevent oscillation")
        app.noteWindowWidth(1120)
        try expect(!app.compactDetailMode && app.columnVisibility == .all, "restore sidebar")
        app.libraryWindow = nil
        app.openLibraryManagement()
        try expect(app.studioPanel?.id == "libraries", "library panel")
        app.studioPanel = nil
        app.selectAllInCurrentContext()
        try expect(app.selection.count == 2, "select all across sources")
        let bankFolder = pkg.deletingLastPathComponent().appendingPathComponent("bank")
        let bank = LibraryScanner().makeItem(folder: bankFolder)
        let art = await PreviewArtwork.shared.load(for: bank)
        try expect(art?.width == 1 && art?.height == 1, "bounded first frame without extraction")
        let gridArt = ThumbnailLoader.gridThumbnail(for: bank.previewURL!, maxPixel: 512)
        let smaller = ThumbnailLoader.gridThumbnail(for: bank.previewURL!, maxPixel: 256)
        try expect(gridArt != nil && gridArt === smaller, "reuse larger grid thumbnails")
        try expect(art === gridArt, "cover and gallery reuse a native-size first frame")
        ThumbnailLoader.clearCache()
        let reloaded = ThumbnailLoader.gridThumbnail(for: bank.previewURL!, maxPixel: 512)
        try expect(reloaded?.width == 1 && reloaded?.height == 1, "correct thumbnail after cache purge")
        let cachedIndex = PackageInfoCache(directory: home.appendingPathComponent("info"))
        func openBank(_ purpose: PackagePreview.Purpose, quality: SceneRenderQuality = .high) async throws -> PackagePreview {
            try await PackagePreview.open(item: bank, engineURL: app.queue.engineURL,
                                          quality: quality, temporaryBase: home, purpose: purpose,
                                          packageInfoCache: cachedIndex)
        }
        let fast = try await openBank(.display)
        let warmedByEngine = await cachedIndex.load(for: bank.pkgURL!)
        try expect(warmedByEngine == nil, "standard indexed bank avoids separate engine inspection")
        let warm = try await openBank(.display)
        let full = try await openBank(.allAssets)
        try expect(fast.deferredAssets && fast.images.count == 1 && warm.deferredAssets, "static dependency-only render")
        try expect(!full.deferredAssets && full.images.count == 10, "asset browser keeps all textures")
        guard let firstScene = fast.sceneURL, let reusedScene = warm.sceneURL, let allScene = full.sceneURL else {
            throw Assertion(detail: "expected a scene from every preview path")
        }
        let retained = try fm.contentsOfDirectory(atPath: firstScene.deletingLastPathComponent().path)
        try expect(retained == [firstScene.lastPathComponent], "display lease retains only the rendered scene")
        let png = try Data(contentsOf: firstScene)
        let warmPNG = try Data(contentsOf: reusedScene)
        let fullPNG = try Data(contentsOf: allScene)
        try expect(png == warmPNG && png == fullPNG, "static, cached and full outputs match")
        PackagePreview.clearStillCache()
        try expect(try Data(contentsOf: reusedScene) == png, "clearing the cache preserves active previews")
        let original = try await openBank(.display, quality: .original)
        try expect(original.images.first?.image?.width == 100, "cache respects requested quality")
        let oldSource = bankFolder.appendingPathComponent("scene.pkg")
        // A trailing payload outside the declared ranges must invalidate both
        // the previously cached still and the indexed shortcut. The normal
        // engine can either reject the package or validate and extract it.
        var altered = try Data(contentsOf: oldSource)
        altered.append(0)
        try altered.write(to: oldSource, options: .atomic)
        let fallback = try? await openBank(.display, quality: .original)
        let checked = await cachedIndex.load(for: oldSource)
        try expect(fallback == nil || checked != nil, "unclaimed payload forces full engine validation")
        try fm.removeItem(at: oldSource)
        try fm.copyItem(at: pkg, to: oldSource)
        let replaced = try await openBank(.display)
        try expect(!replaced.deferredAssets && replaced.images.count == 2, "replacement invalidates still and index")
        let sample = app.filteredItems[0]
        let emptyWidth = try await testExportButton([])
        let singleWidth = try await testExportButton([sample])
        let batchWidth = try await testExportButton(Array(repeating: sample, count: 120))
        try expect(emptyWidth == singleWidth && singleWidth == batchWidth && emptyWidth > 0,
                   "toolbar width is independent of export count")
        try expect(app.contextExportTargets(for: sample).map(\.id) == app.filteredItems.map(\.id),
                   "context menu respects the visible batch")
        try expect(app.contextExportTitle(for: sample) == "导出所选 2 张壁纸", "context count")
        app.settings.confirmBeforeStart = true
        app.requestExtraction(for: app.contextExportTargets(for: sample))
        try expect(app.pendingConfirm?.items.count == 2 && app.pendingConfirm?.actionTitle == "导出 2 张壁纸",
                   "multi-item confirmation count")
        app.pendingConfirm = nil
        app.searchText = "A"
        try expect(app.hiddenSelectionCount == 1 && app.visibleIndex(of: sample.id) == 0, "visible index after search")
        try expect(app.extractableSelection.count == 1 && app.focusedItem?.title == "A", "visible only")
        try expect(app.contextExportTitle(for: sample) == "导出所选 1 张壁纸" &&
                   app.contextExportTargets(for: sample).map(\.title) == ["A"], "context excludes hidden selections")
        app.onlyXRay = true
        try expect(app.extractableSelection.isEmpty && app.focusedItem == nil, "X-Ray excludes absent items")
        app.clearLibraryFilters()
        try expect(app.extractableSelection.count == 2 && app.hiddenSelectionCount == 0, "hidden selection restored")
        app.searchText = "a"
        try expect(app.filteredItems.map(\.title) == ["A"], "case insensitive search")
        app.searchText = "123"
        try expect(app.filteredItems.count == 2, "numeric workshop ID search")
        app.clearLibraryFilters()
        let first = app.filteredItems[0], last = app.filteredItems[1]
        app.selectWallpaper(first.id, extend: false, range: false, fromGrid: true)
        let outside = app.contextExportTargets(for: last)
        try expect(outside.map(\.id) == [last.id], "right click on unselected item")
        app.requestExtraction(for: [last])
        try expect(app.pendingConfirm?.items.map(\.id) == [last.id] && app.selection == [first.id],
                   "single-item shortcut preserves selection")
        app.pendingConfirm = nil
        app.selectWallpaper(last.id, extend: false, range: true, fromGrid: true)
        try expect(app.selection.count == 2, "shift-select range")
        app.isMultiSelecting = true
        app.moveGridFocus(from: last.id, to: first.id, extending: false)
        try expect(app.selection.count == 2, "arrows preserve multi-selection")
        app.isMultiSelecting = false
        app.searchText = last.title
        app.clearHiddenSelection()
        try expect(app.selection == [last.id] && app.selectionAnchor == last.id, "remove hidden anchor")
        app.clearLibraryFilters()
        app.noteWindowWidth(640)
        app.toggleInspector()
        try expect(app.isDetailSheetPresented && !app.isInspectorPresented, "compact inspector")
        app.noteWindowWidth(1120)
        try expect(!app.isDetailSheetPresented && app.isInspectorPresented, "transfer compact inspector to sidebar")
        app.setInspectorPresented(false)
        app.toggleFavorite(first)
        app.navigateLibrary(.favorites)
        try expect(app.filteredItems.map(\.id) == [first.id], "favorites")
        app.markVisited(first)
        app.markVisited(last)
        app.navigateLibrary(.recent)
        let order = app.filteredItems.map(\.id)
        app.openPreview(app.filteredItems.first)
        try expect(app.previewItem?.id == order.first && app.queue.jobs.isEmpty, "preview only")
        try expect(!app.canStepPreview(-1) && app.canStepPreview(1), "preview bounds")
        app.stepPreview(1)
        try expect(app.previewItem?.id == order.last && !app.canStepPreview(1), "stable forward navigation")
        app.settings.confirmBeforeStart = true
        app.requestExtraction()
        try expect(app.pendingConfirm?.items.map(\.id) == [order[1]], "preview targets current image only")
        app.pendingConfirm = nil
        app.stepPreview(-1)
        try expect(app.previewItem?.id == order.first, "stable back navigation")
        app.closePreview()
        app.showLibrary(a.path)
        try expect(app.filteredItems.map(\.title) == ["A"] && app.workspaceTitle == "A", "source scope")
        app.selectAllInCurrentContext()
        try expect(app.selection.count == 1, "scope limits selection")
        app.openPreview(app.focusedItem)
        try expect(app.previewItem?.title == "A" && app.pendingConfirm == nil && app.queue.jobs.isEmpty, "preview without export")
        try await render(RootView(), width: 920, height: 600, name: "preview")
        app.closePreview()
        try expect(app.focusedItem?.title == "A" && app.previewItem == nil, "return to selection")
        app.studioPanel = .rules
        var rules = ExportPreferences()
        rules.rules.largestOnly = true
        rules.rules.only4K = true
        rules.rules.deduplicate = true
        rules.rules.excludeAuxiliary = true
        rules.quality = .original
        rules.cleanStaticLayers = false
        app.applyExportPreferences(rules)
        try await wait("quality preserved, old filters ignored") {
            app.queue.batchRules == BatchRules() && app.queue.sceneQuality == .original && !app.queue.cleanStaticLayers
        }
        app.settings.confirmBeforeStart = true
        app.requestExtraction()
        guard app.pendingConfirm?.sceneImageContent == .complete else { throw Assertion(detail:"wrong confirmation") }
        app.setExportChoice(.both)
        guard app.settings.sceneImageContent == .complete else { throw Assertion(detail:"changed during confirmation") }
        app.pendingConfirm = nil
        app.settings.confirmBeforeStart = false
        app.queue.pause()
        app.requestExtraction()
        try expect(app.queue.jobs.first?.sceneImageContent == .complete, "first mode enqueued")
        try expect(app.contextExportTargets(for: first).isEmpty &&
                   app.contextExportTitle(for: first) == "已在导出队列中", "context excludes queued items")
        app.showLibrary()
        app.selectAllInCurrentContext()
        try expect(app.contextExportTargets(for: first).map(\.title) == ["B"] &&
                   app.contextExportTitle(for: first) == "导出所选 1 张壁纸", "context excludes only matching queued jobs")
        app.showLibrary(a.path)
        app.selectAllInCurrentContext()
        app.requestExtraction()
        try expect(app.queue.jobs.count == 1 && app.extractableSelection.isEmpty, "repeated request ignored")
        app.alertMessage = nil
        app.setExportChoice(.both)
        try expect(app.settings.sceneImageContent == .both &&
            SettingsStore(defaults: defaults).sceneImageContent == .both, "choice saved")
        app.setExportChoice(.parts)
        try expect(app.settings.sceneImageContent == .both, "legacy UI mode rejected")
        app.requestExtraction()
        try expect(app.queue.jobs.count == 2 && app.queue.jobs.last?.sceneImageContent == .both, "second mode enqueued")
        app.nav = .queue
        try expect(app.queue.activeCount == 0 && app.queue.isPaused, "queue paused")
        app.queue.resume()
        try await wait("one image and all parts plus composite") {
            app.queue.activeCount == 0 && app.queue.jobs.first?.exportedImages?.files.count == 1 &&
            app.queue.jobs.last?.exportedImages?.files.count == 2 &&
            app.queue.jobs.allSatisfy { $0.exportedImages?.sceneFilename != nil }
        }
        let previewSource = app.queue.jobs[0].item
        let openPackage = try await PackagePreview.open(item: previewSource, engineURL: app.queue.engineURL,
            cleanStaticLayers: app.batch.cleanStaticLayers, quality: app.batch.quality, temporaryBase: home)
        guard let asset = openPackage.images.first(where: { $0.role == "场景整图" }),
              let queued = app.queue.jobs[0].resultDirectory else { throw Assertion(detail:"two saved routes") }
        let saved = try await openPackage.save(ids: [asset.id], to: home)
        let regular = try ExportedImage.scan(directory:queued)
        let manuallySaved = try ExportedImage.scan(directory:saved)
        guard regular.count == 1, manuallySaved.count == 1, regular[0].width == 100, regular[0].height == 80,
              try Data(contentsOf:regular[0].url) == Data(contentsOf:manuallySaved[0].url) else {
            throw Assertion(detail:"same size and identical bytes on original quality")
        }
        checks += 1
        try await wait("frozen static cleanup") { app.queue.jobs.first?.cleanStaticLayers == false }
        try await wait("static success is not retryable") { app.queue.jobs.allSatisfy { $0.state == .succeeded && !$0.canRetry } }
        let zoom = NativeImageZoom()
        await zoom.load(regular[0].url, in: queued)
        try expect(zoom.pixels != nil && zoom.renderedURL == regular[0].url, "native image decoding")
        zoom.resize(CGSize(width: 400, height: 320), displayScale: 2)
        zoom.actualSize()
        try expect(zoom.pixelScale == 1 && zoom.displayedSize == CGSize(width: 50, height: 40), "Retina pixel mapping")
        zoom.adjust(2)
        try expect(zoom.pixelScale == 2, "zoom in")
        zoom.fit()
        try expect(zoom.pixelScale == nil, "fit")
        zoom.reset()
        try expect(zoom.pixels == nil && zoom.renderedURL == nil, "release decoded image")
        app.nav = .library(.all)
        app.showLibrary()
        app.exportFilter = .exported
        try await wait("exported status") { app.filteredItems.count == 1 && app.filteredItems[0].title == "A" }
        app.exportFilter = .pending
        try await wait("pending status") { app.filteredItems.count == 1 && app.filteredItems[0].title == "B" }
        app.clearLibraryFilters()
        var reveals = [[URL]]()
        app.revealBatch = { urls in reveals.append(urls) }
        app.settings.openFinderWhenDone = true
        app.performExtraction(app.items)
        try await wait("one callback per user batch") { app.queue.activeCount == 0 && reveals.count == 1 && reveals.first?.count == 2 }
        try expect(app.exportFeedback == "已导出 2 张壁纸", "completed batch feedback")
        app.settings.openFinderWhenDone = false
        app.onlyXRay = true
        app.importWallpapers([pkg])
        try await wait("import clears incompatible filters") { !app.isImporting && !app.onlyXRay && app.focusedItem?.id.hasPrefix("local-") == true }
        app.navigateLibrary(.local)
        try expect(app.filteredItems.count == 1 && app.importedCount == 1, "local sidebar")
        if let item = app.filteredItems.first { app.removeImported(item) }
        try expect(app.nav == .library(.all) && app.importedCount == 0, "last temporary package removed")
        print("✅ Native macOS windows and app workflows (\(checks) checks)")
    }
}
