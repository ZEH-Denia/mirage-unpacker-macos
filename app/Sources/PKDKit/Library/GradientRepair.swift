import CoreGraphics
import Foundation

/// Detect a dropped colour plane in an otherwise uniform alpha gradient.
/// Require alternating whole tiles, uniform intact rows, identical opacity,
/// and confirmation from *every* inner pixel. Never modify a source texture.
enum GradientRepair {
    static func corrected(_ image: CGImage, on thumbnail: CGImage? = nil) throws -> CGImage? {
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
            if let thumbnail {
                // Preserve the old ImageIO reduction filter. The native image is evidence
                // of the damaged area, not a replacement for the downsampled layer.
                let tw = thumbnail.width, th = thumbnail.height
                guard let target = CGContext(data: nil, width: tw, height: th, bitsPerComponent: 8, bytesPerRow: tw*4,
                                             space: rgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),
                      let storage = target.data else { return nil }
                target.draw(thumbnail, in: CGRect(x:0,y:0,width:tw,height:th))
                let pixels = storage.assumingMemoryBound(to: UInt8.self)
                let y0 = max(0, (first.0/(w*4))*th/h-1)
                let y1 = min(th, (last.0/(w*4)+1)*th/h+2)
                for y in y0..<y1 {
                    let offset = y*tw*4 + first.1
                    let reference = pixels[offset + (pitch*tw/(2*w))*4]
                    for block in stride(from:pitch, to:w-pitch, by:2*pitch) {
                        let x0 = max(0,block*tw/w-2)
                        let x1 = min(tw,(block+pitch)*tw/w+3)
                        for x in x0..<x1 where Int(reference) > Int(pixels[offset+x*4])+1 {
                            pixels[offset+x*4] = min(reference, pixels[y*tw*4+x*4+3])
                        }
                    }
                }
                return target.makeImage()
            }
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
