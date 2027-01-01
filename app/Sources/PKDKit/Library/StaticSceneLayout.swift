import Foundation
import CoreGraphics
import ImageIO

/// Coordinates are in scene space (bottom left). Anchor correction happens in layer space,
/// after the object's rotation and scale have been placed on the context.
enum StaticSceneLayout {
    static func anchor(_ value: Any?, size: [CGFloat]) -> CGPoint {
        let text = ((value as? [String: Any])?["value"] ?? value) as? String ?? ""
        let key = text.lowercased().filter(\.isLetter)
        let x: CGFloat
        switch key {
        case "left","topleft","lefttop","bottomleft","leftbottom","centerleft": x = 0
        case "right","topright","righttop","bottomright","rightbottom","centerright": x = -size[0]
        default: x = -size[0]/2
        }
        let y: CGFloat
        switch key {
        case "top","topleft","topright","lefttop","righttop","topcenter": y = -size[1]
        case "bottom","bottomleft","bottomright","leftbottom","rightbottom","bottomcenter": y = 0
        default: y = -size[1]/2
        }
        return CGPoint(x: x, y: y)
    }

    /// Camera parallax may leave a thin exposed strip at the bottom. Only extend
    /// the flat, opaque edge of a verified clamp-to-edge, full-width gradient.
    static func edgeStrip(_ image: CGImage, object: [String:Any], area: CGRect, origin: [CGFloat],
                          scale: [CGFloat], canvas: CGSize) -> (CGImage, CGRect)? {
        guard object["clampuvs"] as? Bool == true, object["parallaxDepth"] != nil,
              object["alignment"] == nil, scale[0] >= 1, scale[1] >= 1,
              origin[0]+area.minX*scale[0] <= 0, origin[0]+area.maxX*scale[0] >= canvas.width,
              image.width >= 256, image.height >= 32, image.width >= image.height*2 else { return nil }
        let gap = origin[1]+area.minY*scale[1]
        guard gap > 0, gap < min(canvas.height*0.02, 32),
              let edge = image.cropping(to: CGRect(x:0, y:image.height-8, width:image.width, height:4)),
              let context = CGContext(data:nil, width:image.width, height:4, bitsPerComponent:8, bytesPerRow:image.width*4,
                                      space:CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),
              let data = context.data else { return nil }
        context.draw(edge, in:CGRect(x:0,y:0,width:image.width,height:4))
        let rgba = data.assumingMemoryBound(to: UInt8.self)
        for y in 0..<4 {
            for x in 4..<(image.width-4) {
                let offset = 4*(y*image.width+x)
                guard rgba[offset+3] >= 252 else { return nil }
                for c in 0..<3 where abs(Int(rgba[offset+c])-Int(rgba[16+c])) > 3 { return nil }
            }
        }
        return (edge, CGRect(x:area.minX, y:area.minY-gap/scale[1]-1, width:area.width, height:gap/scale[1]+4))
    }

    /// Ignore an empty media widget only if an invisible controller has both a dynamic
    /// album thumbnail and live audio bars. Do not infer from a name, colour or size.
    static func mediaPlaceholders(_ objects: [[String: Any]]) -> Set<Int> {
        var children: [Int: [Int]] = [:], covers = Set<Int>(), audio = Set<Int>(), controllers = Set<Int>()
        for object in objects {
            guard let id = object["id"] as? Int else { continue }
            if let parent = object["parent"] as? Int { children[parent, default: []].append(id) }
            let path = object["image"] as? String ?? ""
            if path.hasPrefix("models/util/solidlayer") {
                if (object["alpha"] as? NSNumber)?.doubleValue == 0 && object["disablepropagation"] as? Bool == true {
                    controllers.insert(id)
                }
                let effects = (object["effects"] as? [[String:Any]]) ?? []
                if effects.contains(where: {
                    let parts = ($0["file"] as? String ?? "").lowercased().split(separator: "/")
                    return parts.contains { $0.hasPrefix("audio_") || $0.contains("audio_bars") || $0 == "audioline" }
                }) { audio.insert(id) }
            }
            if let script = (object["color"] as? [String: Any])?["script"] as? String,
               script.contains("mediaThumbnailChanged"), script.contains("primaryColor") {
                covers.insert(id)
            }
        }
        var omitted = audio
        for root in controllers {
            let ids = Set(children[root, default: []])
            guard !ids.isDisjoint(with: covers), !ids.isDisjoint(with: audio) else { continue }
            // Keep unrelated decorative layers under the same parent.
            let branches = ids.intersection(covers)
            for cover in branches {
                omitted.insert(cover)
                for child in children[cover, default: []] {
                    if let node = objects.first(where: { $0["id"] as? Int == child }),
                       node["image"] as? String == objects.first(where: { $0["id"] as? Int == cover })?["image"] as? String {
                        omitted.insert(child)
                    }
                }
            }
        }
        return omitted
    }

    /// A custom scrolling material can be sampled at t=0 only if its fragment reduces
    /// to an unmodified repeating texture and its vertex transform has no other offsets.
    static func staticScroll(_ pass: [String: Any], in root: URL) -> Bool {
        guard let shader = pass["shader"] as? String, shader.count < 160,
              let frag = safePackageRelativeURL("shaders/" + shader + ".frag", in: root),
              let vert = safePackageRelativeURL("shaders/" + shader + ".vert", in: root) else { return false }
        func body(_ url: URL) -> String {
            guard let count = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, count < 16384,
                  let source = try? String(contentsOf: url, encoding: .utf8) else { return "" }
            let text = source.filter { !$0.isWhitespace }
            return text.range(of: "voidmain(){").map { String(text[$0.upperBound...]) } ?? ""
        }
        let fragment = body(frag), vertex = body(vert)
        return fragment == "gl_FragColor=texSample2D(g_Texture0,frac(v_TexCoord));}" &&
            vertex.range(of: #"^gl_Position=mul\(vec4\(a_Position,1\.0\),g_ModelViewProjectionMatrix\);v_TexCoord=a_TexCoord[-+]vec2\(g_Time/[1-9][0-9]*(?:\.0+)?,g_Time/[1-9][0-9]*(?:\.0+)?\);\}$"#, options: .regularExpression) != nil
    }

    /// Some authored scenes describe their first sprite in a literal clip table and create
    /// the actual layer only at startup. Parse that data, never evaluate SceneScript.
    static func initialSprite(in objects: [[String: Any]], width: Int, height: Int,
                              root: URL) -> [String: Any]? {
        for object in objects {
            guard let script = (object["angles"] as? [String: Any])?["script"] as? String,
                  script.utf8.count < 1_000_000, script.contains("thisScene.createLayer"),
                  script.contains("source_canvas"), script.contains("getClip(0)"),
                  let token = script.range(of: #"\bconst\s+BANK\s*=\s*\["#, options: .regularExpression),
                  let clip = try? JSONDecoder().decode(FirstClip.self, from: Data(script[token.upperBound...].prefix(while: { $0 != "}" }).appending("}").utf8)),
                  clip.id == 0, clip.bbox.count == 4, clip.source_canvas.count == 2,
                  clip.source_canvas.allSatisfy({ $0 > 0 && $0 <= 16384 }),
                  clip.model.hasPrefix("models/"), clip.model.hasSuffix(".json"),
                  let model = safePackageRelativeURL(clip.model, in: root), FileManager.default.fileExists(atPath: model.path),
                  !objects.contains(where: { $0["image"] as? String == clip.model }) else { continue }
            let b = clip.bbox, c = clip.source_canvas
            guard b[2] <= c[0], b[3] <= c[1], b[0] >= 0, b[1] >= 0, b[2] > b[0], b[3] > b[1] else { continue }
            let compact = script.filter { !$0.isWhitespace }
            guard compact.contains("b=c.bbox"), compact.contains("image:c.model"), compact.contains("origin:baseOrigin"),
                  let match = compact.range(of: #"k=[0-9]+(?:\.[0-9]+)?/c\.source_canvas\[1\]"#, options:.regularExpression),
                  let span = Double(compact[match].dropFirst(2).prefix(while: { $0 != "/" })),
                  let offset = compact.range(of: #"-[0-9]+(?:\.[0-9]+)?-\(b\[1\]\+b\[3\]\)/2\*k"#, options:.regularExpression),
                  let margin = Double(compact[offset].dropFirst().prefix(while:{ $0 != "-" })),
                  span > 0, span <= 2 * Double(height), margin >= 0, margin <= Double(height) else { continue }
            let k = span / c[1]
            let x = (Double(width) - c[0]*k + (b[0]+b[2])*k)/2
            let y = Double(height) - margin - (b[1]+b[3])*k/2
            return ["image": clip.model, "size": "\(b[2]-b[0]) \(b[3]-b[1])",
                    "scale": "\(k) \(k) 1", "origin": "\(x) \(y) 0"]
        }
        return nil
    }
    private struct FirstClip: Decodable {
        let id: Int
        let bbox, source_canvas: [Double]
        let model: String
    }
}
