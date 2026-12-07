import SwiftUI

extension View {
    func pkdCard(padding: CGFloat = PKD.Space.m, radius: CGFloat = PKD.Radius.card) -> some View {
        self
            .padding(padding)
            .background(PKD.Palette.card, in: RoundedRectangle(cornerRadius: radius))
    }

    func pkdGlass<S: Shape>(in shape: S, interactive: Bool = false, clear: Bool = false) -> some View {
        modifier(PKDGlassSurface(shape: shape, interactive: interactive, clear: clear))
    }

    func pkdWorkspacePanel() -> some View {
        pkdGlass(in: RoundedRectangle(cornerRadius: PKD.Radius.panel))
    }

    func pkdPillButton(prominent: Bool = false) -> some View {
        buttonStyle(PKDPillStyle(prominent: prominent))
    }
}

private struct PKDGlassSurface<S: Shape>: ViewModifier {
    @EnvironmentObject private var appearance: AppearanceSettings
    @EnvironmentObject private var accessibility: AccessibilitySettings
    @Environment(\.colorScheme) private var colorScheme
    let shape: S
    let interactive: Bool
    let clear: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        let outline = shape.stroke(PKD.Palette.hairline, lineWidth: 1).allowsHitTesting(false)
        if accessibility.reduceTransparency || accessibility.increaseContrast || appearance.effectiveGlassMode == .off {
            content
                .background(PKD.Palette.card, in: shape)
                .overlay(outline)
        } else if appearance.effectiveGlassMode == .native, #available(macOS 26.0, *) {
            let respondsToPointer = interactive && !appearance.reducesMotion(system: accessibility.reduceMotion)
            if clear {
                content
                    .background {
                        Color.clear
                            .glassEffect(.clear.interactive(respondsToPointer), in: shape)
                            .opacity(colorScheme == .light ? 0.92 : 0.40)
                    }
                    .overlay(clearRim)
            } else {
                content
                    .background(PKD.Palette.card.opacity(0.76), in: shape)
                    .glassEffect(.regular.interactive(respondsToPointer), in: shape)
                    .overlay(outline)
            }
        } else if clear {
            content
                .background {
                    shape.fill(.ultraThinMaterial)
                        .opacity(colorScheme == .light ? 0.32 : 0.40)
                        .allowsHitTesting(false)
                }
                .overlay(clearRim)
        } else {
            content
                .background(PKD.Palette.card.opacity(0.76), in: shape)
                .background(.regularMaterial, in: shape)
                .overlay(outline)
        }
    }

    private var clearRim: some View {
        ZStack {
            if colorScheme == .light {
                // 白色反光沿边缘分布，中心由玻璃材质采样背景。
                shape.stroke(
                    LinearGradient(colors: [.white.opacity(0.56), .clear, .white.opacity(0.94)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing),
                    lineWidth: 2.5
                )
            }
            shape.stroke(
                LinearGradient(
                    colors: [PKD.Palette.controlOutline, PKD.Palette.hairline, PKD.Palette.controlOutline.opacity(0.84)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ),
                lineWidth: 1
            )
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct PKDPillStyle: ButtonStyle {
    @EnvironmentObject private var appearance: AppearanceSettings
    @EnvironmentObject private var accessibility: AccessibilitySettings
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.controlSize) private var controlSize
    let prominent: Bool

    @ViewBuilder
    func makeBody(configuration: Configuration) -> some View {
        let dark = colorScheme == .dark
        let compact = controlSize == .small || controlSize == .mini
        let label = configuration.label
            .font((compact ? Font.caption : .callout).weight(prominent ? .semibold : .medium))
            .padding(.horizontal, compact ? PKD.Space.xs : PKD.Control.hPadding)
            .frame(minHeight: compact ? 26 : PKD.Control.height)

        if !accessibility.reduceTransparency,
           !accessibility.increaseContrast,
           appearance.effectiveGlassMode != .off {
            label
                .foregroundStyle(PKD.Palette.ink)
                .background {
                    if prominent {
                        let tintOpacity = dark
                            ? (configuration.isPressed ? 0.23 : 0.13)
                            : (configuration.isPressed ? 0.15 : 0.055)
                        Capsule().fill(appearance.accentColor.opacity(tintOpacity))
                    } else if configuration.isPressed {
                        Capsule().fill(PKD.Palette.controlFill)
                    }
                }
                .pkdGlass(in: Capsule(), interactive: true, clear: true)
                .overlay {
                    if prominent && !dark {
                        Capsule().strokeBorder(appearance.accentColor.opacity(0.68)).allowsHitTesting(false)
                    }
                }
                .contentShape(Capsule())
                .opacity(isEnabled ? 1 : 0.44)
        } else {
            label
                .foregroundStyle(prominent ? (dark ? Color.black : .white) : PKD.Palette.ink)
                .background(prominent ? appearance.accentColor : PKD.Palette.card, in: Capsule())
                .overlay {
                    if !prominent {
                        Capsule().strokeBorder(PKD.Palette.hairline, lineWidth: 1).allowsHitTesting(false)
                    }
                }
                .contentShape(Capsule())
                .opacity(isEnabled ? (configuration.isPressed ? 0.78 : 1) : 0.44)
        }
    }
}
