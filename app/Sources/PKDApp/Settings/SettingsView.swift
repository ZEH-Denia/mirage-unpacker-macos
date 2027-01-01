import AppKit
import PKDKit
import ServiceManagement
import SwiftUI

struct SettingsView: View {
    enum Pane: String {
        case general, appearance, advanced

        var title: String {
            switch self {
            case .general: return "常规"
            case .appearance: return "外观"
            case .advanced: return "高级"
            }
        }
    }

    private static let paneKey = "pkd.settings.selectedPane"
    @EnvironmentObject private var model: AppModel
    @State private var selection: Pane
    private let defaults: UserDefaults?

    init(initialTab: Pane? = nil, defaults: UserDefaults = .standard) {
        // A specific initial pane is used for previews, without changing the user's selection.
        self.defaults = initialTab == nil ? defaults : nil
        let last = defaults.string(forKey: Self.paneKey).flatMap(Pane.init(rawValue:))
        _selection = State(initialValue: initialTab ?? last ?? .general)
    }

    var body: some View {
        Group {
            if model.isReady {
                TabView(selection: $selection) {
                    GeneralPane(settings: model.settings, model: model)
                        .tabItem { Label(Pane.general.title, systemImage: "gearshape") }
                        .tag(Pane.general)
                    AppearancePane()
                        .tabItem { Label(Pane.appearance.title, systemImage: "circle.lefthalf.filled") }
                        .tag(Pane.appearance)
                    AdvancedPane(settings: model.settings, model: model)
                        .tabItem { Label(Pane.advanced.title, systemImage: "slider.horizontal.3") }
                        .tag(Pane.advanced)
                }
                .formStyle(.grouped)
                .toggleStyle(.switch)
                .navigationTitle(selection.title)
                .onChange(of: selection) { _, pane in
                    defaults?.set(pane.rawValue, forKey: Self.paneKey)
                }
            } else {
                ContentUnavailableView("请先完成初次设置", systemImage: "gearshape",
                                       description: Text("请返回主窗口，确认文件访问范围并选择素材库。"))
            }
        }
        .frame(width: 560, height: 448)
    }
}

struct ExportContentPicker: View {
    @Binding var selection: SceneImageContent

    var body: some View {
        Picker("每张壁纸的导出内容", selection: $selection) {
            ForEach(SceneImageContent.exportChoices, id: \.self) { content in
                Text(content == .both ? content.actionTitle : content.title).tag(content)
            }
        }
        .pickerStyle(.radioGroup)
        .labelsHidden()
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct SettingsFolderLabel: View {
    let type: SettingsActions.Folder
    let url: URL

    var body: some View {
        Label {
            Text(SettingsActions.folderName(url, type: type))
                .lineLimit(1)
                .truncationMode(.middle)
        } icon: {
            Image(systemName: "folder.fill").foregroundStyle(.tint)
        }
        .labelStyle(.titleAndIcon)
        .foregroundStyle(.primary)
        .help(url.path)
        .accessibilityValue(url.path)
    }
}

private struct GeneralPane: View {
    @ObservedObject var settings: SettingsStore
    @ObservedObject var model: AppModel

    var body: some View {
        Form {
            Section("导出内容") {
                ExportContentPicker(selection: $settings.sceneImageContent)
            }
            Section("保存") {
                LabeledContent("保存位置") {
                    HStack(spacing: 12) {
                        Button { SettingsActions.openImageFolder(model) } label: {
                            SettingsFolderLabel(type: .images, url: settings.imageExportRoot)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("在 Finder 中打开保存位置")
                        Button("选择…") { SettingsActions.chooseImageFolder(model) }
                            .accessibilityLabel("选择保存位置")
                            .fixedSize()
                    }
                }
                Picker("遇到同名图片", selection: $settings.imageConflictPolicy) {
                    ForEach(ImageConflictPolicy.allCases, id: \.self) { policy in
                        Text(policy.title).tag(policy)
                    }
                }
                .pickerStyle(.menu)
                Toggle("导出前确认", isOn: $settings.confirmBeforeStart)
                Toggle("整批完成后在 Finder 中显示", isOn: $settings.openFinderWhenDone)
                if let problem = SettingsActions.exportProblem(in: model) {
                    Label(problem, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Section("素材库") {
                LabeledContent("主素材库") {
                    HStack(spacing: 12) {
                        SettingsFolderLabel(type: .library, url: settings.libraryRoot)
                        Button("管理…") { model.openLibraryManagement() }
                            .accessibilityLabel("管理素材库")
                            .fixedSize()
                            .disabled(model.pendingConfirm != nil || model.exportGallery != nil || model.studioPanel != nil)
                    }
                }
            }
        }
    }
}

private struct AppearancePane: View {
    @EnvironmentObject private var appearance: AppearanceSettings

    var body: some View {
        Form {
            Section("素材库") {
                Picker("视图", selection: $appearance.libraryPresentation) {
                    ForEach(AppearanceSettings.LibraryPresentation.allCases) { view in
                        Text(view.label).tag(view)
                    }
                }
                .pickerStyle(.segmented)
                Slider(value: $appearance.thumbnailSize, in: AppearanceSettings.thumbnailRange, step: 2) {
                    Text("缩略图大小")
                } minimumValueLabel: {
                    Image(systemName: "square.grid.3x3")
                } maximumValueLabel: {
                    Image(systemName: "square.grid.2x2")
                }
                .accessibilityValue("\(Int(appearance.thumbnailSize)) 点")
                .disabled(appearance.libraryPresentation == .list)
                Picker("字号", selection: $appearance.fontScale) {
                    ForEach(AppearanceSettings.FontScale.allCases) { size in
                        Text(size.label).tag(size)
                    }
                }
                .pickerStyle(.segmented)
            }
            Section("界面") {
                Picker("主题", selection: $appearance.theme) {
                    ForEach(AppearanceSettings.Theme.allCases) { theme in Text(theme.label).tag(theme) }
                }
                .pickerStyle(.segmented)
                Toggle("玻璃效果", isOn: $appearance.glassEnabled)
                    .help("调整应用内的操作按钮和浮层，系统工具栏与边栏仍由 macOS 管理。")
                Toggle("减弱动效", isOn: $appearance.reduceMotion)
                    .help("关闭后跟随系统的减弱动态效果设置。")
                Button("恢复默认外观") { appearance.reset() }
            }
        }
    }
}

private struct AdvancedPane: View {
    @ObservedObject var settings: SettingsStore
    @ObservedObject var model: AppModel
    @StateObject private var loginItem = LoginItemSettings.shared

    var body: some View {
        Form {
            Section("整图导出") {
                Picker("合成画质", selection: preference(\.quality)) {
                    ForEach(SceneRenderQuality.allCases) { quality in
                        Text(quality.title).tag(quality)
                    }
                }
                .pickerStyle(.segmented)
                Text(model.batch.quality.detail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Toggle(isOn: preference(\.cleanStaticLayers)) {
                    Text("静态画面修复")
                    Text("修补渐变缺块和视差露底，隐藏空白媒体控件。")
                }
                if let error = model.preferencesError {
                    Label(error, systemImage: "exclamationmark.circle.fill")
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Section("性能") {
                Stepper(value: $settings.maxConcurrentJobs, in: 1...2) {
                    Text("同时导出的任务数：\(settings.maxConcurrentJobs)")
                    Text("导出大型壁纸时建议选择 1，减少内存占用。")
                }
                .onChange(of: settings.maxConcurrentJobs) { _, value in model.queue.concurrency = value }
            }
            Section("维护") {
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
            }
        }
        .onAppear { loginItem.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            loginItem.refresh()
        }
    }

    private func preference<Value>(_ keyPath: WritableKeyPath<ExportPreferences, Value>) -> Binding<Value> {
        Binding(
            get: { model.batch[keyPath: keyPath] },
            set: { value in
                var next = model.batch
                next[keyPath: keyPath] = value
                model.applyExportPreferences(next)
            }
        )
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
