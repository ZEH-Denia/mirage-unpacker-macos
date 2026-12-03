import SwiftUI
import PKDKit

/// 壁纸预览、可用的导出操作和结果入口。
struct DetailInspector: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var appearance: AppearanceSettings

    var body: some View {
        if let item = model.focusedItem {
            content(item)
        } else {
            ContentUnavailableView {
                Label("未选择壁纸", systemImage: "square.grid.2x2")
            } description: {
                Text("选择一张壁纸即可查看。")
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func content(_ item: WallpaperItem) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: PKD.Space.m) {
                preview(item)
                header(item)
                actions(item)
                exportNote(item)
            }
            .padding(PKD.Space.l)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .task(id: item.id) {
            model.loadInfo(for: item)
        }
    }

    // MARK: - 预览

    private func preview(_ item: WallpaperItem) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: PKD.Radius.card, style: .continuous)
                .fill(.quaternary.opacity(0.25))

            if let url = item.previewURL {
                AsyncPreview(url: url)
            } else {
                VStack(spacing: PKD.Space.xxs) {
                    Image(systemName: "photo").font(.title2)
                    Text("无预览图").font(.caption)
                }
                .foregroundStyle(.tertiary)
            }
        }
        .aspectRatio(16.0 / 9.0, contentMode: .fit)
        .frame(maxWidth: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: PKD.Radius.card, style: .continuous))
    }

    // MARK: - 标题

    private func header(_ item: WallpaperItem) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(item.title)
                .font(.title3.weight(.semibold))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)

            Text(metaLine(item))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func metaLine(_ item: WallpaperItem) -> String {
        var parts = [item.typeLabel]
        if item.pkgSize > 0 { parts.append(item.sizeText) }
        if case .loaded(true) = model.xrayState(for: item.id) { parts.append("含 X-Ray") }
        return parts.joined(separator: " · ")
    }

    // MARK: - 操作

    @ViewBuilder
    private func exportNote(_ item: WallpaperItem) -> some View {
        if !item.isExtractable {
            Text("这张壁纸无法导出，可尝试选择其他壁纸。")
                .font(.caption)
                .foregroundStyle(.secondary)
        } else if model.canExportSceneImages(for: item),
                  model.settings.sceneImageContent != .parts,
                  let pkg = item.pkgURL,
                  let info = model.infoCache[pkg.path] {
            let kind = ExportAssessment(info: info).kind
            if kind == .model || kind == .layered {
                Text("导出的整图是静态图片，画面可能与播放时不同。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func actions(_ item: WallpaperItem) -> some View {
        let scene = model.canExportSceneImages(for: item)
        let imageOnly = model.settings.exportImagesOnly
        return VStack(spacing: PKD.Space.xs) {
            Button {
                model.toggleFavorite(item)
            } label: {
                Label(model.collections.favoriteIDs.contains(item.id) ? "已收藏" : "收藏", systemImage: model.collections.favoriteIDs.contains(item.id) ? "star.fill" : "star")
            }
            .pkdPillButton()
            .controlSize(.small)
            Button {
                model.requestExtraction(for: [item])
            } label: {
                Label(
                    imageOnly && !scene ? "导出图片" : model.extractionActionTitle,
                    systemImage: imageOnly
                        ? "photo.on.rectangle.angled"
                        : "shippingbox.and.arrow.backward"
                )
                .frame(maxWidth: .infinity)
            }
            .pkdPillButton(prominent: true)
            .controlSize(.large)
            .disabled(!item.isExtractable)

            if scene, !imageOnly {
                Button {
                    model.requestExtraction(for: [item], imageOnly: true)
                } label: {
                    Label(model.settings.sceneImageContent.actionTitle, systemImage: "photo.on.rectangle.angled")
                        .frame(maxWidth: .infinity)
                }
                .pkdPillButton()
                .controlSize(.regular)
            }

            HStack(spacing: PKD.Space.xs) {
                if model.history.entry(for: item.id) != nil {
                    Button("查看导出图片") { model.showResults(for: item) }
                    Button {
                        model.openOutput(for: item)
                    } label: {
                        Label("打开保存文件夹", systemImage: "folder")
                    }
                }

            }
            .pkdPillButton()
            .controlSize(.small)
        }
    }
}

final class PreviewState: ObservableObject {
    @Published var image: NSImage?
}

/// 预览图也走降采样，避免把 8K 原图读进内存。
struct AsyncPreview: View {
    let url: URL
    @StateObject private var state = PreviewState()

    var body: some View {
        Group {
            if let image = state.image {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
            } else {
                ProgressView()
            }
        }
        .task(id: url) {
            let loaded = await Task.detached(priority: .userInitiated) { () -> NSImage? in
                guard let cg = ThumbnailLoader.thumbnail(for: url, maxPixel: 1024) else { return nil }
                return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
            }.value
            if let loaded { state.image = loaded }
        }
    }
}
