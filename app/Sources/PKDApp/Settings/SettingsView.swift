import SwiftUI
import AppKit
import PKDKit
import ServiceManagement

struct SettingsView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        if model.isReady {
            SettingsForm(settings: model.settings, model: model)
        } else {
            Text("请先在主窗口完成首次设置。")
                .padding(PKD.Space.xl)
        }
    }
}

private struct SettingsForm: View {
    @ObservedObject var settings: SettingsStore
    let model: AppModel
    @EnvironmentObject private var appearance: AppearanceSettings
    @StateObject private var loginItem = LoginItemSettings()

    var body: some View {
        Form {
            appearanceSection

            Section("路径") {
                pathRow("素材库", path: settings.libraryRoot.path) {
                    Button("选择…") { chooseLibraryRoot() }
                    Button("恢复默认") {
                        settings.libraryRoot = LibraryScanner.defaultRoot
                        model.refresh()
                    }
                }

                pathRow("输出目录", path: settings.outputRoot.path) {
                    Button("选择…") { chooseOutputRoot() }
                    Button("打开") {
                        try? FileManager.default.createDirectory(at: settings.outputRoot, withIntermediateDirectories: true)
                        NSWorkspace.shared.open(settings.outputRoot)
                    }
                }
            }

            Section("导出模式") {
                Picker("模式", selection: $settings.exportImagesOnly) {
                    Text("完整解包").tag(false)
                    Text("仅导出图片").tag(true)
                }
                .pickerStyle(.segmented)

                Picker("场景导出内容", selection: $settings.sceneImageContent) {
                    ForEach(SceneImageContent.allCases, id: \.self) { content in
                        Text(content.title).tag(content)
                    }
                }
                .pickerStyle(.segmented)
                Text("场景图片导出按钮和「仅导出图片」模式使用此设置。整图为静态画面。")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Picker("重复图片", selection: $settings.imageConflictPolicy) {
                    ForEach(ImageConflictPolicy.allCases, id: \.self) { policy in
                        Text(policy.title).tag(policy)
                    }
                }
                pathRow("图片目录", path: settings.imageExportRoot.path) {
                    Button("选择…") { chooseImageRoot() }
                    Button("打开") {
                        try? FileManager.default.createDirectory(
                            at: settings.imageExportRoot,
                            withIntermediateDirectories: true
                        )
                        NSWorkspace.shared.open(settings.imageExportRoot)
                    }
                }
            }

            Section("解包选项") {
                Toggle("覆盖已存在的文件", isOn: $settings.overwrite)
                Toggle("把 TEX 转换为图片", isOn: $settings.convertTextures)
                Toggle("复制 project.json 与预览图", isOn: $settings.copyProjectFiles)
                    .disabled(settings.flattenOutput)
                Toggle("平铺输出（不保留目录结构）", isOn: $settings.flattenOutput)
                Text("平铺后无法自动复制 project.json（repkg 的限制）")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("行为") {
                Toggle("登录后自动启动", isOn: Binding(
                    get: { loginItem.status == .enabled || loginItem.status == .requiresApproval },
                    set: { loginItem.setEnabled($0) }
                ))
                .disabled(DevelopmentEnvironment.isDevelopment)
                if loginItem.status == .requiresApproval {
                    HStack {
                        Text("需要在系统设置中允许后才会自动启动。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Button("打开登录项设置") { SMAppService.openSystemSettingsLoginItems() }
                    }
                }
                if let error = loginItem.error {
                    Text(error).font(.caption).foregroundStyle(.red)
                }
                Toggle("完成后在 Finder 中显示", isOn: $settings.openFinderWhenDone)
                Toggle("批量解包前确认", isOn: $settings.confirmBeforeStart)
                Stepper(
                    "同时解包任务数：\(settings.maxConcurrentJobs)",
                    value: $settings.maxConcurrentJobs,
                    in: 1...2
                )
                .onChange(of: settings.maxConcurrentJobs) { _, newValue in
                    model.queue.concurrency = newValue
                }
                Text("建议保持 1：单个大包解包时内存峰值可达 2–3 GB")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("引擎") {
                LabeledContent("状态") {
                    switch model.engineStatus {
                    case .ok(let text):
                        Text(text).font(.caption).foregroundStyle(.green)
                    case .missing:
                        Text("未找到").font(.caption).foregroundStyle(.red)
                    case .broken(let message):
                        Text(message).font(.caption).foregroundStyle(.orange)
                    case .unknown:
                        Text("检测中…").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 600, height: 700)
        .onAppear { loginItem.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            loginItem.refresh()
        }
    }

    // MARK: - 路径行

    /// 路径 + 尾部按钮的自定义行。
    ///
    /// 不能用 `LabeledContent`：路径一长，它会自动把值换到下一行，
    /// 于是这一行比其它行高出一截，标签和值也不在同一条基线上。
    /// 这里固定为单行——路径按中间截断，按钮始终贴右缘。
    private func pathRow<Actions: View>(
        _ label: String,
        path: String,
        @ViewBuilder actions: () -> Actions
    ) -> some View {
        HStack(spacing: PKD.Space.xs) {
            Text(label)

            Text(path)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .trailing)

            actions()
        }
    }

    // MARK: - 外观

    @ViewBuilder
    private var appearanceSection: some View {
        Section("外观") {
            Picker("主题", selection: $appearance.theme) {
                ForEach(AppearanceSettings.Theme.allCases) { theme in
                    Text(theme.label).tag(theme)
                }
            }
            .pickerStyle(.segmented)

            Picker("强调色", selection: $appearance.accent) {
                ForEach(AppearanceSettings.Accent.allCases) { accent in
                    Text(accent.label).tag(accent)
                }
            }
            .pickerStyle(.menu)

            Picker("玻璃效果", selection: $appearance.glassMode) {
                ForEach(AppearanceSettings.GlassMode.allCases) { mode in
                    Text(mode.label).tag(mode)
                }
            }
            .pickerStyle(.menu)

            Text(glassDescription)
                .font(.caption)
                .foregroundStyle(.secondary)

            Picker("界面密度", selection: $appearance.density) {
                ForEach(AppearanceSettings.Density.allCases) { density in
                    Text(density.label).tag(density)
                }
            }
            .pickerStyle(.segmented)

            Picker("字号", selection: $appearance.fontScale) {
                ForEach(AppearanceSettings.FontScale.allCases) { scale in
                    Text(scale.label).tag(scale)
                }
            }
            .pickerStyle(.segmented)

            Picker("动效", selection: $appearance.motionMode) {
                ForEach(AppearanceSettings.MotionMode.allCases) { mode in
                    Text(mode.label).tag(mode)
                }
            }
            .pickerStyle(.menu)

            Toggle("在网格显示预览图", isOn: $appearance.showThumbnails)

            HStack {
                Spacer()
                Button("恢复默认外观") { appearance.reset() }
            }
        }
    }

    private var glassDescription: String {
        if !AppearanceSettings.nativeGlassSupported {
            return "当前系统低于 macOS 26，玻璃只出现在侧栏与工具栏，由系统绘制。"
        }
        switch appearance.glassMode {
        case .native:
            return "侧栏、工具栏、检查器由系统绘制 Liquid Glass，任务胶囊带指针悬停响应。"
        case .standard:
            return "使用标准毛玻璃材质，观感更保守，旧系统上也一致。"
        case .off:
            return "关闭半透明效果，全部改为不透明背景。"
        }
    }

    private func chooseLibraryRoot() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "选择素材库"
        panel.directoryURL = settings.libraryRoot
        if panel.runModal() == .OK, let url = panel.url {
            settings.libraryRoot = url
            model.refresh()
        }
    }

    private func chooseImageRoot() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "选择图片目录"
        panel.directoryURL = settings.imageExportRoot
        if panel.runModal() == .OK, let url = panel.url {
            settings.imageExportRoot = url
        }
    }

    private func chooseOutputRoot() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "选择输出目录"
        panel.directoryURL = settings.outputRoot
        if panel.runModal() == .OK, let url = panel.url {
            settings.outputRoot = url
        }
    }
}

@MainActor
private final class LoginItemSettings: ObservableObject {
    @Published private(set) var status = SMAppService.mainApp.status
    @Published private(set) var error: String?

    func refresh() { status = SMAppService.mainApp.status }

    func setEnabled(_ enabled: Bool) {
        error = nil
        do {
            if enabled { try SMAppService.mainApp.register() }
            else { try SMAppService.mainApp.unregister() }
        } catch {
            self.error = "无法更改自动启动：\(error.localizedDescription)"
        }
        refresh()
    }
}
