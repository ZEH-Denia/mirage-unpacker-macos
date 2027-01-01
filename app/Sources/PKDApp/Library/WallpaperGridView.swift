import SwiftUI
import PKDKit

/// Use the width proposed by the split view (after sidebar, inspector and safe area),
/// including during live resize. Keyboard navigation uses the same column count.
struct WallpaperGridLayout: Equatable {
    let columnCount: Int
    let tileWidth: CGFloat
    let horizontalInset: CGFloat
    let columnSpacing: CGFloat
    let rowSpacing: CGFloat

    init(width: CGFloat, target: CGFloat, compact: Bool, list: Bool, pinchColumns: Int? = nil) {
        let width = width.isFinite ? min(32_768, max(width, 1)) : 1
        let inset: CGFloat = width < 600 ? 12 : 16
        let gap: CGFloat = compact ? 8 : 10
        let usable = max(width - 2 * inset, 1)
        let preferred = Self.clamp(target)
        let suggested = Int(((usable + gap) / (preferred + gap)).rounded())
        let limit = max(1, Int((usable + gap) / (AppearanceSettings.thumbnailRange.lowerBound + gap)))
        let n = list ? 1 : min(max(1, pinchColumns ?? suggested), limit)
        columnCount = n
        horizontalInset = inset
        columnSpacing = gap
        rowSpacing = list ? 2 : (compact ? 14 : 20)
        tileWidth = (usable - gap * CGFloat(n - 1)) / CGFloat(n)
    }

    static func clamp(_ value: CGFloat) -> CGFloat {
        let range = AppearanceSettings.thumbnailRange
        return value.isFinite ? min(range.upperBound, max(range.lowerBound, value)) : range.lowerBound
    }

    func destination(from index: Int, count: Int, key: KeyEquivalent) -> Int? {
        guard (0..<count).contains(index) else { return nil }
        switch key {
        case .leftArrow: return columnCount > 1 && index > 0 ? index - 1 : nil
        case .rightArrow: return columnCount > 1 && index + 1 < count ? index + 1 : nil
        case .upArrow: return index >= columnCount ? index - columnCount : nil
        case .downArrow:
            guard index / columnCount < (count - 1) / columnCount else { return nil }
            return min(count - 1, index + columnCount)
        default: return nil
        }
    }
}

struct WallpaperGridView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var appearance: AppearanceSettings
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @GestureState private var pinchColumns: Int?
    @FocusState private var focusedID: String?
    @State private var keyboardTarget: String?

    var body: some View {
        VStack(spacing: 0) {
            notices
            if model.filteredItems.isEmpty {
                emptyState
            } else {
                GeometryReader { proxy in
                    let layout = layout(for: proxy.size.width, pinch: pinchColumns)
                    browser(layout: layout)
                        .simultaneousGesture(pinch(in: proxy.size.width),
                                             including: appearance.showThumbnails ? .all : .subviews)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .dropDestination(for: URL.self) { urls, _ in
            guard !urls.isEmpty else { return false }
            model.importWallpapers(urls)
            return true
        } isTargeted: { model.isDropTargeted = $0 }
        .overlay {
            if model.isDropTargeted {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.accentColor, lineWidth: 3)
                    .overlay {
                        Label("释放以导入壁纸", systemImage: "arrow.down.doc")
                            .padding(14).background(.regularMaterial, in: Capsule())
                    }
                    .padding(6)
                    .allowsHitTesting(false)
            }
        }
    }

    private func layout(for width: CGFloat, target: CGFloat? = nil, pinch: Int? = nil) -> WallpaperGridLayout {
        WallpaperGridLayout(width: width, target: target ?? appearance.thumbnailSize,
                            compact: appearance.density == .compact, list: !appearance.showThumbnails,
                            pinchColumns: pinch)
    }

    /// Only change the number of columns when crossing a threshold. Store one size
    /// on completion instead of publishing a new setting for every gesture event.
    private func pinch(in width: CGFloat) -> some Gesture {
        let start = appearance.thumbnailSize
        return MagnifyGesture(minimumScaleDelta: 0.025)
            .updating($pinchColumns) { event, columns, transaction in
                transaction.disablesAnimations = true
                columns = layout(for: width, target: start * event.magnification).columnCount
            }
            .onEnded { event in
                guard appearance.showThumbnails else { return }
                appearance.thumbnailSize = WallpaperGridLayout.clamp((start * event.magnification).rounded())
            }
    }

    private func browser(layout: WallpaperGridLayout) -> some View {
        let column = GridItem(.flexible(minimum: 1), spacing: layout.columnSpacing, alignment: .top)
        let columns = Array(repeating: column, count: layout.columnCount)
        let targetPixels = Int(ceil(layout.tileWidth * displayScale / 128)) * 128
        let thumb = min(1280, max(384, targetPixels))
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVGrid(columns: columns, spacing: layout.rowSpacing) {
                    ForEach(model.filteredItems) { item in
                        cell(item, thumbnailPixels: thumb)
                            .id(item.id)
                            .focusable()
                            .focusEffectDisabled(appearance.showThumbnails && model.selection.contains(item.id))
                            .focused($focusedID, equals: item.id)
                            .onKeyPress(keys: [.space], phases: .down) { key in
                                guard key.modifiers.isDisjoint(with: [.command, .control, .option]),
                                      item.isExtractable else { return .ignored }
                                preview(item)
                                return .handled
                            }
                            .onKeyPress(keys: [.return], phases: .down) { key in
                                guard key.modifiers.isDisjoint(with: [.command, .control, .option]) else { return .ignored }
                                handleTap(item)
                                return .handled
                            }
                            .onKeyPress(keys: [.upArrow, .downArrow, .leftArrow, .rightArrow],
                                        phases: [.down, .repeat]) { key in
                                move(from: item.id, key: key, layout: layout, proxy: proxy)
                            }
                            .onAppear {
                                if keyboardTarget == item.id {
                                    focusedID = item.id
                                    keyboardTarget = nil
                                }
                            }
                            .contextMenu { menu(for: item) }
                    }
                }
                .padding(.horizontal, layout.horizontalInset)
                .padding(.top, 14)
                .padding(.bottom, 20)
                .transaction { transaction in
                    if appearance.reducesMotion(system: reduceMotion) || pinchColumns != nil {
                        transaction.disablesAnimations = true
                        transaction.animation = nil
                    }
                }
            }
            .accessibilityLabel(appearance.showThumbnails ? "壁纸网格" : "壁纸列表")
            .task(id: layout.columnCount) {
                // Defer until the split view has restored its columns and assigned the grid width.
                guard let item = model.focusedItem else { return }
                await Task.yield()
                guard !Task.isCancelled, model.focusedItem?.id == item.id else { return }
                proxy.scrollTo(item.id, anchor: .center)
                if focusedID == nil, !(NSApp.keyWindow?.firstResponder is NSTextView) {
                    focusedID = item.id
                }
            }
            .onChange(of: focusedID) { _, id in
                if id != nil { keyboardTarget = nil }
            }
        }
    }

    private func cell(_ item: WallpaperItem, thumbnailPixels: Int) -> some View {
        WallpaperCard(item: item, isSelected: model.selection.contains(item.id),
                      isExtracted: model.history.entry(for: item.id) != nil,
                      xrayStatus: model.xrayState(for: item.id),
                      isFavorite: model.collections.favoriteIDs.contains(item.id),
                      multiSelecting: model.isMultiSelecting,
                      showThumbnail: appearance.showThumbnails,
                      subtitle: model.itemSubtitle(item), revision: model.thumbnailRevision,
                      maxPixel: thumbnailPixels, onTap: { handleTap(item) },
                      onPreview: { preview(item) }, onFavorite: { model.toggleFavorite(item) },
                      quickExport: quickExport(for: item))
    }

    private func quickExport(for item: WallpaperItem) -> WallpaperCard.QuickExport? {
        guard appearance.showThumbnails, item.isExtractable,
              !model.isMultiSelecting, model.selection.count <= 1 else { return nil }
        let content = model.settings.sceneImageContent.exportChoice
        return WallpaperCard.QuickExport(
            mode: content.title,
            isQueued: { model.unscheduled([item], content: content).isEmpty },
            perform: { model.requestExtraction(for: [item]) }
        )
    }

    @ViewBuilder
    private func menu(for item: WallpaperItem) -> some View {
        Button("预览壁纸") { preview(item) }.disabled(!item.isExtractable)
        Button(model.collections.favoriteIDs.contains(item.id) ? "取消收藏" : "收藏") { model.toggleFavorite(item) }
        Divider()
        let targets = model.contextExportTargets(for: item)
        Button(model.contextExportTitle(for: item)) {
            model.requestExtraction(for: targets)
        }
        .disabled(targets.isEmpty)
        if model.history.entry(for: item.id) != nil {
            Button("查看导出结果") { model.showResults(for: item) }
            Button("打开保存文件夹") { model.openOutput(for: item) }
        }
        Divider()
        Button("在 Finder 中显示") { model.revealInFinder(item.pkgURL ?? item.folderURL) }
        if item.id.hasPrefix("local-") {
            Button("移出临时素材") { model.removeImported(item) }
        }
    }

    private func preview(_ item: WallpaperItem) {
        guard item.isExtractable else { return }
        // AppModel restores a single selection on close and preserves a batch.
        model.openPreview(item)
    }

    private func handleTap(_ item: WallpaperItem) {
        keyboardTarget = nil
        focusedID = item.id
        let event = NSApp.currentEvent
        let flags = event?.modifierFlags ?? NSEvent.modifierFlags
        let command = flags.contains(.command)
        let shift = flags.contains(.shift)
        let mouse = event?.type == .leftMouseDown || event?.type == .leftMouseUp
        // Reading clickCount on keyDown throws an Objective-C exception.
        if mouse, let clicks = event?.clickCount, clicks > 1 {
            guard clicks == 2, !model.isMultiSelecting, !command, !shift else { return }
            preview(item)
            return
        }
        model.selectWallpaper(item.id, extend: command, range: shift, fromGrid: true)
    }

    private func move(from id: String, key: KeyPress, layout: WallpaperGridLayout,
                      proxy: ScrollViewProxy) -> KeyPress.Result {
        guard key.modifiers.isDisjoint(with: [.command, .control, .option]) else { return .ignored }
        let items = model.filteredItems
        guard let current = items.firstIndex(where: { $0.id == id }),
              let destination = layout.destination(from: current, count: items.count, key: key.key) else {
            return .ignored
        }
        let next = items[destination].id
        model.moveGridFocus(from: id, to: next, extending: key.modifiers.contains(.shift))
        keyboardTarget = next
        proxy.scrollTo(next)
        focusedID = next
        return .handled
    }

    @ViewBuilder
    private var notices: some View {
        let hidden = model.selection.isEmpty ? 0 :
            model.selection.subtracting(model.filteredItems.map(\.id)).count
        if model.offlineLibraryCount > 0 {
            notice("\(model.offlineLibraryCount) 个位置未载入", action: "管理素材库", perform: model.openLibraryManagement)
        }
        if hidden > 0 {
            notice("\(hidden) 张已隐藏，本次不导出", action: "清除隐藏选择", perform: model.clearHiddenSelection)
        }
        if !model.filteredItems.isEmpty, let text = model.xrayNotice {
            Text(text)
                .font(.callout)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16).padding(.top, 6)
        }
    }

    private func notice(_ text: String, action: String, perform: @escaping () -> Void) -> some View {
        HStack(spacing: 8) {
            Text(text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button(action, action: perform).buttonStyle(.link)
        }
        .font(.callout)
        .padding(.horizontal, 16).padding(.top, 6)
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label(model.isScanning ? "正在扫描…" : "没有可显示的壁纸",
                  systemImage: model.isScanning ? "hourglass" : "photo.on.rectangle.angled")
        } description: {
            Text(model.libraryEmptyMessage)
        } actions: {
            if model.onlyXRay || model.exportFilter != .any || !model.searchText.isEmpty {
                Button("清除筛选") { model.clearLibraryFilters() }
            } else if model.filteringSource {
                Button("浏览全部位置") { model.showLibrary() }
            } else if model.filter == .all {
                Button("打开壁纸包…") { model.chooseLocalPackages() }.disabled(model.isScanning)
            } else {
                Button("查看全部壁纸") { model.showLibrary() }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
