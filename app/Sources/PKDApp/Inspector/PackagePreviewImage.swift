import AppKit
import PKDKit
import ImageIO
import SwiftUI

private actor PreviewThumbnails {
    static let shared = PreviewThumbnails()

    func thumbnail(_ url: URL) -> CGImage? {
        Task.isCancelled ? nil : ThumbnailLoader.thumbnail(for: url, maxPixel: 124)
    }
}

struct PackagePreviewThumbnail: View {
    let url: URL
    @State private var thumbnail: CGImage?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 5).fill(.quaternary.opacity(0.4))
            if let thumbnail {
                Image(decorative: thumbnail, scale: 1).resizable().scaledToFit()
            } else {
                Image(systemName: "photo").foregroundStyle(.secondary)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 5))
        .task(id: url) {
            thumbnail = nil
            let result = await PreviewThumbnails.shared.thumbnail(url)
            if !Task.isCancelled { thumbnail = result }
        }
        .onDisappear { thumbnail = nil }
    }
}

/// 文件列表只解码首帧。用户正查看的动画逐帧降采样，避免一次性驻留整段 GIF。
private actor PreviewFrames {
    struct Frame {
        let image: CGImage
        let delay: Double
    }
    private let url: URL
    private lazy var source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary)

    init(url: URL) { self.url = url }

    func frame(at index: Int, animated: Bool) -> Frame? {
        autoreleasepool { decode(at: index, animated: animated) }
    }

    private func decode(at index: Int, animated: Bool) -> Frame? {
        guard !Task.isCancelled, let source else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: animated ? 1280 : 2304,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceShouldCache: false
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, index, options as CFDictionary) else { return nil }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
        let gif = properties?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
        let seconds = (gif?[kCGImagePropertyGIFUnclampedDelayTime] as? Double)
            ?? (gif?[kCGImagePropertyGIFDelayTime] as? Double) ?? 0.1
        return Frame(image: image, delay: seconds.isFinite ? max(0.02, min(seconds, 60)) : 0.1)
    }
}

struct PackagePreviewImage: View {
    let url: URL
    let frames: Int
    var reduceMotion = false
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @State private var image: CGImage?
    @State private var frameIndex = 0
    @State private var playing = false
    @State private var obscured = false
    @State private var failed = false

    var body: some View {
        VStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 12).fill(.quaternary.opacity(0.45))
                if let image {
                    Image(decorative: image, scale: 1)
                        .resizable().scaledToFit()
                        .accessibilityLabel(url.lastPathComponent)
                } else if failed {
                    Text("无法读取图片预览").foregroundStyle(.secondary)
                } else {
                    ProgressView()
                }
            }.clipShape(RoundedRectangle(cornerRadius: 12))
            if frames > 1 {
                HStack {
                    Button(playing ? "暂停" : "播放", systemImage: playing ? "pause.fill" : "play.fill") {
                        playing.toggle()
                    }
                    Text("\(frameIndex + 1) / \(frames)").monospacedDigit().foregroundStyle(.secondary)
                    if failed { Text("当前帧无法读取").foregroundStyle(.secondary) }
                }
            }
        }
        .onAppear { playing = frames > 1 && !reduceMotion && !systemReduceMotion }
        .onChange(of: reduceMotion || systemReduceMotion) { _, reduce in if reduce { playing = false } }
        .onDisappear { image = nil }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeOcclusionStateNotification)) { _ in
            obscured = !NSApp.occlusionState.contains(.visible)
        }
        .task(id: obscured ? nil : playing) {
            // Pause a hidden animation without losing the requested play state or
            // decoding the same frame again just to display the paused image.
            guard !obscured else { return }
            let animate = playing && frames > 1
            if !animate && image != nil { return }
            let stream = PreviewFrames(url: url)
            var index = frameIndex
            repeat {
                let clock = ContinuousClock()
                let start = clock.now
                let result = await stream.frame(at: index, animated: frames > 1)
                guard !Task.isCancelled else { return }
                guard let result else { failed = true; return }
                image = result.image
                failed = false
                frameIndex = index
                if !animate { return }
                index = (index + 1) % frames
                do { try await clock.sleep(until: start.advanced(by: .seconds(result.delay))) }
                catch { return }
            } while !Task.isCancelled
        }
    }
}
