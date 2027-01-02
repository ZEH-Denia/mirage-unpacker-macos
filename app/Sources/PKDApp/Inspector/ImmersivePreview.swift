import AppKit
import SwiftUI
import UniformTypeIdentifiers
import PKDKit

/// Read a bounded first frame. A separate reader lets this image appear even
/// while a previous wallpaper is still unwinding a full-size ImageIO request.
actor PreviewArtwork {
    static let shared = PreviewArtwork()

    func load(for item: WallpaperItem) -> CGImage? {
        guard !Task.isCancelled, let file = PreviewComparison.reference(for: item),
              (try? file.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == false else { return nil }
        return ThumbnailLoader.previewArtwork(for: file)
    }
}

/// The item's identity owns the decoded frame, tools and temporary package lease.
struct ImmersivePreview: View {
    let item: WallpaperItem

    var body: some View {
        PreviewStage(item: item).id(item.id)
    }
}

private struct PreviewStage: View {
    let item: WallpaperItem
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var appearance: AppearanceSettings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme
    @StateObject private var zoom = NativeImageZoom()
    @State private var package: PackagePreview?
    @State private var expandedPackage: PackagePreview?
    @State private var artwork: CGImage?
    @State private var stage = "正在打开壁纸包…"
    @State private var failure: String?
    @State private var attempt = UUID()
    @State private var width: CGFloat = 900
    @State private var showingInfo = false
    @State private var showingFiles = false
    @State private var comparing = false
    @State private var pair: PackagePreview.Pair?

    private var favorite: Bool { model.collections.favoriteIDs.contains(item.id) }
    private var compact: Bool { width < 920 }
    private var currentScene: URL? {
        guard zoom.pixels != nil, let scene = package?.sceneURL, scene == zoom.renderedURL else { return nil }
        return scene
    }
    private var subtitle: String {
        if artwork != nil, zoom.pixels == nil, failure == nil {
            return "自带预览 · \(stage)"
        }
        if zoom.pixels != nil {
            if currentScene != nil { return zoom.metadata }
            let isReference = package?.referenceURL == zoom.renderedURL || package == nil
            return isReference ? "自带预览 · \(zoom.metadata)" : "包内素材 · \(zoom.metadata)"
        }
        return failure != nil || zoom.error != nil ? "无法预览" : stage
    }

    var body: some View {
        NativeImageCanvas(
            zoom: zoom, title: item.title,
            previous: model.canStepPreview(-1) ? { model.stepPreview(-1) } : nil,
            next: model.canStepPreview(1) ? { model.stepPreview(1) } : nil,
            status: failure == nil ? stage : nil,
            artwork: failure == nil ? artwork : nil,
            reduceMotion: appearance.reducesMotion(system: reduceMotion)
        )
        .overlay {
            if let failure, zoom.pixels == nil, zoom.error == nil {
                ContentUnavailableView {
                    Label("没有可显示的整图", systemImage: "photo")
                } description: {
                    Text(failure)
                } actions: {
                    if package != nil { filesButton }
                    Button("重试", action: retry)
                }
                .padding(.horizontal, 62)
            }
        }
        .overlay(alignment: .top) {
            if let failure, zoom.pixels != nil || zoom.error != nil {
                HStack(spacing: 10) {
                    Label(failure, systemImage: "exclamationmark.triangle")
                        .lineLimit(2).help(failure)
                    if package != nil { filesButton }
                    Button("重试", action: retry)
                }
                .controlSize(.small)
                .padding(.horizontal, 12).padding(.vertical, 9)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                .padding()
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .onKeyPress(.space) {
            guard !showingFiles, !comparing, pair == nil, !showingInfo else { return .ignored }
            model.closePreview()
            return .handled
        }
        .contextMenu {
            if let package = expandedPackage ?? package { tools(package); Divider() }
            favoriteButton
            Button("返回素材库", systemImage: "chevron.backward") { model.closePreview() }
        }
        .navigationTitle(item.title)
        .toolbar { previewToolbar }
        .toolbarBackground(scheme == .light ? Color.white : Color(nsColor: .windowBackgroundColor), for: .windowToolbar)
        .toolbarBackground(.visible, for: .windowToolbar)
        .task(id: attempt) {
            let current = attempt
            guard artwork == nil, let frame = await PreviewArtwork.shared.load(for: item),
                  !Task.isCancelled, current == attempt, zoom.pixels == nil, failure == nil else { return }
            artwork = frame
        }
        .task(id: attempt) { await open() }
        .onDisappear {
            // Invalidate any stage callbacks already queued on the main actor.
            attempt = UUID()
            package = nil
            expandedPackage = nil
            artwork = nil
            zoom.reset()
        }
        .sheet(isPresented: $showingFiles) {
            if let package = expandedPackage ?? package {
                PackagePreviewView(item: item, engineURL: model.queue.engineURL,
                                   cleanStaticLayers: model.batch.cleanStaticLayers,
                                   quality: model.batch.quality,
                                   reduceMotion: appearance.reducesMotion(system: reduceMotion),
                                   xrayComparison: { normal, xray in
                                       AnyView(XRayComparisonView(normalURL: normal, xrayURL: xray))
                                   },
                                   existingPreview: package.deferredAssets ? nil : package,
                                   packageInfoCache: model.packageInfoCache,
                                   didExpand: { expandedPackage = $0 })
            }
        }
        .sheet(isPresented: $comparing) {
            if let package, let original = package.referenceURL, let result = package.sceneURL {
                PreviewComparisonSheet(comparison: package.comparison, reference: original, result: result)
            }
        }
        .sheet(item: $pair) { pair in
            XRayComparisonView(normalURL: pair.normal, xrayURL: pair.xray, resolveOriginal: { source in
                guard let package, package.deferredAssets,
                      package.pairs.contains(where: { $0.id == pair.id }) else { return source }
                if let expandedPackage { return try package.originalFile(for: source, in: expandedPackage) }
                let full = try await PackagePreview.open(item: item, engineURL: model.queue.engineURL,
                    cleanStaticLayers: model.batch.cleanStaticLayers, quality: model.batch.quality,
                    packageInfoCache: model.packageInfoCache)
                let original = try package.originalFile(for: source, in: full)
                expandedPackage = full
                return original
            }).frame(idealWidth: 780, idealHeight: 530)
        }
    }

    @ToolbarContentBuilder private var previewToolbar: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            Button { model.closePreview() } label: {
                Label("返回素材库", systemImage: "chevron.backward")
            }
            .labelStyle(.iconOnly)
            .keyboardShortcut(.cancelAction)
            .help("返回素材库（Esc 或空格）")
            .accessibilityIdentifier("preview.back")
        }
        if #available(macOS 26, *) {
            ToolbarItem(placement: .navigation) { previewTitle }
                .sharedBackgroundVisibility(.hidden)
        } else {
            ToolbarItem(placement: .navigation) { previewTitle }
        }
        if #available(macOS 26, *) {
            ToolbarSpacer(.flexible, placement: .automatic)
        }
        ToolbarItemGroup(placement: .automatic) {
            if compact {
                NativeZoomControls(zoom: zoom, compact: true)
            } else {
                NativeZoomButtons(zoom: zoom, sliderWidth: width < 1020 ? 72 : 110)
            }
        }
        if #available(macOS 26, *) {
            ToolbarSpacer(.flexible, placement: .automatic)
        }
        ToolbarItem(placement: .primaryAction) { favoriteButton.labelStyle(.iconOnly) }
        ToolbarItem(placement: .primaryAction) { shareButton.labelStyle(.iconOnly) }
        ToolbarItem(placement: .primaryAction) {
            Button { showingInfo.toggle() } label: {
                Label("壁纸信息与包内文件", systemImage: "info.circle")
            }
            .labelStyle(.iconOnly)
            .help("查看壁纸信息、浏览包内文件与对比图层")
            .accessibilityIdentifier("preview.info")
            .popover(isPresented: $showingInfo, arrowEdge: .bottom) { info }
        }
        if #available(macOS 26, *) {
            ToolbarItem(placement: .primaryAction) { exportButton }
                .sharedBackgroundVisibility(.hidden)
        } else {
            ToolbarItem(placement: .primaryAction) { exportButton }
        }
    }

    private var previewTitle: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(item.title).font(.headline).truncationMode(.middle)
            Text(model.exportFeedback ?? subtitle)
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary).truncationMode(.middle)
        }
        .lineLimit(1)
        .frame(width: compact ? 146 : min(240, width * 0.18), alignment: .leading)
        .help("\(item.title)\n\(subtitle)")
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    private var exportButton: some View {
        NativeExportButton(items: [item]).layoutPriority(10)
    }

    private var favoriteButton: some View {
        Button(favorite ? "取消收藏" : "收藏", systemImage: favorite ? "heart.fill" : "heart") {
            model.toggleFavorite(item)
        }
        .help(favorite ? "取消收藏" : "收藏")
        .accessibilityIdentifier("preview.favorite")
    }

    @ViewBuilder private var shareButton: some View {
        if let package, let scene = currentScene {
            ShareLink(item: SharedScene(url: scene, lease: package), preview: SharePreview(item.title)) {
                Label("分享整图", systemImage: "square.and.arrow.up")
            }
            .help("分享原始分辨率的整图")
            .accessibilityIdentifier("preview.share")
        } else {
            Button("分享整图", systemImage: "square.and.arrow.up") {}.disabled(true)
                .help("生成整图后即可分享")
        }
    }

    private var info: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(item.title).font(.headline).lineLimit(2).truncationMode(.middle).textSelection(.enabled)
            Text("\(item.typeLabel) · \(item.sizeText)").foregroundStyle(.secondary)
            if zoom.pixels != nil { Text(subtitle).monospacedDigit() }
            if let package = expandedPackage ?? package {
                Divider()
                tools(package)
                if package.deferredAssets {
                    Text("打开包内文件时加载全部素材。")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("\(package.images.count) 张图片 · \(package.originals.count) 个原始文件")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Divider()
                ViewThatFits(in: .vertical) {
                    details(package).fixedSize(horizontal: false, vertical: true)
                    ScrollView { details(package) }
                }
                .frame(maxHeight: 170)
            } else {
                Text(failure ?? stage).foregroundStyle(.secondary)
            }
        }
        .labelStyle(.titleAndIcon)
        .buttonStyle(.bordered)
        .padding(18)
        .frame(width: 316, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func details(_ package: PackagePreview) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(package.sceneSummary)
            if package.referenceURL != nil, currentScene != nil {
                Text(package.comparison.summary)
            }
            if zoom.pixels?.animated == true { Text("大图显示首帧，可在包内文件中播放动画。") }
            if zoom.pixels?.reduced == true { Text("图片过大，当前仅显示缩略图。导出和分享仍使用原文件。") }
            ForEach(Array(package.warnings.enumerated()), id: \.offset) { _, warning in
                Label(warning, systemImage: "exclamationmark.triangle")
            }
        }
        .font(.callout).foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .textSelection(.enabled)
    }

    private var filesButton: some View {
        Button("浏览包内文件…", systemImage: "square.stack.3d.up") {
            showingInfo = false
            showingFiles = true
        }
        .accessibilityIdentifier("preview.files")
    }

    @ViewBuilder private func tools(_ package: PackagePreview) -> some View {
        filesButton
        if package.referenceURL != nil, currentScene != nil {
            Button("与自带预览对比…", systemImage: "rectangle.split.2x1") {
                showingInfo = false
                comparing = true
            }
        }
        if !package.pairs.isEmpty {
            Menu("对比 X-Ray 图层", systemImage: "square.split.2x1") {
                ForEach(package.pairs) { candidate in
                    Button("\(candidate.name) · \(candidate.xray.lastPathComponent)") {
                        showingInfo = false
                        pair = candidate
                    }
                }
            }.fixedSize()
        }
    }

    private func retry() {
        expandedPackage = nil
        package = nil
        zoom.reset()
        failure = nil
        stage = "正在打开壁纸包…"
        attempt = UUID()
    }

    @MainActor private func open() async {
        let current = attempt
        do {
            let result = try await PackagePreview.open(item: item, engineURL: model.queue.engineURL,
                                                       cleanStaticLayers: model.batch.cleanStaticLayers,
                                                       quality: model.batch.quality,
                                                       purpose: .display,
                                                       packageInfoCache: model.packageInfoCache) { message in
                Task { @MainActor in
                    if attempt == current && package == nil && failure == nil && stage != message { stage = message }
                }
            }
            try Task.checkCancellation()
            guard attempt == current else { return }
            package = result
            stage = "正在读取图片…"
            if let scene = result.sceneURL {
                await zoom.load(scene, in: scene.deletingLastPathComponent())
                try Task.checkCancellation()
                guard current == attempt else { return }
                if zoom.pixels != nil { return }
            }
            if let file = result.referenceURL ?? result.images.first?.image?.url {
                await zoom.load(file, in: file.deletingLastPathComponent())
                try Task.checkCancellation()
                guard current == attempt else { return }
                if zoom.pixels != nil {
                    failure = result.referenceURL == nil ? "整图不可用，当前显示包内素材。" : "整图不可用，当前显示自带预览。"
                } else {
                    failure = "整图与预览图均不可用，仍可浏览包内文件。"
                }
            } else {
                failure = "此壁纸没有可预览的图像，仍可浏览和保存包内文件。"
            }
        } catch {
            guard !Task.isCancelled, current == attempt else { return }
            let reference = await Task.detached { [item] in PreviewComparison.reference(for: item) }.value
            guard !Task.isCancelled, current == attempt else { return }
            if let reference { await zoom.load(reference, in: item.folderURL) }
            guard !Task.isCancelled, current == attempt else { return }
            failure = zoom.pixels == nil ? error.localizedDescription : "只显示自带预览。\(error.localizedDescription)"
        }
    }
}

/// Share the original still through the system service, without exposing the package
/// or allowing the recipient to edit our leased file.
private struct SharedScene: Transferable {
    let url: URL
    let lease: PackagePreview

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .image) { scene in
            SentTransferredFile(scene.url, allowAccessingOriginalFile: false)
        }
    }
}
