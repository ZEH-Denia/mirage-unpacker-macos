import SwiftUI
import PKDKit

/// The window uses one native toolbar. Search remains a system search field, including ⌘F.
@MainActor
struct WorkspaceToolbar: ToolbarContent {
    @ObservedObject var model: AppModel
    @ObservedObject var appearance: AppearanceSettings

    var body: some ToolbarContent {
        if #available(macOS 26, *) {
            ToolbarItem(placement: .navigation) { title }
                .sharedBackgroundVisibility(.hidden)
            ToolbarSpacer(.flexible, placement: .automatic)
        } else {
            ToolbarItem(placement: .navigation) { title }
        }
        if model.nav.isLibrary {
            ToolbarItem(placement: .automatic) {
                Menu {
                    Picker("显示方式", selection: $appearance.showThumbnails) {
                        Label("网格", systemImage: "square.grid.2x2").tag(true)
                        Label("列表", systemImage: "list.bullet").tag(false)
                    }
                    .pickerStyle(.inline)
                    if appearance.showThumbnails {
                        Divider()
                        Button("放大缩略图") { adjustThumbnail(by: 32) }
                            .disabled(appearance.thumbnailSize >= AppearanceSettings.thumbnailRange.upperBound)
                        Button("缩小缩略图") { adjustThumbnail(by: -32) }
                            .disabled(appearance.thumbnailSize <= AppearanceSettings.thumbnailRange.lowerBound)
                        Button("恢复默认大小") { appearance.density = .standard }
                    }
                    Divider()
                    Toggle("多选", isOn: $model.isMultiSelecting)
                    Button("刷新素材库") { model.refresh() }.disabled(model.isScanning)
                    Button("管理素材库…") { model.openLibraryManagement() }
                } label: {
                    menuIcon("显示方式", symbol: appearance.showThumbnails ? "square.grid.2x2" : "list.bullet")
                }
                .accessibilityLabel("显示方式")
                .help("切换网格或列表、调整缩略图大小")
            }
            ToolbarItem(placement: .automatic) {
                Menu {
                    if model.filter != .recent {
                        Picker("排序方式", selection: $model.sort) {
                            ForEach(LibrarySort.allCases) { sort in Text(sort.label).tag(sort) }
                        }
                        .pickerStyle(.inline)
                        Divider()
                    } else {
                        Button("清空最近使用") { model.clearRecent() }
                        Divider()
                    }
                    Picker("导出状态", selection: $model.exportFilter) {
                        ForEach(AppModel.ExportFilter.allCases) { filter in Text(filter.title).tag(filter) }
                    }
                    .pickerStyle(.inline)
                    Toggle("仅显示 X-Ray", isOn: $model.onlyXRay)
                    if filtering {
                        Divider()
                        Button("清除筛选") { model.clearLibraryFilters() }
                    }
                } label: {
                    menuIcon("排序与筛选", symbol: filtering ? "line.3.horizontal.decrease.circle.fill" : "slider.horizontal.3")
                }
                .accessibilityLabel("排序与筛选")
                .help(filtering ? "已应用筛选条件" : "排序与筛选")
            }
            ToolbarItem(placement: .automatic) {
                Button { model.chooseLocalPackages() } label: {
                    Label("导入壁纸包", systemImage: "folder.badge.plus")
                }
                .disabled(model.isImporting)
                .help("打开本地壁纸包 (⌘O)")
            }
            if #available(macOS 26, *) {
                ToolbarSpacer(.fixed, placement: .automatic)
                ToolbarItem(placement: .automatic) { LibrarySearchField() }
                ToolbarSpacer(.fixed, placement: .primaryAction)
            } else {
                ToolbarItem(placement: .automatic) { LibrarySearchField() }
            }
            ToolbarItem(placement: .primaryAction) {
                Button { model.toggleInspector() } label: {
                    Label("详情", systemImage: model.isInspectorPresented || model.isDetailSheetPresented
                          ? "info.circle.fill" : "info.circle")
                }
                .help("显示或隐藏详情 (⌥⌘L)")
                .disabled(model.compactDetailMode && model.focusedItem == nil && !model.isDetailSheetPresented)
            }
            if #available(macOS 26, *) {
                ToolbarItem(placement: .primaryAction) { exportButton }
                    .sharedBackgroundVisibility(.hidden)
            } else {
                ToolbarItem(placement: .primaryAction) { exportButton }
            }
        } else if model.nav == .storage {
            ToolbarItem(placement: .primaryAction) {
                Button { model.refreshStorage() } label: {
                    Label("重新扫描", systemImage: "arrow.clockwise")
                }
                .disabled(model.isScanningStorage)
                .help("重新扫描存储空间 (⌘R)")
            }
        }
    }

    // AppKit uses the symbol description for native menu buttons.
    private func menuIcon(_ title: String, symbol: String) -> some View {
        Label {
            Text(title)
        } icon: {
            if let icon = NSImage(systemSymbolName: symbol, accessibilityDescription: title) {
                Image(nsImage: icon)
            } else {
                Image(systemName: symbol)
            }
        }
    }

    private var title: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(model.workspaceTitle).font(.system(size: 16, weight: .semibold))
            if model.nav.isLibrary, let message = model.exportFeedback {
                Text(message).font(.caption).foregroundStyle(.secondary)
            }
        }
            .lineLimit(1)
            .truncationMode(.middle)
            .frame(maxWidth: model.layout == .narrow ? 114 : 210, alignment: .leading)
            .padding(.leading, 6)
            .accessibilityAddTraits(.isHeader)
            .help(model.workspaceTitle)
    }

    private var exportButton: some View {
        NativeExportButton(items: model.visibleExportSelection).layoutPriority(10)
    }

    private var filtering: Bool { model.onlyXRay || model.exportFilter != .any }

    private func adjustThumbnail(by delta: CGFloat) {
        let limits = AppearanceSettings.thumbnailRange
        appearance.thumbnailSize = min(limits.upperBound, max(limits.lowerBound, appearance.thumbnailSize + delta))
    }
}

/// The disclosure remains available with an empty selection.
struct NativeExportButton: View {
    @EnvironmentObject private var model: AppModel
    let items: [WallpaperItem]

    private var choice: Binding<SceneImageContent> {
        Binding(get: { model.settings.sceneImageContent.exportChoice }, set: model.setExportChoice)
    }

    var body: some View {
        let targets = model.unscheduled(items.filter(\.isExtractable), content: choice.wrappedValue)
        let title = targets.isEmpty ? (items.isEmpty ? "导出" : "已入队") : "导出 \(targets.count) 张"
        HStack(spacing: 0) {
            Button { model.requestExtraction(for: targets) } label: {
                Text(title).fontWeight(.semibold)
                    .padding(.leading, 13).padding(.trailing, 10)
                    .frame(minHeight: 30).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(targets.isEmpty)
            .help(targets.isEmpty ? (items.isEmpty ? "请先选择壁纸" : "所选壁纸已在队列中") : "\(choice.wrappedValue.title) (⌘↩)")
            .accessibilityValue(choice.wrappedValue.title)
            Rectangle().fill(.white.opacity(0.45)).frame(width: 1, height: 15)
                .accessibilityHidden(true)
            Menu {
                Picker("导出内容", selection: choice) {
                    ForEach(SceneImageContent.exportChoices, id: \.self) { option in
                        Text(option.title).tag(option)
                    }
                }
                .pickerStyle(.inline)
            } label: {
                Color.clear.frame(width: 32, height: 30).contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .frame(width: 32, height: 30)
            .overlay {
                Image(systemName: "chevron.down")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.white)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .accessibilityLabel("选择导出内容")
            .accessibilityValue(choice.wrappedValue.title)
            .help("选择导出内容")
        }
        .foregroundStyle(.white)
        .background(Color.accentColor, in: Capsule())
        .fixedSize()
        .disabled(model.pendingConfirm != nil)
    }
}
