import CoreGraphics
import Foundation

/// Detect a dropped colour plane in an otherwise uniform alpha gradient.
/// Require alternating whole tiles, uniform intact rows, identical opacity,
/// and confirmation from *every* inner pixel. Never modify a source texture.
enum GradientRepair {
    static func corrected(_ image: CGImage) throws -> CGImage? {
        let w = image.width, h = image.height
        guard h >= 128, w >= h * 2, w <= 8192, w*h <= 16_777_216,
              [.first,.last,.premultipliedFirst,.premultipliedLast].contains(image.alphaInfo) else { return nil }
        let pitches = [1024,512,256,128].filter { w % $0 == 0 && w / $0 >= 5 && (w / $0) % 2 == 1 }
        guard !pitches.isEmpty, let rgb = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 4*w,
                                  space: rgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),
              let data = ctx.data else { return nil }
        ctx.draw(image, in: CGRect(x:0,y:0,width:w,height:h))
        let bytes = data.assumingMemoryBound(to: UInt8.self)
        for pitch in pitches {
            var bad = [(Int,Int)]()
            var intactRows = 0, lowest = 255, highest = 0, plane: Int?
            var ambiguous = false
            for y in 0..<h {
                if y % 64 == 0 { try Task.checkCancellation() }
                let row = y*w*4
                let first = row + pitch*2, second = first + pitch*4
                let opacity = Int(bytes[first+3])
                if opacity < 24 { continue }
                var different: Int?
                for c in 0..<4 where bytes[first+c] != bytes[second+c] {
                    if c == 3 || bytes[second+c] != 0 || bytes[first+c] < 8 || different != nil { ambiguous = true; break }
                    different = c
                }
                if ambiguous { break }
                if let channel = different {
                    guard plane == nil || plane == channel else { ambiguous = true; break }
                    plane = channel
                    bad.append((row,channel))
                    lowest = min(lowest,opacity)
                    highest = max(highest,opacity)
                } else { intactRows += 1 }
                for x in 2..<(w-2) {
                    let start = (x/pitch).isMultiple(of:2) ? first : second
                    let at = row + x*4
                    if bytes[at] != bytes[start] || bytes[at+1] != bytes[start+1] ||
                       bytes[at+2] != bytes[start+2] || bytes[at+3] != bytes[start+3] {
                        ambiguous = true
                        break
                    }
                }
                if ambiguous { break }
            }
            guard !ambiguous, let first = bad.first, let last = bad.last,
                  intactRows >= h/10, bad.count >= h/6, highest-lowest >= 48,
                  last.0 - first.0 == (bad.count-1)*w*4 else { continue }
            for (row,channel) in bad {
                for column in stride(from:pitch, to:w-pitch, by:pitch*2) {
                    for x in column..<(column+pitch) { bytes[row+4*x+channel] = bytes[row+pitch*2+channel] }
                }
            }
            return ctx.makeImage()
        }
        return nil
    }
}
