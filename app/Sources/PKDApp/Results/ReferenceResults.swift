import AppKit
import Combine
import ImageIO
import PKDKit
import UniformTypeIdentifiers

struct ReferenceResultsSnapshot: Equatable, Encodable {
    struct Item: Equatable, Encodable {
        let name: String
        let role: String
        let detail: String
        let isScenePreview: Bool
    }

    struct ImagePreview: Equatable, Encodable, Sendable {
        let source: String
        let width: Int
        let height: Int
    }

    let title: String
    var items: [Item] = []
    var selectedIndex: Int?
    var preview: ImagePreview?
    var loading = true
    var decoding = false
    var error: String?
}

/// The web gallery selects a scanned index. Output paths and image decoding stay with Swift.
@MainActor
final class ReferenceResults: ObservableObject {
    @Published private(set) var snapshot: ReferenceResultsSnapshot
    private let root: URL
    private var images: [ExportedImage] = []
    private let cache = NSCache<NSString, CachedPreview>()
    private var scanTask: Task<Void, Never>?
    private var decodeTask: Task<Void, Never>?

    init(request: ExportGalleryRequest) {
        snapshot = ReferenceResultsSnapshot(title: request.title)
        root = request.directory.standardizedFileURL.resolvingSymlinksInPath()
        cache.totalCostLimit = 24 * 1024 * 1024
        cache.countLimit = 8

        scanTask = Task.detached(priority: .userInitiated) { [weak self, root] in
            do {
                let items = try ExportedImage.scan(directory: root)
                guard !Task.isCancelled else { return }
                await self?.loaded(items)
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                await self?.loadFailed()
            }
        }
    }

    deinit {
        scanTask?.cancel()
        decodeTask?.cancel()
    }

    func handle(action: String, payload: [String: Any], presenter: NSWindow? = nil) -> Bool {
        switch action {
        case "gallerySelect":
            if let index = payload["index"] as? Int { select(index) }
        case "galleryPrevious":
            if let index = snapshot.selectedIndex { select(index - 1) }
        case "galleryNext":
            if let index = snapshot.selectedIndex { select(index + 1) }
        case "galleryPixels":
            guard let presenter, let index = snapshot.selectedIndex, images.indices.contains(index),
                  payload["index"] as? Int == index else { return true }
            GalleryPixelView.present(file: images[index].url, directory: root, in: presenter)
        case "galleryReveal":
            let selected = snapshot.selectedIndex.flatMap { images.indices.contains($0) ? images[$0].url : nil }
            NSWorkspace.shared.activateFileViewerSelecting([selected.flatMap(validatedURL) ?? root])
        default:
            return false
        }
        return true
    }

    private func loaded(_ items: [ExportedImage]) {
        images = items
        snapshot.items = items.map { item in
            ReferenceResultsSnapshot.Item(name: item.url.lastPathComponent, role: item.role,
                                          detail: item.detail, isScenePreview: item.isScenePreview)
        }
        snapshot.loading = false
        if !items.isEmpty { select(items.startIndex) }
    }

    private func loadFailed() {
        snapshot.error = "无法打开导出图片，请检查保存文件夹。"
        snapshot.loading = false
    }

    private func validatedURL(_ source: URL) -> URL? {
        let url = source.standardizedFileURL.resolvingSymlinksInPath()
        let prefix = root.path == "/" ? "/" : root.path + "/"
        guard url.isFileURL, url.path.hasPrefix(prefix), url != root else { return nil }
        return url
    }

    private func select(_ index: Int) {
        guard images.indices.contains(index), snapshot.selectedIndex != index else { return }
        decodeTask?.cancel()
        snapshot.selectedIndex = index
        snapshot.preview = nil
        snapshot.decoding = false
        guard let url = validatedURL(images[index].url),
              let metadata = try? url.resourceValues(forKeys: [.isRegularFileKey, .contentModificationDateKey, .fileSizeKey]),
              metadata.isRegularFile == true else { return }
        let stamp = metadata.contentModificationDate?.timeIntervalSince1970 ?? 0
        let key = "\(url.path)|\(stamp)|\(metadata.fileSize ?? 0)"
        if let cached = cache.object(forKey: key as NSString) {
            snapshot.preview = cached.image
            return
        }
        snapshot.decoding = true
        decodeTask = Task.detached(priority: .userInitiated) { [weak self] in
            let preview = Self.decode(url)
            guard !Task.isCancelled else { return }
            await self?.decoded(preview, at: index, key: key)
        }
    }

    private func decoded(_ preview: ReferenceResultsSnapshot.ImagePreview?, at index: Int, key: String) {
        guard !Task.isCancelled, snapshot.selectedIndex == index else { return }
        if let preview {
            cache.setObject(CachedPreview(preview), forKey: key as NSString, cost: preview.source.utf8.count)
        }
        snapshot.preview = preview
        snapshot.decoding = false
    }

    private nonisolated static func decode(_ url: URL) -> ReferenceResultsSnapshot.ImagePreview? {
        guard let image = ThumbnailLoader.thumbnail(for: url, maxPixel: 2560),
              !Task.isCancelled else { return nil }
        let format: UTType
        switch image.alphaInfo {
        case .first, .last, .premultipliedFirst, .premultipliedLast, .alphaOnly:
            format = .png
        default:
            format = image.bitsPerComponent > 8 ? .png : .jpeg
        }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, format.identifier as CFString, 1, nil),
              let mime = format.preferredMIMEType else { return nil }
        let quality = [kCGImageDestinationLossyCompressionQuality: 0.92] as CFDictionary
        CGImageDestinationAddImage(destination, image, format == .jpeg ? quality : nil)
        guard CGImageDestinationFinalize(destination), !Task.isCancelled else { return nil }
        return .init(source: "data:\(mime);base64," + data.base64EncodedString(),
                     width: image.width, height: image.height)
    }

    private final class CachedPreview {
        let image: ReferenceResultsSnapshot.ImagePreview
        init(_ image: ReferenceResultsSnapshot.ImagePreview) { self.image = image }
    }
}

struct ReferenceInspectorSnapshot: Encodable, Equatable {
    let canShowLogs: Bool
    let tab: String
    let logs: String
    let exportNote: String?
}

@MainActor
enum ReferenceInspector {
    private static var developerLogsEnabled: Bool {
        DevelopmentEnvironment.isDevelopment &&
        UserDefaults.standard.string(forKey: "pkd.debug.inspectorTab") == "logs"
    }

    static func logsAreVisible(model: AppModel) -> Bool {
        developerLogsEnabled && model.isInspectorPresented && model.inspectorTab == .logs
    }

    static func snapshot(model: AppModel) -> ReferenceInspectorSnapshot {
        let showLogs = logsAreVisible(model: model)
        if showLogs { model.logController.append(model.log.drain()) }

        let item = model.focusedItem
        let scene = item.map(model.canExportSceneImages(for:)) ?? false
        let note: String?
        if let item, !item.isExtractable {
            note = "这张壁纸无法导出，可尝试选择其他壁纸。"
        } else if scene,
                  let package = item?.pkgURL, let info = model.infoCache[package.path] {
            let kind = ExportAssessment(info: info).kind
            note = kind == .model || kind == .layered ? "导出的整图是静态图片，画面可能与播放时不同。" : nil
        } else {
            note = nil
        }
        return ReferenceInspectorSnapshot(
            canShowLogs: developerLogsEnabled, tab: showLogs ? "logs" : "detail",
            logs: showLogs ? model.logController.referenceText : "",
            exportNote: note
        )
    }

    static func handle(action: String, payload: [String: Any], model: AppModel) -> Bool {
        switch action {
        case "inspectorLoadItem":
            if let item = model.focusedItem, item.id == payload["id"] as? String {
                model.loadInfo(for: item)
            }
        case "inspectorTab":
            if developerLogsEnabled, let tab = payload["tab"] as? String,
               let selected = AppModel.InspectorTab(rawValue: tab) {
                model.inspectorTab = selected
            }
        case "inspectorClearLogs":
            if developerLogsEnabled { model.logController.clear() }
        case "inspectorCopyLogs":
            if developerLogsEnabled {
                let text = model.logController.referenceText
                guard !text.isEmpty else { return true }
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
            }
        case "inspectorOpenLogs":
            if developerLogsEnabled { model.openDiagnosticLogs() }
        case "inspectorRevealOutput":
            if let item = model.focusedItem { model.openOutput(for: item) }
        default:
            return false
        }
        return true
    }
}
