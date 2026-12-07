import SwiftUI
import AppKit
import PKDKit

struct StorageView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var appearance: AppearanceSettings

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "MM-dd HH:mm"
        return formatter
    }()

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header

            if !model.storageRootWarnings.isEmpty {
                warnings
            }

            if model.storageItems.isEmpty {
                ContentUnavailableView {
                    Label(
                        model.isScanningStorage ? "正在统计…" : "没有可清理的内容",
                        systemImage: model.isScanningStorage ? "hourglass" : "externaldrive"
                    )
                } description: {
                    Text(model.isScanningStorage
                         ? "正在计算各目录占用"
                         : "解包产物与导出图片都会出现在这里，可随时清理")
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                list
            }
        }
        .onAppear {
            if model.storageItems.isEmpty {
                model.refreshStorage()
            }
        }
        .sheet(item: $model.pendingStoragePlan, onDismiss: {
            // 关闭确认面板等同取消：不能静默执行任何清理。
            model.storagePlanDismissed()
        }) { plan in
            confirmSheet(plan)
        }
        .alert("清理结果", isPresented: resultBinding) {
            Button("好", role: .cancel) { model.storageResultMessage = nil }
        } message: {
            Text(model.storageResultMessage ?? "")
        }
    }

    // MARK: - 顶部

    private func confirmSheet(_ plan: CleanupPlan) -> some View {
        CleanupConfirmSheet(plan: plan,
                            onCancel: { model.cancelStorageTrash() },
                            onConfirm: { model.performTrashSelection() })
    }

    private var header: some View {
        PageHeader(title: "存储", subtitle: summaryLine, titleFont: appearance.pageTitleFont) {
            HStack(spacing: PKD.Space.xs) {
                Button(allSelected ? "取消全选" : "全选") {
                    if allSelected {
                        model.storageSelection = []
                    } else {
                        model.selectAllStorage(nil)
                    }
                }
                .disabled(model.storageTrashableItems.isEmpty)

                Button(role: .destructive) {
                    model.requestTrashSelection()
                } label: {
                    Label {
                        Text("移到废纸篓")
                    } icon: {
                        Image(systemName: "trash").foregroundStyle(.red)
                    }
                }
                .disabled(model.selectedStorageItems.isEmpty)
            }
            .pkdPillButton()
        }
    }

    private var warnings: some View {
        VStack(alignment: .leading, spacing: PKD.Space.xxs) {
            Label {
                Text("部分文件夹无法安全清理")
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            }
            .font(.callout)
            Text("可以查看只读条目。标记为「可逐项检查」的旧产物仍可单独确认。")
                .font(.caption)
                .foregroundStyle(PKD.Palette.secondary)
        }
        .padding(.horizontal, PKD.Space.m)
        .padding(.bottom, PKD.Space.s)
    }

    private var allSelected: Bool {
        StorageCleanupSummary.allTrashableSelected(model.storageSelection, items: model.storageItems)
    }

    private var summaryLine: String {
        var line = StorageCleanupSummary.headerLine(items: model.storageItems,
                                                    selection: model.storageSelection)
        let legacyCount = model.storageLegacyReviewItems.count
        if legacyCount > 0 {
            line += " · 旧产物可逐项检查 \(legacyCount) 项"
        }
        return line
    }

    // MARK: - 列表

    /// 分段必须**无条件**直接挂在 List 下。
    ///
    /// 踩过的坑：`ForEach(kinds) { Section { … } }` 和 `if !items.isEmpty { Section { … } }`
    /// 这两种写法都会让 `List(selection:)` 认不出段内行的 tag——`storageSelection`
    /// 明明有值，行却不高亮，点行也选不中，「全选」于是看起来毫无反应。
    /// 改成四段常量存在、只让表头按需显示后，选择恢复正常（实测高亮与计数都对）。
    private var list: some View {
        List(selection: selectionBinding) {
            section(.extracted)
            section(.images)
            section(.temporary)
            section(.orphan)
        }
        .listStyle(.inset)
        .scrollContentBackground(.hidden)
        .scrollIndicators(.hidden)
        .clipShape(RoundedRectangle(cornerRadius: PKD.Radius.panel))
        .pkdWorkspacePanel()
        .padding(.horizontal, PKD.Layout.libraryInset)
        .padding(.bottom, PKD.Space.m)
    }

    /// 只允许选中「可清理」的条目，未知/只读条目不会被全选或误选。
    private var selectionBinding: Binding<Set<String>> {
        Binding(
            get: {
                StorageCleanupSummary.trashableSelection(model.storageSelection,
                                                         items: model.storageItems)
            },
            set: { newValue in
                model.storageSelection = StorageCleanupSummary.trashableSelection(newValue,
                                                                                  items: model.storageItems)
            }
        )
    }

    private func items(_ kind: StorageItem.Kind) -> [StorageItem] {
        model.storageItems(of: kind)
    }

    private func section(_ kind: StorageItem.Kind) -> some View {
        let items = items(kind)
        return Section {
            ForEach(items) { item in
                row(item)
                    .tag(item.id)
                    .contextMenu {
                        Button("在 Finder 中显示") {
                            model.revealInFinder(item.url)
                        }
                        if item.isTrashable {
                            Button("移到废纸篓", role: .destructive) {
                                model.storageSelection = [item.id]
                                model.requestTrashSelection()
                            }
                        }
                        if item.canReviewLegacy {
                            Button("查看并清理旧产物…") {
                                model.requestLegacyCleanup(item.id)
                            }
                        }
                    }
            }
        } header: {
            if !items.isEmpty {
                sectionHeader(kind)
            }
        }
    }

    private func sectionHeader(_ kind: StorageItem.Kind) -> some View {
        HStack {
            Text(kind.sectionTitle)
            Spacer()
            Text(ByteCountFormatter.string(
                fromByteCount: items(kind).reduce(0) { $0 + $1.sizeBytes },
                countStyle: .file
            ))
            .foregroundStyle(PKD.Palette.secondary)
        }
        .font(.caption)
    }

    private func row(_ item: StorageItem) -> some View {
        HStack(spacing: PKD.Space.xs) {
            Image(systemName: icon(for: item))
                .font(.callout)
                .foregroundStyle(item.isTrashable ? PKD.Palette.secondary : PKD.Palette.tertiary)
                .frame(width: 18)

            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: PKD.Space.xxs) {
                    Text(item.displayName)
                        .font(.body)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    ownershipBadge(item)
                    if item.canReviewLegacy {
                        Text("可逐项检查")
                            .font(.caption2)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(PKD.Palette.controlFill, in: Capsule())
                            .foregroundStyle(PKD.Palette.accent)
                    }
                }

                Text("\(item.fileCount) 个文件"
                     + (item.modified.map { " · " + Self.dateFormatter.string(from: $0) } ?? "")
                     + (item.isTrashable ? "" : " · 只读"))
                    .font(.caption)
                    .foregroundStyle(PKD.Palette.secondary)

                if item.note != nil, !item.isTrashable {
                    Text(item.canReviewLegacy ? "请确认文件夹内容后再清理。" : "该文件夹无法通过 PKD 清理。")
                        .font(.caption2)
                        .foregroundStyle(PKD.Palette.secondary)
                        .lineLimit(2)
                }

                // 行上可见入口：旧产物不靠右键也能被发现（不参与全选/批量）。
                if item.canReviewLegacy {
                    Button("查看并清理旧产物…") {
                        model.requestLegacyCleanup(item.id)
                    }
                    .buttonStyle(.link)
                    .font(.caption)
                    .help("逐项检查并清理该旧产物目录；它没有新版文件归属证据，可能包含你自己加入的文件。")
                }
            }

            Spacer()

            Text(item.sizeText)
                .font(.caption.monospacedDigit())
                .foregroundStyle(PKD.Palette.secondary)
        }
        .padding(.vertical, PKD.Space.xxs)
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private func ownershipBadge(_ item: StorageItem) -> some View {
        HStack(spacing: PKD.Space.xxs) {
            Circle()
                .fill(badgeColor(item))
                .frame(width: 6, height: 6)
                .accessibilityHidden(true)
            Text(item.ownership.label)
                .font(.caption2)
                .foregroundStyle(PKD.Palette.secondary)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(PKD.Palette.controlFill, in: Capsule())
    }

    private func badgeColor(_ item: StorageItem) -> Color {
        switch item.ownership {
        case .owned: return .green
        case .legacy: return .blue
        case .temporary: return .orange
        case .unknown: return .secondary
        }
    }

    private func icon(for item: StorageItem) -> String {
        if !item.isTrashable { return "lock" }
        switch item.kind {
        case .extracted: return "shippingbox"
        case .images: return "photo.on.rectangle.angled"
        case .temporary: return "clock.arrow.circlepath"
        case .orphan: return "questionmark.folder"
        }
    }

    private var resultBinding: Binding<Bool> {
        Binding(
            get: { model.storageResultMessage != nil },
            set: { if !$0 { model.storageResultMessage = nil } }
        )
    }
}

// MARK: - 确认面板

/// 清理确认面板：逐项列出文件夹，并提供 Finder 定位供用户核对。
private struct CleanupConfirmSheet: View {
    let plan: CleanupPlan
    let onCancel: () -> Void
    let onConfirm: () -> Void

    private var summary: StorageCleanupSummary {
        StorageCleanupSummary.make(plan: plan)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: PKD.Space.s) {
            HStack(spacing: PKD.Space.xs) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Text(summary.isLegacyReview ? "确认清理旧产物" : "确认清理")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
            }

            Text(summary.headline)
                .font(.callout)

            Text(summary.isLegacyReview
                 ? "旧产物可能包含你自己加入的文件。请先在 Finder 中核对。文件移到废纸篓后可恢复。"
                 : summary.safetyNote)
                .font(.caption)
                .foregroundStyle(PKD.Palette.secondary)

            ScrollView {
                VStack(alignment: .leading, spacing: PKD.Space.xs) {
                    ForEach(summary.rows) { row in
                        rowView(row, canReveal: true)
                    }

                    if summary.rejectedCount > 0 {
                        Divider()
                        Text("以下 \(summary.rejectedCount) 项已跳过（状态变化或不符合安全规则）：")
                            .font(.caption)
                            .foregroundStyle(PKD.Palette.secondary)
                        ForEach(summary.rejectedRows) { row in
                            rowView(row, canReveal: false)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(minHeight: 160, maxHeight: 320)
            .padding(PKD.Space.s)
            .pkdWorkspacePanel()

            HStack {
                Text("取消不会移动任何文件。")
                    .font(.caption)
                    .foregroundStyle(PKD.Palette.secondary)
                Spacer()
                Button("取消") { onCancel() }
                    .keyboardShortcut(.cancelAction)
                Button(role: .destructive, action: onConfirm) {
                    Label {
                        Text("移到废纸篓")
                    } icon: {
                        Image(systemName: "trash").foregroundStyle(.red)
                    }
                }
                .disabled(plan.items.isEmpty)
            }
            .pkdPillButton()
        }
        .padding(PKD.Space.l)
        .frame(width: 620)
        .background { PKDCanvas().ignoresSafeArea() }
    }

    private func rowView(_ row: StorageCleanupSummary.Row, canReveal: Bool) -> some View {
        let url = URL(fileURLWithPath: row.path)
        let parent = url.deletingLastPathComponent()
        return HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(FileManager.default.displayName(atPath: url.path))
                    .font(.callout.weight(.medium))
                    .fixedSize(horizontal: false, vertical: true)
                Text(canReveal
                     ? "位于「\(FileManager.default.displayName(atPath: parent.path))」 · \(row.meta)"
                     : "文件夹已变化或无法安全清理。")
                    .font(.caption)
                    .foregroundStyle(PKD.Palette.secondary)
            }
            Spacer()
            if canReveal {
                Button("在 Finder 中显示") {
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                }
                .pkdPillButton()
                .controlSize(.small)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 2)
    }
}
