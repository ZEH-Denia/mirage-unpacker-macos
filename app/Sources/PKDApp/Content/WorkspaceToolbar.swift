import SwiftUI
import AppKit
import PKDKit

/// Use the actual toolbar span, which changes when the sidebar is dragged or hidden.
/// These tiers reserve space for the title, the inspector toggle and the split export
/// button. Switching tiers does not depend on changes to the current selection.
enum LibraryToolbarLayout: Equatable {
    case compact, text, standard, wide

    init(columnWidth: CGFloat, sidebarHidden: Bool) {
        let available = columnWidth - (sidebarHidden ? 132 : 0)
        switch available {
        case ..<680: self = .compact
        case ..<770: self = .text
        case ..<900: self = .standard
        default: self = .wide
        }
    }

    var showsIcons: Bool { self == .standard || self == .wide }

    var searchWidth: CGFloat? {
        switch self {
        case .compact: return nil
        case .wide: return 208
        case .text: return 136
        case .standard: return 152
        }
    }

    var titleLimit: CGFloat {
        switch self {
        case .compact: return 68
        case .text: return 96
        case .standard: return 106
        case .wide: return 144
        }
    }
}

/// The window uses one native toolbar. Search remains a system search field, including ⌘F.
@MainActor
struct WorkspaceToolbar: ToolbarContent {
    @ObservedObject var model: AppModel
    @ObservedObject var appearance: AppearanceSettings
    let layout: LibraryToolbarLayout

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
                    Button("刷新素材库") { model.refresh() }.disabled(model.isScanning)
                    Button("管理素材库…") { model.openLibraryManagement() }
                } label: {
                    toolLabel("视图", symbol: appearance.showThumbnails ? "square.grid.2x2" : "list.bullet")
                }
                .accessibilityLabel("显示方式")
                .accessibilityIdentifier("library.view")
                .help("切换网格或列表、调整缩略图大小")
            }
            if #available(macOS 26, *) {
                ToolbarSpacer(.fixed, placement: .automatic)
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
                    toolLabel(layout == .wide ? "排序与筛选" : "筛选",
                              symbol: filtering ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease")
                }
                .accessibilityLabel("排序与筛选")
                .accessibilityValue(filtering ? "已筛选" : "全部")
                .accessibilityIdentifier("library.filter")
                .help(filtering ? "已应用筛选条件，点按修改或清除" : "调整排序、导出状态与 X-Ray 筛选")
            }
            if #available(macOS 26, *) {
                ToolbarSpacer(.fixed, placement: .automatic)
            }
            ToolbarItem(placement: .automatic) {
                Toggle(isOn: $model.isMultiSelecting) {
                    toolLabel("多选", symbol: model.isMultiSelecting ? "checkmark.circle.fill" : "checkmark.circle")
                }
                .toggleStyle(.button)
                .help(model.isMultiSelecting ? "退出多选，保留已选壁纸" : "多选壁纸，点按即可勾选或取消")
                .accessibilityLabel("多选壁纸")
                .accessibilityIdentifier("library.multiSelect")
            }
            if #available(macOS 26, *) {
                ToolbarSpacer(.fixed, placement: .automatic)
            }
            ToolbarItem(placement: .automatic) {
                Button { model.chooseLocalPackages() } label: {
                    toolLabel("导入", symbol: "folder.badge.plus")
                }
                .accessibilityLabel("导入壁纸包")
                .accessibilityIdentifier("library.import")
                .disabled(model.isImporting)
                .help("打开本地壁纸包 (⌘O)")
            }
            if #available(macOS 26, *) {
                ToolbarSpacer(.fixed, placement: .automatic)
                ToolbarItem(placement: .automatic) { LibrarySearchField(width: layout.searchWidth) }
                ToolbarSpacer(.fixed, placement: .primaryAction)
            } else {
                ToolbarItem(placement: .automatic) { LibrarySearchField(width: layout.searchWidth) }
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

    // At the smallest widths keep the verb visible instead of four unlabelled icons.
    @ViewBuilder private func toolLabel(_ title: String, symbol: String) -> some View {
        if !layout.showsIcons {
            Text(title).lineLimit(1).fixedSize()
        } else {
            HStack(spacing: 5) {
                Image(systemName: symbol).accessibilityHidden(true)
                Text(title)
            }
            .fixedSize()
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
            .frame(maxWidth: model.nav.isLibrary ? layout.titleLimit : 210, alignment: .leading)
            .padding(.leading, 12)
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
                Text(title)
                    .fontWeight(.semibold)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.82)
                    .padding(.horizontal, 5)
                    .frame(width: 88, height: 30)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("export.primary")
            .disabled(targets.isEmpty)
            .help(targets.isEmpty ? (items.isEmpty ? "请先选择壁纸" : "所选壁纸已在队列中") : "\(choice.wrappedValue.title) (⌘↩)")
            .accessibilityValue(choice.wrappedValue.title)
            ExportDisclosure(selection: choice)
                .frame(width: 34, height: 30)
                .overlay(alignment: .leading) {
                    Rectangle().fill(.white.opacity(0.45)).frame(width: 1, height: 15)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
                .overlay {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.white)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
        }
        .foregroundStyle(.white)
        .background(Color.accentColor, in: Capsule())
        .fixedSize()
        .disabled(model.pendingConfirm != nil)
    }
}

/// SwiftUI's borderless Menu hit-tests only the text line on macOS.
/// Give the full trailing segment to a native pull-down control.
private struct ExportDisclosure: NSViewRepresentable {
    @Binding var selection: SceneImageContent
    @Environment(\.isEnabled) private var isEnabled

    func makeNSView(context: Context) -> NSPopUpButton {
        let button = NSPopUpButton(frame: .zero, pullsDown: true)
        button.isBordered = false
        button.bezelStyle = .regularSquare
        (button.cell as? NSPopUpButtonCell)?.arrowPosition = .noArrow
        button.setAccessibilityLabel("选择导出内容")
        button.setAccessibilityIdentifier("export.options")
        button.toolTip = "选择导出内容"
        // The first entry is the pull-down's face. The SwiftUI overlay draws its symbol.
        button.addItem(withTitle: "")
        for option in SceneImageContent.exportChoices {
            let item = NSMenuItem(title: option.title, action: #selector(Coordinator.selectOption(_:)), keyEquivalent: "")
            item.representedObject = option.rawValue
            item.target = context.coordinator
            button.menu?.addItem(item)
        }
        return button
    }

    func updateNSView(_ button: NSPopUpButton, context: Context) {
        context.coordinator.selection = $selection
        button.isEnabled = isEnabled
        button.setAccessibilityValue(selection.title)
        for item in button.itemArray.dropFirst() {
            item.state = item.representedObject as? String == selection.rawValue ? .on : .off
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator($selection) }

    @MainActor
    final class Coordinator: NSObject {
        var selection: Binding<SceneImageContent>
        init(_ selection: Binding<SceneImageContent>) { self.selection = selection }

        @objc func selectOption(_ sender: NSMenuItem) {
            guard let raw = sender.representedObject as? String,
                  let option = SceneImageContent(rawValue: raw) else { return }
            selection.wrappedValue = option
        }
    }
}
