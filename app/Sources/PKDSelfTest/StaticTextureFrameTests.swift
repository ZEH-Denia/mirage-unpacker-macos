import Foundation
import AVFoundation
import ImageIO
import UniformTypeIdentifiers
import PKDKit

private struct FrameFixtureError: Error, CustomStringConvertible {
    let description: String
    init(_ text: String) { description = text }
}

/// 仅在临时目录写入两个色块。首帧红、次帧蓝，防止只核对“能解码”，漏过取错帧。
private func makeTextureMovie(_ url: URL, width: Int, height: Int, rotate: Bool) async throws {
    let writer = try AVAssetWriter(url: url, fileType: rotate ? .mov : .mp4)
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
        AVVideoCompressionPropertiesKey: [AVVideoAllowFrameReorderingKey: false, AVVideoMaxKeyFrameIntervalKey: 1]
    ])
    if rotate { input.transform = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: CGFloat(height), ty: 0) }
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height
    ])
    guard writer.canAdd(input) else { throw FrameFixtureError("不能构造 H.264 测试轨道") }
    writer.add(input)
    guard writer.startWriting() else { throw writer.error ?? FrameFixtureError("不能创建测试视频") }
    defer { if writer.status == .writing { writer.cancelWriting() } }
    writer.startSession(atSourceTime: .zero)
    for (index, color) in [UInt32(0xffff0000), UInt32(0xff0000ff)].enumerated() {
        for _ in 0..<500 where !input.isReadyForMoreMediaData {
            if writer.status != .writing { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        guard input.isReadyForMoreMediaData, let pool = adaptor.pixelBufferPool else {
            throw writer.error ?? FrameFixtureError("视频编码器未准备好")
        }
        var buffer: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) == kCVReturnSuccess, let buffer,
              CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess else {
            throw FrameFixtureError("不能构造测试帧")
        }
        do {
            defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
            guard let address = CVPixelBufferGetBaseAddress(buffer) else { throw FrameFixtureError("无像素数据") }
            let stride = CVPixelBufferGetBytesPerRow(buffer)
            for y in 0..<height {
                address.advanced(by: y * stride).assumingMemoryBound(to: UInt32.self).initialize(repeating: color, count: width)
            }
        }
        guard adaptor.append(buffer, withPresentationTime: CMTime(value: Int64(index), timescale: 30)) else {
            throw writer.error ?? FrameFixtureError("写入测试帧失败")
        }
    }
    input.markAsFinished()
    writer.endSession(atSourceTime: CMTime(value: 2, timescale: 30))
    await writer.finishWriting()
    guard writer.status == .completed else { throw writer.error ?? FrameFixtureError("视频收尾失败") }
}

func runStaticTextureFrameTests() async throws {
    let fm = FileManager.default
    let folder = fm.temporaryDirectory.appendingPathComponent("pkd-first-frame-\(UUID().uuidString)", isDirectory: true)
    try fm.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? fm.removeItem(at: folder) }
    var checks = 0
    func require(_ ok: Bool, _ reason: String) throws {
        if !ok { throw FrameFixtureError(reason) }
        checks += 1
    }
    func context(_ size: Int) throws -> CGContext {
        guard let color = CGColorSpace(name: CGColorSpace.sRGB),
              let canvas = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4,
                                     space: color, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                                     | CGBitmapInfo.byteOrder32Big.rawValue) else { throw FrameFixtureError("不能创建测试画布") }
        return canvas
    }
    func verify(_ url: URL, width: Int, height: Int) throws {
        let image = try StaticTextureFrame.firstFrame(at: url)
        try require(image.width == width && image.height == height, "\(url.lastPathComponent) 画布或旋转方向错误")
        let canvas = try context(1)
        canvas.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        guard let pixel = canvas.data?.assumingMemoryBound(to: UInt8.self) else { throw FrameFixtureError("不能读取输出颜色") }
        try require(pixel[0] > 220 && pixel[1] < 35 && pixel[2] < 35 && pixel[3] == 255,
                    "\(url.lastPathComponent) 未返回红色首帧")
    }
    let mp4 = folder.appendingPathComponent("test.mp4")
    try await makeTextureMovie(mp4, width: 3840, height: 2160, rotate: false)
    try verify(mp4, width: 3840, height: 2160)
    let mov = folder.appendingPathComponent("rotate.MOV")
    try await makeTextureMovie(mov, width: 96, height: 64, rotate: true)
    try verify(mov, width: 64, height: 96)
    let gif = folder.appendingPathComponent("test.gif")
    guard let writer = CGImageDestinationCreateWithURL(gif as CFURL, UTType.gif.identifier as CFString, 2, nil) else {
        throw FrameFixtureError("无法生成测试 GIF")
    }
    for red in [CGFloat(1), CGFloat(0)] {
        let canvas = try context(16)
        canvas.setFillColor(red: red, green: 0, blue: 1 - red, alpha: 1)
        canvas.fill(CGRect(x: 0, y: 0, width: 16, height: 16))
        guard let image = canvas.makeImage() else { throw FrameFixtureError("生成 GIF 帧失败") }
        CGImageDestinationAddImage(writer, image, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.5]] as CFDictionary)
    }
    guard CGImageDestinationFinalize(writer) else { throw FrameFixtureError("无法保存 GIF") }
    try verify(gif, width: 16, height: 16)
    let invalid = folder.appendingPathComponent("invalid.mov")
    try Data("invalid video".utf8).write(to: invalid)
    let link = folder.appendingPathComponent("link.gif")
    try fm.createSymbolicLink(at: link, withDestinationURL: gif)
    for invalidInput in [invalid, link, folder] {
        let decoded = try? StaticTextureFrame.firstFrame(at: invalidInput)
        try require(decoded == nil, "错误接受不支持的文件或间接引用")
    }
    print("✅ 本地视频与动画纹理首帧通过（\(checks) 项断言）")
}
