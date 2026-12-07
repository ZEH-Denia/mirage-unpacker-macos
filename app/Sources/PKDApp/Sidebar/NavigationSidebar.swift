import SwiftUI
import PKDKit

/// 纯导航侧栏：只放目的地，不再放素材清单。
///
/// 素材改为在右侧主区用网格浏览（参考 Apple Music 的信息架构：
/// 左边导航、右边内容）。筛选档位本身也是导航的一档，所以侧栏只有一套高亮。
struct NavigationSidebar: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        // Section 必须无条件直接挂在 List 下：包 if/ForEach 会让 List(selection:)
        // 认不出行的 tag，选中不高亮也点不中（存储页踩过同样的坑）。
        List(selection: navBinding) {
            Section {
                ForEach(NavItem.libraryItems) { item in
                    navRow(item)
                }
            } header: {
                Text("素材库")
            }

            Section {
                navRow(.queue)
                navRow(.storage)
            } header: {
                Text("任务")
            }
        }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
        .safeAreaInset(edge: .bottom, spacing: 0) { footer }
        .padding(.vertical, PKD.Space.xxs)
        .pkdWorkspacePanel()
        .padding(PKD.Space.xxs)
        .background { PKDCanvas().ignoresSafeArea(edges: .top) }
    }

    private func navRow(_ item: NavItem) -> some View {
        HStack(spacing: PKD.Space.xs) {
            Label(item.title, systemImage: item.icon)
                .font(.callout.weight(model.nav == item ? .semibold : .regular))
                .foregroundStyle(model.nav == item ? PKD.Palette.accent : PKD.Palette.ink)

            Spacer(minLength: PKD.Space.xxs)

            if let count = model.badgeCount(for: item) {
                Text("\(count)")
                    .font(.caption)
                    .foregroundStyle(PKD.Palette.secondary)
                    .monospacedDigit()
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(PKD.Palette.controlFill, in: Capsule())
            }
        }
        .tag(item)
        // List(selection:) 的选中态经 AX 不跟随 model.nav（实测切换筛选后 AXSelected
        // 仍停在「全部」），VoiceOver 因此不会把当前页读成「已选择」。用显式 trait
        // 把当前导航项的语义补齐；视觉高亮仍由 List 负责。
        .accessibilityAddTraits(model.nav == item ? .isSelected : [])
    }

    /// 取消选择时保持当前页，避免内容区变空白
    private var navBinding: Binding<NavItem?> {
        Binding(
            get: { model.nav },
            set: { if let value = $0 { model.nav = value } }
        )
    }

    private var footer: some View {
        VStack(spacing: 0) {
            Divider().padding(.horizontal, PKD.Space.s)
            SidebarStatus(
                text: "\(model.extractableCount) 个可解包 · \(model.totalPkgSize)",
                detail: model.selection.isEmpty ? nil : "已选 \(model.selection.count)",
                isBusy: model.isScanning
            )
        }
    }
}
