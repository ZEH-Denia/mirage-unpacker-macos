import SwiftUI
import PKDKit

enum StudioPanel: Identifiable {
    case libraries, rules, preview(WallpaperItem)
    var id: String {
        switch self {
        case .libraries: return "libraries"
        case .rules: return "rules"
        case .preview(let item): return "preview-" + item.id
        }
    }
}

struct ExportPreferences: Codable, Equatable {
    var rules = BatchRules()
    var quality = SceneRenderQuality.high
    private var clean: Bool? = nil
    var cleanStaticLayers: Bool {
        get { clean ?? true }
        set { clean = newValue }
    }
    static func load(from url: URL) throws -> Self {
        do { return try JSONDecoder().decode(Self.self, from: Data(contentsOf: url)) }
        catch CocoaError.fileReadNoSuchFile { return Self() }
    }
    func save(to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(self).write(to: url, options: .atomic)
    }
}

struct StudioSheet: View {
    let panel: StudioPanel
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var appearance: AppearanceSettings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        switch panel {
        case .libraries: LibraryLocationsView()
        case .rules: ExportRulesView(initial: model.batch)
        case .preview(let item):
            PackagePreviewView(item: item, engineURL: model.queue.engineURL, cleanStaticLayers: model.batch.cleanStaticLayers,
                               quality: model.batch.quality, reduceMotion: appearance.reducesMotion(system: reduceMotion), xrayComparison: { normal, layer in
                AnyView(XRayComparisonView(normalURL: normal, xrayURL: layer))
            })
        }
    }
}

private struct ExportRulesView: View {
    @EnvironmentObject private var model: AppModel
    @State private var draft: ExportPreferences
    init(initial: ExportPreferences) { _draft = State(initialValue: initial) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("合成画质", systemImage: "slider.horizontal.3").font(.title2.bold())
            Text("以下设置仅影响整图，散件保留原始尺寸。")
                .foregroundStyle(.secondary)
            Form {
                Section("场景合成") {
                    Picker("质量", selection: $draft.quality) {
                        ForEach(SceneRenderQuality.allCases) { mode in Text(mode.title).tag(mode) }
                    }.pickerStyle(.segmented).labelsHidden().accessibilityLabel("合成质量")
                    Toggle("静态画面修复", isOn: $draft.cleanStaticLayers)
                        .help("修补渐变缺块和视差露底，隐藏空白媒体控件。仅影响整图。")
                    Text(draft.quality.detail).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }.formStyle(.grouped)
            if let error = model.preferencesError { Text(error).foregroundStyle(.red) }
            HStack {
                Button("恢复默认") { draft = ExportPreferences() }
                Spacer()
                Button("取消") { model.studioPanel = nil }.keyboardShortcut(.cancelAction)
                Button("保存") { model.applyExportPreferences(draft) }.keyboardShortcut(.defaultAction)
            }
        }.padding(22).frame(width: 530, height: 315)
    }
}

private struct LibraryLocationsView: View {
    @EnvironmentObject private var model: AppModel
    @State private var viewingGroups = false
    @State private var checking = false
    @State private var scan: LibraryCatalog.DuplicateScan?
    @State private var task: Task<Void,Never>?
    @State private var checkID = UUID()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("管理素材库", systemImage: "books.vertical").font(.title2.bold())
                Spacer()
                if model.isScanning { ProgressView().controlSize(.small) }
                Button("重新扫描") { stop(); model.refresh() }.disabled(model.isScanning)
            }
            Text("位置可以来自 Mirage、Steam 创意工坊、本地归档或外置硬盘。移除位置会保留原文件、收藏和历史。")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if viewingGroups, let scan { groups(scan) } else {
            List {
                ForEach(model.librarySections) { section in
                    HStack(spacing: 12) {
                        Image(systemName: section.issue == nil ? "folder.fill" : "externaldrive.badge.questionmark")
                            .font(.title2).foregroundStyle(section.issue == nil ? Color.accentColor : Color.orange)
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(section.title).font(.headline).lineLimit(1)
                                if section.root.path == model.settings.libraryRoot.path {
                                    Text("主素材库").font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            Text(section.root.path).lineLimit(1).truncationMode(.middle)
                                .font(.caption).foregroundStyle(.secondary).help(section.root.path)
                            Text(section.issue ?? "\(section.items.count) 项壁纸").font(.callout)
                                .foregroundStyle(section.issue == nil ? Color.secondary : Color.orange)
                        }
                        Spacer()
                        if section.root.path == model.settings.libraryRoot.path {
                            Button("更换…") { changePrimary() }
                                .disabled(model.isScanning || DevelopmentEnvironment.isDevelopment)
                        }
                        Button("浏览") { model.showLibrary(section.id) }.disabled(section.issue != nil)
                        if section.root.path != model.settings.libraryRoot.path {
                            Button("移除") {
                                stop()
                                model.updateLibraries(model.additionalLibraries.filter { $0.path != section.id })
                            }.disabled(model.isScanning)
                        }
                    }.padding(.vertical, 6).buttonStyle(.bordered)
                }
            }.listStyle(.inset).clipShape(RoundedRectangle(cornerRadius: 10))
            }
            HStack {
                Menu("添加位置") {
                    Button("选择文件夹…") { selectFolders() }
                    Button("Mirage 默认目录") { add([LibraryScanner.defaultRoot]) }
                    Button("Steam 创意工坊默认目录") { add([LibraryCatalog.steamRoot]) }
                }.fixedSize().disabled(DevelopmentEnvironment.isDevelopment || model.isScanning)
                Button("浏览全部") { model.showLibrary() }
                Spacer()
                if checking { ProgressView().controlSize(.small) }
                Button(checking ? "停止检查" : "检查重复壁纸") {
                    if checking { stop() } else { compare() }
                }.disabled(model.isScanning || model.librarySections.isEmpty)
            }
            if let scan {
                HStack {
                    Text("发现 \(scan.groups.count) 组内容相同的包，共 \(scan.ids.count) 项。未能读取 \(scan.unreadable) 项。")
                    Spacer()
                    if !scan.groups.isEmpty {
                        Button(viewingGroups ? "返回位置" : "按组查看") { viewingGroups.toggle() }
                    }
                }
            }
            if let error = model.libraryError { Text(error).foregroundStyle(.red) }
            HStack {
                Text(viewingGroups ? "每组中的文件内容相同，点击文件夹图标可定位原件。" : "主素材库排在首位。").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("完成") { model.studioPanel = nil }.keyboardShortcut(.defaultAction)
            }
        }.padding(22).frame(width: 660, height: 500)
        .onDisappear { stop() }
        .onChange(of: model.thumbnailRevision) { _, _ in stop() }
    }
    private func groups(_ scan: LibraryCatalog.DuplicateScan) -> some View {
        List {
            ForEach(Array(scan.groups.enumerated()), id: \.offset) { index, ids in
                Section("第 \(index + 1) 组 · \(ids.count) 份") {
                    ForEach(ids, id: \.self) { id in
                        if let item = model.libraryItem(withID: id), let url = item.pkgURL {
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(item.title).font(.headline).lineLimit(2)
                                    Text(url.path).font(.callout).foregroundStyle(.secondary)
                                        .lineLimit(2).textSelection(.enabled).help(url.path)
                                }
                                Spacer()
                                Button { model.revealInFinder(url) } label: { Image(systemName: "folder") }
                                    .accessibilityLabel("在 Finder 中显示 \(item.title)")
                            }
                        }
                    }
                }
            }
        }.listStyle(.inset)
    }

    private func changePrimary() {
        let picker = NSOpenPanel()
        picker.canChooseDirectories = true
        picker.canChooseFiles = false
        picker.directoryURL = model.settings.libraryRoot
        picker.prompt = "设为主素材库"
        if picker.runModal() == .OK, let url = picker.url {
            stop()
            model.updateLibraries(model.additionalLibraries, primaryRoot: url)
        }
    }
    private func selectFolders() {
        let picker = NSOpenPanel()
        picker.canChooseDirectories = true
        picker.canChooseFiles = false
        picker.allowsMultipleSelection = true
        picker.prompt = "添加"
        if picker.runModal() == .OK { add(picker.urls) }
    }
    private func add(_ urls: [URL]) {
        stop()
        model.updateLibraries(model.additionalLibraries + urls)
    }
    private func stop() {
        checkID = UUID()
        task?.cancel()
        task = nil
        scan = nil
        checking = false
        viewingGroups = false
    }
    private func compare() {
        stop()
        checking = true
        let id = checkID
        let items = model.librarySections.flatMap(\.items)
        task = Task { @MainActor in
            let worker = Task.detached(priority: .utility) { try LibraryCatalog.duplicates(in: items) }
            let result = await withTaskCancellationHandler(operation: { await worker.result }, onCancel: { worker.cancel() })
            guard checkID == id, !Task.isCancelled else { return }
            checking = false
            if case .success(let matches) = result { scan = matches }
        }
    }
}
