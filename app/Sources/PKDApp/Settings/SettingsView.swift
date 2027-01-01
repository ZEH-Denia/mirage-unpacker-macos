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
    @ObservedObject var model: AppModel
    @EnvironmentObject private var appearance: AppearanceSettings
    @StateObject private var loginItem = LoginItemSettings.shared

    var body: some View {
        Form {
            Section {
                ExportContentPicker(selection: $settings.sceneImageContent)
            } header: { sectionTitle("每张壁纸的导出内容", symbol: "square.and.arrow.up") }

            Section {
                folderRow("图片保存位置", folder: settings.imageExportRoot) {
                    Button("选择…") {
                        ReferencePreferences.chooseImageFolder(model)
                    }
                    Button("打开") { ReferencePreferences.openImageFolder(model) }
                }
                Picker("同名图片", selection: $settings.imageConflictPolicy) {
                    ForEach(ImageConflictPolicy.allCases, id: \.self) { policy in
                        Text(policy.title).tag(policy)
                    }
                }
                Toggle("导出前确认", isOn: $settings.confirmBeforeStart)
                Toggle("整批完成后在 Finder 中显示", isOn: $settings.openFinderWhenDone)
                if let problem = ReferencePreferences.exportProblem(in: model) {
                    Label(problem, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } header: { sectionTitle("保存与确认", symbol: "folder") }

            Section {
                folderRow("主素材库", folder: settings.libraryRoot) {
                    Button("管理素材库…") { model.openLibraryManagement() }
                        .disabled(model.pendingConfirm != nil || model.exportGallery != nil || model.studioPanel != nil)
                }
            } header: { sectionTitle("素材库", symbol: "books.vertical") }

            appearanceSection
            advancedSection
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
                .font(.callout)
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

    private var appearanceSection: some View {
        DisclosureGroup {
            PKDChoicePicker(title: "主题", selection: $appearance.theme,
                            options: AppearanceSettings.Theme.allCases, label: \.label)
            PKDChoicePicker(title: "素材库视图", selection: $appearance.libraryPresentation,
                            options: AppearanceSettings.LibraryPresentation.allCases, label: \.label)
            PKDChoicePicker(title: "字号", selection: $appearance.fontScale,
                            options: AppearanceSettings.FontScale.allCases, label: \.label)
            Toggle("玻璃效果", isOn: $appearance.glassEnabled)
            Toggle("减弱动效", isOn: $appearance.reduceMotion)
                .help("关闭后跟随系统设置。")
            HStack {
                Spacer()
                Button("恢复默认外观") { appearance.reset() }
                    .pkdPillButton()
                    .controlSize(.small)
            }
        } label: {
            LabeledContent("外观", value: "\(appearance.libraryPresentation.label) · \(appearance.fontScale.label)字号")
        }
    }

    private var advancedSection: some View {
        DisclosureGroup {
            PKDChoicePicker(title: "合成画质", selection: Binding(
                get: { model.batch.quality },
                set: { value in
                    var next = model.batch
                    next.quality = value
                    model.applyExportPreferences(next)
                }
            ), options: SceneRenderQuality.allCases, label: \.title)
            Text(model.batch.quality.detail)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Toggle("静态画面修复", isOn: Binding(
                get: { model.batch.cleanStaticLayers },
                set: { on in
                    var next = model.batch
                    next.cleanStaticLayers = on
                    model.applyExportPreferences(next)
                }
            )).help("修补渐变缺块和视差露底，隐藏空白媒体控件。仅影响整图。")
            Stepper("同时导出的任务数：\(settings.maxConcurrentJobs)",
                    value: $settings.maxConcurrentJobs, in: 1...2)
                .onChange(of: settings.maxConcurrentJobs) { _, value in model.queue.concurrency = value }
            Text("建议保持 1，降低大型壁纸的内存占用。")
                .font(.callout).foregroundStyle(.secondary)
            if loginItem.canDisable {
                Button("取消登录时自动启动") { loginItem.disable() }
                    .disabled(DevelopmentEnvironment.isDevelopment)
            }
            if let error = loginItem.error {
                Label(error, systemImage: "exclamationmark.circle.fill")
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button("打开诊断日志文件夹") { model.openDiagnosticLogs() }
        } label: {
            LabeledContent("高级", value: "\(model.batch.quality.title) · 任务数 \(settings.maxConcurrentJobs)")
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

    var canDisable: Bool { status == .enabled || status == .requiresApproval }

    func disable() {
        refresh()
        guard canDisable, !DevelopmentEnvironment.isDevelopment else { return }
        error = nil
        do {
            try SMAppService.mainApp.unregister()
        } catch {
            self.error = "无法更改自动启动：\(error.localizedDescription)"
        }
        refresh()
    }
}
