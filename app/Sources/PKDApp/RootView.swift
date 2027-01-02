import SwiftUI
import PKDKit

struct RootView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var appearance: AppearanceSettings
    @Environment(\.openSettings) private var openSettings
    @State private var toolbarLayout = LibraryToolbarLayout.compact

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
                .background(Color(nsColor: .textBackgroundColor))
                .navigationTitle(model.workspaceTitle)
                .toolbar { WorkspaceToolbar(model: model, appearance: appearance, layout: toolbarLayout) }
                .inspector(isPresented: inspectorBinding) {
                    InspectorPanel()
                        .inspectorColumnWidth(
                            min: PKD.Size.inspectorMin,
                            ideal: PKD.Size.inspectorIdeal,
                            max: PKD.Size.inspectorMax
                        )
                }
                .onGeometryChange(for: LibraryToolbarLayout.self) { [hidden = model.columnVisibility == .detailOnly] geometry in
                    LibraryToolbarLayout(columnWidth: geometry.size.width, sidebarHidden: hidden)
                } action: { toolbarLayout = $0 }
        }
        .navigationSplitViewStyle(.balanced)
        .tint(appearance.accentColor)
    }

    var body: some View {
        Group {
            if let item = model.previewItem {
                ImmersivePreview(item: item)
                    .id(item.id)
            } else {
                nativeWorkspace
            }
        }
        .frame(minWidth: PKD.Size.windowMinWidth, minHeight: PKD.Size.windowMinHeight)
        .background(
            WindowConfigurator(
                minSize: NSSize(width: PKD.Size.windowMinWidth, height: PKD.Size.windowMinHeight),
                debugWidth: UserDefaults.standard.object(forKey: "pkd.debug.windowWidth") as? CGFloat
            )
        )
        .sheet(item: $model.studioPanel) { panel in
            StudioSheet(panel: panel).environmentObject(model).environmentObject(appearance)
        }
        .sheet(item: $model.exportGallery) { request in
            ExportGallery(request: request) { model.exportGallery = nil }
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
            if model.isDetailSheetPresented && model.nav.isLibrary && model.previewItem == nil {
                compactDetailOverlay
            }
        }
        .alert(confirmationTitle, isPresented: confirmBinding, presenting: model.pendingConfirm) { request in
            Button("取消", role: .cancel) { model.pendingConfirm = nil }
            Button("开始导出") {
                model.pendingConfirm = nil
                model.performExtraction(request.items, sceneImageContent: request.sceneImageContent)
            }
        } message: { request in
            Text(model.exportConfirmationMessage(request))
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
                                .font(.system(size: 16))
                                .foregroundStyle(.secondary)
                                .frame(width: 32, height: 32)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .keyboardShortcut(.cancelAction)
                        .help("关闭详情")
                        .accessibilityLabel("关闭详情")
                        .accessibilityIdentifier("library.closeDetails")
                    }
                    .padding(.leading, PKD.Layout.libraryInset)
                    .padding(.trailing, PKD.Space.xs)
                    .padding(.vertical, 4)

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

    // MARK: - 绑定

    private var columnBinding: Binding<NavigationSplitViewVisibility> {
        Binding(
            get: { model.columnVisibility },
            set: { model.setColumnVisibility($0) }
        )
    }

    private var inspectorBinding: Binding<Bool> {
        Binding(
            get: { model.nav.isLibrary && model.isInspectorPresented },
            set: { if model.nav.isLibrary { model.setInspectorPresented($0) } }
        )
    }

    // MARK: - 提示

    private var confirmBinding: Binding<Bool> {
        Binding(
            get: { model.pendingConfirm != nil },
            set: { if !$0 { model.pendingConfirm = nil } }
        )
    }

    private var alertBinding: Binding<Bool> {
        Binding(
            get: { model.alertMessage != nil },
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
        let contents = request.sceneImageContent == .complete ? "一张整图" : "一张整图和全部图片散件"
        let folder = (settings.imageExportRoot.path as NSString).abbreviatingWithTildeInPath
        var lines = [
            "已选 \(count) 张壁纸，计划为每张导出\(contents)。",
            "保存到「\(folder)」",
            "遇到同名图片时：\(settings.imageConflictPolicy.title)"
        ]

        if request.sceneImageContent == .both {
            lines.append("无法合成整图时，会保留可用的散件。")
        }

        for check in request.diskChecks {
            if let available = check.available, available >= check.required { continue }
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
    case sidebarCollapsed, sidebarGap, medium, inspectorGap, wide

    init(width: CGFloat) {
        switch width {
        case ...PKD.Breakpoint.sidebarCollapse: self = .sidebarCollapsed
        case ..<PKD.Breakpoint.sidebarRestore: self = .sidebarGap
        case ...PKD.Breakpoint.inspectorCollapse: self = .medium
        case ..<PKD.Breakpoint.inspectorRestore: self = .inspectorGap
        default: self = .wide
        }
    }

    var representativeWidth: CGFloat {
        switch self {
        case .sidebarCollapsed: return PKD.Breakpoint.sidebarCollapse
        case .sidebarGap: return PKD.Breakpoint.sidebarCollapse + 1
        case .medium: return PKD.Breakpoint.sidebarRestore
        case .inspectorGap: return PKD.Breakpoint.inspectorCollapse + 1
        case .wide: return PKD.Breakpoint.inspectorRestore
        }
    }
}

// MARK: - 内容区

private struct ContentColumn: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            if model.nav.isLibrary { notice }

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
