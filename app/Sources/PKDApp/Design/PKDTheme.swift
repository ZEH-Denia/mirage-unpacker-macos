import SwiftUI
import AppKit

/// 全局视觉令牌：所有尺寸、间距、颜色、字体的唯一来源。
///
/// 字体映射（重构前 → 现在），作为 review 依据：
/// | 旧写法                          | 位置                  | 现在                          |
/// |---------------------------------|-----------------------|-------------------------------|
/// | `.system(size: 12)`             | TabBar.swift:54       | 已删除（改用系统 Picker）      |
/// | `.system(size: 9, .bold)`       | TabBar.swift:59       | 已删除（低于 HIG 10pt 下限）   |
/// | `.caption2` ×26                 | 列表/队列/存储        | 正文 `.subheadline`，次要 `.caption` |
/// | `.title3.weight(.semibold)`     | 详情页标题            | `.largeTitle.bold()`          |
/// | `.callout.weight(.medium)` 行标题 | 队列行              | `.body` + medium 字重         |
/// | 等宽 11pt                       | 日志                  | 保留（11pt ≥ 10pt，合理例外）  |
enum PKD {
    enum Radius {
        static let panel: CGFloat = 18
        static let card: CGFloat = 14
    }

    enum Control {
        static let height: CGFloat = 34
        static let hPadding: CGFloat = 14
        static let fieldHeight: CGFloat = 36
    }

    /// 4pt 基准的间距阶梯。
    enum Space {
        static let xxs: CGFloat = 4
        static let xs: CGFloat = 8
        static let s: CGFloat = 12
        static let m: CGFloat = 16
        static let l: CGFloat = 24
        static let xl: CGFloat = 32
    }

    enum Layout {
        static let pageInset: CGFloat = 24
        static let libraryInset: CGFloat = 16
    }

    enum Size {
        static let thumb: CGFloat = 40
        /// 网格卡片最小 / 最大宽度（配合 LazyVGrid 的 adaptive 列）
        static let gridMin: CGFloat = 185
        static let gridMax: CGFloat = 260
        /// 页头里搜索框的最大宽度
        static let searchWidth: CGFloat = 220
        static let heroWide: CGFloat = 300
        static let heroMedium: CGFloat = 240
        static let heroNarrow: CGFloat = 180
        static let sidebarMin: CGFloat = 200
        static let sidebarIdeal: CGFloat = 224
        static let sidebarMax: CGFloat = 260
        static let contentMin: CGFloat = 520
        static let inspectorMin: CGFloat = 260
        static let inspectorIdeal: CGFloat = 288
        static let inspectorMax: CGFloat = 560
        static let windowMinWidth: CGFloat = 640
        static let windowMinHeight: CGFloat = 520
    }

    /// 窗口宽度断点。全部由列最小宽推导：240 + 520 + 260 = 1020。
    ///
    /// 折叠阈值用 `<=` 而不是 `<`：`.windowResizability(.contentMinSize)` 下三列全开时
    /// 窗口下限就是 1020，用 `<=` 才能在拖到边界时触发折叠、把下限降到 760。
    /// 恢复阈值比折叠阈值高 40pt，避免在边界来回抖动。
    enum Breakpoint {
        static let tabIcons: CGFloat = 1100
        static let tabMenu: CGFloat = 900
        static let inspectorCollapse: CGFloat = 1020
        static let inspectorRestore: CGFloat = 1060
        static let sidebarCollapse: CGFloat = 780
        static let sidebarRestore: CGFloat = 820
    }

    /// 黑白承担文本与底色，蓝色区分层级、操作和选中状态。
    enum Palette {
        static let canvas = adaptive(light: 0xFFFFFF, dark: 0x000000)
        static let card = adaptive(light: 0xFFFFFF, dark: 0x091831)
        static let ink = adaptive(light: 0x000000, dark: 0xFFFFFF)
        static let secondary = adaptive(light: 0x19365F, dark: 0xDCEBFF)
        static let tertiary = adaptive(light: 0x244878, dark: 0xB5D0F8)
        static let hairline = adaptive(light: 0xB4CEF3, dark: 0x345988)
        static let controlOutline = adaptive(light: 0x688FCA, dark: 0x7DA8E8)
        static let accent = adaptive(light: 0x0054B8, dark: 0x80B7FF)
        static let vividBlue = adaptive(light: 0x064DC8, dark: 0xA0C9FF)
        static let controlFill = accent.opacity(0.10)

        static let windowTop = adaptive(light: 0xE8F2FF, dark: 0x081329)
        static let windowBottom = adaptive(light: 0xFFFFFF, dark: 0x000000)
        static let artworkBlue = Color(nsColor: rgb(0x2A62B2))
        static let artworkShadow = Color(nsColor: rgb(0x051A3C))

        private static func adaptive(light: UInt32, dark: UInt32) -> Color {
            Color(nsColor: NSColor(name: nil) { appearance in
                let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                return rgb(isDark ? dark : light)
            })
        }

        private static func rgb(_ value: UInt32) -> NSColor {
            NSColor(
                srgbRed: CGFloat((value >> 16) & 0xFF) / 255,
                green: CGFloat((value >> 8) & 0xFF) / 255,
                blue: CGFloat(value & 0xFF) / 255,
                alpha: 1
            )
        }
    }
}

struct PKDCanvas: View {
    @EnvironmentObject private var appearance: AppearanceSettings
    @EnvironmentObject private var accessibility: AccessibilitySettings

    var body: some View {
        if accessibility.reduceTransparency || accessibility.increaseContrast || appearance.effectiveGlassMode == .off {
            PKD.Palette.canvas
        } else {
            LinearGradient(
                colors: [PKD.Palette.windowTop, PKD.Palette.windowBottom],
                startPoint: .top,
                endPoint: .bottom
            )
        }
    }
}
