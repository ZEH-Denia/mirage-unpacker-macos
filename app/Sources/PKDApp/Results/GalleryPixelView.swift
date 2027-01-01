import AppKit
import ImageIO
import SwiftUI
import PKDKit

/// Full-resolution inspection never uses a downsampled image or a WebKit data URI.
struct GalleryPixelImage: Sendable {
    let image: CGImage
    let orientation: CGImagePropertyOrientation
    let animated: Bool
    var reduced = false

    enum Failure: LocalizedError {
        case unavailable, oversized
        var errorDescription: String? {
            switch self {
            case .unavailable: return "原文件已移动、无法访问或无法解码。"
            case .oversized: return "原图过大，无法安全载入。请在 Finder 中打开原文件。"
            }
        }
    }

    static func read(_ file: URL, in directory: URL, allowReducedPreview: Bool = false) throws -> Self {
        try Task.checkCancellation()
        let root = StorageScanner.canonicalPath(directory)
        let path = StorageScanner.canonicalPath(file)
        guard file.isFileURL, directory.isFileURL, !root.isEmpty, root != "/",
              path.hasPrefix(root + "/"),
              let attrs = try? file.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey]),
              attrs.isRegularFile == true, attrs.isSymbolicLink != true,
              let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let metadata = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let width = metadata[kCGImagePropertyPixelWidth] as? Int,
              let height = metadata[kCGImagePropertyPixelHeight] as? Int else { throw Failure.unavailable }
        let depth = metadata[kCGImagePropertyDepth] as? Int ?? 8
        guard (1...16_384).contains(width), (1...16_384).contains(height),
              width * height <= 134_000_000, (1...16).contains(depth),
              width * height * (depth > 8 ? 8 : 4) <= 536_870_912 else {
            // Preserve fit-to-window for oversized exports without pretending a thumbnail is 1:1.
            guard allowReducedPreview, (1...65_536).contains(width), (1...65_536).contains(height),
                  width * height <= 268_435_456, (1...16).contains(depth), !Task.isCancelled,
                  let thumbnail = CGImageSourceCreateThumbnailAtIndex(src, 0, [
                      kCGImageSourceCreateThumbnailFromImageAlways: true,
                      kCGImageSourceThumbnailMaxPixelSize: 2560,
                      kCGImageSourceCreateThumbnailWithTransform: true,
                      kCGImageSourceShouldCacheImmediately: true
                  ] as CFDictionary) else { throw Failure.oversized }
            return Self(image: thumbnail, orientation: .up, animated: CGImageSourceGetCount(src) > 1, reduced: true)
        }
        try Task.checkCancellation()
        guard let image = CGImageSourceCreateImageAtIndex(src, 0,
                [kCGImageSourceShouldCacheImmediately: true] as CFDictionary),
              image.width == width, image.height == height else { throw Failure.unavailable }
        try Task.checkCancellation()
        let orientation = CGImagePropertyOrientation(rawValue: metadata[kCGImagePropertyOrientation] as? UInt32 ?? 1) ?? .up
        return Self(image: image, orientation: orientation, animated: CGImageSourceGetCount(src) > 1)
    }

    var displayOrientation: Image.Orientation {
        switch orientation {
        case .up: return .up
        case .upMirrored: return .upMirrored
        case .down: return .down
        case .downMirrored: return .downMirrored
        case .left: return .left
        case .leftMirrored: return .leftMirrored
        case .right: return .right
        case .rightMirrored: return .rightMirrored
        @unknown default: return .up
        }
    }
}

struct GalleryPixelView: View {
    let file: URL
    let directory: URL
    let close: () -> Void
    @Environment(\.displayScale) private var displayScale
    @State private var content: GalleryPixelImage?
    @State private var failure: String?

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Text("原图 1:1").font(.headline)
                Text(file.lastPathComponent).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                Spacer()
                Button("返回预览", action: close).keyboardShortcut(.cancelAction)
            }
            Group {
                if let content {
                    // Points must follow the current display even after moving between 1× and 2× screens.
                    ScrollView([.horizontal, .vertical]) {
                        Image(decorative: content.image, scale: max(displayScale, 1), orientation: content.displayOrientation)
                            .interpolation(.none)
                            .fixedSize()
                            .accessibilityLabel(file.lastPathComponent)
                    }
                    .defaultScrollAnchor(.center)
                    .id(displayScale)
                } else if let failure {
                    ContentUnavailableView("无法查看原图", systemImage: "photo", description: Text(failure))
                } else {
                    ProgressView("正在读取原图…")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))
            if let content {
                HStack {
                    Text("\(content.image.width) × \(content.image.height) 像素").monospacedDigit()
                    if content.animated { Text("动画首帧") }
                    Spacer()
                    Text("一个图像像素对应一个屏幕像素")
                }.font(.callout).foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .frame(minWidth: 540, minHeight: 340)
        .task(id: file) {
            let worker = Task.detached(priority: .userInitiated) { [file, directory] in
                try GalleryPixelImage.read(file, in: directory)
            }
            do {
                let result = try await withTaskCancellationHandler(operation: { try await worker.value },
                                                                   onCancel: { worker.cancel() })
                try Task.checkCancellation()
                content = result
            } catch {
                if !Task.isCancelled { failure = error.localizedDescription }
            }
        }
    }

    /// Keep access to the original file in Swift. The page only selects a scanned index.
    @MainActor static func present(file: URL, directory: URL, in parent: NSWindow) {
        guard parent.attachedSheet == nil else { return }
        let sheet = NSWindow(contentRect: .zero, styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        sheet.isReleasedWhenClosed = false
        sheet.title = "原图 1:1"
        sheet.contentView = NSHostingView(rootView: Self(file: file, directory: directory) { [weak sheet, weak parent] in
            guard let sheet else { return }
            parent?.endSheet(sheet)
        })
        let area = parent.contentLayoutRect.size
        sheet.setContentSize(NSSize(width: max(540, area.width - 24), height: max(340, area.height - 56)))
        parent.beginSheet(sheet) { [weak sheet] _ in sheet?.contentView = nil }
    }
}
