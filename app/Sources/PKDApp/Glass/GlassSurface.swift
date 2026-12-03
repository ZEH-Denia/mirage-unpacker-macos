import SwiftUI

extension View {
    func pkdCard(padding: CGFloat = PKD.Space.m, radius: CGFloat = PKD.Radius.card) -> some View {
        self
            .padding(padding)
            .background(PKD.Palette.card, in: RoundedRectangle(cornerRadius: radius))
    }

    func pkdGlass<S: Shape>(in shape: S, interactive: Bool = false) -> some View {
        modifier(PKDGlassSurface(shape: shape, interactive: interactive))
    }

    func pkdGlassGroup() -> some View {
        modifier(PKDGlassGroup())
    }

    func pkdPillButton(prominent: Bool = false) -> some View {
        modifier(PKDGlassButton(prominent: prominent))
    }
}

private struct PKDGlassSurface<S: Shape>: ViewModifier {
    @EnvironmentObject private var appearance: AppearanceSettings
    @EnvironmentObject private var accessibility: AccessibilitySettings
    let shape: S
    let interactive: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        let outline = shape.stroke(PKD.Palette.hairline, lineWidth: 1).allowsHitTesting(false)
        if accessibility.reduceTransparency || appearance.effectiveGlassMode == .off {
            content
                .background(PKD.Palette.card, in: shape)
                .overlay(outline)
        } else if appearance.effectiveGlassMode == .native, #available(macOS 26.0, *) {
            let respondsToPointer = interactive && !appearance.reducesMotion(system: accessibility.reduceMotion)
            content.glassEffect(.regular.interactive(respondsToPointer), in: shape)
        } else {
            content
                .background(.regularMaterial, in: shape)
                .overlay(outline)
        }
    }
}

private struct PKDGlassGroup: ViewModifier {
    @EnvironmentObject private var appearance: AppearanceSettings
    @EnvironmentObject private var accessibility: AccessibilitySettings

    @ViewBuilder
    func body(content: Content) -> some View {
        if appearance.effectiveGlassMode == .native,
           !accessibility.reduceTransparency,
           #available(macOS 26.0, *) {
            GlassEffectContainer(spacing: 6) { content }
        } else {
            content
        }
    }
}

private struct PKDGlassButton: ViewModifier {
    @EnvironmentObject private var appearance: AppearanceSettings
    @EnvironmentObject private var accessibility: AccessibilitySettings
    let prominent: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        let button = content.buttonBorderShape(.capsule)
        if appearance.effectiveGlassMode == .native,
           !accessibility.reduceTransparency,
           #available(macOS 26.0, *) {
            if prominent {
                button.buttonStyle(.glassProminent)
            } else {
                button.buttonStyle(.glass)
            }
        } else {
            button.buttonStyle(PKDPillStyle(prominent: prominent))
        }
    }
}

struct PKDPillStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var colorScheme
    let prominent: Bool

    func makeBody(configuration: Configuration) -> some View {
        let dark = colorScheme == .dark
        let ink = Color(red: 0.11, green: 0.15, blue: 0.17)
        let fill = prominent ? (dark ? Color.white : ink) : PKD.Palette.card
        let text = prominent ? (dark ? ink : Color.white) : Color.primary

        configuration.label
            .font(.callout.weight(prominent ? .semibold : .medium))
            .foregroundStyle(text)
            .padding(.horizontal, PKD.Control.hPadding)
            .frame(minHeight: PKD.Control.height)
            .background(fill, in: Capsule())
            .overlay {
                if !prominent {
                    Capsule().strokeBorder(PKD.Palette.hairline, lineWidth: 1).allowsHitTesting(false)
                }
            }
            .contentShape(Capsule())
            .opacity(isEnabled ? (configuration.isPressed ? 0.78 : 1) : 0.44)
    }
}
