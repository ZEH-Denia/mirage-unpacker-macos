import SwiftUI
import PKDKit

@main
struct PKDApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var model = AppModel()
    @StateObject private var appearance = AppearanceSettings()
    @StateObject private var accessibility = AccessibilitySettings()
    @StateObject private var updater = AppUpdater()

    init() {
        // Older builds overrode the system preference in the app's own domain.
        let defaults = UserDefaults.standard
        if let id = Bundle.main.bundleIdentifier,
           defaults.persistentDomain(forName: id)?["AppleShowScrollBars"] as? String == "WhenScrolling" {
            defaults.removeObject(forKey: "AppleShowScrollBars")
        }

        // 1.3.0 及更早版本的皮肤参数已废弃
        AppearanceSettings.purgeLegacyKeys()
    }

    var body: some Scene {
        Window(mainWindowTitle, id: "library") {
            Group {
                if model.isReady {
                    RootView()
                } else {
                    FirstRunGuide(model: model)
                }
            }
                .environmentObject(model)
                .environmentObject(appearance)
                .environmentObject(accessibility)
                .onAppear { appearance.applyTheme() }
                .alert(item: $updater.failure) { failure in
                    Alert(
                        title: Text("更新未能完成"),
                        message: Text(failure.message),
                        primaryButton: .default(Text("前往 GitHub 手动下载")) {
                            updater.openGitHubReleases()
                        },
                        secondaryButton: .cancel(Text("关闭"))
                    )
                }
        }
        .defaultSize(width: 1120, height: 750)
        .windowToolbarStyle(.unified(showsTitle: false))
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(after: .appInfo) {
                Button("检查更新…") {
                    updater.checkForUpdates()
                }
                .disabled(!model.isReady)
            }

            CommandGroup(after: .newItem) {
                Button("打开壁纸包…") { model.chooseLocalPackages() }
                    .keyboardShortcut("o", modifiers: .command)
                    .disabled(!model.isReady || model.previewItem != nil || model.isImporting)
                Button("预览壁纸") { model.openPreview(model.focusedItem) }
                    .keyboardShortcut("p", modifiers: [.command, .option])
                    .disabled(!model.isReady || model.previewItem != nil || model.focusedItem?.isExtractable != true)
                Button("管理素材库…") { model.openLibraryManagement() }
                    .disabled(!model.isReady)
                Button("合成画质…") { model.studioPanel = .rules }
                    .disabled(!model.isReady || model.studioPanel != nil || model.pendingConfirm != nil || model.exportGallery != nil)
                Button("刷新素材库") {
                    model.refreshCurrentContext()
                }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(!model.isReady)

                Button(model.extractionActionTitle) {
                    model.requestExtraction()
                }
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(!model.isReady || model.previewItem == nil && model.extractableSelection.isEmpty)

                Divider()

                Button("打开保存文件夹") {
                    if let item = (model.previewItem ?? model.focusedItem) {
                        model.openOutput(for: item)
                    }
                }
                .keyboardShortcut("o", modifiers: [.command, .shift])
                .disabled(!model.isReady || (model.previewItem ?? model.focusedItem).map { model.history.entry(for: $0.id) != nil } != true)

                Button("在 Finder 中显示") {
                    if let item = (model.previewItem ?? model.focusedItem) {
                        model.revealInFinder(item.pkgURL ?? item.folderURL)
                    }
                }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(!model.isReady || model.previewItem == nil && model.focusedItem == nil)
            }

            CommandGroup(after: .help) {
                Button("打开诊断日志文件夹") { model.openDiagnosticLogs() }
                    .disabled(!model.isReady)
            }

            CommandGroup(before: .pasteboard) {
                if case .library = model.nav {
                    Button("全选壁纸") {
                        if let editor = NSApp.keyWindow?.firstResponder as? NSTextView {
                            editor.selectAll(nil)
                        } else if model.previewItem == nil && NSApp.keyWindow === model.libraryWindow {
                            model.selectAllInCurrentContext()
                        }
                    }
                    .keyboardShortcut("a", modifiers: .command)
                    .disabled(!model.isReady)
                }
            }

            CommandMenu("任务") {
                Button(model.queue.isPaused ? "继续队列" : "暂停队列") {
                    if model.queue.isPaused { model.queue.resume() } else { model.queue.pause() }
                }.disabled(!model.isReady || !(model.queue.canPause || model.queue.isPaused))

                Button("重试失败任务") { model.queue.retryAllFailed() }
                    .disabled(!model.isReady || model.queue.retryableFailedCount == 0)

                Button("清除已完成任务") { model.queue.removeFinished() }
                    .disabled(!model.isReady || !model.queue.jobs.contains { $0.state.isTerminal })

                Divider()

                Button("取消全部任务") { model.queue.cancelAll() }
                    .keyboardShortcut(".", modifiers: .command)
                    .disabled(!model.isReady || !model.queue.jobs.contains(where: { $0.state.canCancel }))
            }

            CommandGroup(after: .pasteboard) {
                Button("搜索壁纸") { model.searchFocusRequest &+= 1 }
                    .keyboardShortcut("f", modifiers: .command)
                    .disabled(!model.isReady || !model.nav.isLibrary || model.previewItem != nil)
            }

            CommandMenu("视图") {
                Button("全部壁纸") { model.navigateLibrary(.all) }
                    .keyboardShortcut("1", modifiers: .command)
                    .disabled(!model.isReady)
                Button("收藏") { model.navigateLibrary(.favorites) }
                    .keyboardShortcut("2", modifiers: .command)
                    .disabled(!model.isReady)
                Button("最近使用") { model.navigateLibrary(.recent) }
                    .keyboardShortcut("3", modifiers: .command)
                    .disabled(!model.isReady)

                Divider()

                Button("队列") { model.nav = .queue }
                    .keyboardShortcut("5", modifiers: .command)
                    .disabled(!model.isReady)
                Button("存储") { model.nav = .storage }
                    .keyboardShortcut("6", modifiers: .command)
                    .disabled(!model.isReady)

                Divider()

                Button(model.isInspectorPresented || model.isDetailSheetPresented ? "隐藏详情" : "显示详情") {
                    model.toggleInspector()
                }
                .keyboardShortcut("l", modifiers: [.command, .option])
                .disabled(!model.isReady || !model.nav.isLibrary || model.previewItem != nil || (model.compactDetailMode && model.focusedItem == nil && !model.isDetailSheetPresented))

                if DevelopmentEnvironment.isDevelopment {
                    Button("清空日志") { model.logController.clear() }
                        .keyboardShortcut("k", modifiers: .command)
                        .disabled(!model.logController.hasContent)
                }

                Button(model.columnVisibility == .detailOnly ? "显示侧栏" : "隐藏侧栏") {
                    model.setColumnVisibility(
                        model.columnVisibility == .detailOnly ? .all : .detailOnly
                    )
                }
                .keyboardShortcut("s", modifiers: [.command, .control])
                .disabled(!model.isReady)
            }
        }

        Settings {
            SettingsView()
                .environmentObject(model)
                .environmentObject(appearance)
                .environmentObject(accessibility)
                .tint(appearance.accentColor)
        }
    }

    private var mainWindowTitle: String {
        return DevelopmentEnvironment.isDevelopment ? "PKD 开发预览" : "PKD 解包器"
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    func applicationWillTerminate(_ notification: Notification) {
        // 同步强杀子进程：否则退出后 repkg 会继续往输出目录写 GB 级文件
        if let model = AppModel.current, model.isReady {
            model.queue.terminateAllChildren()
            model.history.flush()
        }
    }
}
