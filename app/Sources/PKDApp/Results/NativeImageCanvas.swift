import AppKit
import SwiftUI
import PKDKit

// Do not overlap large ImageIO allocations when a user steps through results rapidly.
private actor PreviewPixelReader {
    static let shared = PreviewPixelReader()
    func read(_ url: URL, in directory: URL) throws -> GalleryPixelImage {
        try autoreleasepool { try GalleryPixelImage.read(url, in: directory, allowReducedPreview: true) }
    }
}

/// A zoom setting is either relative to the original or an explicit fit request.
/// In particular, 1:1 always means one physical pixel per unscaled image pixel.
@MainActor
final class NativeImageZoom: ObservableObject {
    private var loadRevision: UInt64 = 0
    @Published private(set) var pixels: GalleryPixelImage?
    @Published private(set) var pixelScale: CGFloat?
    @Published private(set) var error: String?
    @Published private(set) var renderedURL: URL?
    @Published private(set) var viewport: CGSize = .zero
    @Published private(set) var backing: CGFloat = 1

    var dimensions: CGSize {
        guard let pixels else { return .zero }
        let w = pixels.image.width, h = pixels.image.height
        switch pixels.orientation {
        case .left, .leftMirrored, .right, .rightMirrored: return CGSize(width: h, height: w)
        default: return CGSize(width: w, height: h)
        }
    }

    var metadata: String {
        guard let pixels, let renderedURL else { return "" }
        let size = pixels.reduced ? "缩略预览" : "\(Int(dimensions.width)) × \(Int(dimensions.height))"
        let format = renderedURL.pathExtension.uppercased()
        return [size, format, pixels.animated ? "首帧" : ""].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    var fitScale: CGFloat {
        let source = dimensions
        guard source.width > 0, source.height > 0, viewport.width > 0, viewport.height > 0 else { return 1 }
        return backing * min(viewport.width/source.width, viewport.height/source.height)
    }

    var displayedSize: CGSize {
        let ratio = (pixelScale ?? fitScale) / backing
        return CGSize(width: dimensions.width * ratio, height: dimensions.height * ratio)
    }

    var sliderPosition: Double {
        let range = logRange
        return (log2(Double(pixelScale ?? fitScale)) - range.lowerBound) / (range.upperBound - range.lowerBound)
    }

    var description: String {
        if pixelScale == nil { return "适应窗口" }
        if pixelScale == 1, pixels?.reduced == false { return "原图 1:1" }
        return String(format: "%.0f%%", (pixelScale ?? fitScale) * 100)
    }

    private var logRange: ClosedRange<Double> {
        let fit = log2(Double(fitScale))
        return min(fit-1, -1)...max(fit+1, 2)
    }

    func resize(_ size: CGSize, displayScale: CGFloat) {
        let scale = max(1, displayScale)
        guard viewport != size || backing != scale else { return }
        if backing != scale { backing = scale }
        if viewport != size { viewport = size }
        if let pixelScale { setScale(pixelScale) }
    }

    func adjust(_ factor: CGFloat) { setScale((pixelScale ?? fitScale) * factor) }
    func fit() { if pixelScale != nil { pixelScale = nil } }
    func actualSize() { if pixels?.reduced == false, pixelScale != 1 { pixelScale = 1 } }
    func toggleSize() {
        if pixelScale == nil { actualSize() } else { fit() }
    }

    func scrub(_ value: Double) {
        let range = logRange
        setScale(CGFloat(exp2(range.lowerBound + value * (range.upperBound - range.lowerBound))))
    }

    func setScale(_ value: CGFloat) {
        guard value.isFinite, value > 0 else { return }
        let range = logRange
        let bounded = min(max(value, CGFloat(exp2(range.lowerBound))), CGFloat(exp2(range.upperBound)))
        if pixelScale != bounded { pixelScale = bounded }
    }

    func reset() {
        loadRevision &+= 1
        if renderedURL != nil { renderedURL = nil }
        if pixels != nil { pixels = nil }
        if error != nil { error = nil }
        fit()
    }

    func load(_ url: URL, in directory: URL) async {
        guard !Task.isCancelled else { return }
        reset()
        let revision = loadRevision
        renderedURL = url
        do {
            let frame = try await PreviewPixelReader.shared.read(url, in: directory)
            try Task.checkCancellation()
            guard revision == loadRevision else { return }
            pixels = frame
        } catch {
            guard !Task.isCancelled, revision == loadRevision else { return }
            self.error = error.localizedDescription
        }
    }
}

/// A shared native zoom cluster. It moves into a menu instead of competing for space
/// with navigation and export in small windows.
/// Expose each button individually so AppKit doesn't assign the first button's
/// accessibility description to the entire toolbar item.
struct NativeZoomButtons: View {
    @ObservedObject var zoom: NativeImageZoom
    let sliderWidth: CGFloat

    var body: some View {
        Group {
            Button { zoom.adjust(0.8) } label: { Label("缩小", systemImage: "minus.magnifyingglass") }
                .labelStyle(.iconOnly).accessibilityLabel("缩小").help("缩小").accessibilityIdentifier("preview.zoomOut")
            Slider(value: Binding(get: { zoom.sliderPosition }, set: zoom.scrub), in: 0...1)
                .controlSize(.small)
                .frame(width: sliderWidth)
                .accessibilityLabel("图片缩放")
                .accessibilityValue(zoom.description)
                .help(zoom.description)
            Button { zoom.adjust(1.25) } label: { Label("放大", systemImage: "plus.magnifyingglass") }
                .labelStyle(.iconOnly).accessibilityLabel("放大").help("放大").accessibilityIdentifier("preview.zoomIn")
            Button("适应窗口") { zoom.fit() }.accessibilityLabel("适应窗口").help("完整显示图片")
                .accessibilityIdentifier("preview.fit")
            Button("1:1") { zoom.actualSize() }
                .font(.body.monospacedDigit()).accessibilityLabel("原图 1:1")
                .accessibilityIdentifier("preview.actualSize")
                .disabled(zoom.pixels?.reduced == true)
                .help(zoom.pixels?.reduced == true ? "图片过大，无法安全载入原图" : "按屏幕像素显示原始文件")
        }
        .disabled(zoom.pixels == nil)
    }
}

struct NativeZoomControls: View {
    @ObservedObject var zoom: NativeImageZoom
    var compact = false
    var sliderWidth: CGFloat = 110

    var body: some View {
        Group {
            if compact {
                Menu {
                    Button("放大", systemImage: "plus.magnifyingglass") { zoom.adjust(1.25) }
                    Button("缩小", systemImage: "minus.magnifyingglass") { zoom.adjust(0.8) }
                    Divider()
                    Button("适应窗口") { zoom.fit() }
                    Button("原图 1:1") { zoom.actualSize() }.disabled(zoom.pixels?.reduced == true)
                } label: {
                    Label("缩放", systemImage: "magnifyingglass")
                }
                .labelStyle(.iconOnly)
                .help("缩放 · \(zoom.description)")
                .accessibilityIdentifier("preview.zoom")
            } else {
                HStack(spacing: 9) {
                    NativeZoomButtons(zoom: zoom, sliderWidth: sliderWidth)
                }.fixedSize()
            }
        }
        .disabled(zoom.pixels == nil)
    }
}

struct NativeImageCanvas: View {
    @ObservedObject var zoom: NativeImageZoom
    let title: String
    let previous: (() -> Void)?
    let next: (() -> Void)?
    var status: String? = "正在读取图片…"
    // Independent from zoom.pixels: a provisional image must never enable 1:1 or sharing.
    var artwork: CGImage? = nil
    var reduceMotion = false
    @Environment(\.displayScale) private var displayScale
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var pinchBase: CGFloat?
    @FocusState private var focused: Bool

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                Color(nsColor: .windowBackgroundColor)
                if let pixels = zoom.pixels {
                    let size = zoom.displayedSize
                    ScrollView([.horizontal, .vertical]) {
                        Image(decorative: pixels.image, scale: 1, orientation: pixels.displayOrientation)
                            .resizable()
                            .interpolation(zoom.pixelScale == 1 ? .none : .high)
                            .frame(width: size.width, height: size.height)
                            .frame(minWidth: geometry.size.width, minHeight: geometry.size.height)
                            .contentShape(Rectangle())
                            .onTapGesture(count: 2) { zoom.toggleSize() }
                            .onTapGesture { focused = true }
                            .accessibilityElement()
                            .accessibilityLabel(title)
                            .accessibilityValue(zoom.description)
                    }
                    .defaultScrollAnchor(.center)
                    .simultaneousGesture(
                        MagnifyGesture()
                            .onChanged { gesture in
                                let initial = pinchBase ?? zoom.pixelScale ?? zoom.fitScale
                                pinchBase = initial
                                zoom.setScale(initial * gesture.magnification)
                            }
                            .onEnded { _ in pinchBase = nil }
                    )
                    // Present the full image underneath the fading poster without blank frames.
                    .transition(.identity)
                } else if let artwork {
                    Image(decorative: artwork, scale: 1)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .accessibilityElement()
                        .accessibilityLabel("\(title)，自带预览")
                        .accessibilityValue(status ?? "")
                        .accessibilityIdentifier("preview.artwork")
                        .transition(.opacity)
                        .zIndex(1)
                } else if let error = zoom.error {
                    ContentUnavailableView("无法显示原图", systemImage: "photo", description: Text(error))
                } else if let status {
                    ProgressView(status)
                }
                HStack {
                    if let previous { stepButton("上一张", symbol: "chevron.left", key: .leftArrow, action: previous) }
                    Spacer(minLength: 0)
                    if let next { stepButton("下一张", symbol: "chevron.right", key: .rightArrow, action: next) }
                }.padding(.horizontal, 16).zIndex(2)
            }
            .animation(artwork != nil && !reduceMotion ? .easeOut(duration: 0.14) : nil, value: zoom.pixels != nil)
            .onChange(of: geometry.size, initial: true) { _, size in zoom.resize(size, displayScale: displayScale) }
            .onChange(of: displayScale) { _, scale in zoom.resize(geometry.size, displayScale: scale) }
            .onChange(of: zoom.renderedURL, initial: true) { _, _ in
                pinchBase = nil
                focused = true
            }
        }
        .clipped()
        .focusable()
        .focused($focused)
        .onKeyPress(.leftArrow) {
            guard let previous else { return .ignored }
            previous()
            return .handled
        }
        .onKeyPress(.rightArrow) {
            guard let next else { return .ignored }
            next()
            return .handled
        }
        .focusEffectDisabled()
        .accessibilityIdentifier("preview.canvas")
    }

    private func stepButton(_ title: String, symbol: String, key: KeyEquivalent,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 36, height: 36)
                .background(.black.opacity(contrast == .increased ? 0.8 : 0.55), in: Circle())
                .overlay { Circle().strokeBorder(.white.opacity(0.8), lineWidth: 1) }
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .keyboardShortcut(key, modifiers: [])
        .help(title)
        .accessibilityLabel(title)
        .accessibilityIdentifier(key == .leftArrow ? "preview.previous" : "preview.next")
    }
}
