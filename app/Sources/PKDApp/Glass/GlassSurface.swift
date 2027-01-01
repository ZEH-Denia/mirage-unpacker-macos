import SwiftUI

extension View {
    func pkdCard(padding: CGFloat = PKD.Space.m, radius: CGFloat = PKD.Radius.card) -> some View {
        self.padding(padding)
            .background(PKD.Palette.card, in: RoundedRectangle(cornerRadius: radius))
    }

    func pkdWorkspacePanel() -> some View {
        modifier(WorkspacePanel())
    }

    func pkdPillButton() -> some View {
        modifier(ActionButtonStyle())
    }
}

private struct WorkspacePanel: ViewModifier {
    @EnvironmentObject private var appearance: AppearanceSettings
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: PKD.Radius.panel)
        if reduceTransparency || contrast == .increased || !appearance.glassEnabled {
            content.background(PKD.Palette.canvas, in: shape)
                .overlay { shape.stroke(PKD.Palette.hairline).allowsHitTesting(false) }
        } else {
            content.background(.regularMaterial, in: shape)
        }
    }
}

private struct ActionButtonStyle: ViewModifier {
    @EnvironmentObject private var appearance: AppearanceSettings
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        if #available(macOS 26, *), appearance.effectiveGlassMode == .native,
           !reduceTransparency, contrast != .increased {
            content.buttonStyle(.glass)
        } else {
            content.buttonStyle(.bordered)
        }
    }
}
