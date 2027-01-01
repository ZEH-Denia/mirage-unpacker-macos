import SwiftUI
import PKDKit

/// 壁纸预览、收藏和已有结果。
struct DetailInspector: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var appearance: AppearanceSettings

    var showsHeading = true

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if showsHeading {
                Text("壁纸详情")
                    .font(.callout.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                    .padding(.horizontal, PKD.Layout.libraryInset)
                    .padding(.top, PKD.Space.s)
                    .padding(.bottom, PKD.Space.xs)
            }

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
    }

    private func content(_ item: WallpaperItem) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: PKD.Space.s) {
                preview(item)
                Text(item.title)
                    .font(appearance.cardTitleFont.weight(.semibold))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                metadata(item)
                actions(item)
                exportNote(item)
            }
            .padding(.horizontal, PKD.Layout.libraryInset)
            .padding(.bottom, PKD.Space.m)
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
                AsyncPreview(url: url).id(model.thumbnailRevision)
            } else {
                VStack(spacing: PKD.Space.xxs) {
                    Image(systemName: "photo").font(.title2)
                    Text("无预览图").font(.caption)
                }
                .foregroundStyle(PKD.Palette.tertiary)
            }
        }
        .aspectRatio(16.0 / 9.0, contentMode: .fit)
        .frame(maxWidth: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: PKD.Radius.card, style: .continuous))
    }

    // MARK: - 标题

    private func metadata(_ item: WallpaperItem) -> some View {
        VStack(alignment: .leading, spacing: PKD.Space.xs) {
            metadataRow("素材类型", value: item.typeLabel)
            if item.pkgSize > 0 {
                metadataRow("文件大小", value: item.sizeText)
            }
            metadataRow("导出记录", value: model.history.entry(for: item.id)?.verdict ?? "无")
            if case .loaded(true) = model.xrayState(for: item.id) {
                metadataRow("X-Ray", value: "包含")
            }
        }
        .font(.caption)
        .monospacedDigit()
        .pkdCard(padding: PKD.Space.s)
    }

    private func metadataRow(_ label: String, value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: PKD.Space.xs) {
            Text(label)
                .foregroundStyle(PKD.Palette.secondary)
                .layoutPriority(1)
            Spacer(minLength: 0)
            Text(value)
                .multilineTextAlignment(.trailing)
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: - 操作

    @ViewBuilder
    private func exportNote(_ item: WallpaperItem) -> some View {
        if !item.isExtractable {
            Text("这张壁纸无法导出，可尝试选择其他壁纸。")
                .font(.caption)
                .foregroundStyle(PKD.Palette.secondary)
        } else if model.canExportSceneImages(for: item),
                  model.settings.sceneImageContent != .parts,
                  let pkg = item.pkgURL,
                  let info = model.infoCache[pkg.path] {
            let kind = ExportAssessment(info: info).kind
            if kind == .model || kind == .layered {
                Text("导出的整图是静态图片，画面可能与播放时不同。")
                    .font(.caption)
                    .foregroundStyle(PKD.Palette.secondary)
            }
        }
    }

    private func actions(_ item: WallpaperItem) -> some View {
        VStack(spacing: PKD.Space.xs) {
            Button("预览包内容…") { model.openPreview(item) }
                .disabled(!item.isExtractable).pkdPillButton().controlSize(.small)
            Button {
                model.toggleFavorite(item)
            } label: {
                Label(model.collections.favoriteIDs.contains(item.id) ? "已收藏" : "收藏", systemImage: model.collections.favoriteIDs.contains(item.id) ? "star.fill" : "star")
            }
            .pkdPillButton()
            .controlSize(.small)
            if model.history.entry(for: item.id) != nil {
                HStack(spacing: PKD.Space.xs) {
                    Button("查看导出图片") { model.showResults(for: item) }
                    Button {
                        model.openOutput(for: item)
                    } label: {
                        Label("打开保存文件夹", systemImage: "folder")
                    }
                }
                .pkdPillButton()
                .controlSize(.small)
            }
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
            if !Task.isCancelled { state.image = loaded }
        }
    }
}
