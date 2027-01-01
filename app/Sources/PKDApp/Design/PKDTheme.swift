import SwiftUI
import AppKit

/// 主窗口、详情和辅助面板使用的尺寸与语义色。
enum PKD {
    enum Radius {
        static let panel: CGFloat = 18
        static let card: CGFloat = 14
    }

    /// 4pt 基准的间距阶梯。
    enum Space {
        static let xxs: CGFloat = 4
        static let xs: CGFloat = 8
        static let s: CGFloat = 12
        static let m: CGFloat = 16
        static let l: CGFloat = 24
    }

    enum Layout {
        static let pageInset: CGFloat = 24
        static let libraryInset: CGFloat = 16
    }

    enum Size {
        static let sidebarMin: CGFloat = 164
        static let sidebarIdeal: CGFloat = 196
        static let sidebarMax: CGFloat = 280
        static let contentMin: CGFloat = 520
        static let inspectorMin: CGFloat = 260
        static let inspectorIdeal: CGFloat = 288
        static let inspectorMax: CGFloat = 560
        static let windowMinWidth: CGFloat = 640
        static let windowMinHeight: CGFloat = 520
    }

    /// 恢复阈值比折叠阈值高 40pt，避免在边界来回抖动。
    enum Breakpoint {
        static let tabIcons: CGFloat = 1100
        static let tabMenu: CGFloat = 900
        static let inspectorCollapse: CGFloat = 1020
        static let inspectorRestore: CGFloat = 1060
        static let sidebarCollapse: CGFloat = 780
        static let sidebarRestore: CGFloat = 820
    }

    /// 语义颜色跟随系统外观和强调色。
    enum Palette {
        static let canvas = Color(nsColor: .textBackgroundColor)
        static let card = Color(nsColor: .controlBackgroundColor)
        static let ink = Color(nsColor: .labelColor)
        static let secondary = Color(nsColor: .secondaryLabelColor)
        static let tertiary = Color(nsColor: .secondaryLabelColor)
        static let hairline = Color(nsColor: .separatorColor)
        static let accent = Color.accentColor
        static let controlFill = accent.opacity(0.10)
    }
}

struct PKDCanvas: View {
    var body: some View { PKD.Palette.canvas }
}
