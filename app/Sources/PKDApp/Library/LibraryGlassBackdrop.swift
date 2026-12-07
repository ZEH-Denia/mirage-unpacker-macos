import SwiftUI

/// 页头右侧的壁纸预览，同时为玻璃控件提供取样坐标。
struct LibraryGlassBackdrop: View {
    static let coordinateSpace = "PKD.LibraryGlassHeader"

    let image: CGImage?

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                LinearGradient(
                    colors: [PKD.Palette.artworkBlue, PKD.Palette.artworkShadow],
                    startPoint: .bottomLeading,
                    endPoint: .topTrailing
                )
                if let image {
                    Self.artwork(image, size: geometry.size)
                }
            }
            .mask {
                LinearGradient(
                    stops: [.init(color: .clear, location: 0.14), .init(color: .white, location: 0.49)],
                    startPoint: .leading,
                    endPoint: .trailing
                )
            }
        }
        .background(PKD.Palette.card)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    static func artwork(_ image: CGImage, size: CGSize) -> some View {
        Image(decorative: image, scale: 1)
            .resizable()
            .scaledToFill()
            .frame(width: size.width, height: size.height)
            .clipped()
            .saturation(0)
            .colorMultiply(PKD.Palette.artworkBlue)
            .overlay(.black.opacity(0.16))
    }
}

/// 从同一张页头壁纸取样，让胶囊内的细节随镜片边缘移动。
struct LibraryGlassLens: View {
    let image: CGImage
    let headerSize: CGSize

    var body: some View {
        GeometryReader { geometry in
            let lens = geometry.frame(in: .named(LibraryGlassBackdrop.coordinateSpace))
            let anchor = UnitPoint(x: lens.midX / headerSize.width, y: lens.midY / headerSize.height)

            LibraryGlassBackdrop.artwork(image, size: headerSize)
                .scaleEffect(x: 1.18, y: 1.37, anchor: anchor)
                .position(x: headerSize.width / 2 - lens.minX, y: headerSize.height / 2 - lens.minY)
                .opacity(0.66)
                .frame(width: geometry.size.width, height: geometry.size.height)
                .clipShape(Capsule())
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
