import AppKit
import SwiftUI
import UniformTypeIdentifiers
import PKDKit

/// 成对图层对比器通过闭包注入，仅在匹配到同一个效果的两个图层时展示。
struct PackagePreviewView: View {
    let item: WallpaperItem
    let engineURL: URL?
    var cleanStaticLayers = true
    var quality: SceneRenderQuality = .high
    var reduceMotion = false
    var xrayComparison: ((URL, URL) -> AnyView)? = nil
    // Keep one temporary output lease while switching between the canvas and its file browser.
    var existingPreview: PackagePreview? = nil
    var packageInfoCache: PackageInfoCache? = nil
    var didExpand: ((PackagePreview) -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @State private var preview: PackagePreview?
    @State private var stage = "正在打开壁纸包…"
    @State private var error: String?
    @State private var attempt = UUID()
    @State private var originals = false
    @State private var query = ""
    @State private var focus: String?
    @State private var selected: Set<String> = []
    @State private var pair: PackagePreview.Pair?
    @State private var showingComparison = false
    @State private var showingFolder = false
    @State private var saving: Task<Void, Never>?
    @State private var saved: URL?
    @State private var saveError: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Button { close() } label: { Image(systemName: "xmark") }
                    .accessibilityLabel("关闭包内文件")
                    .keyboardShortcut(.cancelAction)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title).font(.headline).lineLimit(1).truncationMode(.middle)
                    Text("包内文件").font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer()
                if let preview {
                    if !preview.warnings.isEmpty { warnings(preview) }
                    if !preview.pairs.isEmpty, xrayComparison != nil {
                        comparisons(preview)
                    } else if preview.layerCount > 0 {
                        Text("\(preview.layerCount) 个 X-Ray 效果").foregroundStyle(.secondary)
                    }
                }
            }.padding()
            Divider()
            if let preview {
                let rows = visibleRows(preview)
                let visibleIDs = Set(rows.map(\.id))
                workspace(preview, rows: rows, visibleIDs: visibleIDs)
                Divider()
                footer(preview, visible: visibleIDs)
            } else if let error {
                ContentUnavailableView {
                    Label("无法打开预览", systemImage: "exclamationmark.triangle")
                } description: { Text(error) } actions: {
                    Button("重试") { self.error = nil; attempt = UUID() }
                }
            } else {
                VStack(spacing: 14) {
                    ProgressView()
                    Text(stage).font(.headline)
                    Text("临时文件会在关闭预览时清理。").foregroundStyle(.secondary)
                    Button("取消", action: close)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(minWidth: 620, idealWidth: 950, minHeight: 430, idealHeight: 640)
        .task(id: attempt) { await open() }
        .onDisappear {
            saving?.cancel()
            preview = nil
        }
        .sheet(item: $pair) { value in
            if let xrayComparison {
                xrayComparison(value.normal, value.xray).frame(idealWidth: 780, idealHeight: 530)
            }
        }
        .sheet(isPresented: $showingComparison) {
            if let preview, let reference = preview.referenceURL, let result = preview.sceneURL {
                PreviewComparisonSheet(comparison: preview.comparison, reference: reference, result: result)
            }
        }
        .fileImporter(isPresented: $showingFolder, allowedContentTypes: [.folder]) { result in
            switch result {
            case .success(let directory): save(to: directory)
            case .failure(let error): saveError = error.localizedDescription
            }
        }
        .alert("未能保存所选文件", isPresented: Binding(
            get: { saveError != nil }, set: { if !$0 { saveError = nil } }
        )) {
            Button("好", role: .cancel) {}
        } message: { Text(saveError ?? "") }
    }

    private func comparisons(_ preview: PackagePreview) -> some View {
        Group {
            if preview.pairs.count == 1, let first = preview.pairs.first {
                Button("对比 X-Ray", systemImage: "square.split.2x1") { pair = first }
            } else {
                Menu("对比 X-Ray", systemImage: "square.split.2x1") {
                    ForEach(preview.pairs) { value in
                        Button("\(value.name) · \(value.xray.lastPathComponent)") { pair = value }
                    }
                }.fixedSize()
            }
        }
    }

    private func warnings(_ preview: PackagePreview) -> some View {
        Menu("预览提示", systemImage: "exclamationmark.triangle") {
            ForEach(Array(preview.warnings.prefix(12).enumerated()), id: \.offset) { _, warning in
                Text(warning)
            }
        }.fixedSize()
    }

    private func visibleRows(_ preview: PackagePreview) -> [PackagePreview.Asset] {
        let items = originals ? preview.originals : preview.images
        return query.isEmpty ? items : items.filter {
            $0.path.localizedCaseInsensitiveContains(query) || $0.role.localizedCaseInsensitiveContains(query)
        }
    }

    private func workspace(_ preview: PackagePreview, rows: [PackagePreview.Asset],
                           visibleIDs: Set<String>) -> some View {
        let allSelected = visibleIDs.isSubset(of: selected)
        let active = rows.first { $0.id == focus } ?? rows.first
        return HSplitView {
            VStack(spacing: 10) {
                Picker("内容", selection: $originals) {
                    Text("图片 \(preview.images.count)").tag(false)
                    Text("原始文件 \(preview.originals.count)").tag(true)
                }.pickerStyle(.segmented).labelsHidden()
                .onChange(of: originals) { _, newValue in
                    query = ""
                    focus = (newValue ? preview.originals : preview.images).first?.id
                }
                TextField("搜索文件名或图层", text: $query)
                    .textFieldStyle(.roundedBorder)
                    .onChange(of: query) { _, _ in
                        if !visibleIDs.contains(focus ?? "") { focus = rows.first?.id }
                    }
                Text("点文件查看预览，勾选后才会保存。")
                    .font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                HStack {
                    Text("\(rows.count) 项").foregroundStyle(.secondary)
                    Spacer()
                    Button(allSelected && !rows.isEmpty ? "取消本列表勾选" : "全选当前列表") {
                        if allSelected { selected.subtract(visibleIDs) } else { selected.formUnion(visibleIDs) }
                    }.disabled(rows.isEmpty || saving != nil).controlSize(.small)
                }
                List(rows, selection: $focus) { asset in
                    HStack(spacing: 9) {
                        Toggle("选择 \(asset.path)", isOn: Binding(
                            get: { selected.contains(asset.id) },
                            set: { include in
                                if include { selected.insert(asset.id) } else { selected.remove(asset.id) }
                            }
                        )).toggleStyle(.checkbox).labelsHidden().disabled(saving != nil)
                        if let image = asset.image {
                            PackagePreviewThumbnail(url: image.url)
                                .frame(width: 52, height: 42).accessibilityHidden(true)
                        }
                        VStack(alignment: .leading, spacing: 3) {
                            Text(asset.path).lineLimit(2).truncationMode(.middle)
                            Text(asset.detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            if asset.image != nil {
                                Text(asset.role).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }.padding(.vertical, 3).tag(asset.id).help(asset.path)
                }
                .listStyle(.inset)
                .overlay {
                    if rows.isEmpty { Text("没有匹配的文件").foregroundStyle(.secondary) }
                }
            }.padding(12).frame(minWidth: 280, idealWidth: 328, maxWidth: 480)
            VStack(spacing: 12) {
                if let active {
                    if let image = active.image {
                        PackagePreviewImage(url: image.url, frames: active.frames, reduceMotion: reduceMotion).id(active.id)
                    } else {
                        ContentUnavailableView("包内原始文件", systemImage: "doc", description:
                            Text("勾选后按包内目录保存，保留文件原有格式。"))
                    }
                    Text(active.path).font(.headline).textSelection(.enabled).lineLimit(2).truncationMode(.middle)
                    Text("\(active.role) · \(active.detail)").foregroundStyle(.secondary)
                    if active.role == "场景整图" {
                        Divider()
                        Text(preview.sceneSummary).font(.callout).foregroundStyle(.secondary)
                            .lineLimit(3).help(preview.sceneSummary)
                        comparisonLine(preview.comparison)
                    }
                } else {
                    ContentUnavailableView("没有可查看的内容", systemImage: "photo.on.rectangle.angled",
                                           description: Text(query.isEmpty ? "切换到原始文件列表查看包内目录。" : "请更换搜索词。"))
                }
            }
            .padding(16).frame(minWidth: 300, maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func comparisonLine(_ comparison: PreviewComparison) -> some View {
        HStack(spacing: 8) {
            Label(comparison.summary, systemImage: comparison.icon)
                .font(.callout)
                .foregroundStyle(comparison.status == .different ? Color.orange : Color.secondary)
                .lineLimit(2)
                .help(comparison.detail)
            if comparison.status != .unavailable {
                Button("并排对比…") { showingComparison = true }
                    .controlSize(.small)
            }
        }
    }

    private func footer(_ preview: PackagePreview, visible: Set<String>) -> some View {
        let raw = selected.isEmpty ? 0 : preview.originals.reduce(0) { $0 + (selected.contains($1.id) ? 1 : 0) }
        let hiddenCount = selected.reduce(0) { $0 + (visible.contains($1) ? 0 : 1) }
        return VStack(alignment: .leading, spacing: 10) {
            if hiddenCount > 0 {
                HStack {
                    Label("还有 \(hiddenCount) 项不在当前列表，也将一起保存。", systemImage: "eye.slash")
                        .font(.callout)
                    Spacer()
                    Button("仅保留当前列表的勾选") { selected.formIntersection(visible) }
                        .disabled(saving != nil)
                }
            }
            HStack(spacing: 12) {
                Text("已勾选 \(selected.count - raw) 张图片，\(raw) 个原始文件").monospacedDigit()
                if !selected.isEmpty {
                    Button("清空勾选") { selected.removeAll() }.disabled(saving != nil)
                }
                Spacer()
                if saving != nil {
                    ProgressView().controlSize(.small)
                    Text("正在保存…")
                    Button("取消保存") { saving?.cancel() }
                } else {
                    if let saved {
                        Button("查看已保存文件夹") { NSWorkspace.shared.open(saved) }
                    }
                    Button(selected.isEmpty ? "保存勾选文件…" : "保存 \(selected.count) 项…", systemImage: "square.and.arrow.down") { showingFolder = true }
                        .buttonStyle(.borderedProminent)
                        .disabled(selected.isEmpty)
                        .help("在所选位置新建文件夹，保留包内目录和已有文件。")
                }
            }
        }.padding()
    }

    @MainActor private func open() async {
        let current = attempt
        do {
            let result: PackagePreview
            if let existingPreview, !existingPreview.deferredAssets {
                result = existingPreview
            } else {
                result = try await PackagePreview.open(item: item, engineURL: engineURL, cleanStaticLayers: cleanStaticLayers,
                                                       quality: quality, packageInfoCache: packageInfoCache) { message in
                    Task { @MainActor in
                        if attempt == current && preview == nil && stage != message { stage = message }
                    }
                }
            }
            try Task.checkCancellation()
            guard current == attempt else { return }
            if existingPreview == nil { didExpand?(result) }
            originals = result.images.isEmpty
            focus = result.images.first?.id ?? result.originals.first?.id
            preview = result
        } catch {
            guard !Task.isCancelled, current == attempt else { return }
            self.error = error.localizedDescription
        }
    }

    private func close() {
        saving?.cancel()
        dismiss()
    }

    private func save(to directory: URL) {
        guard let preview, saving == nil, !selected.isEmpty else { return }
        let ids = selected
        saved = nil
        saving = Task { @MainActor in
            let access = directory.startAccessingSecurityScopedResource()
            defer {
                if access { directory.stopAccessingSecurityScopedResource() }
                saving = nil
            }
            do { saved = try await preview.save(ids: ids, to: directory) }
            catch { if !Task.isCancelled { saveError = error.localizedDescription } }
        }
    }
}

private extension PreviewComparison {
    var icon: String {
        switch status {
        case .similar: return "checkmark.circle"
        case .different: return "exclamationmark.triangle"
        case .review: return "rectangle.split.2x1"
        case .unavailable: return "info.circle"
        }
    }
}

struct PreviewComparisonSheet: View {
    let comparison: PreviewComparison
    let reference: URL
    let result: URL
    @Environment(\.dismiss) private var dismiss
    @State private var showCrop = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("整图对比", systemImage: "rectangle.split.2x1").font(.title2.bold())
                Spacer()
                if comparison.centerCropped {
                    Toggle("查看中心裁切范围", isOn: $showCrop).toggleStyle(.switch)
                        .help("只改变当前视图，不修改文件。")
                }
                Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            HStack(spacing: 18) {
                side("壁纸自带预览", size: comparison.previewSize, url: reference)
                side("场景整图", size: comparison.exportedSize, url: result, crop: showCrop)
            }
            Divider()
            Label(comparison.summary, systemImage: comparison.icon).font(.headline)
            Text(comparison.detail)
                .font(.callout).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            Text("对比只反映两张缩略图的外观。壁纸作者可以另选封面、画幅和动画帧。")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(20)
        .frame(minWidth: 620, idealWidth: 930, minHeight: 430, idealHeight: 620)
    }

    private func side(_ title: String, size: PreviewComparison.Dimensions?, url: URL, crop: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title).font(.headline)
                Spacer()
                if let size { Text(size.label).monospacedDigit().foregroundStyle(.secondary) }
            }
            ComparisonStill(url: url, cropTo: crop ? comparison.previewSize : nil)
            Text(url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                .foregroundStyle(.secondary).help(url.lastPathComponent)
        }
        .frame(minWidth: 0, maxWidth: .infinity)
    }
}

/// 与自动对比一致，动画只显示首帧。切换裁切仅改变显示范围，始终保持像素宽高比。
private struct ComparisonStill: View {
    let url: URL
    let cropTo: PreviewComparison.Dimensions?
    @State private var image: CGImage?
    @State private var failed = false

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 10).fill(.quaternary.opacity(0.45))
            if let image {
                if let cropTo {
                    Color.clear
                        .aspectRatio(CGFloat(cropTo.width) / CGFloat(cropTo.height), contentMode: .fit)
                        .overlay {
                            Image(decorative: image, scale: 1).resizable().scaledToFill()
                        }.clipped()
                } else {
                    Image(decorative: image, scale: 1).resizable().scaledToFit()
                }
            } else if failed {
                Text("文件已不可用").foregroundStyle(.secondary)
            } else {
                ProgressView()
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(failed ? "文件已不可用" : url.lastPathComponent)
        .task(id: url) {
            let task = Task.detached(priority: .userInitiated) { ThumbnailLoader.thumbnail(for: url, maxPixel: 1536) }
            let result = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
            guard !Task.isCancelled else { return }
            image = result
            failed = result == nil
        }
        .onDisappear { image = nil }
    }
}
