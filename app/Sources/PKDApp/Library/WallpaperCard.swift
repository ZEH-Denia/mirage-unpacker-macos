import SwiftUI
import PKDKit

/// The library can publish progress several times a second. Keep thumbnail, hover
/// and accessibility state local; a card never subscribes to the queue or AppModel.
struct WallpaperCard: View {
    struct QuickExport {
        let mode: String
        let isQueued: () -> Bool
        let perform: () -> Void
    }

    let item: WallpaperItem
    let isSelected: Bool
    let isExtracted: Bool
    let xrayStatus: XRayStatus
    let isFavorite: Bool
    let multiSelecting: Bool
    let showThumbnail: Bool
    let subtitle: String
    let revision: UInt64
    let maxPixel: Int
    let onTap: () -> Void
    let onPreview: () -> Void
    let onFavorite: () -> Void
    let quickExport: QuickExport?

    @EnvironmentObject private var appearance: AppearanceSettings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.isFocused) private var focused
    @State private var hovering = false
    @State private var image: CGImage?
    @State private var loading = false
    @State private var loadedRequest: ImageRequest?

    private struct ImageRequest: Equatable {
        let source: URL?
        let pixels: Int
        let revision: UInt64
    }

    var body: some View {
        Group {
            if showThumbnail { gridCell }
            else { selectable(listRow) }
        }
        // The favorite is a sibling of the tap gesture, not an action inside a
        // selection button. Clicking the heart must not toggle multi-selection.
        .overlay(alignment: showThumbnail ? .topLeading : .trailing) {
            if hovering || focused || isFavorite {
                favoriteButton
                    .padding(showThumbnail ? 5 : 6)
            }
        }
        .onHover { hovering = $0 }
        .help("\(item.title)\n\(subtitle)")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityDescription)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(.default, onTap)
        .accessibilityAction(named: Text(isFavorite ? "取消收藏" : "收藏"), onFavorite)
        .accessibilityAction(named: Text("预览壁纸"), onPreview)
        .accessibilityActions {
            if let quickExport {
                Button("导出当前壁纸，\(quickExport.mode)", action: quickExport.perform)
            }
        }
        .task(id: ImageRequest(source: showThumbnail ? item.previewURL : nil,
                               pixels: maxPixel, revision: revision), priority: .utility) {
            await loadThumbnail()
        }
        .onDisappear {
            // LazyVGrid may retain state well beyond the viewport. Let the
            // shared thumbnail cache decide which decoded images to retain.
            image = nil
            loadedRequest = nil
            hovering = false
        }
    }

    // Keep accessory buttons outside the tap gesture so they never replace
    // the selection or turn a second click into a package preview.
    private func selectable<Content: View>(_ content: Content) -> some View {
        content.contentShape(Rectangle()).onTapGesture(perform: onTap)
    }

    private var gridCell: some View {
        VStack(spacing: 0) {
            selectable(thumbnail)
                .overlay(alignment: .bottomTrailing) {
                    if hovering, let quickExport {
                        exportButton(quickExport).padding(5)
                    }
                }
            selectable(
                Text(item.title)
                    .font(appearance.bodyFont.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 5)
                    .padding(.top, 6)
                    .frame(maxWidth: .infinity)
            )
        }
        .frame(maxWidth: .infinity, alignment: .top)
    }

    private var thumbnail: some View {
        RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(Color(nsColor: .quaternaryLabelColor).opacity(0.52))
            .aspectRatio(16.0/9.0, contentMode: .fit)
            .overlay {
                if let image {
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFill()
                } else {
                    Image(systemName: loading ? "photo" : "photo.on.rectangle.angled")
                        .font(.title2).foregroundStyle(.secondary)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(alignment: .topTrailing) {
                if isSelected || multiSelecting {
                    selectionMark.padding(8)
                }
            }
            .overlay(alignment: .bottomLeading) { badges }
            .overlay {
                if isSelected {
                    // One clear gap, then a fine accent ring outside the artwork.
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .inset(by: -3)
                        .stroke(Color.accentColor, lineWidth: contrast == .increased ? 3 : 2)
                } else if hovering || contrast == .increased {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(.primary.opacity(contrast == .increased ? 0.7 : 0.2), lineWidth: 1)
                }
            }
    }

    private var listRow: some View {
        HStack(spacing: 10) {
            Image(systemName: isSelected ? "checkmark.circle.fill" : multiSelecting ? "circle" : "photo")
                .font(.body)
                .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                .frame(width: 20)
            Text(item.title)
                .font(appearance.bodyFont)
                .foregroundStyle(.primary)
                .lineLimit(2)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
                .layoutPriority(1)
            if case .loaded(true) = xrayStatus {
                Label("X-Ray", systemImage: "eye")
                    .labelStyle(.iconOnly)
                    .foregroundStyle(.secondary)
                    .help("含 X-Ray")
            }
            if !item.isExtractable {
                Image(systemName: "exclamationmark.triangle")
                    .foregroundStyle(.orange).help("缺少可导出的壁纸包")
            } else if isExtracted {
                Image(systemName: "checkmark.circle")
                    .foregroundStyle(.secondary).help("已导出")
            }
            Text(subtitle)
                .font(appearance.secondaryFont)
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(minWidth: 65, idealWidth: 125, maxWidth: 190, alignment: .trailing)
        }
        .padding(.leading, 10)
        .padding(.trailing, 44)
        .frame(minHeight: appearance.density == .compact ? 33 : 40)
        .padding(.vertical, 2)
        .background {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(isSelected ? Color.accentColor.opacity(0.17) :
                      hovering ? Color.primary.opacity(0.06) : Color.clear)
                .overlay {
                    if isSelected {
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(Color.accentColor, lineWidth: contrast == .increased ? 2 : 1)
                    }
                }
        }
    }

    private var favoriteButton: some View {
        Button(action: onFavorite) {
            Image(systemName: isFavorite ? "heart.fill" : "heart")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(showThumbnail ? Color.white : (isFavorite ? Color.accentColor : Color.secondary))
                .frame(width: 24, height: 24)
                .background(showThumbnail ? Color.black.opacity(0.60) : Color.clear, in: Circle())
                .frame(width: 30, height: 30)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .help(isFavorite ? "取消收藏" : "收藏")
        .accessibilityHidden(true) // The item's named action remains available to VoiceOver.
    }

    private func exportButton(_ action: QuickExport) -> some View {
        let queued = action.isQueued()
        return Button {
            if let event = NSApp.currentEvent, event.type == .leftMouseUp || event.type == .leftMouseDown {
                guard event.clickCount <= 1 else { return }
                if !event.modifierFlags.isDisjoint(with: [.command, .shift]) {
                    onTap()
                    return
                }
            }
            action.perform()
        } label: {
            Image(systemName: queued ? "clock" : "square.and.arrow.down")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.white)
                .frame(width: 24, height: 24)
                .background(.black.opacity(contrast == .increased ? 0.85 : 0.60), in: Circle())
                .frame(width: 30, height: 30)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(queued)
        .focusable(false)
        .help(queued ? "这张壁纸已在队列中" : "导出当前壁纸（\(action.mode)）")
        .accessibilityHidden(true)
    }

    private var selectionMark: some View {
        Circle()
            .fill(isSelected ? Color.accentColor : Color.black.opacity(0.35))
            .frame(width: 20, height: 20)
            .overlay { Circle().stroke(.white, lineWidth: 1.5) }
            .overlay {
                if isSelected {
                    Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle(.white)
                }
            }
    }

    private var badges: some View {
        HStack(spacing: 5) {
            if case .loaded(true) = xrayStatus {
                Text("X-Ray").font(.caption.weight(.semibold))
                    .padding(.horizontal, 7).padding(.vertical, 3)
                    .background(.black.opacity(0.65), in: Capsule())
            }
            if !item.isExtractable {
                statusIcon("exclamationmark.triangle.fill").help("缺少可导出的壁纸包")
            } else if isExtracted {
                statusIcon("checkmark").help("已导出")
            }
        }
        .foregroundStyle(.white)
        .padding(7)
    }

    private func statusIcon(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 11, weight: .semibold))
            .frame(width: 20, height: 20)
            .background(.black.opacity(0.65), in: Circle())
    }

    private var accessibilityDescription: String {
        var parts = [item.title, item.typeLabel, subtitle]
        if !item.isExtractable { parts.append("不可导出") }
        parts.append(isExtracted ? "已导出" : "未导出")
        if isFavorite { parts.append("已收藏") }
        switch xrayStatus {
        case .loaded(true): parts.append("含 X-Ray")
        case .loaded(false): parts.append("不含 X-Ray")
        case .scanning: parts.append("X-Ray 读取中")
        case .failed: parts.append("X-Ray 读取失败")
        case .unknown: parts.append("X-Ray 尚未读取")
        case .unavailable: break
        }
        return parts.joined(separator: "，")
    }

    private func loadThumbnail() async {
        guard !Task.isCancelled else { return }
        guard showThumbnail, let url = item.previewURL else {
            image = nil
            loadedRequest = nil
            loading = false
            return
        }
        if let loadedRequest, loadedRequest.source == url,
           loadedRequest.revision == revision, image != nil {
            guard loadedRequest.pixels < maxPixel else { return }
            // Keep drawing during a pinch or live resize. Only the latest larger
            // request needs a fresh decode. Initial loads never wait on this delay.
            do { try await Task.sleep(for: .milliseconds(85)) } catch { return }
        } else {
            if loadedRequest?.source != url { image = nil }
            if image == nil { loading = true }
        }
        let decoded = await ThumbnailLane.loaders[url.hashValue & 1].decode(url, width: maxPixel)
        guard !Task.isCancelled else { return }
        loadedRequest = ImageRequest(source: url, pixels: maxPixel, revision: revision)
        if loading { loading = false }
        if appearance.reducesMotion(system: reduceMotion) || image != nil {
            image = decoded
        } else {
            withAnimation(.easeOut(duration: 0.12)) { image = decoded }
        }
    }
}

/// Bounded decoding, independent of the number of SwiftUI tasks created during a fling.
private actor ThumbnailLane {
    static let loaders = [ThumbnailLane(), ThumbnailLane()]

    func decode(_ url: URL, width: Int) -> CGImage? {
        guard !Task.isCancelled else { return nil }
        return autoreleasepool { ThumbnailLoader.gridThumbnail(for: url, maxPixel: width) }
    }
}
