import AppKit
import PKDKit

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
        var disclosureSummary: String? = nil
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
        case "prefSet", "prefFolder", "prefResetAppearance", "prefManageLibraries", "prefDiagnostics", "disableLoginItem":
            guard model.isReady else { return true }
            switch action {
            case "prefSet":
                if let key = payload["key"] as? String {
                    setPreference(key, value: payload["value"], model: model, appearance: appearance)
                }
            case "prefFolder":
                guard folder(in: payload) == .images else { return true }
                switch payload["intent"] as? String {
                case "choose": chooseImageFolder(model)
                case "open": openImageFolder(model)
                default: break
                }
            case "prefResetAppearance":
                appearance.reset()
            case "prefManageLibraries":
                model.openLibraryManagement()
            case "prefDiagnostics":
                model.openDiagnosticLogs()
            case "disableLoginItem":
                LoginItemSettings.shared.disable()
            default: break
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
        var advanced: [Row] = [
            choice("quality", "合成画质", model.batch.quality, SceneRenderQuality.allCases,
                   hint: model.batch.quality.detail, label: { $0.title }),
            toggle("cleanStaticLayers", "静态画面修复", model.batch.cleanStaticLayers,
                   hint: "修补渐变缺块和视差露底，隐藏空白媒体控件。仅影响整图。"),
            Row(id: "maxConcurrentJobs", kind: "count", title: "同时导出的任务数",
                count: settings.maxConcurrentJobs, hint: "建议保持 1，降低大型壁纸的内存占用。")
        ]
        if login.canDisable {
            advanced.append(Row(id: "disableLoginItem", kind: "action", title: "取消登录时自动启动",
                                disabled: DevelopmentEnvironment.isDevelopment))
        }
        if let error = login.error {
            advanced.append(Row(id: "loginError", kind: "note", title: error, tone: "error"))
        }
        advanced.append(Row(id: "prefDiagnostics", kind: "action", title: "打开诊断日志文件夹"))

        var general: [Row] = [
            folderRow(.images, url: settings.imageExportRoot, extra: "open"),
            choice("imageConflictPolicy", "同名图片", settings.imageConflictPolicy,
                   ImageConflictPolicy.allCases, kind: "select", label: { $0.title }),
            toggle("confirmBeforeStart", "导出前确认", settings.confirmBeforeStart),
            toggle("openFinderWhenDone", "整批完成后在 Finder 中显示", settings.openFinderWhenDone)
        ]
        if let problem = exportProblem(in: model) {
            general.append(Row(id: "exportProblem", kind: "note", title: problem, tone: "error"))
        }
        return [
            Section(id: "export", title: "每张壁纸的导出内容", rows: [
                exportChoice(settings.sceneImageContent)
            ]),
            Section(id: "general", title: "保存与确认", rows: general),
            Section(id: "libraries", title: "素材库", rows: [
                Row(id: "prefManageLibraries", kind: "management", title: "管理素材库…",
                    value: FileManager.default.displayName(atPath: settings.libraryRoot.path),
                    disabled: model.pendingConfirm != nil || model.exportGallery != nil || model.studioPanel != nil)
            ]),
            Section(id: "appearance", title: "外观", rows: [
                choice("theme", "主题", appearance.theme, AppearanceSettings.Theme.allCases, label: { $0.label }),
                choice("libraryPresentation", "素材库视图", appearance.libraryPresentation,
                       AppearanceSettings.LibraryPresentation.allCases, label: { $0.label }),
                choice("fontScale", "字号", appearance.fontScale, AppearanceSettings.FontScale.allCases, label: { $0.label }),
                toggle("glassEnabled", "玻璃效果", appearance.glassEnabled),
                toggle("reduceMotion", "减弱动效", appearance.reduceMotion, hint: "关闭后跟随系统设置。"),
                Row(id: "prefResetAppearance", kind: "action", title: "恢复默认外观")
            ], disclosureSummary: "\(appearance.libraryPresentation.label) · \(appearance.fontScale.label)字号"),
            Section(id: "advanced", title: "高级", rows: advanced,
                    disclosureSummary: "\(model.batch.quality.title) · 任务数 \(settings.maxConcurrentJobs)")
        ]
    }

    static func exportProblem(in model: AppModel) -> String? {
        switch model.engineStatus {
        case .missing: return "未找到解包引擎。请检查应用是否完整，或重新安装。"
        case .broken: return "解包引擎无法运行。请查看高级设置中的诊断日志。"
        case .ok, .unknown: return model.preferencesError
        }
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

    private static func setPreference(_ key: String, value: Any?, model: AppModel, appearance: AppearanceSettings) {
        let settings = model.settings
        switch key {
        case "theme": assign(value, on: appearance, at: \.theme)
        case "glassEnabled": assignBool(value, on: appearance, at: \.glassEnabled)
        case "libraryPresentation": assign(value, on: appearance, at: \.libraryPresentation)
        case "fontScale": assign(value, on: appearance, at: \.fontScale)
        case "reduceMotion": assignBool(value, on: appearance, at: \.reduceMotion)
        case "quality":
            if let raw = value as? String, let mode = SceneRenderQuality(rawValue: raw), mode != model.batch.quality {
                var next = model.batch
                next.quality = mode
                model.applyExportPreferences(next)
            }
        case "cleanStaticLayers":
            if let on = value as? Bool, on != model.batch.cleanStaticLayers {
                var next = model.batch
                next.cleanStaticLayers = on
                model.applyExportPreferences(next)
            }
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

    static func chooseImageFolder(_ model: AppModel) {
        if let url = chooseFolder(.images, current: model.settings.imageExportRoot, createsDirectories: true) {
            model.settings.imageExportRoot = url
        }
    }

    static func openImageFolder(_ model: AppModel) {
        let url = model.settings.imageExportRoot
        guard allowedFolder(url) else { return }
        do {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            if NSWorkspace.shared.open(url) { return }
        } catch { /* Show the same recovery action for an offline or inaccessible location. */ }
        let alert = NSAlert()
        alert.messageText = "无法打开保存位置"
        alert.informativeText = "请检查外置盘和访问权限，或选择其他文件夹。"
        alert.addButton(withTitle: "好")
        alert.runModal()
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
