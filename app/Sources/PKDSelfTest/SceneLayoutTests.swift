import Foundation
import PKDKit
import ImageIO
import CoreGraphics

/// A split colour plane, a media widget, and an anchored foreground over a synthetic scene.
/// The inputs below contain no artwork from a real wallpaper.
func runSceneLayoutTests() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    let materials = root.appendingPathComponent("materials", isDirectory: true)
    try fm.createDirectory(at: materials, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }
    var count = 0
    func check(_ ok: Bool, _ why: String) throws {
        if !ok { throw NSError(domain:"SceneLayout", code:count, userInfo:[NSLocalizedDescriptionKey:why]) }
        count += 1
    }
    func write(_ name: String, _ json: [String:Any]) throws {
        try JSONSerialization.data(withJSONObject:json).write(to:root.appendingPathComponent(name),options:.atomic)
    }
    let width = 640, height = 360
    let rgba = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
    func buffer(_ h: Int) -> CGContext {
        CGContext(data:nil, width:width, height:h, bitsPerComponent:8, bytesPerRow:4*width,
                  space:CGColorSpace(name:CGColorSpace.sRGB)!, bitmapInfo:rgba)!
    }
    let texture = materials.appendingPathComponent("ramp.png")
    func ramp(_ dropout: Bool, _ noise: Bool = false) throws {
        let ctx = buffer(160)
        let data = ctx.data!.assumingMemoryBound(to:UInt8.self)
        for y in 0..<160 {
            let alpha = min(255, y*2+24)
            for x in 0..<width {
                let pos = 4*(y*width+x)
                data[pos] = UInt8(alpha*4/5)
                data[pos+1] = UInt8(alpha)
                data[pos+2] = dropout && y>=80 && (x/128)%2 == 1 ? 0 : UInt8(alpha*3/10)
                data[pos+3] = UInt8(alpha)
                if noise && x==60 && y==114 { data[pos]=0 }
            }
        }
        let dest = CGImageDestinationCreateWithURL(texture as CFURL,"public.png" as CFString,1,nil)!
        CGImageDestinationAddImage(dest,ctx.makeImage()!,nil)
        try check(CGImageDestinationFinalize(dest),"texture")
    }
    let image: [String:Any] = ["id":1,"image":"plate.json","size":"640 160","origin":"320 84 0",
                               "clampuvs":true,"parallaxDepth":"1 1"]
    let square: [String:Any] = ["id":2,"image":"models/util/solidlayer.json","size":"30 30",
                               "origin":"100 320 0","color":"1 0 0","alignment":"topleft"]
    let dynamic: [String:Any] = ["id":3,"image":"models/util/solidlayer.json","size":"40 40",
                               "origin":"200 310 0","effects":[["file":"effects/audio_bars/effect.json"]]]
    let controller: [String:Any] = ["id":4,"image":"models/util/solidlayer.json","alpha":0,"disablepropagation":true]
    var cover: [String:Any] = ["id":5,"parent":4,"image":"models/util/solidlayer.json","size":"20 20",
                             "origin":"310 300 0","color":["script":"mediaThumbnailChanged primaryColor","value":"0 1 0"]]
    var meter = dynamic
    meter["parent"] = 4
    try write("plate.json",["material":"plate-material.json"])
    try write("plate-material.json",["passes":[["shader":"genericimage4","textures":["ramp"]]]])
    func render(_ objects:[[String:Any]], clean: Bool = true) throws -> (ScenePreviewReport, [UInt8]) {
        try write("scene.json",["general":["orthogonalprojection":["width":width,"height":height]],"objects":objects])
        let result = try ExperimentalPuppetPreview.renderDetailed(in:root, quality:.original, cleanStaticLayers:clean)
        guard result.rendered, let source=CGImageSourceCreateWithURL(root.appendingPathComponent(ExperimentalPuppetPreview.outputName) as CFURL,nil),
              let png=CGImageSourceCreateImageAtIndex(source,0,nil) else { throw CocoaError(.fileReadCorruptFile) }
        let ctx=buffer(height)
        ctx.draw(png,in:CGRect(x:0,y:0,width:width,height:height))
        return (result.report,Array(UnsafeBufferPointer(start:ctx.data!.assumingMemoryBound(to:UInt8.self),count:4*width*height)))
    }
    func v(_ pixels: [UInt8], _ x: Int, _ y: Int, _ c: Int = 0) -> Int {
        Int(pixels[((height-1-y)*width+x)*4+c])
    }
    try ramp(true)
    let before = try Data(contentsOf:texture)
    let objects = [image,square,controller,meter,cover]
    let (old, raw) = try render(objects,clean:false)
    try check(old.repairedGradients==0 && old.mediaPlaceholders==0 && old.clampedEdges==0,"opt out")
    try check(v(raw,180,23,2)==0 && v(raw,60,23,2)>60,"fixture must have broken plane")
    let (report, fixed) = try render(objects)
    try check(report.repairedGradients==1 && report.clampedEdges==1,"repair counters")
    try check(report.mediaPlaceholders==2 && v(fixed,200,310)==0 && v(fixed,310,300,1)==0,"media placeholders")
    try check(v(fixed,180,23,2)==v(fixed,60,23,2) && v(fixed,210,0,1)>250,"uniform edge")
    try check(report.anchoredLayers==1 && v(fixed,127,292)>250 && v(fixed,96,312)==0,"top left anchor")
    try check(try Data(contentsOf:texture)==before,"source unchanged")
    cover["color"] = "0 1 0"
    let (_, visible) = try render([image,controller,meter,cover])
    try check(v(visible,310,300,1)>250,"preserve ordinary children")
    try ramp(true,true)
    let (detail, _) = try render([image,square])
    try check(detail.repairedGradients==0,"reject real detail")
    try ramp(false)
    let (original, _) = try render([image,square])
    try check(original.repairedGradients==0,"reject unaffected ramp")
    var shifted = image
    shifted["origin"] = "320 130 0"
    let (offset, _) = try render([shifted,square])
    try check(offset.clampedEdges==0,"preserve intentional margins")
    // Quickly reducing a texture before looking for 512-pixel seams loses the
    // evidence. Re-render the same plate at the quick setting and compare the
    // decoded unaffected rows (not just output dimensions).
    let wide = 2560, tall = 640
    guard let ctx = CGContext(data:nil,width:wide,height:tall,bitsPerComponent:8,
                              bytesPerRow:wide*4,space:CGColorSpace(name:CGColorSpace.sRGB)!,bitmapInfo:rgba),
          let buf = ctx.data?.assumingMemoryBound(to:UInt8.self) else { throw CocoaError(.fileWriteUnknown) }
    for y in 0..<tall {
        let alpha = min(255,y/2+24)
        for x in 0..<wide {
            let p = 4*(y*wide+x)
            buf[p] = UInt8(alpha*4/5)
            buf[p+1] = UInt8(alpha)
            buf[p+2] = y>=320 && (x/512)%2 == 1 ? 0 : UInt8(alpha*3/10)
            buf[p+3] = UInt8(alpha)
        }
    }
    let dst = CGImageDestinationCreateWithURL(texture as CFURL,"public.png" as CFString,1,nil)!
    CGImageDestinationAddImage(dst,ctx.makeImage()!,nil)
    try check(CGImageDestinationFinalize(dst), "wide gradient")
    let plate: [String:Any] = ["image":"plate.json","origin":"1280 320 0","size":"2560 640",
                                "parallaxDepth":"1 1","clampuvs":true]
    try write("scene.json",["general":["orthogonalprojection":["width":wide,"height":tall]],"objects":[plate]])
    func quick(_ clean: Bool) throws -> [UInt8] {
        let outcome = try ExperimentalPuppetPreview.renderDetailed(in:root, quality:.quick,cleanStaticLayers:clean)
        try check(outcome.report.repairedGradients == (clean ? 1 : 0), "native gradient detection for quick mode")
        let output = root.appendingPathComponent(ExperimentalPuppetPreview.outputName)
        guard let src = CGImageSourceCreateWithURL(output as CFURL,nil), let im = CGImageSourceCreateImageAtIndex(src,0,nil),
              im.width == 1600, im.height == 400, let rgb = CGColorSpace(name:CGColorSpace.sRGB),
              let dest = CGContext(data:nil,width:1600,height:400,bitsPerComponent:8,bytesPerRow:6400,space:rgb,bitmapInfo:rgba)
        else { throw CocoaError(.fileReadCorruptFile) }
        dest.draw(im,in:CGRect(x:0,y:0,width:1600,height:400))
        return Array(UnsafeBufferPointer(start:dest.data!.assumingMemoryBound(to:UInt8.self),count:6400*400))
    }
    let q0 = try quick(false), q1 = try quick(true)
    try check(q0.prefix(6400*195) == q1.prefix(6400*195), "untouched rows must keep ImageIO interpolation")
    try check(q0[360*6400+480*4+2] == 0 && q1[360*6400+480*4+2] > 60, "correct channel at reduced size")
    print("✅ 渐变、锚点、媒体与边界通过（\(count) 项断言）")
}
