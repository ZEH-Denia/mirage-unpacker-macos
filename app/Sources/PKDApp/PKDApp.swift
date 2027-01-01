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
        // 本应用统一使用 overlay 滚动条。
        //
        // 系统偏好是「显示滚动条：自动」且接了鼠标时，`NSScroller.preferredScrollerStyle`
        // 就是 `.legacy`——AppKit 会给每个滚动视图画一条常驻的白色轨道。侧栏是半透明灰底，
        // 这条白底非常突兀；而 SwiftUI 的列表每次更新都会把 `scrollerStyle` 重置回系统偏好，
        // 所以逐个滚动视图设 `.overlay` 会被立刻撤销（实测 1 秒内退回 legacy）。
        //
        // 这个键只写进应用自己的 defaults 域，不改系统设置；AppKit 读到后
        // preferredScrollerStyle 直接变成 overlay，SwiftUI 再怎么重置也只会重置成 overlay。
        UserDefaults.standard.set("WhenScrolling", forKey: "AppleShowScrollBars")

        // 1.3.0 及更早版本的皮肤参数已废弃
        AppearanceSettings.purgeLegacyKeys()
    }

    var body: some Scene {
        WindowGroup(mainWindowTitle) {
            Group {
                if model.isReady {
                    RootView()
                } else {
                    ReferencePane(surface: .firstRun) { FirstRunGuide(model: model) }
                }
            }
                .environmentObject(model)
                .environmentObject(appearance)
                .environmentObject(accessibility)
                .foregroundStyle(PKD.Palette.ink)
                .background { PKDWindowChrome(compactToolbar: !model.isReady, hidesTitle: usesReferenceChrome) }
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
        .defaultSize(width: 1100, height: 740)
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
                    .disabled(!model.isReady || model.isImporting)
                Button("预览包内容…") { model.openPreview(model.focusedItem) }
                    .keyboardShortcut("p", modifiers: [.command, .option])
                    .disabled(!model.isReady || model.focusedItem?.isExtractable != true)
                Button("管理素材库…") { model.studioPanel = .libraries }
                    .disabled(!model.isReady)
                Button("图片导出规则…") { model.studioPanel = .rules }
                    .disabled(!model.isReady)
                Button("刷新素材库") {
                    model.refreshCurrentContext()
                }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(!model.isReady)

                Button(model.extractionActionTitle) {
                    model.requestExtraction()
                }
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(!model.isReady || model.extractableSelection.isEmpty)

                Button("取消全部任务") {
                    model.queue.cancelAll()
                }
                .keyboardShortcut(".", modifiers: .command)
                .disabled(!model.isReady || !model.queue.jobs.contains(where: { $0.state.canCancel }))

                Divider()

                Button("打开保存文件夹") {
                    if let item = model.focusedItem {
                        model.openOutput(for: item)
                    }
                }
                .keyboardShortcut("o", modifiers: [.command, .shift])
                .disabled(!model.isReady || model.focusedItem.map { model.history.entry(for: $0.id) != nil } != true)

                Button("在 Finder 中显示") {
                    if let item = model.focusedItem {
                        model.revealInFinder(item.pkgURL ?? item.folderURL)
                    }
                }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(!model.isReady || model.focusedItem == nil)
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
                        } else if !ReferenceLibraryView.selectAll(in: NSApp.keyWindow) {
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
                }.disabled(!model.isReady)

                Button("重试失败任务") { model.queue.retryAllFailed() }
                    .disabled(!model.isReady || model.queue.failedCount == 0)

                Button("清除已完成任务") { model.queue.removeFinished() }
                    .disabled(!model.isReady || !model.queue.jobs.contains { $0.state.isTerminal })

                Divider()

                Button("取消全部任务") { model.queue.cancelAll() }
                    .disabled(!model.isReady || !model.queue.jobs.contains(where: { $0.state.canCancel }))
            }

            CommandMenu("视图") {
                Button("全部壁纸") { model.nav = .library(.all) }
                    .keyboardShortcut("1", modifiers: .command)
                    .disabled(!model.isReady)
                Button("可解包") { model.nav = .library(.extractable) }
                    .keyboardShortcut("2", modifiers: .command)
                    .disabled(!model.isReady)
                Button("未解包") { model.nav = .library(.notExtracted) }
                    .keyboardShortcut("3", modifiers: .command)
                    .disabled(!model.isReady)
                Button("已解包") { model.nav = .library(.extracted) }
                    .keyboardShortcut("4", modifiers: .command)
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
                .disabled(!model.isReady || (model.compactDetailMode && model.focusedItem == nil && !model.isDetailSheetPresented))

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
            ReferencePane(surface: .settings) { SettingsView() }
                .environmentObject(model)
                .environmentObject(appearance)
                .environmentObject(accessibility)
                .foregroundStyle(PKD.Palette.ink)
                .tint(appearance.accentColor)
                .navigationTitle("")
                .background { PKDWindowChrome(compactToolbar: true, hidesTitle: true) }
        }
        .windowStyle(.hiddenTitleBar)
    }

    private var mainWindowTitle: String {
        if usesReferenceChrome { return "" }
        return DevelopmentEnvironment.isDevelopment ? "PKD 开发预览" : "PKD 解包器"
    }

    private var usesReferenceChrome: Bool {
        ReferenceLibraryView.entryURL(appearance: appearance, accessibility: accessibility) != nil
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
