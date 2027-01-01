import SwiftUI
import PKDKit

/// 壁纸卡片保留 16:9 缩略图，标题与状态放在图片外。
///
/// 卡片只接收值参数，**不订阅 AppModel**：`AppModel` 会转发 `queue.objectWillChange`
/// （解包时约 10Hz），若每张卡都观察它，26 张卡会跟着进度条一起重算。
struct WallpaperCard: View {
    let item: WallpaperItem
    let isSelected: Bool
    let isExtracted: Bool
    let xrayStatus: XRayStatus
    var isFavorite = false
    let onPreview: () -> Void
    let onTap: () -> Void

    @EnvironmentObject private var appearance: AppearanceSettings
    @EnvironmentObject private var accessibility: AccessibilitySettings
    @Environment(\.accessibilityReduceMotion) private var accessibilityReduceMotion
    @StateObject private var thumbnail = CardThumbnail()
    @StateObject private var hover = HoverState()

    var body: some View {
        Group {
            if appearance.showThumbnails {
                VStack(alignment: .leading, spacing: PKD.Space.xs) {
            Rectangle()
                .fill(PKD.Palette.card)
                .aspectRatio(16.0 / 9.0, contentMode: .fit)
                .overlay { thumbnailView }
                .overlay(alignment: .topTrailing) { badges }
                .overlay(alignment: .topLeading) { selectionMark }
                .clipShape(RoundedRectangle(cornerRadius: PKD.Radius.card - 4))

            caption
                }
            } else {
                HStack(spacing: 10) {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "photo")
                        .foregroundStyle(isSelected ? PKD.Palette.accent : PKD.Palette.secondary)
                    Text(item.title).font(appearance.cardTitleFont).lineLimit(2).truncationMode(.middle)
                    Spacer()
                    Text(metaLine).font(appearance.secondaryFont).foregroundStyle(PKD.Palette.secondary)
                        .lineLimit(1).truncationMode(.middle)
                }.padding(.horizontal, 8).frame(minHeight: 36)
            }
        }
        .padding(PKD.Space.xs)
        .background(cardFill, in: RoundedRectangle(cornerRadius: PKD.Radius.card))
        .overlay {
            RoundedRectangle(cornerRadius: PKD.Radius.card)
                .strokeBorder(isSelected ? PKD.Palette.accent : PKD.Palette.hairline, lineWidth: isSelected ? 2 : 1)
                .allowsHitTesting(false)
        }
        .animation(animation, value: hover.isHovering)
        .contentShape(RoundedRectangle(cornerRadius: PKD.Radius.card))
        .onTapGesture(perform: onTap)
        .onHover { hover.isHovering = $0 }
        .help(item.title)
        // 键盘可达：Tab 聚焦后用空格或回车选中，与点击走同一条路径
        .focusable()
        .onKeyPress(.space) { onPreview(); return .handled }
        .onKeyPress(.return) { onTap(); return .handled }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityDescription)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(.default) { onTap() }
        .task(id: "\(item.id):\(appearance.showThumbnails)") { await loadThumbnail() }
    }

    private var cardFill: Color {
        if isSelected || hover.isHovering || accessibility.reduceTransparency ||
            accessibility.increaseContrast || appearance.effectiveGlassMode == .off {
            return PKD.Palette.card
        }
        return PKD.Palette.card.opacity(0.68)
    }

    @ViewBuilder
    private var selectionMark: some View {
        if isSelected {
            Image(systemName: "checkmark")
                .font(.caption.weight(.bold))
                .foregroundStyle(.white)
                .frame(width: 22, height: 22)
                .background(.black.opacity(0.84), in: Circle())
                .padding(6)
                .accessibilityHidden(true)
        }
    }

    private var caption: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(item.title)
                .font(appearance.cardTitleFont.weight(.semibold))
                .lineLimit(2, reservesSpace: true)
                .truncationMode(.middle)

            Text(metaLine)
                .font(appearance.secondaryFont)
                .lineLimit(1)
                .foregroundStyle(PKD.Palette.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(minHeight: appearance.density == .standard ? 44 : 31, alignment: .topLeading)
        .padding(.horizontal, 3)
    }

    private var animation: Animation? {
        appearance.reducesMotion(system: accessibilityReduceMotion) ? nil : .easeOut(duration: 0.12)
    }

    private var metaLine: String {
        var parts = [item.typeLabel]
        if item.pkgSize > 0 { parts.append(item.sizeText) }
        if !item.isExtractable { parts.append("不可导出") }
        if isExtracted { parts.append("已导出") }
        if case .loaded(true) = xrayStatus { parts.append("X-Ray") }
        return parts.joined(separator: " · ")
    }

    /// VoiceOver 需要把状态读全：标题、类型、体积、能否解包、是否已导出、X-Ray 状态
    private var accessibilityDescription: String {
        var parts = [item.title, item.typeLabel]
        if item.pkgSize > 0 { parts.append(item.sizeText) }
        parts.append(item.isExtractable ? "可导出" : "不可导出")
        parts.append(isExtracted ? "已导出" : "未导出")
        if isFavorite { parts.append("已收藏") }

        switch xrayStatus {
        case .loaded(true): parts.append("含 X-Ray")
        case .loaded(false): parts.append("不含 X-Ray")
        case .scanning: parts.append("X-Ray 读取中")
        case .failed: parts.append("X-Ray 读取失败")
        case .unknown: parts.append("X-Ray 尚未读取")
        case .unavailable: break   // 无 pkg，不参与 X-Ray 分类
        }

        return parts.joined(separator: "，")
    }

    // MARK: - 缩略图

    @ViewBuilder
    private var thumbnailView: some View {
        if !appearance.showThumbnails {
            placeholder
        } else if let image = thumbnail.image {
            Image(nsImage: image)
                .resizable()
                .scaledToFill()
                .transition(thumbnailTransition)
        } else {
            placeholder
        }
    }

    /// 减少动态效果时缩略图直接出现，不做淡入。
    private var thumbnailTransition: AnyTransition {
        appearance.reducesMotion(system: accessibilityReduceMotion) ? .identity : .opacity
    }

    private var placeholder: some View {
        ZStack {
            PKD.Palette.card
            Image(systemName: "photo")
                .font(.title2)
                .foregroundStyle(PKD.Palette.tertiary)
        }
    }

    private func loadThumbnail() async {
        guard appearance.showThumbnails, let url = item.previewURL else { return }
        let decodeTask = Task.detached(priority: .utility) { () -> NSImage? in
            guard !Task.isCancelled else { return nil }
            // ThumbnailLoader 自带 NSCache（64MB / 256 条），滚动回来不会重复解码
            guard let cg = ThumbnailLoader.thumbnail(for: url, maxPixel: 480) else { return nil }
            guard !Task.isCancelled else { return nil }
            return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        }
        let image = await withTaskCancellationHandler {
            await decodeTask.value
        } onCancel: {
            decodeTask.cancel()
        }
        guard !Task.isCancelled else { return }
        if let image { thumbnail.image = image }
    }

    // MARK: - 角标

    @ViewBuilder
    private var badges: some View {
        HStack(spacing: 4) {
            if isFavorite { tag(nil, symbol: "star.fill", tint: .yellow) }
            if case .loaded(true) = xrayStatus {
                tag("X-Ray", symbol: "eye", tint: .orange)
            }
            if isExtracted {
                tag(nil, symbol: "checkmark.circle.fill", tint: .green)
            }
            if !item.isExtractable {
                tag(nil, symbol: "nosign", tint: .white.opacity(0.9))
            }
        }
        .padding(8)
    }

    private func tag(_ text: String?, symbol: String, tint: Color) -> some View {
        HStack(spacing: 3) {
            Image(systemName: symbol)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(tint)
            if let text {
                Text(text)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.white)
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(.black.opacity(0.45), in: Capsule())
    }
}

/// 每张卡自己的 hover 状态：避免把 hover 放到共享模型里导致整格重绘
final class HoverState: ObservableObject {
    @Published var isHovering = false
}

/// 卡片缩略图状态（CLT 环境没有 SwiftUI 宏，不能用 @State）
final class CardThumbnail: ObservableObject {
    @Published var image: NSImage?
}
