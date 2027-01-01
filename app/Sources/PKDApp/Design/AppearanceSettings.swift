import SwiftUI
import AppKit
import Combine

/// 外观偏好：只保留有实际意义的个性化项，不再暴露色相/高光/流速这类皮肤参数。
final class AppearanceSettings: ObservableObject {
    // MARK: - 选项

    enum Theme: String, CaseIterable, Identifiable {
        case system, light, dark
        var id: String { rawValue }
        var label: String {
            switch self {
            case .system: return "跟随系统"
            case .light: return "浅色"
            case .dark: return "深色"
            }
        }
    }

    enum Accent: String, CaseIterable, Identifiable {
        case system, blue
        var id: String { rawValue }

        var label: String {
            switch self {
            case .system: return "跟随系统"
            case .blue: return "亮蓝"
            }
        }

        var color: Color {
            switch self {
            case .system: return Color(nsColor: .controlAccentColor)
            case .blue: return .blue
            }
        }
    }

    enum GlassMode: String, CaseIterable, Identifiable {
        case native, standard, off
        var id: String { rawValue }
        var label: String {
            switch self {
            case .native: return "系统原生"
            case .standard: return "标准材质"
            case .off: return "关闭"
            }
        }
    }

    enum LibraryPresentation: String, CaseIterable, Identifiable {
        case grid, list
        var id: String { rawValue }
        var label: String { self == .grid ? "网格" : "列表" }
    }

    enum Density: String, CaseIterable, Identifiable {
        case compact, standard
        var id: String { rawValue }
        var label: String {
            switch self {
            case .compact: return "紧凑"
            case .standard: return "标准"
            }
        }
    }

    enum FontScale: String, CaseIterable, Identifiable {
        case small, standard, large
        var id: String { rawValue }
        var label: String {
            switch self {
            case .small: return "小"
            case .standard: return "标准"
            case .large: return "大"
            }
        }
    }

    enum MotionMode: String, CaseIterable, Identifiable {
        case system, reduced, off
        var id: String { rawValue }
        var label: String {
            switch self {
            case .system: return "跟随系统"
            case .reduced: return "减弱"
            case .off: return "关闭"
            }
        }
    }

    // MARK: - 持久化

    private enum Keys {
        static let theme = "pkd.appearance.theme"
        static let accent = "pkd.appearance.accent"
        static let glass = "pkd.appearance.glass"
        static let density = "pkd.appearance.density"
        static let thumbnailSize = "pkd.appearance.thumbnailSize"
        static let font = "pkd.appearance.font"
        static let motion = "pkd.appearance.motion"
        static let thumbnails = "pkd.appearance.thumbnails"
    }

    private let defaults: UserDefaults

    @Published var theme: Theme {
        didSet { defaults.set(theme.rawValue, forKey: Keys.theme); applyTheme() }
    }

    @Published var accent: Accent {
        didSet { defaults.set(accent.rawValue, forKey: Keys.accent) }
    }

    @Published var glassMode: GlassMode {
        didSet { defaults.set(glassMode.rawValue, forKey: Keys.glass) }
    }

    static let thumbnailRange: ClosedRange<CGFloat> = 140...380
    @Published private var thumbnailWidth: CGFloat
    var thumbnailSize: CGFloat {
        get { thumbnailWidth }
        set {
            guard newValue.isFinite else { return }
            let width = Self.clampedThumbnailSize(newValue)
            guard width != thumbnailWidth else { return }
            thumbnailWidth = width
            defaults.set(Double(width), forKey: Keys.thumbnailSize)
            defaults.set(density.rawValue, forKey: Keys.density)
        }
    }

    // Older versions only stored a two-value grid density.
    var density: Density {
        get { thumbnailWidth < 210 ? .compact : .standard }
        set { thumbnailSize = Self.thumbnailSize(for: newValue) }
    }

    private static func thumbnailSize(for density: Density) -> CGFloat {
        density == .compact ? 160 : 254
    }

    private static func clampedThumbnailSize(_ width: CGFloat) -> CGFloat {
        min(thumbnailRange.upperBound, max(thumbnailRange.lowerBound, width))
    }


    @Published var fontScale: FontScale {
        didSet { defaults.set(fontScale.rawValue, forKey: Keys.font) }
    }

    @Published var motionMode: MotionMode {
        didSet { defaults.set(motionMode.rawValue, forKey: Keys.motion) }
    }

    @Published var showThumbnails: Bool {
        didSet { defaults.set(showThumbnails, forKey: Keys.thumbnails) }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults

        theme = Theme(rawValue: defaults.string(forKey: Keys.theme) ?? "") ?? .system
        accent = Accent(rawValue: defaults.string(forKey: Keys.accent) ?? "") ?? .system
        glassMode = GlassMode(rawValue: defaults.string(forKey: Keys.glass) ?? "") ?? .native
        let density = Density(rawValue: defaults.string(forKey: Keys.density) ?? "") ?? .standard
        let width = CGFloat(defaults.double(forKey: Keys.thumbnailSize))
        thumbnailWidth = width.isFinite && width > 0 ? Self.clampedThumbnailSize(width) : Self.thumbnailSize(for: density)
        fontScale = FontScale(rawValue: defaults.string(forKey: Keys.font) ?? "") ?? .standard
        motionMode = MotionMode(rawValue: defaults.string(forKey: Keys.motion) ?? "") ?? .system
        showThumbnails = defaults.object(forKey: Keys.thumbnails) as? Bool ?? true
    }

    // MARK: - 派生值

    static var nativeGlassSupported: Bool {
        if #available(macOS 26.0, *) { return true }
        return false
    }

    /// 实际使用的玻璃模式（系统不支持时自动降级为标准材质）
    var effectiveGlassMode: GlassMode {
        glassMode == .native && !Self.nativeGlassSupported ? .standard : glassMode
    }

    /// Keep old raw preferences readable, including standard glass on older systems.
    var glassEnabled: Bool {
        get { glassMode != .off }
        set { glassMode = newValue ? .native : .off }
    }

    var libraryPresentation: LibraryPresentation {
        get { showThumbnails ? .grid : .list }
        set { showThumbnails = newValue == .grid }
    }

    var reduceMotion: Bool {
        get { motionMode != .system }
        set { motionMode = newValue ? .reduced : .system }
    }

    var accentColor: Color { accent.color }

    var nsAppearance: NSAppearance? {
        switch theme {
        case .system: return nil
        case .light: return NSAppearance(named: .aqua)
        case .dark: return NSAppearance(named: .darkAqua)
        }
    }

    /// 列表行垂直内边距
    var rowPadding: CGFloat {
        switch density {
        case .compact: return 2
        case .standard: return 6
        }
    }

    /// 网格卡片最小宽度：密度直接决定一屏能放几列
    var gridMin: CGFloat { thumbnailSize }

    var gridMax: CGFloat {
        gridMin + 80
    }

    /// 网格间距
    var gridSpacing: CGFloat {
        switch density {
        case .compact: return 10
        case .standard: return 16
        }
    }

    /// 卡片标题字号：跟随「字号」设置
    var cardTitleFont: Font {
        switch fontScale {
        case .small: return .footnote
        case .standard: return .callout
        case .large: return .body
        }
    }

    /// 卡片内边距
    var cardPadding: CGFloat {
        switch density {
        case .compact: return 12
        case .standard: return 16
        }
    }

    var pageTitleFont: Font {
        switch fontScale {
        case .small: return .body
        case .standard: return .title3
        case .large: return .title2
        }
    }

    /// 正文
    var bodyFont: Font {
        switch fontScale {
        case .small: return .callout
        case .standard: return .body
        case .large: return .title3
        }
    }

    /// 次要信息
    var secondaryFont: Font {
        switch fontScale {
        case .small: return .caption
        case .standard: return .subheadline
        case .large: return .body
        }
    }

    /// 动效是否应当减弱
    func reducesMotion(system: Bool) -> Bool {
        system || reduceMotion
    }

    func applyTheme() {
        NSApp?.appearance = nsAppearance
    }

    var hasCustomStyle: Bool {
        theme != .system || accent != .system || glassMode != .native || motionMode != .system
    }

    func useSystemStyle() {
        theme = .system
        accent = .system
        glassMode = .native
        motionMode = .system
    }

    func reset() {
        useSystemStyle()
        density = .standard
        fontScale = .standard
        showThumbnails = true
    }

    static func purgeLegacyKeys(defaults: UserDefaults = .standard) {
        let legacy = [
            "pkd.glass.enabled", "pkd.glass.blur", "pkd.glass.tintHue", "pkd.glass.tintStrength",
            "pkd.glass.corner", "pkd.glass.highlight", "pkd.glass.motion", "pkd.glass.speed",
            "pkd.glass.shadow", "pkd.glass.backdrop", "pkd.glass.native", "pkd.glass.tintSaturation",
        ]
        for key in legacy {
            defaults.removeObject(forKey: key)
        }
    }
}
