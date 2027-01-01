import Foundation
import CoreGraphics
import ImageIO

/// 可直接按声明顺序绘制的静态图片 pass。没有足够信息确定采样或叠加语义时交回场景回退逻辑。
struct StaticMaterial {
    let textureName: String
    let blend: CGBlendMode
    let mask: Mask?

    enum Failure: LocalizedError {
        case unsupported, ambiguousMask, invalidMask, noAlpha, drawing
        var errorDescription: String? {
            switch self {
            case .unsupported: return "材质依赖未支持的着色器、绘制通道或混合方式。"
            case .ambiguousMask: return "材质的遮罩标记与纹理通道不匹配。"
            case .invalidMask: return "遮罩纹理无法读取或尺寸超出支持范围。"
            case .noAlpha: return "材质指定了透明度遮罩，但纹理没有 Alpha 通道。"
            case .drawing: return "无法为遮罩创建图像缓冲区。"
            }
        }
    }

    static func parse(_ material: [String: Any]) throws -> [StaticMaterial] {
        guard let passes = material["passes"] as? [[String: Any]], (1...16).contains(passes.count) else {
            throw Failure.unsupported
        }
        let multiple = passes.count > 1
        return try passes.map { pass in
            guard let shader = pass["shader"] as? String,
                  ["genericimage", "genericimage2", "genericimage3", "genericimage4"].contains(shader),
                  let textures = pass["textures"] as? [String], (1...2).contains(textures.count),
                  textures.allSatisfy({ !$0.isEmpty && !$0.lowercased().hasPrefix("_rt_") }) else {
                throw Failure.unsupported
            }
            if multiple {
                // 缺少混合声明或引用额外渲染目标/中间结果的多通道不能当作多张普通贴图。
                let known: Set<String> = ["shader", "textures", "blending", "combos"]
                guard pass["blending"] is String, pass.keys.allSatisfy(known.contains) else {
                    throw Failure.unsupported
                }
            }
            guard pass["blending"] == nil || pass["blending"] is String else { throw Failure.unsupported }
            let mode = (pass["blending"] as? String ?? "translucent").lowercased()
            let blend: CGBlendMode
            switch mode {
            case "normal", "translucent": blend = .normal
            case "multiply": blend = .multiply
            case "screen": blend = .screen
            case "add": blend = .plusLighter
            case "overlay": blend = .overlay
            case "darken": blend = .darken
            case "lighten": blend = .lighten
            case "softlight": blend = .softLight
            case "hardlight": blend = .hardLight
            case "difference": blend = .difference
            case "exclusion": blend = .exclusion
            default: throw Failure.unsupported
            }

            var channels = [Mask.Channel]()
            let combos = pass["combos"] as? [String: Any]
            if pass["combos"] != nil && combos == nil && (multiple || textures.count > 1) {
                throw Failure.unsupported
            }
            for (key, value) in combos ?? [:] {
                let flag = key.uppercased()
                guard flag == "MASK" || flag == "ALPHAMASK" else {
                    // 单纹理保持旧行为。明确的逐层合成和遮罩不能依赖未知的已启用通道。
                    if (multiple || textures.count == 2) && enabled(value) != false { throw Failure.unsupported }
                    continue
                }
                guard let active = enabled(value) else { throw Failure.ambiguousMask }
                if active { channels.append(flag == "MASK" ? .luminance : .alpha) }
            }
            guard channels.count == textures.count - 1 else { throw Failure.ambiguousMask }
            let mask = channels.first.map { Mask(textureName: textures[1], channel: $0) }
            return StaticMaterial(textureName: textures[0], blend: blend, mask: mask)
        }
    }

    private static func enabled(_ raw: Any) -> Bool? {
        if let number = raw as? NSNumber {
            if number.doubleValue == 1 { return true }
            if number.doubleValue == 0 { return false }
        }
        if let string = raw as? String {
            switch string.lowercased() {
            case "1", "true": return true
            case "0", "false": return false
            default: break
            }
        }
        return nil
    }

    struct Mask {
        enum Channel { case luminance, alpha }
        let textureName: String
        let channel: Channel

        /// 在颜色纹理的 UV 空间应用，随后二者一同接受模型裁切、变换与骨骼形变。
        /// 正常视图和快速预览均以实际解码尺寸为准，避免按场景尺寸重采样导致错位。
        func apply(to image: CGImage, from url: URL) throws -> CGImage {
            try Task.checkCancellation()
            guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
                  let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let w = properties[kCGImagePropertyPixelWidth] as? Int,
                  let h = properties[kCGImagePropertyPixelHeight] as? Int,
                  (1...8192).contains(w), (1...8192).contains(h),
                  (1...8192).contains(image.width), (1...8192).contains(image.height),
                  let mask = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCache: false] as CFDictionary)
            else { throw Failure.invalidMask }
            let width = image.width, height = image.height
            let bounds = CGRect(x: 0, y: 0, width: width, height: height)
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width * 4, space: space,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { throw Failure.drawing }
            context.clear(bounds)
            context.interpolationQuality = .high
            switch channel {
            case .luminance:
                // 非 image-mask 的 DeviceGray 图像作为 clip：白色保留，黑色隐藏。
                // 先在黑底合成，透明区域的 RGB 不会泄漏为可见覆盖率。
                guard let gray = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                           bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                                           bitmapInfo: CGImageAlphaInfo.none.rawValue)
                else { throw Failure.drawing }
                gray.setFillColor(gray: 0, alpha: 1)
                gray.fill(bounds)
                gray.interpolationQuality = .high
                gray.draw(mask, in: bounds)
                try Task.checkCancellation()
                guard let coverage = gray.makeImage() else { throw Failure.drawing }
                context.clip(to: bounds, mask: coverage)
                context.draw(image, in: bounds)
            case .alpha:
                switch mask.alphaInfo {
                case .none, .noneSkipFirst, .noneSkipLast: throw Failure.noAlpha
                default: break
                }
                context.draw(image, in: bounds)
                try Task.checkCancellation()
                context.setBlendMode(.destinationIn)
                context.draw(mask, in: bounds)
            }
            try Task.checkCancellation()
            guard let result = context.makeImage() else { throw Failure.drawing }
            return result
        }
    }
}
