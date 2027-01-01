#!/usr/bin/env swift
import AppKit

let size = 1024
let arguments = CommandLine.arguments
guard arguments.count == 3,
      let artwork = NSImage(contentsOfFile: arguments[1]),
      let bitmap = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
      ) else {
    FileHandle.standardError.write(Data("无法加载应用图标母图。\n".utf8))
    exit(1)
}

let canvas = NSRect(x: 0, y: 0, width: size, height: size)
let plate = NSBezierPath(roundedRect: canvas.insetBy(dx: 48, dy: 48), xRadius: 190, yRadius: 190)

NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
NSColor.clear.setFill()
canvas.fill(using: .copy)

// Use the legacy macOS icon silhouette so Icon Services displays the artwork at full size.
plate.addClip()
NSGradient(
    starting: NSColor(srgbRed: 0.10, green: 0.39, blue: 0.82, alpha: 1),
    ending: NSColor(srgbRed: 0.02, green: 0.15, blue: 0.42, alpha: 1)
)?.draw(in: canvas, angle: -90)
NSGraphicsContext.current?.imageInterpolation = .high
artwork.draw(in: canvas.insetBy(dx: -20, dy: -20), from: .zero, operation: .sourceOver, fraction: 1)
NSGraphicsContext.restoreGraphicsState()

guard let png = bitmap.representation(using: .png, properties: [:]) else {
    FileHandle.standardError.write(Data("应用图标 PNG 编码失败。\n".utf8))
    exit(1)
}
try png.write(to: URL(fileURLWithPath: arguments[2]), options: .atomic)
