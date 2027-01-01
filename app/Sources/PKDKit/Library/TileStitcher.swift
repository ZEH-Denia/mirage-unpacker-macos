import Foundation
import CoreGraphics
import ImageIO

public struct TileStitchResult: Sendable {
    public let url: URL
    public let report: ScenePreviewReport
    public let summary: String
    public let columns: Int
    public let rows: Int
    /// 由最弱接缝计算的匹配分数，不是统计概率。
    public let confidence: Double
}

/// 没有场景坐标时的保守回退。仅接受未经旋转、无重叠的完整矩形网格，绝不补洞或丢弃孤立纹理。
public enum TileStitcher {
    private struct Cell: Hashable {
        let x: Int
        let y: Int
        func moved(_ dx: Int, _ dy: Int) -> Cell { Cell(x: x + dx, y: y + dy) }
    }

    private struct Grid {
        let cells: [Cell: Int]
        let columns: Int
        let rows: Int
        let score: Double
    }

    private struct Edge {
        let outer: [Int]
        let inner: [Int]
    }

    private struct Tile {
        let url: URL
        let width: Int
        let height: Int
        let left: Edge
        let right: Edge
        let top: Edge
        let bottom: Edge
        let signature: [UInt8]
    }

    public static func renderIfConfident(in directory: URL,
                                         quality: SceneRenderQuality = .high) throws -> TileStitchResult? {
        try Task.checkCancellation()
        let root = directory.standardizedFileURL.resolvingSymlinksInPath()
        let target = root.appendingPathComponent(ExperimentalPuppetPreview.outputName)
        guard !FileManager.default.fileExists(atPath: target.path), layoutMissing(root),
              let sources = try collect(root) else { return nil }

        var tiles: [Tile] = []
        var seen = Set<[UInt8]>()
        for source in sources {
            try Task.checkCancellation()
            guard let tile = try autoreleasepool(invoking: { try inspect(source, count: sources.count) }),
                  tile.width == (tiles.first?.width ?? tile.width),
                  tile.height == (tiles.first?.height ?? tile.height),
                  seen.insert(tile.signature).inserted else { return nil }
            tiles.append(tile)
        }
        guard let first = tiles.first, let grid = try resolve(tiles) else { return nil }
        let canvasWidth = grid.columns * first.width
        let canvasHeight = grid.rows * first.height
        // 切片已是成品纹理，分辨率档位只缩小拼图，不插值放大原图。
        let scale = min(1, quality.scale(width: canvasWidth, height: canvasHeight))
        let width = Int((CGFloat(canvasWidth) * scale).rounded())
        let height = Int((CGFloat(canvasHeight) * scale).rounded())
        guard width >= grid.columns, height >= grid.rows else { return nil }

        let bands = try BandedPNG.write(width: width, height: height, to: target, opaque: true,
                                        replaceExisting: false) { ctx, _ in
            ctx.setShouldAntialias(false)
            ctx.interpolationQuality = scale == 1 ? .none : .high
            let clip = ctx.boundingBoxOfClipPath
            for (cell, index) in grid.cells {
                try Task.checkCancellation()
                let x = cell.x * width / grid.columns
                let y = cell.y * height / grid.rows
                let right = (cell.x + 1) * width / grid.columns
                let bottom = (cell.y + 1) * height / grid.rows
                let rect = CGRect(x: x, y: height - bottom, width: right - x, height: bottom - y)
                guard rect.intersects(clip) else { continue }
                try autoreleasepool {
                    guard let image = decode(tiles[index].url), image.width == first.width,
                          image.height == first.height else { throw CocoaError(.fileReadCorruptFile) }
                    ctx.draw(image, in: rect)
                }
            }
        }
        let summary = "按纹理接缝拼图 \(grid.columns) 列 × \(grid.rows) 行，最低接缝匹配分 \(Int((grid.score * 100).rounded()))/100"
        var report = ScenePreviewReport()
        report.quality = quality
        report.outputWidth = width
        report.outputHeight = height
        report.renderedBands = bands
        report.drawnLayers = tiles.count
        report.tileSummary = summary
        return TileStitchResult(url: target, report: report, summary: summary,
                                columns: grid.columns, rows: grid.rows, confidence: grid.score)
    }

    private static func layoutMissing(_ root: URL) -> Bool {
        let path = root.appendingPathComponent("scene.json")
        guard FileManager.default.fileExists(atPath: path.path) else { return true }
        guard let values = try? path.resourceValues(forKeys: [.isSymbolicLinkKey, .fileSizeKey]),
              values.isSymbolicLink == false, let length = values.fileSize, length < 10_000_000,
              let data = try? Data(contentsOf: path),
              let scene = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
        guard let objects = scene["objects"] as? [[String: Any]] else { return true }
        // 有明确布局时不绕过原渲染器对缺失模型、变换或效果的检查。
        if objects.contains(where: { !(($0["effects"] as? [Any]) ?? []).isEmpty }) { return false }
        return !objects.contains { $0["image"] != nil && ($0["origin"] != nil || $0["size"] != nil || $0["parent"] != nil) }
            && !(objects.contains { $0["image"] != nil } &&
                 (scene["general"] as? [String: Any])?["orthogonalprojection"] != nil)
    }

    private static func collect(_ root: URL) throws -> [URL]? {
        let keys: [URLResourceKey] = [.isSymbolicLinkKey, .isRegularFileKey]
        var readError = false
        guard let entries = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys,
                        options: [.skipsHiddenFiles], errorHandler: { _, _ in readError = true; return false }) else { return nil }
        var files: [URL] = []
        var textures: Set<String> = []
        var visited = 0
        for case let url as URL in entries {
            try Task.checkCancellation()
            visited += 1
            guard visited <= 4096, let values = try? url.resourceValues(forKeys: Set(keys)),
                  values.isSymbolicLink != true else { return nil }
            guard values.isRegularFile == true else { continue }
            let ext = url.pathExtension.lowercased()
            if ["gif", "mp4", "webm", "mov", "mdl"].contains(ext) { return nil }
            if ext == "tex" { textures.insert(StorageScanner.canonicalPath(url.deletingLastPathComponent()).appending("/" + url.deletingPathExtension().lastPathComponent)); continue }
            guard ["png", "jpg", "jpeg", "webp"].contains(ext),
                  url.lastPathComponent.lowercased() != "preview.jpg" else { continue }
            // 一张辅助纹理也不能丢掉后继续拼，避免把同一图层的遮罩当成邻接图块。
            let words = url.deletingPathExtension().lastPathComponent.lowercased().split { !$0.isLetter }
            if words.contains(where: { ["mask", "alpha", "noise", "heightmap", "normalmap", "xray", "遮罩"].contains($0) }) {
                return nil
            }
            guard files.count < 64,
                  files.first.map({ $0.deletingLastPathComponent() == url.deletingLastPathComponent() }) ?? true else { return nil }
            files.append(url)
        }
        guard !readError, files.count >= 2,
              textures.isSubset(of: Set(files.map { StorageScanner.canonicalPath($0.deletingLastPathComponent()) + "/" + $0.deletingPathExtension().lastPathComponent })) else { return nil }
        return files.sorted { $0.path < $1.path }
    }

    private static func decode(_ url: URL) -> CGImage? {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, options),
              CGImageSourceGetCount(source) == 1,
              let meta = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = meta[kCGImagePropertyPixelWidth] as? Int, let h = meta[kCGImagePropertyPixelHeight] as? Int,
              (8...4096).contains(w), (8...4096).contains(h),
              (meta[kCGImagePropertyOrientation] as? Int ?? 1) == 1,
              let image = CGImageSourceCreateImageAtIndex(source, 0, options),
              image.width == w, image.height == h else { return nil }
        return image
    }

    private static func inspect(_ url: URL, count: Int) throws -> Tile? {
        guard let image = decode(url), image.width * image.height * count <= 134_000_000,
              let colors = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let w = image.width, h = image.height
        let format = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        guard let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
                                      bytesPerRow: w * 4, space: colors, bitmapInfo: format),
              let data = context.data else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        context.flush()
        let pixels = data.assumingMemoryBound(to: UInt8.self)
        defer { withExtendedLifetime(context) {} }
        if ![CGImageAlphaInfo.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo) {
            for row in 0..<h {
                if row % 64 == 0 { try Task.checkCancellation() }
                for column in 0..<w where pixels[4 * (row * w + column) + 3] != 255 { return nil }
            }
        }
        // 取原始外边缘及相邻内侧一列或一行，等距采样，不在缩略图上判断接缝。
        func edge(_ length: Int, start: Int, step: Int, inward: Int) -> Edge {
            let n = min(128, length)
            var outer: [Int] = [], inner: [Int] = []
            for sample in 0..<n {
                let index = start + (sample * (length - 1) / (n - 1)) * step
                for channel in 0...2 {
                    outer.append(Int(pixels[4 * index + channel]))
                    inner.append(Int(pixels[4 * (index + inward) + channel]))
                }
            }
            return Edge(outer: outer, inner: inner)
        }
        var signature: [UInt8] = []
        for y in 0..<8 {
            for x in 0..<8 {
                let index = 4 * ((y * (h - 1) / 7) * w + (x * (w - 1) / 7))
                for channel in 0...2 { signature.append(pixels[index + channel]) }
            }
        }
        return Tile(url: url, width: w, height: h,
                    left: edge(h, start: 0, step: w, inward: 1),
                    right: edge(h, start: w - 1, step: w, inward: -1),
                    top: edge(w, start: 0, step: 1, inward: w),
                    bottom: edge(w, start: w * (h - 1), step: 1, inward: -w), signature: signature)
    }

    /// 同时约束跨缝色差、局部梯度、异常点及沿边信息量。平坦纯色或左右/上下对称的边不提供方向证据。
    private static func match(_ first: Edge, _ second: Edge) -> Double {
        let count = first.outer.count
        var jump = 0, local = 0, prediction = 0, reversed = 0, signal = 0, outliers = 0
        for i in 0..<count {
            let a = first.outer[i], b = second.outer[i]
            let delta = b - a
            let before = a - first.inner[i], after = second.inner[i] - b
            jump += abs(delta)
            local += abs(before) + abs(after)
            prediction += abs(2 * delta - before - after)
            reversed += abs(a - second.outer[count - 3 - (i / 3) * 3 + i % 3])
            signal += abs(a - first.outer[i % 3])
            if abs(delta) > 48 { outliers += 1 }
        }
        guard signal >= 5 * count, reversed > jump + 3 * count,
              outliers * 16 <= count, jump <= 18 * count,
              jump * 4 <= local * 3 + 10 * count,
              prediction <= 36 * count else { return 0 }
        let error = (Double(jump) * 0.65 + Double(prediction) * 0.175) / Double(count)
        return max(0, 1 - error / 65)
    }

    /// 允许文件名提供行列约束，但不能凭命名绕过接缝校验。通用双数字后缀允许两种轴序。
    private static func namesAgree(_ tiles: [Tile], positions: [Cell]) -> Bool {
        let patterns = [
            #"^(.*?)(?:row|r|y)[_-]?([0-9]{1,4})[_ -]*(?:column|col|c|x)[_-]?([0-9]{1,4})$"#,
            #"^(.*?)(?:column|col|c|x)[_-]?([0-9]{1,4})[_ -]*(?:row|r|y)[_-]?([0-9]{1,4})$"#,
            #"^(.*?)[_ -]?([0-9]{1,4})[_ -]([0-9]{1,4})$"#
        ].compactMap { try? NSRegularExpression(pattern: $0) }
        var indexed: [Cell] = []
        var family: String?, axis: Int?
        for tile in tiles {
            let name = tile.url.deletingPathExtension().lastPathComponent.lowercased()
            for (order, pattern) in patterns.enumerated() {
                let str = name as NSString
                guard let found = pattern.firstMatch(in: name, range: NSRange(location: 0, length: str.length)) else { continue }
                let prefix = str.substring(with: found.range(at: 1))
                guard let a = Int(str.substring(with: found.range(at: 2))),
                      let b = Int(str.substring(with: found.range(at: 3))),
                      family == nil || family == prefix, axis == nil || axis == order else { return false }
                family = prefix
                axis = order
                indexed.append(order == 0 ? Cell(x: b, y: a) : Cell(x: a, y: b))
                break
            }
        }
        if indexed.isEmpty { return true }
        guard indexed.count == positions.count,
              let x = indexed.map(\.x).min(), let y = indexed.map(\.y).min(),
              x <= 1, y <= 1 else { return false }
        let normalized = indexed.map { $0.moved(-x, -y) }
        return normalized == positions || (axis == 2 && normalized.map { Cell(x: $0.y, y: $0.x) } == positions)
    }

    private static func resolve(_ tiles: [Tile]) throws -> Grid? {
        let count = tiles.count
        // 每个方向只认互为唯一最优的邻居；方向颠倒时同样相似的图不能自动排列。
        func links(from start: KeyPath<Tile, Edge>, to end: KeyPath<Tile, Edge>) throws -> [Int: (index: Int, score: Double)] {
            var scores = Array(repeating: Array(repeating: 0.0, count: count), count: count)
            for i in tiles.indices {
                try Task.checkCancellation()
                for j in tiles.indices where i != j {
                    scores[i][j] = match(tiles[i][keyPath: start], tiles[j][keyPath: end])
                }
            }
            func best(_ row: [Double]) -> Int? {
                guard let index = row.indices.max(by: { row[$0] < row[$1] }),
                      row[index] >= 0.80,
                      !row.indices.contains(where: { $0 != index && row[$0] >= row[index] - 0.04 }) else { return nil }
                return index
            }
            var result: [Int: (Int, Double)] = [:]
            for i in tiles.indices {
                guard let j = best(scores[i]), scores[j][i] + 0.04 < scores[i][j],
                      best(scores.map { $0[j] }) == i else { continue }
                result[i] = (j, scores[i][j])
            }
            return result
        }

        let right = try links(from: \.right, to: \.left)
        let down = try links(from: \.bottom, to: \.top)
        var neighbors = Array(repeating: [(index: Int, dx: Int, dy: Int)](), count: count)
        for (table, dx, dy) in [(right, 1, 0), (down, 0, 1)] {
            for (i, next) in table {
                neighbors[i].append((next.index, dx, dy))
                neighbors[next.index].append((i, -dx, -dy))
            }
        }
        var stack = [0]
        var assignments = [0: Cell(x: 0, y: 0)]
        while let i = stack.popLast(), let position = assignments[i] {
            for edge in neighbors[i] {
                let next = position.moved(edge.dx, edge.dy)
                if let assigned = assignments[edge.index] {
                    guard assigned == next else { return nil }
                } else {
                    assignments[edge.index] = next
                    stack.append(edge.index)
                }
            }
        }
        let raw = tiles.indices.compactMap { assignments[$0] }
        guard raw.count == count, Set(raw).count == count,
              let minX = raw.map(\.x).min(), let minY = raw.map(\.y).min(),
              let maxX = raw.map(\.x).max(), let maxY = raw.map(\.y).max() else { return nil }
        let columns = maxX - minX + 1, rows = maxY - minY + 1
        let positions = raw.map { $0.moved(-minX, -minY) }
        guard columns * rows == count, namesAgree(tiles, positions: positions) else { return nil }
        let cells = Dictionary(uniqueKeysWithValues: zip(positions, tiles.indices))
        var score = 1.0
        for (cell, index) in cells {
            if cell.x + 1 < columns {
                guard let adjacent = right[index], adjacent.index == cells[cell.moved(1, 0)] else { return nil }
                score = min(score, adjacent.score)
            }
            if cell.y + 1 < rows {
                guard let adjacent = down[index], adjacent.index == cells[cell.moved(0, 1)] else { return nil }
                score = min(score, adjacent.score)
            }
        }
        return Grid(cells: cells, columns: columns, rows: rows, score: score)
    }
}
