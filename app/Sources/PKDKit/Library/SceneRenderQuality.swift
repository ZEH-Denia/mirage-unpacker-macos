import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import zlib

public enum SceneRenderQuality: String, CaseIterable, Codable, Identifiable, Sendable {
    case quick, high, original
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .quick: return "快速预览"
        case .high: return "高质量合成"
        case .original: return "原始分辨率"
        }
    }
    public var detail: String {
        switch self {
        case .quick: return "长边最多 1600 像素，不放大小图。"
        case .high: return "合成长边最多 4096 像素，单张可直接导出的原图保留原尺寸。"
        case .original: return "按场景画布 1:1 合成，大图分块写出。单边最多 16384 像素，总计不超过 1.34 亿像素。"
        }
    }

    func scale(width: Int, height: Int) -> CGFloat {
        let longest = CGFloat(max(width, height))
        switch self {
        case .quick: return min(1, 1600 / longest)
        case .high: return min(4, 4096 / longest)
        case .original: return 1
        }
    }
}

/// 从上至下逐带绘制，共用完整画布的坐标系；临时文件完整写出后才替换目标。
enum BandedPNG {
    private enum WriteError: LocalizedError {
        case tooLarge, encoding
        var errorDescription: String? {
            switch self {
            case .tooLarge: return "画布超过可导出范围，请使用高质量合成或快速预览。"
            case .encoding: return "PNG 写入失败，请检查空间和写入权限。"
            }
        }
    }

    static func write(width: Int, height: Int, to target: URL, opaque: Bool,
                      replaceExisting: Bool = true, maxBandPixels: Int = 4_194_304,
                      draw: (CGContext, Bool) throws -> Void) throws -> Int {
        guard (1...16_384).contains(width), (1...16_384).contains(height),
              width * height <= 134_000_000 else { throw WriteError.tooLarge }
        guard let rgb = CGColorSpace(name: CGColorSpace.sRGB) else { throw WriteError.encoding }
        let rows = max(1, maxBandPixels / width)
        let temporary = target.deletingLastPathComponent().appendingPathComponent(".pkd-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: temporary) }
        let encoder = height > rows ? try Encoder(width: width, height: height, file: temporary) : nil
        let pixelFormat = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        var bands = 0
        for top in stride(from: 0, to: height, by: rows) {
            try Task.checkCancellation()
            try autoreleasepool {
                let count = min(rows, height - top)
                guard let ctx = CGContext(data: nil, width: width, height: count, bitsPerComponent: 8,
                                          bytesPerRow: width * 4, space: rgb, bitmapInfo: pixelFormat)
                else { throw WriteError.encoding }
                ctx.clear(CGRect(x: 0, y: 0, width: width, height: count))
                ctx.translateBy(x: 0, y: CGFloat(top + count - height))
                try draw(ctx, top == 0)
                try Task.checkCancellation()
                if let encoder {
                    ctx.flush()
                    guard let bytes = ctx.data else { throw WriteError.encoding }
                    try encoder.append(bytes, width: width, rows: count, opaque: opaque)
                } else {
                    guard let image = ctx.makeImage(),
                          let dest = CGImageDestinationCreateWithURL(temporary as CFURL,
                            UTType.png.identifier as CFString, 1, nil) else { throw WriteError.encoding }
                    CGImageDestinationAddImage(dest, image, nil)
                    guard CGImageDestinationFinalize(dest) else { throw WriteError.encoding }
                }
            }
            bands += 1
        }
        try encoder?.finish()
        try Task.checkCancellation()
        if replaceExisting {
            guard rename(temporary.path, target.path) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        } else {
            try FileManager.default.moveItem(at: temporary, to: target)
        }
        return bands
    }

    /// 多带图用一个连续 zlib 流生成 PNG，避免 ImageIO 在编码时再次分配整个画布。
    private final class Encoder {
        private let file: FileHandle
        private var stream = z_stream()
        private var initialized = false
        private var compressed = [UInt8](repeating: 0, count: 64 * 1024)

        init(width: Int, height: Int, file url: URL) throws {
            guard FileManager.default.createFile(atPath: url.path, contents: nil) else { throw WriteError.encoding }
            file = try FileHandle(forWritingTo: url)
            guard deflateInit_(&stream, Z_BEST_SPEED, zlibVersion(), Int32(MemoryLayout<z_stream>.size)) == Z_OK
            else { throw WriteError.encoding }
            initialized = true
            try file.write(contentsOf: Data([137, 80, 78, 71, 13, 10, 26, 10]))
            var header = Self.word(UInt32(width)) + Self.word(UInt32(height))
            header.append(contentsOf: [8, 6, 0, 0, 0]) // RGBA, 8 位，无隔行扫描
            try chunk("IHDR", header)
            try chunk("sRGB", Data([0]))
        }

        deinit {
            if initialized { deflateEnd(&stream) }
            try? file.close()
        }

        private static func word(_ value: UInt32) -> Data {
            withUnsafeBytes(of: value.bigEndian) { Data($0) }
        }

        private func chunk(_ name: String, _ payload: Data) throws {
            var body = Data(name.utf8)
            body.append(payload)
            let checksum = body.withUnsafeBytes { bytes in
                crc32(0, bytes.bindMemory(to: UInt8.self).baseAddress, uInt(bytes.count))
            }
            try file.write(contentsOf: Self.word(UInt32(payload.count)))
            try file.write(contentsOf: body)
            try file.write(contentsOf: Self.word(UInt32(checksum)))
        }

        func append(_ pixels: UnsafeMutableRawPointer, width: Int, rows: Int, opaque: Bool) throws {
            let strideBytes = width * 4
            var row = [UInt8](repeating: 0, count: 1 + strideBytes) // PNG 过滤类型 0
            try row.withUnsafeMutableBufferPointer { buffer in
                let data = buffer.baseAddress!
                for y in 0..<rows {
                    if y % 32 == 0 { try Task.checkCancellation() }
                    memcpy(data + 1, pixels + y * strideBytes, strideBytes)
                    if !opaque {
                        for x in stride(from: 1, to: buffer.count, by: 4) {
                            let alpha = Int(data[x + 3])
                            if alpha > 0 && alpha < 255 {
                                for c in x..<(x + 3) {
                                    data[c] = UInt8(clamping: (Int(data[c]) * 255 + alpha / 2) / alpha)
                                }
                            }
                        }
                    }
                    stream.next_in = data
                    stream.avail_in = uInt(buffer.count)
                    try drain(finishing: false)
                }
            }
        }

        private func drain(finishing: Bool) throws {
            defer { stream.next_in = nil; stream.next_out = nil }
            repeat {
                let status = compressed.withUnsafeMutableBufferPointer { bytes -> Int32 in
                    stream.next_out = bytes.baseAddress
                    stream.avail_out = uInt(bytes.count)
                    return deflate(&stream, finishing ? Z_FINISH : Z_NO_FLUSH)
                }
                guard status == Z_OK || status == Z_STREAM_END else { throw WriteError.encoding }
                let written = compressed.count - Int(stream.avail_out)
                if written > 0 { try chunk("IDAT", Data(compressed.prefix(written))) }
                if status == Z_STREAM_END { break }
            } while finishing || stream.avail_in > 0
        }

        func finish() throws {
            try drain(finishing: true)
            try chunk("IEND", Data())
            try file.close()
        }
    }
}
