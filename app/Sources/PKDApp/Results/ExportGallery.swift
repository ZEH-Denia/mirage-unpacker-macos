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
    @Published var isLoading = true
    @Published var error: String?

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

    func step(_ offset: Int) -> (() -> Void)? {
        guard let index = images.firstIndex(where: { $0.id == selection }),
              images.indices.contains(index + offset) else { return nil }
        let id = images[index + offset].id
        return { self.selection = id }
    }
}

/// A results sheet keeps the same zoom semantics as the main window. A single
/// result has no list, bottom bar or separate window for inspecting pixels.
struct ExportGallery: View {
    let request: ExportGalleryRequest
    let onClose: () -> Void
    @StateObject private var gallery = GalleryModel()
    @StateObject private var zoom = NativeImageZoom()
    @Environment(\.colorScheme) private var scheme
    @State private var width: CGFloat = 900
    @State private var showingList = true
    @State private var showingInfo = false

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if gallery.isLoading {
                ProgressView("正在读取导出图片…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if gallery.images.isEmpty {
                ContentUnavailableView("没有可预览的图片", systemImage: "photo",
                                       description: Text(gallery.error ?? "文件可能已移动、删除或未成功导出。"))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HStack(spacing: 0) {
                    if gallery.images.count > 1, showingList {
                        fileList
                        Divider()
                    }
                    NativeImageCanvas(zoom: zoom, title: gallery.selection?.lastPathComponent ?? request.title,
                                      previous: gallery.step(-1), next: gallery.step(1))
                }
            }
        }
        .frame(minWidth: 560, idealWidth: 960, minHeight: 380, idealHeight: 620)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .onKeyPress(.space) { onClose(); return .handled }
        .task(id: request.id) { await gallery.load(request.directory) }
        .task(id: gallery.selection) {
            if let url = gallery.selection {
                await zoom.load(url, in: request.directory)
            } else {
                zoom.reset()
            }
        }
        .onDisappear { zoom.reset() }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Button(action: onClose) { Label("关闭结果预览", systemImage: "xmark") }
                .labelStyle(.iconOnly)
                .help("关闭结果预览（Esc 或空格）")
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier("results.close")
            if gallery.images.count > 1 {
                Button { showingList.toggle() } label: {
                    Label(showingList ? "隐藏文件列表" : "显示文件列表", systemImage: "sidebar.left")
                }
                .labelStyle(.iconOnly)
                .help(showingList ? "隐藏文件列表" : "显示文件列表")
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(gallery.images.count > 1 ? gallery.selection?.lastPathComponent ?? request.title : request.title)
                    .font(.headline).truncationMode(.middle)
                if gallery.selection == zoom.renderedURL, zoom.pixels != nil {
                    Text(zoom.metadata).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
            .lineLimit(1)
            .frame(minWidth: 90, maxWidth: 240, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
            .help(request.title)
            Spacer(minLength: 0)
            NativeZoomControls(zoom: zoom, compact: width < 780, sliderWidth: width < 920 ? 70 : 110)
            Spacer(minLength: 0)
            if let selected = gallery.selected {
                ShareLink(item: selected.url) { Label("分享图片", systemImage: "square.and.arrow.up") }
                    .labelStyle(.iconOnly).help("分享原文件")
                    .disabled(zoom.pixels == nil || zoom.renderedURL != selected.url)
                Button { showingInfo.toggle() } label: { Label("图片信息", systemImage: "info.circle") }
                    .labelStyle(.iconOnly).help("查看图片信息")
                    .popover(isPresented: $showingInfo) { info(selected) }
            }
            Button {
                NSWorkspace.shared.activateFileViewerSelecting([gallery.selection ?? request.directory])
            } label: {
                Label("在 Finder 中显示", systemImage: "folder")
            }
            .labelStyle(.iconOnly)
            .help("在 Finder 中显示")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(minHeight: 56)
        .background(scheme == .light ? Color.white : Color(nsColor: .windowBackgroundColor))
    }

    private func info(_ selected: ExportedImage) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(selected.url.lastPathComponent).font(.headline).textSelection(.enabled)
            Text(selected.role)
            Text(selected.detail).monospacedDigit()
            if selected.isScenePreview {
                Text("整图为静态画面，部分动态效果已省略。").foregroundStyle(.secondary)
            }
            if zoom.pixels?.reduced == true {
                Text("原图过大，当前仅显示缩略图。请在 Finder 中打开原文件。").foregroundStyle(.secondary)
            }
        }.padding().frame(width: 280, alignment: .leading)
    }

    private var fileList: some View {
        List(selection: Binding(get: { gallery.selection }, set: { if let id = $0 { gallery.selection = id } })) {
            Section("\(gallery.images.count) 张图片") {
                ForEach(gallery.images) { image in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(image.url.lastPathComponent).lineLimit(2).truncationMode(.middle)
                        Text(image.role).font(.callout).foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 3).tag(image.id).help(image.url.lastPathComponent)
                }
            }
        }
        .listStyle(.sidebar)
        .frame(width: min(230, max(164, width * 0.23)))
        .accessibilityLabel("导出文件")
    }
}
