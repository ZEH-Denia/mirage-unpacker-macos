import SwiftUI
import AppKit
import PKDKit

// MARK: - 文字/图标自适应标签

/// 空间不足时把按钮文字降级为图标。
///
/// 不能写成 `.labelStyle(cond ? .titleAndIcon : .iconOnly)`——三元两侧类型不同，
/// `labelStyle` 是泛型，编译不过。这里用一个具体类型包住分支。
struct AdaptiveLabelStyle: LabelStyle {
    var showTitle: Bool

    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 6) {
            configuration.icon
            if showTitle {
                configuration.title
            }
        }
    }
}

// MARK: - 窗口配置

/// 让应用画布延伸至 AppKit 标题栏。
struct PKDWindowChrome: NSViewRepresentable {
    var compactToolbar = false
    var hidesTitle = false

    func makeNSView(context: Context) -> Anchor {
        let view = Anchor()
        view.compactToolbar = compactToolbar
        view.hidesTitle = hidesTitle
        return view
    }

    func updateNSView(_ nsView: Anchor, context: Context) {
        guard nsView.compactToolbar != compactToolbar || nsView.hidesTitle != hidesTitle else { return }
        nsView.compactToolbar = compactToolbar
        nsView.hidesTitle = hidesTitle
        nsView.scheduleConfiguration()
    }

    final class Anchor: NSView {
        var compactToolbar = false
        var hidesTitle = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            scheduleConfiguration()
        }

        func scheduleConfiguration() {
            DispatchQueue.main.async { [weak self] in
                self?.configureWindow()
            }
        }

        private func configureWindow() {
            guard let window else { return }
            if !window.styleMask.contains(.fullSizeContentView) {
                window.styleMask.insert(.fullSizeContentView)
            }
            window.titlebarAppearsTransparent = true
            window.titlebarSeparatorStyle = .none
            window.titleVisibility = hidesTitle ? .hidden : .visible
            window.toolbarStyle = compactToolbar ? .unifiedCompact : .automatic
            window.backgroundColor = NSColor(PKD.Palette.windowTop)
        }
    }
}

/// 供较短的选择组使用，使文字在浅色和深色选中状态下都有明确对比度。
struct PKDChoicePicker<Value: Hashable>: View {
    let title: String
    @Binding var selection: Value
    let options: [Value]
    let label: (Value) -> String
    var showsTitle = true

    @Environment(\.colorScheme) private var colorScheme
    @EnvironmentObject private var appearance: AppearanceSettings
    @EnvironmentObject private var accessibility: AccessibilitySettings
    @FocusState private var focusedOption: Value?

    private var usesLightGlass: Bool {
        colorScheme == .light && appearance.effectiveGlassMode != .off
            && !accessibility.reduceTransparency && !accessibility.increaseContrast
    }

    var body: some View {
        Group {
            if showsTitle {
                LabeledContent(title) { choices }
            } else {
                choices
            }
        }
        .accessibilityRepresentation {
            Picker(title, selection: $selection) {
                ForEach(options, id: \.self) { Text(label($0)).tag($0) }
            }
            .pickerStyle(.segmented)
        }
    }

    private var choices: some View {
        HStack(spacing: PKD.Space.xxs) {
            ForEach(options, id: \.self) { option in
                let selected = selection == option
                Button {
                    selection = option
                } label: {
                    Text(label(option))
                        .font(.callout.weight(selected ? .semibold : .medium))
                        .foregroundStyle(selected && !usesLightGlass
                                         ? (colorScheme == .dark ? .black : .white) : PKD.Palette.ink)
                        .padding(.horizontal, PKD.Space.xs)
                        .frame(maxWidth: .infinity, minHeight: 28)
                        .background {
                            if selected {
                                if usesLightGlass {
                                    Capsule()
                                        .fill(appearance.accentColor.opacity(0.08))
                                        .pkdGlass(in: Capsule(), interactive: true, clear: true)
                                        .overlay {
                                            Capsule().strokeBorder(appearance.accentColor.opacity(0.68))
                                        }
                                        .allowsHitTesting(false)
                                } else {
                                    Capsule().fill(appearance.accentColor)
                                }
                            }
                        }
                        .contentShape(Capsule())
                        .overlay {
                            if focusedOption == option {
                                Capsule().strokeBorder(PKD.Palette.ink, lineWidth: 2).allowsHitTesting(false)
                            }
                        }
                }
                .buttonStyle(.plain)
                .focused($focusedOption, equals: option)
                .onKeyPress(.leftArrow) { step(from: option, by: -1) }
                .onKeyPress(.rightArrow) { step(from: option, by: 1) }
            }
        }
        .padding(3)
        .background(PKD.Palette.accent.opacity(usesLightGlass ? 0.025 : 0.10), in: Capsule())
        .overlay { Capsule().strokeBorder(PKD.Palette.hairline).allowsHitTesting(false) }
    }

    private func step(from option: Value, by offset: Int) -> KeyPress.Result {
        guard let index = options.firstIndex(of: option) else { return .ignored }
        let indexAfterStep = index + offset
        guard options.indices.contains(indexAfterStep) else { return .handled }
        let next = options[indexAfterStep]
        selection = next
        focusedOption = next
        return .handled
    }
}

/// 设置窗口内容最小尺寸；若 `pkd.debug.windowWidth` 存在则按该宽度启动（用于截图回归）。
///
/// 直接设 `contentMinSize` 而不是只依赖 `.windowResizability(.contentMinSize)`：
/// NavigationSplitView 会把列最小宽并入下限（240+520+260=1020），
/// 那样窗口永远到不了 780 的折叠阈值。
struct WindowConfigurator: NSViewRepresentable {
    var minSize: NSSize
    var debugWidth: CGFloat?

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        DispatchQueue.main.async { apply(to: view) }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async { apply(to: nsView) }
    }

    private func apply(to view: NSView) {
        guard let window = view.window else { return }
        AppModel.current?.libraryWindow = window
        window.contentMinSize = minSize

        if let debugWidth, abs(window.frame.width - debugWidth) > 1 {
            var frame = window.frame
            frame.size.width = debugWidth
            window.setFrame(frame, display: true)
        }
    }
}

// MARK: - 滚动条外观

/// 兜底：把窗口内所有 `NSScrollView` 统一改成 overlay 滚动条。
///
/// 真正生效的开关在 `PKDApp.init()` 里——把 `AppleShowScrollBars` 设成 `WhenScrolling`
/// 写进本应用的 defaults 域，`NSScroller.preferredScrollerStyle` 才会变成 `.overlay`。
/// 只在这里逐个滚动视图设 `.overlay` 是没用的：SwiftUI 的 `ListCoreScrollView`
/// 每次更新都会把 `scrollerStyle` 重置回系统偏好（实测设完 1 秒内就退回 legacy）。
///
/// 这个类型保留下来做两件事：给小号滚动条设置 `controlSize`，以及在个别
/// 不走系统偏好的滚动视图（例如设置窗口）上再压一次。
struct WindowScrollStyler: NSViewRepresentable {
    final class Coordinator {
        var lastRun = Date.distantPast
        var observer: NSObjectProtocol?

        deinit {
            if let observer {
                NotificationCenter.default.removeObserver(observer)
            }
        }
    }

    func makeCoordinator() -> Coordinator {
        let coordinator = Coordinator()
        // 设置窗口、弹窗是独立 NSWindow，打开时补一次
        coordinator.observer = NotificationCenter.default.addObserver(
            forName: NSWindow.didBecomeKeyNotification,
            object: nil,
            queue: .main
        ) { _ in
            DispatchQueue.main.async {
                WindowScrollStyler.applyToAllWindows()
            }
        }
        return coordinator
    }

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        schedule(view, context.coordinator)
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        schedule(nsView, context.coordinator)
    }

    private func schedule(_ view: NSView, _ coordinator: Coordinator) {
        // 节流：RootView 的 body 会因各种状态变化重算，不必每次都遍历视图树
        guard Date().timeIntervalSince(coordinator.lastRun) > 0.4 else { return }
        coordinator.lastRun = Date()

        DispatchQueue.main.async {
            guard let window = view.window else { return }
            Self.apply(to: window.contentView)
            // 切页签/展开检查器会新建滚动视图，稍后再补一次
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                Self.applyToAllWindows()
            }
        }
    }

    static func applyToAllWindows() {
        for window in NSApp.windows {
            apply(to: window.contentView)
        }
    }

    private static func apply(to view: NSView?) {
        guard let view else { return }

        if let scrollView = view as? NSScrollView {
            if scrollView.scrollerStyle != .overlay {
                scrollView.scrollerStyle = .overlay
            }
            if !scrollView.autohidesScrollers {
                scrollView.autohidesScrollers = true
            }
            scrollView.verticalScroller?.controlSize = .small
        }

        for subview in view.subviews {
            apply(to: subview)
        }
    }
}

// MARK: - 页面标题

/// 队列 / 存储共用的页头。
///
/// 左右内边距必须用 `PKD.Layout.pageInset`，与列表自带的段内边距一致，
/// 否则页头会比下面的段标题、行图标各缩进 8pt，出现参差的左边缘。
struct PageHeader<Accessory: View>: View {
    let title: String
    let subtitle: String
    let titleFont: Font
    let accessory: Accessory

    init(
        title: String,
        subtitle: String,
        titleFont: Font,
        @ViewBuilder accessory: () -> Accessory
    ) {
        self.title = title
        self.subtitle = subtitle
        self.titleFont = titleFont
        self.accessory = accessory()
    }

    var body: some View {
        HStack(alignment: .center, spacing: PKD.Space.s) {
            VStack(alignment: .leading, spacing: PKD.Space.xxs) {
                Text(title)
                    .font(titleFont.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)

                Text(subtitle)
                    .font(.callout)
                    .foregroundStyle(PKD.Palette.secondary)
            }

            Spacer(minLength: PKD.Space.s)

            accessory
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, PKD.Layout.libraryInset)
        .padding(.vertical, PKD.Space.s)
        .pkdWorkspacePanel()
        .padding(.horizontal, PKD.Layout.libraryInset)
        .padding(.top, PKD.Space.xs)
        .padding(.bottom, PKD.Space.s)
    }
}

extension PageHeader where Accessory == EmptyView {
    init(title: String, subtitle: String, titleFont: Font) {
        self.init(title: title, subtitle: subtitle, titleFont: titleFont) { EmptyView() }
    }
}

// MARK: - 引擎告警条

/// 内容区顶部的告警条（原来是贴在窗口顶部的 safeAreaInset）。
struct NoticeBar: View {
    let color: Color
    let icon: String
    let title: String
    let detail: String

    var body: some View {
        HStack(alignment: .top, spacing: PKD.Space.xs) {
            Image(systemName: icon)
                .foregroundStyle(color)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.callout.weight(.semibold))
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(PKD.Palette.secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, PKD.Layout.pageInset)
        .padding(.vertical, PKD.Space.xs)
        .background(PKD.Palette.controlFill)
        .overlay(alignment: .bottom) { Divider() }
    }
}

// MARK: - 侧栏状态行

/// 被动信息，不是控制：纯文字，不加材质、不加发丝线。
struct SidebarStatus: View {
    let text: String
    let detail: String?
    let isBusy: Bool

    var body: some View {
        HStack(spacing: PKD.Space.xxs) {
            if isBusy {
                ProgressView().controlSize(.small)
            }
            Text(text)
                .font(.caption)
                .foregroundStyle(PKD.Palette.secondary)
            Spacer(minLength: 0)
            if let detail {
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(PKD.Palette.tertiary)
            }
        }
        .padding(.horizontal, PKD.Layout.pageInset)
        .padding(.vertical, PKD.Space.xs)
    }
}

// MARK: - 键值行

// MARK: - 状态标签

/// 符号 + 文字，不单独依赖颜色表意（色觉障碍可用）。
struct StatusTag: View {
    let symbol: String?
    let text: String
    let tint: Color

    var body: some View {
        HStack(spacing: 3) {
            if let symbol {
                Image(systemName: symbol)
                    .font(.caption2)
                    .foregroundStyle(tint)
            }
            Text(text)
                .font(.caption)
                .foregroundStyle(PKD.Palette.secondary)
        }
    }
}
