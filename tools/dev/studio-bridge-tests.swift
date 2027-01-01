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
        let defaults = UserDefaults.standard
        defaults.set(a.path,forKey:"pkd.libraryRoot")
        defaults.set(false,forKey:"pkd.openFinderWhenDone")
        let app = AppModel()
        defer { app.queue.terminateAllChildren(); app.history.flush() }
        let bridge = ReferenceLibraryView.Coordinator(model:app,appearance:AppearanceSettings(),
            accessibility:AccessibilitySettings(), indexURL:index, surface:.workspace,galleryRequest:nil)
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.userContentController.add(bridge, name:"pkd")
        let view = WKWebView(frame:CGRect(x:0,y:0,width:1100,height:740),configuration:config)
        view.navigationDelegate = bridge
        bridge.webView = view
        view.loadFileURL(index, allowingReadAccessTo:index.deletingLastPathComponent())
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
        app.settings.libraryRoot = b
        app.refresh()
        try await wait("latest library") { !app.isScanning && app.items.map(\.title) == ["B"] }
        try await wait("initial web state") { try await js("document.querySelector('.wallpaper-card')?.title === 'B'") }
        app.updateLibraries([a])
        try await wait("multiple sources") { !app.isScanning && app.items.count == 2 }
        try await wait("rendered cards") { try await js("document.querySelectorAll('.wallpaper-card').length === 2") }
        try await click("[aria-label=\"管理素材库\"]")
        try await wait("library panel") { app.studioPanel?.id == "libraries" }
        app.showLibrary(a.path)
        try await wait("scoped rows") { try await js("document.querySelectorAll('.wallpaper-card').length === 1 && document.querySelector('.wallpaper-card').title === 'A'") }
        try await click(".wallpaper-card")
        try await click("[aria-label=\"预览包内容\"]")
        try await wait("preview") { app.studioPanel?.id.hasPrefix("preview-") == true }
        guard let preview = app.studioPanel else { throw Assertion(detail: "missing preview") }
        for panel in [StudioPanel.libraries, .rules, preview] {
            let host = NSHostingView(rootView: StudioSheet(panel: panel).environmentObject(app))
            let size = host.fittingSize
            guard size.width > 0 && size.height > 0 && size.width.isFinite && size.height.isFinite else {
                throw Assertion(detail: panel.id)
            }
            checks += 1
        }
        app.studioPanel = nil
        try await click("[aria-label=\"图片导出规则\"]")
        try await wait("rules panel") { app.studioPanel?.id == "rules" }
        var rules = ExportPreferences()
        rules.rules.largestOnly = true
        rules.quality = .original
        rules.cleanStaticLayers = false
        app.applyExportPreferences(rules)
        try await wait("preferences") { app.queue.batchRules.largestOnly && app.queue.sceneQuality == .original && !app.queue.cleanStaticLayers }
        app.settings.confirmBeforeStart = false
        app.requestExtraction(imageOnly:true,sceneImageContent:.parts)
        guard app.pendingConfirm != nil else { throw Assertion(detail:"filters must be visible before export") }
        app.pendingConfirm = nil
        app.queue.pause()
        app.performExtraction(app.extractableSelection, imageOnly:true,sceneImageContent:.parts)
        app.nav = .queue
        try await wait("queued task") { app.queue.jobs.count == 1 && app.queue.activeCount == 0 }
        try await wait("resume") {
            try await js("(()=>{const b=Array.from(document.querySelectorAll('.operation-actions button')).find(b=>b.textContent==='继续'); if(!b)return false; b.click();return true})()")
        }
        try await wait("filtered image output") {
            app.queue.activeCount == 0 && app.queue.jobs.first?.exportedImages?.files.count == 1
        }
        try await wait("frozen static cleanup") { app.queue.jobs.first?.cleanStaticLayers == false }
        try await wait("queue details") { try await js("document.querySelector('.operation-job')?.textContent.includes('筛除') === true") }
        app.onlyXRay = true
        app.importWallpapers([pkg])
        try await wait("import clears incompatible filters") { !app.isImporting && !app.onlyXRay && app.focusedItem?.id.hasPrefix("local-") == true }
        print("✅ WebKit bridge and app workflows (\(checks) checks)")
    }
}
