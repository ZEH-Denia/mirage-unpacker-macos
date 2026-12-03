import SwiftUI
import AppKit
import PKDKit

/// 素材库主区：标题行 + 居中搜索 + 壁纸网格。
struct WallpaperGridView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var appearance: AppearanceSettings
    @Environment(\.accessibilityReduceMotion) private var accessibilityReduceMotion

    var body: some View {
        VStack(spacing: 0) {
            header
            LibraryFilterBar()
            if model.filter == .recent {
                HStack {
                    Spacer()
                    Button("清空最近使用") { model.clearRecent() }.controlSize(.small)
                }.padding(.horizontal, PKD.Layout.pageInset).padding(.bottom, PKD.Space.xs)
            }
            grid
        }
        .dropDestination(for: URL.self) { urls, _ in
            model.importWallpapers(urls)
            return !urls.isEmpty
        } isTargeted: { model.isDropTargeted = $0 }
        .overlay {
            if model.isDropTargeted {
                RoundedRectangle(cornerRadius: 12).strokeBorder(Color.accentColor, lineWidth: 3)
                    .overlay { Text("拖入壁纸包或文件夹").padding().background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8)) }
                    .allowsHitTesting(false)
            }
        }
    }

    // MARK: - 页头

    private var header: some View {
        HStack(alignment: .center, spacing: PKD.Space.m) {
            VStack(alignment: .leading, spacing: PKD.Space.xxs) {
                Text(model.filter == .all ? "素材库" : model.filter.label)
                    .font(appearance.titleFont.weight(.bold))
                    .accessibilityAddTraits(.isHeader)

                Text(subtitle)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)

                if hiddenSelectionCount > 0 {
                    Button("清除隐藏选择") { model.clearHiddenSelection() }
                        .buttonStyle(.link)
                        .font(.caption)
                        .help("取消选择隐藏的素材")
                }
            }
            .layoutPriority(1)

            Spacer(minLength: 0)

            HStack(spacing: PKD.Space.xs) {
                searchField
                    .frame(minWidth: 130, maxWidth: PKD.Size.searchWidth)

                Button {
                    model.chooseLocalPackages()
                } label: {
                    Label("打开壁纸包…", systemImage: "folder.badge.plus")
                }
                .pkdPillButton()
                .controlSize(.large)
                .fixedSize()
                .help("打开壁纸包或文件夹（⌘O），也可拖入素材库")
                .disabled(model.isImporting)
            }
        }
        .padding(.horizontal, PKD.Layout.pageInset)
        .padding(.top, PKD.Space.l)
        .padding(.bottom, PKD.Space.m)
    }

    private var subtitle: String {
        var parts: [String] = []
        parts.append("\(model.filteredItems.count) 项")
        if !model.searchText.isEmpty { parts.append("搜索「\(model.searchText)」") }
        if !model.selection.isEmpty { parts.append("已选 \(model.selection.count)") }
        if hiddenSelectionCount > 0 { parts.append("其中 \(hiddenSelectionCount) 项被隐藏") }
        return parts.joined(separator: " · ")
    }

    private var hiddenSelectionCount: Int {
        model.selection.subtracting(Set(model.filteredItems.map(\.id))).count
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.caption)
                .foregroundStyle(.secondary)

            TextField("搜索壁纸", text: $model.searchText)
                .textFieldStyle(.plain)
                .font(.callout)
                // 只有 placeholder 时 VoiceOver 读不到稳定的控件名；补一个显式 label
                .accessibilityLabel("搜索壁纸")

            if !model.searchText.isEmpty {
                Button {
                    model.searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清除搜索")
                .help("清除搜索")
            }
        }
        .padding(.horizontal, PKD.Control.hPadding)
        .frame(height: PKD.Control.fieldHeight)
        .pkdGlass(in: Capsule())
    }

    // MARK: - 网格

    private var columns: [GridItem] {
        [GridItem(
            .adaptive(minimum: appearance.gridMin, maximum: appearance.gridMax),
            spacing: appearance.gridSpacing
        )]
    }

    private var grid: some View {
        ScrollView {
            LazyVGrid(columns: columns, spacing: appearance.gridSpacing) {
                ForEach(model.filteredItems) { item in
                    WallpaperCard(
                        item: item,
                        isSelected: model.selection.contains(item.id),
                        isExtracted: model.history.entry(for: item.id) != nil,
                        xrayStatus: model.xrayState(for: item.id),
                        isFavorite: model.collections.favoriteIDs.contains(item.id)
                    ) {
                        handleTap(item)
                    }
                    .contextMenu {
                        Button(model.collections.favoriteIDs.contains(item.id) ? "取消收藏" : "收藏") { model.toggleFavorite(item) }
                        if item.id.hasPrefix("local-") {
                            Button("移出临时素材") { model.removeImported(item) }
                        }
                        Button(model.extractionActionTitle) {
                            model.selection = [item.id]
                            model.requestExtraction()
                        }
                        .disabled(!item.isExtractable)

                        if model.history.entry(for: item.id) != nil {
                            Button("打开保存文件夹") {
                                model.openOutput(for: item)
                            }
                        }

                        Button("在 Finder 中显示") {
                            model.revealInFinder(item.pkgURL ?? item.folderURL)
                        }
                    }
                }
            }
            .animation(sortAnimation, value: model.sort)
            // 密度切换不做过场动画：实测（400 卡）它会制造 13–19 次 CA Stalls、
            // CPU p95 从 ~48% 抬到 ~114%，因为每帧都要重排整屏卡片；
            // 逐帧过渡并不比重排本身更容易看清。排序动画只有 1–3 次 Stalls，保留。
            .animation(layoutAnimation, value: model.isInspectorPresented)
            // 排序菜单本身用 `withAnimation` 提交变更（LibraryFilterBar），只把三个
            // `.animation` 置空拦不住它。减少动态效果时，这里直接把网格子树的动画关掉，
            // 否则「设置 → 动效 → 关闭」下卡片仍会做约 240ms 的重新排列过渡。
            .transaction { transaction in
                if motionReduced {
                    transaction.animation = nil
                    transaction.disablesAnimations = true
                }
            }
            .padding(.horizontal, PKD.Layout.pageInset)
            .padding(.bottom, PKD.Space.l)
        }
        .overlay {
            if model.filteredItems.isEmpty {
                emptyState
            }
        }
    }

    /// 减少动态效果时，网格的排序/密度/检查器重排不做过渡动画。
    private var motionReduced: Bool {
        appearance.reducesMotion(system: accessibilityReduceMotion)
    }

    private var sortAnimation: Animation? {
        motionReduced ? nil : .snappy(duration: 0.24)
    }

    private var layoutAnimation: Animation? {
        motionReduced ? nil : .snappy(duration: 0.2)
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label(
                model.isScanning ? "正在扫描…" : "没有可显示的壁纸",
                systemImage: model.isScanning ? "hourglass" : "photo.on.rectangle.angled"
            )
        } description: {
            Text(emptyDescription)
        } actions: {
            Button("重新扫描") { model.refresh() }
                .disabled(model.isScanning)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var emptyDescription: String {
        if model.isScanning { return "正在读取素材库" }
        if model.onlyXRay { return "没有符合当前条件的 X-Ray 壁纸。" }
        if model.searchText.isEmpty, model.filter == .favorites { return "在卡片右键菜单或详情中收藏素材，即可在这里找到。" }
        if model.searchText.isEmpty, model.filter == .recent { return "查看或导出素材后，会在这里按访问时间显示。" }

        var conditions: [String] = []
        if !model.searchText.isEmpty { conditions.append("搜索「\(model.searchText)」") }
        if model.filter != .all { conditions.append(model.filter.label) }

        if !conditions.isEmpty {
            return "当前条件：" + conditions.joined(separator: " · ")
        }
        return "没有找到壁纸，可以点「打开壁纸包…」导入。"
    }

    // MARK: - 交互

    /// 单击选中、⌘ 切换、⇧ 区间、双击直接解包。
    ///
    /// 不用 `.onTapGesture(count: 2)`：那会给单击加 250ms 延迟。
    /// 修饰键直接读 `NSEvent.modifierFlags`，因为 SwiftUI 的点击手势拿不到。
    private func handleTap(_ item: WallpaperItem) {
        let currentEvent = NSApp.currentEvent
        let flags = currentEvent?.modifierFlags ?? NSEvent.modifierFlags
        let isCommand = flags.contains(.command)
        let isShift = flags.contains(.shift)
        // 只在鼠标事件上读取 clickCount：键盘触发的选中（Space/Return）不是鼠标事件，
        // 在 keyDown 上取 clickCount 会抛 ObjC 异常，SwiftUI 吞掉后整段选中逻辑都不执行。
        let isMouseEvent = currentEvent?.type == .leftMouseDown || currentEvent?.type == .leftMouseUp
        let isDoubleClick = isMouseEvent && currentEvent?.clickCount == 2

        if isDoubleClick, item.isExtractable {
            model.markVisited(item)
            model.selection = [item.id]
            model.selectionAnchor = item.id
            model.requestExtraction(for: [item])
            return
        }

        if isCommand {
            if model.selection.contains(item.id) {
                model.selection.remove(item.id)
            } else {
                model.selection.insert(item.id)
            }
            model.selectionAnchor = item.id
        } else if isShift,
                  let anchor = model.selectionAnchor,
                  let from = model.filteredItems.firstIndex(where: { $0.id == anchor }),
                  let to = model.filteredItems.firstIndex(where: { $0.id == item.id }) {
            let range = from <= to ? from...to : to...from
            model.selection = Set(model.filteredItems[range].map(\.id))
        } else {
            model.selection = [item.id]
            model.selectionAnchor = item.id
        }
    }
}
