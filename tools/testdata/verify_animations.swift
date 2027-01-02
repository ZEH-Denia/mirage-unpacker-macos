import Foundation
import CoreGraphics
import ImageIO

guard (2...3).contains(CommandLine.arguments.count) else { fatalError("Expected extracted materials directory") }
let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
for name in ["encoded.gif", "raw.gif", "atlas.gif"] {
    let url = root.appendingPathComponent(name)
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), CGImageSourceGetCount(source) == 2 else {
        fatalError("Missing two-frame GIF: \(name)")
    }
    if CommandLine.arguments.count == 3 {
        let still = URL(fileURLWithPath: CommandLine.arguments[2]).appendingPathComponent(name)
        guard let fast = CGImageSourceCreateWithURL(still as CFURL, nil), CGImageSourceGetCount(fast) == 1,
              let first = CGImageSourceCreateImageAtIndex(source, 0, nil),
              let decoded = CGImageSourceCreateImageAtIndex(fast, 0, nil),
              decoded.width == first.width, decoded.height == first.height,
              let a = first.dataProvider?.data, let b = decoded.dataProvider?.data, CFEqual(a, b)
        else { fatalError("Static GIF does not match the first animation frame: \(name)") }
    }
    for (index, expected) in [[255, 0, 0], [0, 255, 0]].enumerated() {
        guard let image = CGImageSourceCreateImageAtIndex(source, index, nil), image.width == 8, image.height == 8 else {
            fatalError("Invalid frame dimensions: \(name) frame \(index)")
        }
        var pixel = [UInt8](repeating: 0, count: 4)
        let correct = pixel.withUnsafeMutableBytes { data -> Bool in
            guard let ctx = CGContext(data: data.baseAddress, width: 1, height: 1, bitsPerComponent: 8,
                                      bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else { return false }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            let bytes = data.bindMemory(to: UInt8.self)
            return (0..<3).allSatisfy { abs(Int(bytes[$0]) - expected[$0]) <= 5 }
        }
        guard correct else { fatalError("Wrong frame pixels: \(name) frame \(index)") }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
        let gif = properties?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
        let delay = gif?[kCGImagePropertyGIFDelayTime] as? Double ?? 0
        guard abs(delay - (index == 0 ? 0.1 : 0.2)) < 0.02 else { fatalError("Wrong frame duration: \(name)") }
    }
}
print("✅ PNG-backed, raw and DXT atlas animations: frames, pixels, dimensions and durations verified")
