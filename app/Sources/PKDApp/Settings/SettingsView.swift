import SwiftUI
import AppKit
import PKDKit
import ServiceManagement

struct SettingsView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("设置")
                .font(.system(size: 24, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
                .padding(.horizontal, 28)
                .padding(.top, 43)
                .padding(.bottom, PKD.Space.s)

            if model.isReady {
                SettingsForm(settings: model.settings, model: model)
            } else {
                Text("请先在主窗口完成首次设置。")
                    .padding(PKD.Space.xl)
                    .pkdWorkspacePanel()
                    .padding(PKD.Space.m)
                Spacer(minLength: 0)
            }
        }
        .ignoresSafeArea(edges: .top)
        .frame(width: 600)
        .frame(minHeight: 500, idealHeight: 700, alignment: .top)
        .background { PKDCanvas().ignoresSafeArea() }
        .toolbarBackground(.hidden, for: .windowToolbar)
    }
}

struct ExportContentPicker: View {
    @Binding var selection: SceneImageContent

    var body: some View {
        Picker("每张壁纸的导出内容", selection: $selection) {
            ForEach(SceneImageContent.exportChoices, id: \.self) { content in
                Text(content.title).tag(content)
            }
        }
        .pickerStyle(.radioGroup)
        .labelsHidden()
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct SettingsForm: View {
    @ObservedObject var settings: SettingsStore
    let model: AppModel
    @EnvironmentObject private var appearance: AppearanceSettings
    @StateObject private var loginItem = LoginItemSettings.shared

    var body: some View {
        Form {
            appearanceSection

            Section {
                folderRow("素材库", folder: settings.libraryRoot) {
                    Button("选择…") { chooseLibraryRoot() }
                    Button("恢复默认") {
                        settings.libraryRoot = LibraryScanner.defaultRoot
                        model.refresh()
                    }
                }

                folderRow("图片保存位置", folder: settings.imageExportRoot) {
                    Button("选择…") { chooseImageRoot() }
                    Button("打开") {
                        try? FileManager.default.createDirectory(
                            at: settings.imageExportRoot,
                            withIntermediateDirectories: true
                        )
                        NSWorkspace.shared.open(settings.imageExportRoot)
                    }
                }
            } header: { sectionTitle("文件夹", symbol: "folder") }

            Section {
                ExportContentPicker(selection: $settings.sceneImageContent)
                Picker("重复图片", selection: $settings.imageConflictPolicy) {
                    ForEach(ImageConflictPolicy.allCases, id: \.self) { policy in
                        Text(policy.title).tag(policy)
                    }
                }
            } header: { sectionTitle("每张壁纸的导出内容", symbol: "square.and.arrow.up") }

            Section {
                Toggle("登录后自动启动", isOn: Binding(
                    get: { loginItem.status == .enabled || loginItem.status == .requiresApproval },
                    set: { loginItem.setEnabled($0) }
                ))
                .disabled(DevelopmentEnvironment.isDevelopment)
                if loginItem.status == .requiresApproval {
                    HStack {
                        Text("需要在系统设置中允许后才会自动启动。")
                            .font(.caption)
                            .foregroundStyle(PKD.Palette.secondary)
                        Button("打开登录项设置") { SMAppService.openSystemSettingsLoginItems() }
                            .pkdPillButton()
                            .controlSize(.small)
                    }
                }
                if let error = loginItem.error {
                    StatusTag(symbol: "exclamationmark.circle.fill", text: error, tint: .red)
                }
                Toggle("完成后在 Finder 中显示", isOn: $settings.openFinderWhenDone)
                Toggle("导出前确认", isOn: $settings.confirmBeforeStart)
                Stepper(
                    "同时导出的任务数：\(settings.maxConcurrentJobs)",
                    value: $settings.maxConcurrentJobs,
                    in: 1...2
                )
                .onChange(of: settings.maxConcurrentJobs) { _, newValue in
                    model.queue.concurrency = newValue
                }
                Text("建议保持 1。处理大型壁纸时可能需要 2–3 GB 内存。")
                    .font(.caption)
                    .foregroundStyle(PKD.Palette.secondary)
            } header: { sectionTitle("行为", symbol: "gearshape") }

            Section {
                LabeledContent("状态") {
                    switch model.engineStatus {
                    case .ok:
                        StatusTag(symbol: "checkmark.circle.fill", text: "可以导出", tint: .green)
                    case .missing:
                        StatusTag(symbol: "xmark.circle.fill", text: "未找到", tint: .red)
                    case .broken:
                        StatusTag(symbol: "exclamationmark.triangle.fill", text: "暂时无法导出", tint: .orange)
                    case .unknown:
                        Text("检测中…").font(.caption).foregroundStyle(PKD.Palette.secondary)
                    }
                }
            } header: { sectionTitle("引擎", symbol: "cpu") }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .padding(PKD.Space.xxs)
        .pkdWorkspacePanel()
        .padding(PKD.Space.xs)
        .onAppear { loginItem.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            loginItem.refresh()
        }
    }

    // MARK: - 文件夹行
    private func folderRow<Actions: View>(
        _ label: String,
        folder: URL,
        @ViewBuilder actions: () -> Actions
    ) -> some View {
        HStack(spacing: PKD.Space.xs) {
            Text(label)

            Text(FileManager.default.displayName(atPath: folder.path))
                .font(.caption)
                .foregroundStyle(PKD.Palette.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .trailing)

            actions()
                .pkdPillButton()
                .controlSize(.small)
        }
    }

    private func sectionTitle(_ title: String, symbol: String) -> some View {
        Label(title, systemImage: symbol)
            .font(.callout.weight(.semibold))
            .accessibilityAddTraits(.isHeader)
    }

    // MARK: - 外观

    @ViewBuilder
    private var appearanceSection: some View {
        Section {
            PKDChoicePicker(title: "主题", selection: $appearance.theme,
                            options: AppearanceSettings.Theme.allCases, label: \.label)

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
                .foregroundStyle(PKD.Palette.secondary)

            PKDChoicePicker(title: "界面密度", selection: $appearance.density,
                            options: AppearanceSettings.Density.allCases, label: \.label)
            PKDChoicePicker(title: "字号", selection: $appearance.fontScale,
                            options: AppearanceSettings.FontScale.allCases, label: \.label)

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
                    .pkdPillButton()
                    .controlSize(.small)
            }
        } header: { sectionTitle("外观", symbol: "slider.horizontal.3") }
    }

    private var glassDescription: String {
        switch appearance.effectiveGlassMode {
        case .native:
            return "使用系统 Liquid Glass 绘制面板和透明按键。"
        case .standard:
            return "使用标准材质绘制面板和透明按键。"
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
        panel.prompt = "选择图片保存位置"
        panel.directoryURL = settings.imageExportRoot
        if panel.runModal() == .OK, let url = panel.url {
            settings.imageExportRoot = url
        }
    }
}

@MainActor
final class LoginItemSettings: ObservableObject {
    static let shared = LoginItemSettings()

    @Published private(set) var status = SMAppService.mainApp.status
    @Published private(set) var error: String?

    func refresh() {
        let current = SMAppService.mainApp.status
        if current != status { status = current }
    }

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
