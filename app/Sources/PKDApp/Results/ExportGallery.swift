import SwiftUI
import AppKit
import PKDKit

struct ExportGalleryRequest: Identifiable {
    let id = UUID()
    let title: String
    let directory: URL
}

@MainActor
private final class GalleryModel: ObservableObject {
    @Published var images: [ExportedImage] = []
    @Published var selection: URL?
    @Published var preview: NSImage?
    @Published var isLoading = true
    @Published var isDecoding = false
    @Published var error: String?
    @Published var zoom: Double = 1
    var selected: ExportedImage? { images.first { $0.id == selection } }

    func load(_ directory: URL) async {
        let task = Task.detached(priority: .userInitiated) { try ExportedImage.scan(directory: directory) }
        do {
            let result = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
            try Task.checkCancellation()
            images = result
            selection = result.first?.id
        } catch is CancellationError { return }
        catch { self.error = "无法打开导出图片，请检查保存文件夹。" }
        isLoading = false
    }

    func decode() async {
        preview = nil
        zoom = 1
        guard let url = selection else { return }
        isDecoding = true
        let task = Task.detached(priority: .userInitiated) { ThumbnailLoader.thumbnail(for: url, maxPixel: 2560) }
        let image = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
        guard !Task.isCancelled, selection == url else { return }
        preview = image.map { NSImage(cgImage: $0, size: NSSize(width: $0.width, height: $0.height)) }
        isDecoding = false
    }

    func step(_ offset: Int) {
        guard let index = images.firstIndex(where: { $0.id == selection }), images.indices.contains(index + offset) else { return }
        selection = images[index + offset].id
    }
}

struct ExportGallery: View {
    let request: ExportGalleryRequest
    let onClose: () -> Void
    @StateObject private var gallery = GalleryModel()
    @State private var pixelImage: ExportedImage?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: PKD.Space.s) {
                Button(action: onClose) { Image(systemName: "xmark") }
                    .help("关闭结果预览")
                    .accessibilityLabel("关闭结果预览")
                    .keyboardShortcut(.cancelAction)
                Text(request.title)
                    .font(.headline)
                    .lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                if gallery.images.count > 1 {
                    Text("\(gallery.images.count) 张图片")
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(PKD.Palette.secondary)
                }
                Button("在 Finder 中显示") { NSWorkspace.shared.activateFileViewerSelecting([gallery.selection ?? request.directory]) }
            }
            .pkdPillButton()
            .controlSize(.small)
            .padding(PKD.Space.s)
            .pkdWorkspacePanel()
            .padding(PKD.Space.m)

            if gallery.isLoading {
                ProgressView("正在读取导出图片…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if gallery.images.isEmpty {
                ContentUnavailableView("没有可预览的图片", systemImage: "photo", description: Text(gallery.error ?? "文件可能已移动、删除或未成功导出。"))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HStack(spacing: PKD.Space.s) {
                    if gallery.images.count > 1 {
                        List(selection: $gallery.selection) {
                            ForEach(gallery.images) { image in
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(image.url.lastPathComponent).lineLimit(2).truncationMode(.middle).help(image.url.lastPathComponent)
                                    Text(image.role).font(.callout).foregroundStyle(PKD.Palette.secondary)
                                }.tag(image.id).padding(.vertical, 3)
                            }
                        }
                        .listStyle(.inset)
                        .scrollContentBackground(.hidden)
                        .clipShape(RoundedRectangle(cornerRadius: PKD.Radius.panel))
                        .pkdWorkspacePanel()
                        .frame(width: 210)
                    }
                    VStack(spacing: PKD.Space.xs) {
                        preview
                            .clipShape(RoundedRectangle(cornerRadius: PKD.Radius.card))

                        if let selected = gallery.selected {
                            Text(selected.detail).font(.callout.monospacedDigit()).foregroundStyle(PKD.Palette.secondary)
                            if selected.isScenePreview {
                                Text("整图为静态画面，部分动态效果已省略。")
                                    .font(.caption).foregroundStyle(PKD.Palette.secondary)
                            }
                        }
                        HStack {
                            if gallery.images.count > 1 {
                                Button { gallery.step(-1) } label: { Image(systemName: "chevron.left") }
                                    .accessibilityLabel("上一张").keyboardShortcut(.leftArrow, modifiers: [])
                                    .disabled(gallery.selection == gallery.images.first?.id)
                                Button { gallery.step(1) } label: { Image(systemName: "chevron.right") }
                                    .accessibilityLabel("下一张").keyboardShortcut(.rightArrow, modifiers: [])
                                    .disabled(gallery.selection == gallery.images.last?.id)
                            }
                            Spacer()
                            Text("预览缩放").font(.callout)
                            Slider(value: $gallery.zoom, in: 0.5...3).frame(width: 110)
                                .accessibilityLabel("预览缩放")
                                .accessibilityValue(gallery.zoom == 1 ? "适应窗口" : String(format: "适应窗口的 %.2f 倍", gallery.zoom))
                            Button("适应窗口") { gallery.zoom = 1 }
                            Button("原图 1:1") { pixelImage = gallery.selected }
                                .disabled(gallery.selected == nil)
                                .help("直接读取原文件，按屏幕像素查看")
                        }
                        .pkdPillButton()
                        .controlSize(.small)
                    }
                    .padding(PKD.Space.s)
                    .pkdWorkspacePanel()
                }
                .padding([.horizontal, .bottom], PKD.Space.m)
            }
        }
        .frame(minWidth: 720, idealWidth: 900, minHeight: 480, idealHeight: 620)
        .background { PKDCanvas().ignoresSafeArea() }
        .sheet(item: $pixelImage) { selected in
            GalleryPixelView(file: selected.url, directory: request.directory) { pixelImage = nil }
                .frame(idealWidth: 840, idealHeight: 550)
        }
        .task(id: request.id) { await gallery.load(request.directory) }
        .task(id: gallery.selection) { await gallery.decode() }
    }

    private var preview: some View {
        GeometryReader { geometry in
            if let image = gallery.preview {
                let ratio = min(geometry.size.width / image.size.width, geometry.size.height / image.size.height)
                ScrollView([.horizontal, .vertical]) {
                    Image(nsImage: image).resizable().interpolation(.high)
                        .frame(width: image.size.width * ratio * gallery.zoom, height: image.size.height * ratio * gallery.zoom)
                        .frame(minWidth: geometry.size.width, minHeight: geometry.size.height)
                        .accessibilityLabel(gallery.selected?.url.lastPathComponent ?? "导出图片")
                }
            } else if gallery.isDecoding {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Text("无法预览此文件").foregroundStyle(PKD.Palette.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }
}
