import AppKit
import PKDKit
import ServiceManagement

struct ReferencePreferencesSnapshot: Equatable, Encodable {
    struct Choice: Equatable, Encodable {
        let value: String
        let label: String
    }

    struct Row: Equatable, Encodable {
        let id: String
        let kind: String
        let title: String
        var value: String? = nil
        var checked: Bool? = nil
        var count: Int? = nil
        var options: [Choice]? = nil
        var disabled = false
        var hint: String? = nil
        var folderAction: String? = nil
        var tone: String? = nil
    }

    struct Section: Equatable, Encodable {
        let id: String
        let title: String
        let rows: [Row]
    }

    let ready: Bool
    let step: String
    let settings: [Section]
    let firstRun: [Section]
}

@MainActor
final class ReferencePreferences {
    private typealias Choice = ReferencePreferencesSnapshot.Choice
    private typealias Row = ReferencePreferencesSnapshot.Row
    private typealias Section = ReferencePreferencesSnapshot.Section

    static func snapshot(model: AppModel, appearance: AppearanceSettings) -> ReferencePreferencesSnapshot {
        let step: String
        switch model.firstRunStep {
        case .fileAccess: step = "fileAccess"
        case .setup: step = "setup"
        case .ready: step = "ready"
        }
        return ReferencePreferencesSnapshot(
            ready: model.isReady, step: step,
            settings: model.isReady ? settingsSections(model: model, appearance: appearance) : [],
            firstRun: model.firstRunStep == .setup ? firstRunSections(model.firstRunChoices) : []
        )
    }

    static func handle(action: String, payload: [String: Any], model: AppModel, appearance: AppearanceSettings) -> Bool {
        switch action {
        case "prefSet", "prefFolder", "prefResetAppearance", "prefLoginSettings":
            guard model.isReady else { return true }
            switch action {
            case "prefSet":
                if let key = payload["key"] as? String {
                    setPreference(key, value: payload["value"], model: model, appearance: appearance)
                }
            case "prefFolder":
                if let folder = folder(in: payload), let intent = payload["intent"] as? String {
                    applyFolderAction(intent, folder: folder, model: model)
                }
            case "prefResetAppearance":
                appearance.reset()
            default:
                if !DevelopmentEnvironment.isDevelopment, SMAppService.mainApp.status == .requiresApproval {
                    SMAppService.openSystemSettingsLoginItems()
                }
            }
        case "firstRunSet", "firstRunFolder", "firstRunAdvance", "firstRunBack", "firstRunDecline":
            guard !model.isReady else { return true }
            switch action {
            case "firstRunAdvance":
                if model.firstRunStep == .fileAccess { model.agreeToFileAccess() }
                else { model.completeFirstRun() }
            case "firstRunBack":
                model.returnToFileAccess()
            case "firstRunDecline":
                if model.firstRunStep == .fileAccess { NSApplication.shared.terminate(nil) }
            case "firstRunSet":
                if model.firstRunStep == .setup, let key = payload["key"] as? String {
                    setFirstRun(key, value: payload["value"], model: model)
                }
            default:
                if model.firstRunStep == .setup, let folder = folder(in: payload),
                   let url = chooseFolder(folder, current: model.firstRunChoices[keyPath: folder.initialPath], createsDirectories: true) {
                    model.firstRunChoices[keyPath: folder.initialPath] = url
                }
            }
        default:
            return false
        }
        return true
    }

    private static func settingsSections(model: AppModel, appearance: AppearanceSettings) -> [Section] {
        let settings = model.settings
        let login = LoginItemSettings.shared
        login.refresh()
        var behavior = [
            toggle("loginItem", "登录后自动启动", login.status == .enabled || login.status == .requiresApproval,
                   disabled: DevelopmentEnvironment.isDevelopment)
        ]
        if login.status == .requiresApproval {
            behavior.append(Row(id: "prefLoginSettings", kind: "action", title: "打开登录项设置",
                                disabled: DevelopmentEnvironment.isDevelopment,
                                hint: "需要在系统设置中允许后才会自动启动。"))
        }
        if let error = login.error {
            behavior.append(Row(id: "loginError", kind: "note", title: error, tone: "warning"))
        }
        behavior += [
            toggle("openFinderWhenDone", "完成后在 Finder 中显示", settings.openFinderWhenDone),
            toggle("confirmBeforeStart", "导出前确认", settings.confirmBeforeStart),
            Row(id: "maxConcurrentJobs", kind: "count", title: "同时导出的任务数",
                count: settings.maxConcurrentJobs,
                hint: "建议保持 1。处理大型壁纸时可能需要 2–3 GB 内存。")
        ]

        let engine: (String, String?)
        switch model.engineStatus {
        case .ok: engine = ("可以导出", "success")
        case .missing: engine = ("未找到", "error")
        case .broken: engine = ("暂时无法导出", "warning")
        case .unknown: engine = ("检测中…", nil)
        }

        return [
            Section(id: "appearance", title: "外观", rows: [
                choice("theme", "主题", appearance.theme, AppearanceSettings.Theme.allCases, label: { $0.label }),
                choice("accent", "强调色", appearance.accent, AppearanceSettings.Accent.allCases, kind: "select", label: { $0.label }),
                choice("glassMode", "玻璃效果", appearance.glassMode, AppearanceSettings.GlassMode.allCases,
                       kind: "select", hint: glassDescription(appearance.glassMode), label: { $0.label }),
                choice("density", "界面密度", appearance.density, AppearanceSettings.Density.allCases, label: { $0.label }),
                choice("fontScale", "字号", appearance.fontScale, AppearanceSettings.FontScale.allCases, label: { $0.label }),
                choice("motionMode", "动效", appearance.motionMode, AppearanceSettings.MotionMode.allCases, kind: "select", label: { $0.label }),
                toggle("showThumbnails", "在网格显示预览图", appearance.showThumbnails),
                Row(id: "prefResetAppearance", kind: "action", title: "恢复默认外观")
            ]),
            Section(id: "folders", title: "文件夹", rows: [
                folderRow(.library, url: settings.libraryRoot, extra: "restore"),
                folderRow(.images, url: settings.imageExportRoot, extra: "open")
            ]),
            Section(id: "export", title: "每张壁纸的导出内容", rows: [
                exportChoice(settings.sceneImageContent),
                choice("imageConflictPolicy", "重复图片", settings.imageConflictPolicy,
                       ImageConflictPolicy.allCases, kind: "select", label: { $0.title })
            ]),
            Section(id: "behavior", title: "行为", rows: behavior),
            Section(id: "engine", title: "引擎", rows: [
                Row(id: "engineStatus", kind: "status", title: "状态", value: engine.0, tone: engine.1)
            ])
        ]
    }

    private static func firstRunSections(_ choices: SettingsStore.FirstRunChoices) -> [Section] {
        [
            Section(id: "export", title: "每张壁纸的导出内容", rows: [exportChoice(choices.sceneImageContent)]),
            Section(id: "folders", title: "文件夹", rows: [
                folderRow(.library, title: "素材目录", url: choices.libraryRoot),
                folderRow(.images, url: choices.imageExportRoot)
            ])
        ]
    }

    private static func exportChoice(_ selection: SceneImageContent) -> Row {
        choice("sceneImageContent", "每张壁纸的导出内容", selection, SceneImageContent.exportChoices,
               kind: "radio", label: { $0.title })
    }

    private static func exportChoiceValue(_ raw: Any?) -> SceneImageContent? {
        guard let value = raw as? String else { return nil }
        return SceneImageContent.exportChoices.first { $0.rawValue == value }
    }

    private static func choice<Value: RawRepresentable>(
        _ id: String, _ title: String, _ selection: Value, _ values: [Value],
        kind: String = "tabs", hint: String? = nil, label: (Value) -> String
    ) -> Row where Value.RawValue == String {
        Row(id: id, kind: kind, title: title, value: selection.rawValue,
            options: values.map { Choice(value: $0.rawValue, label: label($0)) }, hint: hint)
    }

    private static func toggle(_ id: String, _ title: String, _ checked: Bool, disabled: Bool = false, hint: String? = nil) -> Row {
        Row(id: id, kind: "toggle", title: title, checked: checked, disabled: disabled, hint: hint)
    }

    private static func glassDescription(_ mode: AppearanceSettings.GlassMode) -> String {
        switch mode {
        case .native: return "使用液态玻璃绘制面板和透明按键。"
        case .standard: return "使用标准材质绘制面板和透明按键。"
        case .off: return "关闭半透明效果，全部改为不透明背景。"
        }
    }

    private static func setPreference(_ key: String, value: Any?, model: AppModel, appearance: AppearanceSettings) {
        let settings = model.settings
        switch key {
        case "theme": assign(value, on: appearance, at: \.theme)
        case "accent": assign(value, on: appearance, at: \.accent)
        case "glassMode": assign(value, on: appearance, at: \.glassMode)
        case "density": assign(value, on: appearance, at: \.density)
        case "fontScale": assign(value, on: appearance, at: \.fontScale)
        case "motionMode": assign(value, on: appearance, at: \.motionMode)
        case "showThumbnails": assignBool(value, on: appearance, at: \.showThumbnails)
        case "sceneImageContent":
            if let next = exportChoiceValue(value), settings.sceneImageContent != next {
                settings.sceneImageContent = next
            }
        case "imageConflictPolicy": assign(value, on: settings, at: \.imageConflictPolicy)
        case "openFinderWhenDone": assignBool(value, on: settings, at: \.openFinderWhenDone)
        case "confirmBeforeStart": assignBool(value, on: settings, at: \.confirmBeforeStart)
        case "maxConcurrentJobs":
            if let count = value as? Int, (1...2).contains(count), count != settings.maxConcurrentJobs {
                settings.maxConcurrentJobs = count
                model.queue.concurrency = count
            }
        case "loginItem":
            if !DevelopmentEnvironment.isDevelopment, let enabled = value as? Bool {
                LoginItemSettings.shared.setEnabled(enabled)
            }
        default: break
        }
    }

    private static func setFirstRun(_ key: String, value: Any?, model: AppModel) {
        switch key {
        case "sceneImageContent":
            if let next = exportChoiceValue(value), model.firstRunChoices.sceneImageContent != next {
                model.firstRunChoices.sceneImageContent = next
            }
        default: break
        }
    }

    private static func assign<Owner: AnyObject, Value: RawRepresentable & Equatable>(
        _ raw: Any?, on owner: Owner, at path: ReferenceWritableKeyPath<Owner, Value>
    ) where Value.RawValue == String {
        if let raw = raw as? String, let next = Value(rawValue: raw), next != owner[keyPath: path] {
            owner[keyPath: path] = next
        }
    }

    private static func assignBool<Owner: AnyObject>(_ raw: Any?, on owner: Owner, at path: ReferenceWritableKeyPath<Owner, Bool>) {
        if let next = raw as? Bool, next != owner[keyPath: path] { owner[keyPath: path] = next }
    }

    private enum Folder: String {
        case library
        case images

        var title: String {
            switch self {
            case .library: return "素材库"
            case .images: return "图片保存位置"
            }
        }

        @MainActor
        func currentPath(in settings: SettingsStore) -> URL {
            switch self {
            case .library: return settings.libraryRoot
            case .images: return settings.imageExportRoot
            }
        }

        @MainActor
        func setPath(_ url: URL, in settings: SettingsStore) {
            switch self {
            case .library: settings.libraryRoot = url
            case .images: settings.imageExportRoot = url
            }
        }

        var initialPath: WritableKeyPath<SettingsStore.FirstRunChoices, URL> {
            switch self {
            case .library: return \.libraryRoot
            case .images: return \.imageExportRoot
            }
        }
    }

    private static func folder(in payload: [String: Any]) -> Folder? {
        (payload["key"] as? String).flatMap(Folder.init(rawValue:))
    }

    private static func folderRow(_ folder: Folder, title: String? = nil, url: URL, extra: String? = nil) -> Row {
        Row(id: folder.rawValue, kind: "folder", title: title ?? folder.title,
            value: FileManager.default.displayName(atPath: url.path), folderAction: extra)
    }

    private static func applyFolderAction(_ intent: String, folder: Folder, model: AppModel) {
        let settings = model.settings
        switch intent {
        case "choose":
            if let url = chooseFolder(folder, current: folder.currentPath(in: settings), createsDirectories: folder != .library) {
                folder.setPath(url, in: settings)
                if folder == .library { model.refresh() }
            }
        case "restore" where folder == .library:
            settings.libraryRoot = DevelopmentEnvironment.root?.appendingPathComponent("Library") ?? LibraryScanner.defaultRoot
            model.refresh()
        case "open" where folder != .library:
            let url = folder.currentPath(in: settings)
            guard allowedFolder(url) else { return }
            try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            NSWorkspace.shared.open(url)
        default:
            break
        }
    }

    private static func chooseFolder(_ folder: Folder, current: URL, createsDirectories: Bool) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = createsDirectories
        panel.prompt = "选择\(folder.title)"
        panel.directoryURL = allowedFolder(current) ? current : DevelopmentEnvironment.root
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        guard allowedFolder(url) else {
            let alert = NSAlert()
            alert.messageText = "请选择预览数据目录中的文件夹"
            alert.addButton(withTitle: "好")
            alert.runModal()
            return nil
        }
        return url
    }

    private static func allowedFolder(_ url: URL) -> Bool {
        guard let root = DevelopmentEnvironment.root?.resolvingSymlinksInPath() else { return true }
        return url.resolvingSymlinksInPath().path.hasPrefix(root.path + "/")
    }
}
