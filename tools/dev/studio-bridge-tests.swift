import Foundation
import AppKit
import WebKit
import PKDKit
import SwiftUI

// Exercise the real React bundle, native message handler and model without opening a window.
@main
struct StudioBridgeTests {
    struct Assertion: Error { let detail: String }
    @MainActor static func main() async {
        do { try await test() }
        catch { print("❌ \(error)"); exit(1) }
    }

    @MainActor static func test() async throws {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        guard CommandLine.arguments.count == 4,
              StorageScanner.canonicalPath(home) == StorageScanner.canonicalPath(URL(fileURLWithPath: CommandLine.arguments[1])),
              fm.fileExists(atPath: home.appendingPathComponent(".pkd-test").path) else {
            throw Assertion(detail: "requires isolated test home")
        }
        NSApplication.shared.setActivationPolicy(.prohibited)
        let index = URL(fileURLWithPath: CommandLine.arguments[2])
        let pkg = URL(fileURLWithPath: CommandLine.arguments[3])
        let a = home.appendingPathComponent("A"), b = home.appendingPathComponent("B")
        for root in [a,b] {
            let folder = root.appendingPathComponent("123")
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            try fm.copyItem(at: pkg, to: folder.appendingPathComponent("scene.pkg"))
            try Data("{\"type\":\"scene\",\"title\":\"\(root.lastPathComponent)\"}".utf8)
                .write(to: folder.appendingPathComponent("project.json"))
        }
        let suite = "app.studio-bridge." + UUID().uuidString
        guard let defaults = UserDefaults(suiteName: suite) else { throw Assertion(detail: "isolated defaults") }
        defer { defaults.removePersistentDomain(forName: suite) }
        let app = AppModel(defaults: defaults)
        guard app.firstRunStep == .fileAccess else { throw Assertion(detail: "fresh isolated defaults") }
        app.agreeToFileAccess()
        app.firstRunChoices.libraryRoot = a
        defer { app.queue.terminateAllChildren(); app.history.flush() }
        let appearance = AppearanceSettings(defaults: defaults)
        let bridge = ReferenceLibraryView.Coordinator(model:app,appearance:appearance,
            accessibility:AccessibilitySettings(), indexURL:index, surface:.workspace,galleryRequest:nil)
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.userContentController.add(bridge, name:"pkd")
        let view = WKWebView(frame:CGRect(x:0,y:0,width:1100,height:740),configuration:config)
        view.navigationDelegate = bridge
        bridge.webView = view
        defer {
            bridge.stop()
            config.userContentController.removeScriptMessageHandler(forName:"pkd")
            view.stopLoading()
        }
        var checks = 0
        func wait(_ detail: String, _ predicate: () async throws -> Bool) async throws {
            for _ in 0..<100 {
                if try await predicate() { checks += 1; return }
                try await Task.sleep(nanoseconds:70_000_000)
            }
            print("Queue status", app.queue.jobs.map { $0.state.label })
            throw Assertion(detail: detail)
        }
        func js(_ code:String) async throws -> Bool {
            try await view.evaluateJavaScript(code) as? Bool == true
        }
        func click(_ selector: String) async throws {
            try await wait("click " + selector) {
                try await js("(()=>{const el = document.querySelector('\(selector)');if(!el || el.disabled)return false; el.click();return true})()")
            }
        }
        func checkSettings(_ surface: ReferenceLibraryView.Surface) async throws {
            let handler = ReferenceLibraryView.Coordinator(model:app, appearance:appearance,
                accessibility:AccessibilitySettings(), indexURL:index, surface:surface, galleryRequest:nil)
            let c = WKWebViewConfiguration()
            c.websiteDataStore = .nonPersistent()
            c.userContentController.add(handler, name:"pkd")
            c.userContentController.addUserScript(WKUserScript(source:"window.pkdSurface='\(surface.rawValue)'",
                injectionTime:.atDocumentStart,forMainFrameOnly:true))
            let page = WKWebView(frame:CGRect(x:0,y:0,width:600,height:620),configuration:c)
            handler.webView = page
            page.navigationDelegate = handler
            page.loadFileURL(index, allowingReadAccessTo:index.deletingLastPathComponent())
            defer {
                handler.stop()
                c.userContentController.removeScriptMessageHandler(forName:"pkd")
                page.stopLoading()
            }
            try await wait("two choices \(surface.rawValue)") {
                try await page.evaluateJavaScript("""
                  Array.from(document.querySelectorAll('input[name="sceneImageContent"]')).map(x=>x.value).join(',') === 'complete,both'
                    && !document.body.innerText.includes('完整解包') && !document.body.innerText.includes('只导出散件')
                    && document.body.innerText.includes('只导出一张整图') && document.body.innerText.includes('导出全部散件和一张整图')
                  """) as? Bool == true
            }
            if surface == .settings {
                try await wait("compact preference hierarchy") {
                    try await page.evaluateJavaScript("""
                      document.querySelectorAll('details[data-section]').length === 2 &&
                      !document.querySelector('details[open]') &&
                      document.querySelector('.prefs-scroll').scrollHeight <= document.querySelector('.prefs-scroll').clientHeight + 5 &&
                      !document.querySelector('[name="accent"], [name="motionMode"]')
                    """) as? Bool == true
                }
                _ = try await page.evaluateJavaScript("""
                  document.querySelector('details[data-section=advanced]').open=true;
                  document.querySelector('input[name=quality][value=original]').click(); true
                """)
                try await wait("quality binding") { app.queue.sceneQuality == .original && app.batch.quality == .original }
                _ = try await page.evaluateJavaScript("""
                  document.querySelector('details[data-section=advanced]').open=false;
                  document.querySelector('details[data-section=appearance]').open=true;
                  document.querySelector('input[name=libraryPresentation][value=list]').click(); true
                """)
                try await wait("list is selected in both layers") {
                    guard !appearance.showThumbnails else { return false }
                    return try await page.evaluateJavaScript("document.querySelector('input[name=libraryPresentation][value=list]').checked") as? Bool == true
                }
                _ = try await page.evaluateJavaScript("""
                  document.querySelector('input[name=libraryPresentation][value=grid]').click(); true
                """)
                try await wait("grid is selected in both layers") {
                    guard appearance.showThumbnails else { return false }
                    return try await page.evaluateJavaScript("document.querySelector('input[name=libraryPresentation][value=grid]').checked") as? Bool == true
                }
                _ = try await page.evaluateJavaScript("""
                  document.querySelector('input[name=reduceMotion]').click(); true
                """)
                try await wait("motion setting") {
                    guard appearance.reducesMotion(system:false) else { return false }
                    return try await page.evaluateJavaScript("document.querySelector('input[name=reduceMotion]').checked") as? Bool == true
                }
                _ = try await page.evaluateJavaScript("""
                  document.querySelector('input[name=reduceMotion]').click(); true
                """)
                try await wait("system motion always wins") {
                    guard !appearance.reduceMotion && appearance.reducesMotion(system:true) else { return false }
                    return try await page.evaluateJavaScript("!document.querySelector('input[name=reduceMotion]').checked") as? Bool == true
                }
                _ = try await page.evaluateJavaScript("""
                  const opt = v => document.querySelector('input[name=libraryPresentation][value='+v+']');
                  opt('list').click(); opt('grid').click(); opt('list').click(); opt('grid').click(); true
                """)
                try await Task.sleep(nanoseconds:250_000_000)
                try await wait("rapid view switches preserve last intent") {
                    guard appearance.showThumbnails else { return false }
                    return try await page.evaluateJavaScript("document.querySelector('input[name=libraryPresentation][value=grid]').checked") as? Bool == true
                }
            }
            let selected = surface == .firstRun ? "both" : "complete"
            _ = try await page.evaluateJavaScript("document.querySelector('input[name=sceneImageContent][value=\(selected)]').click(); true")
            try await wait("settings changed \(surface.rawValue)") {
                surface == .firstRun ? app.firstRunChoices.sceneImageContent == .both : app.settings.sceneImageContent == .complete
            }
        }
        try await checkSettings(.firstRun)
        app.completeFirstRun()
        try await checkSettings(.settings)
        view.loadFileURL(index, allowingReadAccessTo:index.deletingLastPathComponent())
        try await wait("Finder opt-in only") { !app.settings.openFinderWhenDone }
        app.settings.libraryRoot = b
        app.refresh()
        try await wait("latest library") { !app.isScanning && app.items.map(\.title) == ["B"] }
        try await wait("initial web state") { try await js("document.querySelector('.wallpaper-card')?.title === 'B'") }
        app.updateLibraries([a])
        try await wait("multiple sources") { !app.isScanning && app.items.count == 2 }
        try await wait("rendered cards") { try await js("document.querySelectorAll('.wallpaper-card').length === 2") }
        try await click("[aria-label=\"管理素材库\"]")
        try await wait("library panel") { app.studioPanel?.id == "libraries" }
        app.studioPanel = nil
        _ = try await js("document.querySelector('.export-choices input:checked').focus();window.pkdSelectAll();true")
        try await wait("select all after mode change") { app.selection.count == 2 }
        app.selection = Set(app.items.map(\.id))
        app.searchText = "A"
        try await wait("visible-only selection") { app.extractableSelection.count == 1 && app.focusedItem?.title == "A" }
        try await wait("exact count and hidden warning") { try await js("document.querySelector('.export-now')?.textContent === '导出 1 张' && document.body.innerText.includes('1 张已隐藏')") }
        app.onlyXRay = true
        try await wait("X-Ray excludes absent items") { app.extractableSelection.isEmpty && app.focusedItem == nil }
        app.clearLibraryFilters()
        try await wait("visible again") { app.extractableSelection.count == 2 }
        app.showLibrary(a.path)
        try await wait("scoped rows") { try await js("document.querySelectorAll('.wallpaper-card').length === 1 && document.querySelector('.wallpaper-card').title === 'A'") }
        try await click(".wallpaper-card")
        try await wait("Space opens preview") {
            try await js("document.querySelector('.wallpaper-card')?.dispatchEvent(new KeyboardEvent('keydown',{key:' ',bubbles:true}))===true")
        }
        try await wait("no export on Space") { app.studioPanel?.id.hasPrefix("preview-") == true && app.pendingConfirm == nil && app.queue.jobs.isEmpty }
        app.studioPanel = nil
        _ = try await js("document.querySelector('.wallpaper-card')?.dispatchEvent(new MouseEvent('dblclick',{bubbles:true}))===true")
        try await wait("double click previews only") { app.studioPanel?.id.hasPrefix("preview-") == true && app.pendingConfirm == nil && app.queue.jobs.isEmpty }
        app.studioPanel = nil
        try await click("[aria-label=\"预览包内容\"]")
        try await wait("preview") { app.studioPanel?.id.hasPrefix("preview-") == true }
        guard let preview = app.studioPanel else { throw Assertion(detail: "missing preview") }
        for panel in [StudioPanel.libraries, .rules, preview] {
            let host = NSHostingView(rootView: StudioSheet(panel: panel).environmentObject(app).environmentObject(appearance))
            let size = host.fittingSize
            guard size.width > 0 && size.height > 0 && size.width.isFinite && size.height.isFinite else {
                throw Assertion(detail: panel.id)
            }
            checks += 1
        }
        app.studioPanel = nil
        try await wait("exactly two inline choices") {
            try await js("document.querySelectorAll('.export-choices input').length===2 && document.querySelector('.export-choices input:checked')?.value === 'complete'")
        }
        view.setFrameSize(.init(width:800,height:620))
        try await wait("compact layout") {
            try await js("document.querySelector('.export-bar').scrollWidth <= document.querySelector('.export-bar').clientWidth + 1")
        }
        view.setFrameSize(.init(width:1100,height:740))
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
        try await wait("first mode enqueued") { app.queue.jobs.first?.sceneImageContent == .complete }
        app.requestExtraction()
        try await wait("repeated request cannot duplicate pending job") { app.queue.jobs.count == 1 && app.extractableSelection.isEmpty }
        try await click(".export-choices input[value=both]")
        try await wait("choice saved") {
            app.settings.sceneImageContent == .both && SettingsStore(defaults: defaults).sceneImageContent == .both
        }
        app.setExportChoice(.parts)
        try await wait("legacy UI mode rejected") { app.settings.sceneImageContent == .both }
        try await click(".export-bar .primary-action")
        try await wait("second mode enqueued") { app.queue.jobs.count == 2 && app.queue.jobs.last?.sceneImageContent == .both }
        app.nav = .queue
        try await wait("queued task") { app.queue.jobs.count == 2 && app.queue.activeCount == 0 }
        try await wait("resume") {
            try await js("(()=>{const b=Array.from(document.querySelectorAll('.operation-actions button')).find(b=>b.textContent==='继续'); if(!b)return false; b.click();return true})()")
        }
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
        try await wait("queue details") { try await js("document.querySelectorAll('.operation-job').length===2 && !document.querySelector('.operation-job')?.textContent.includes('筛除')") }
        try await wait("static success is not retryable") { app.queue.jobs.allSatisfy { $0.state == .succeeded && !$0.canRetry } }
        try await wait("only completed rows") {
            try await js("document.querySelectorAll('.operation-status[data-state=succeeded]').length===2 && !Array.from(document.querySelectorAll('.operation-actions button')).some(b=>b.textContent==='重试')")
        }
        _ = try await js("Array.from(document.querySelectorAll('.queue-filters button')).find(b=>b.textContent==='需处理').click();true")
        try await wait("no static false alarms") { try await js("document.querySelectorAll('.operation-job').length === 0") }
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
        app.settings.openFinderWhenDone = false
        app.onlyXRay = true
        app.importWallpapers([pkg])
        try await wait("import clears incompatible filters") { !app.isImporting && !app.onlyXRay && app.focusedItem?.id.hasPrefix("local-") == true }
        print("✅ WebKit bridge and app workflows (\(checks) checks)")
    }
}
