import SwiftUI
import AppKit
import PKDKit

/// Short, mutually exclusive filters with system keyboard and accessibility behavior.
struct PKDChoicePicker<Value: Hashable>: View {
    let title: String
    @Binding var selection: Value
    let options: [Value]
    let label: (Value) -> String

    var body: some View {
        Picker(title, selection: $selection) {
            ForEach(options, id: \.self) { value in Text(label(value)).tag(value) }
        }
        .labelsHidden()
        .pickerStyle(.segmented)
    }
}

/// 设置窗口内容最小尺寸；若 `pkd.debug.windowWidth` 存在则按该宽度启动（用于截图回归）。
///
/// 直接设 `contentMinSize` 而不是只依赖 `.windowResizability(.contentMinSize)`：
/// NavigationSplitView 会把各列最小宽并入下限，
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
