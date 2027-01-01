import SwiftUI
import PKDKit

struct RootView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var appearance: AppearanceSettings
    @EnvironmentObject private var accessibility: AccessibilitySettings
    @Environment(\.openSettings) private var openSettings
    @State private var referenceUnavailable = false

    private var referenceURL: URL? {
        guard !referenceUnavailable else { return nil }
        return ReferenceLibraryView.entryURL(appearance: appearance, accessibility: accessibility)
    }

    private var nativeWorkspace: some View {
        NavigationSplitView(columnVisibility: columnBinding) {
            NavigationSidebar()
                .navigationSplitViewColumnWidth(
                    min: PKD.Size.sidebarMin,
                    ideal: PKD.Size.sidebarIdeal,
                    max: PKD.Size.sidebarMax
                )
        } detail: {
            ContentColumn()
                .navigationSplitViewColumnWidth(min: PKD.Size.contentMin, ideal: 760)
                .background {
                    PKDCanvas()
                        .clipShape(RoundedRectangle(cornerRadius: PKD.Radius.panel))
                        .padding(PKD.Space.xxs)
                }
                .inspector(isPresented: inspectorBinding) {
                    InspectorPanel()
                        .inspectorColumnWidth(
                            min: PKD.Size.inspectorMin,
                            ideal: PKD.Size.inspectorIdeal,
                            max: PKD.Size.inspectorMax
                        )
                }
        }
        .navigationSplitViewStyle(.balanced)
        .tint(appearance.accentColor)
        .toolbar { toolbarContent }
        .toolbarBackground(.hidden, for: .windowToolbar)
    }

    var body: some View {
        Group {
            if let indexURL = referenceURL {
                ReferenceLibraryView(indexURL: indexURL, openSettings: { openSettings() },
                                     onFailure: { referenceUnavailable = true })
                    .ignoresSafeArea(edges: .top)
                    .toolbar {
                        ToolbarItem(placement: .principal) {
                            Color.clear.frame(width: 1, height: 1).accessibilityHidden(true)
                        }
                    }
                    .toolbarBackground(.hidden, for: .windowToolbar)
                    .dropDestination(for: URL.self) { urls, _ in
                        guard model.nav.isLibrary else { return false }
                        model.importWallpapers(urls)
                        return !urls.isEmpty
                    } isTargeted: {
                        model.isDropTargeted = $0
                    }
            } else {
                nativeWorkspace
            }
        }
        .background { PKDCanvas().ignoresSafeArea(edges: .top) }
        .frame(minWidth: PKD.Size.windowMinWidth, minHeight: PKD.Size.windowMinHeight)
        .background(
            WindowConfigurator(
                minSize: NSSize(width: PKD.Size.windowMinWidth, height: PKD.Size.windowMinHeight),
                debugWidth: UserDefaults.standard.object(forKey: "pkd.debug.windowWidth") as? CGFloat
            )
        )
        .background(WindowScrollStyler())
        .sheet(item: $model.studioPanel) { panel in
            StudioSheet(panel: panel).environmentObject(model)
        }
        .sheet(item: $model.exportGallery) { request in
            ReferencePane(surface: .gallery, galleryRequest: request, closeGallery: { model.exportGallery = nil }) {
                ExportGallery(request: request) { model.exportGallery = nil }
            }
        }
        .task {
            // 冒烟钩子：pkd.debug.settings=1 时自动打开设置窗口，供截图回归
            guard UserDefaults.standard.bool(forKey: "pkd.debug.settings") else { return }
            try? await Task.sleep(nanoseconds: 900_000_000)
            openSettings()
        }
        .onGeometryChange(for: WindowWidthRegion.self) {
            WindowWidthRegion(width: $0.size.width)
        } action: { region in
            // 必须测 NavigationSplitView 外层：折叠检查器会改变内容列宽度，
            // 若测内容列会形成「折叠→变宽→展开→变窄」的回环
            Task { @MainActor in model.noteWindowWidth(region.representativeWidth) }
        }
        // 窄窗详情使用可点击遮罩，点击详情以外的区域即可返回素材库。
        .overlay {
            if referenceURL == nil, model.isDetailSheetPresented {
                compactDetailOverlay
            }
        }
        .alert(confirmationTitle, isPresented: confirmBinding) {
            Button("取消", role: .cancel) { model.pendingConfirm = nil }
            Button(model.pendingConfirm?.imageOnly == true ? "开始导出" : "开始解包") {
                if let request = model.pendingConfirm {
                    model.pendingConfirm = nil
                    model.performExtraction(
                        request.items,
                        imageOnly: request.imageOnly,
                        sceneImageContent: request.sceneImageContent
                    )
                }
            }
        } message: {
            if let request = model.pendingConfirm {
                Text(model.exportConfirmationMessage(request))
            }
        }
        .alert("提示", isPresented: alertBinding) {
            Button("好", role: .cancel) { model.alertMessage = nil }
        } message: {
            Text(model.alertMessage ?? "")
        }
    }

    private var compactDetailOverlay: some View {
        GeometryReader { geometry in
            ZStack {
                Color.black.opacity(0.45)
                    .contentShape(Rectangle())
                    .onTapGesture { model.isDetailSheetPresented = false }
                    .accessibilityHidden(true)

                VStack(spacing: 0) {
                    HStack {
                        Text("壁纸详情")
                            .font(.callout.weight(.semibold))
                            .accessibilityAddTraits(.isHeader)
                        Spacer()
                        Button {
                            model.isDetailSheetPresented = false
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(PKD.Palette.secondary)
                        }
                        .buttonStyle(.plain)
                        .keyboardShortcut(.cancelAction)
                        .help("关闭详情")
                        .accessibilityLabel("关闭详情")
                    }
                    .padding(.horizontal, PKD.Layout.libraryInset)
                    .padding(.vertical, PKD.Space.s)

                    DetailInspector(showsHeading: false)
                }
                .frame(width: min(420, max(0, geometry.size.width - 32)),
                       height: min(620, max(0, geometry.size.height - 32)))
                .pkdWorkspacePanel()
                .shadow(color: .black.opacity(0.25), radius: 18, y: 8)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: - 工具栏

    /// 导航已经在侧栏里，工具栏只留全局动作；
    /// 窄窗侧栏会自动收起，那时才补一个导航菜单，避免无路可走。
    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        if model.layout == .narrow {
            ToolbarItem(placement: .navigation) {
                navMenu
            }
        }

        ToolbarItem(placement: .primaryAction) {
            HStack(spacing: PKD.Space.xs) {
                moreMenu
                    .pkdGlass(in: Circle(), interactive: true, clear: true)

                Button {
                    model.refreshCurrentContext()
                } label: {
                    toolbarIcon("刷新", symbol: "arrow.clockwise")
                        .pkdGlass(in: Circle(), interactive: true, clear: true)
                }
                .buttonStyle(.plain)
                .help("刷新当前页面（⌘R）")
                .disabled(model.isScanning || model.isScanningStorage)
            }
        }

        if case .library = model.nav {
            ToolbarItem(placement: .primaryAction) {
                Button("多选") { model.isMultiSelecting.toggle() }
                    .pkdPillButton(prominent: model.isMultiSelecting)
                    .controlSize(.regular)
                    .help(model.isMultiSelecting ? "退出多选" : "开启多选")
                    .accessibilityAddTraits(model.isMultiSelecting ? .isSelected : [])
            }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    model.toggleInspector()
                } label: {
                    toolbarIcon("详情", symbol: "sidebar.trailing")
                        .pkdGlass(in: Circle(), interactive: true, clear: true)
                }
                .buttonStyle(.plain)
                .help("打开或关闭壁纸详情（⌥⌘L）")
                .disabled(model.focusedItem == nil && !model.isInspectorPresented)
            }
        }
    }

    private func toolbarIcon(_ title: String, symbol: String) -> some View {
        Label(title, systemImage: symbol)
            .labelStyle(.iconOnly)
            .font(.system(size: 14, weight: .medium))
            .frame(width: PKD.Control.height, height: PKD.Control.height)
            .contentShape(Circle())
    }

    private var navMenu: some View {
        Menu {
            ForEach(NavItem.libraryItems) { item in
                Button {
                    model.nav = item
                } label: {
                    Label(item.title, systemImage: item.icon)
                }
            }

            Divider()

            Button { model.nav = .queue } label: { Label("队列", systemImage: "tray.full") }
            Button { model.nav = .storage } label: { Label("存储", systemImage: "externaldrive") }
        } label: {
            Label(model.nav.title, systemImage: model.nav.icon)
        }
        .labelStyle(.iconOnly)
        .menuIndicator(.hidden)
        .help("切换页面（当前：\(model.nav.title)）")
    }

    /// 页面级命令合并进一个「更多」菜单，随导航位置变化
    private var moreMenu: some View {
        Menu {
            if model.nav.isLibrary {
                Button("预览包内容…") { model.openPreview(model.focusedItem) }
                    .disabled(model.focusedItem?.isExtractable != true)
                Button("管理素材库…") { model.studioPanel = .libraries }
                Button("图片导出规则…") { model.studioPanel = .rules }
                if model.filteringSource { Button("显示所有素材库") { model.showLibrary() } }
                Divider()
            }
            switch model.nav {
            case .library:
                Button {
                    if let item = model.focusedItem {
                        model.revealInFinder(item.pkgURL ?? item.folderURL)
                    }
                } label: {
                    Label("在 Finder 中显示", systemImage: "magnifyingglass")
                }
                .disabled(model.focusedItem == nil)

                Button {
                    if let item = model.focusedItem {
                        model.openOutput(for: item)
                    }
                } label: {
                    Label("打开保存文件夹", systemImage: "folder")
                }
                .disabled(model.focusedItem == nil || model.history.entry(for: model.focusedItem?.id ?? "") == nil)

                Menu("选择本次导出方式") {
                    Button("完整解包") { model.requestExtraction(imageOnly: false) }
                    ForEach(SceneImageContent.allCases, id: \.self) { content in
                        Button(content.actionTitle) {
                            model.requestExtraction(imageOnly: true, sceneImageContent: content)
                        }
                    }
                }
                .disabled(model.extractableSelection.isEmpty || model.pendingConfirm != nil)

            case .queue:
                Button {
                    model.queue.retryAllFailed()
                } label: {
                    Label("重试失败任务", systemImage: "arrow.clockwise.circle")
                }
                .disabled(model.queue.failedCount == 0)

                Button {
                    model.queue.removeFinished()
                } label: {
                    Label("清除已完成任务", systemImage: "trash")
                }
                .disabled(!model.queue.jobs.contains { $0.state.isTerminal })

            case .storage:
                // 全选 / 移到废纸篓是存储页页头上的常驻按钮，这里不重复
                EmptyView()
            }

            Divider()

            Button {
                model.queue.cancelAll()
            } label: {
                Label("取消全部任务", systemImage: "stop.circle")
            }
            .disabled(model.queue.activeCount == 0)
        } label: {
            toolbarIcon("更多", symbol: "ellipsis")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .frame(width: PKD.Control.height, height: PKD.Control.height)
        .accessibilityLabel("更多")
        .help("更多操作")
    }

    // MARK: - 绑定

    private var columnBinding: Binding<NavigationSplitViewVisibility> {
        Binding(
            get: { model.columnVisibility },
            set: { model.setColumnVisibility($0) }
        )
    }

    private var inspectorBinding: Binding<Bool> {
        Binding(
            get: { model.isInspectorPresented },
            set: { model.setInspectorPresented($0) }
        )
    }

    // MARK: - 提示

    private var confirmBinding: Binding<Bool> {
        Binding(
            get: { referenceURL == nil && model.pendingConfirm != nil },
            set: { if !$0 { model.pendingConfirm = nil } }
        )
    }

    private var alertBinding: Binding<Bool> {
        Binding(
            get: { referenceURL == nil && model.alertMessage != nil },
            set: { if !$0 { model.alertMessage = nil } }
        )
    }

    private var confirmationTitle: String {
        guard let request = model.pendingConfirm else { return "确认操作" }
        return request.actionTitle
    }

}

extension AppModel {
    func exportConfirmationMessage(_ request: ConfirmRequest) -> String {
        let count = request.items.count
        let folder = request.imageOnly ? settings.imageExportRoot : settings.outputRoot
        var lines = [
            request.imageOnly ? "将从 \(count) 张壁纸保存图片。" : "将完整保存 \(count) 张壁纸的文件。",
            "保存到「\(FileManager.default.displayName(atPath: folder.path))」"
        ]
        if request.imageOnly {
            if request.sceneImageContent != .parts { lines.append("场景合成 · " + batch.quality.title) }
            if batch.isFiltered { lines.append("筛选 · " + batch.summary) }
            lines.append("遇到同名图片时：\(settings.imageConflictPolicy.title)")
        }

        for check in request.diskChecks {
            let required = ByteCountFormatter.string(fromByteCount: check.required, countStyle: .file)
            guard let available = check.available else {
                lines.append("\(check.label)预计需要 \(required)，无法读取剩余空间。")
                continue
            }
            let remaining = ByteCountFormatter.string(fromByteCount: available, countStyle: .file)
            let warning = available < check.required ? "空间可能不足。" : ""
            lines.append("\(check.label)预计需要 \(required)，可用 \(remaining)。\(warning)")
        }
        return lines.joined(separator: "\n")
    }
}

/// Only notify the model when a resize crosses a layout threshold. The
/// intermediate regions preserve the existing collapse/restore hysteresis.
private enum WindowWidthRegion: Equatable {
    case sidebarCollapsed, sidebarGap, narrow, medium, inspectorGap, wideGap, wide

    init(width: CGFloat) {
        switch width {
        case ...PKD.Breakpoint.sidebarCollapse: self = .sidebarCollapsed
        case ..<PKD.Breakpoint.sidebarRestore: self = .sidebarGap
        case ..<PKD.Breakpoint.tabMenu: self = .narrow
        case ...PKD.Breakpoint.inspectorCollapse: self = .medium
        case ..<PKD.Breakpoint.inspectorRestore: self = .inspectorGap
        case ..<PKD.Breakpoint.tabIcons: self = .wideGap
        default: self = .wide
        }
    }

    var representativeWidth: CGFloat {
        switch self {
        case .sidebarCollapsed: return PKD.Breakpoint.sidebarCollapse
        case .sidebarGap: return PKD.Breakpoint.sidebarCollapse + 1
        case .narrow: return PKD.Breakpoint.sidebarRestore
        case .medium: return PKD.Breakpoint.tabMenu
        case .inspectorGap: return PKD.Breakpoint.inspectorCollapse + 1
        case .wideGap: return PKD.Breakpoint.inspectorRestore
        case .wide: return PKD.Breakpoint.tabIcons
        }
    }
}

// MARK: - 内容区

private struct ContentColumn: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            notice

            Group {
                switch model.nav {
                case .library:
                    WallpaperGridView()
                case .queue:
                    JobQueueView()
                case .storage:
                    StorageView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        // 任务条占据底部安全区：为它让位，绝不盖住页面内容
        .safeAreaInset(edge: .bottom, spacing: 0) {
            TaskBar()
        }
    }

    @ViewBuilder
    private var notice: some View {
        switch model.engineStatus {
        case .missing:
            NoticeBar(
                color: .red,
                icon: "exclamationmark.triangle.fill",
                title: "暂时无法处理壁纸",
                detail: "请重新安装 PKD 后再试。"
            )
        case .broken:
            NoticeBar(
                color: .orange,
                icon: "exclamationmark.triangle.fill",
                title: "暂时无法处理壁纸",
                detail: "请重启 PKD。如果仍无法使用，请重新安装。"
            )
        case .unknown, .ok:
            EmptyView()
        }
    }
}
