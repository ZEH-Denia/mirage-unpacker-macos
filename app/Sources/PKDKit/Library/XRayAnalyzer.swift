import Foundation

func safePackageRelativeURL(_ path: String, in root: URL) -> URL? {
    guard !path.isEmpty, !path.contains("\0"),
          !path.hasPrefix("/"), !path.hasPrefix("\\") else { return nil }

    let components = path.replacingOccurrences(of: "\\", with: "/")
        .split(separator: "/", omittingEmptySubsequences: false)
    guard !components.isEmpty,
          components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else { return nil }

    let candidate = components.reduce(root) { $0.appendingPathComponent(String($1)) }
    let rootPath = StorageScanner.canonicalPath(root)
    let candidatePath = StorageScanner.canonicalPath(candidate)
    guard candidatePath.hasPrefix(rootPath + "/") else { return nil }
    return candidate
}

/// 一处 X-Ray 效果：挂在某个对象上的 effect，把第二张纹理按鼠标位置透出来。
public struct XRayLayer: Sendable, Equatable {
    public let objectName: String
    /// 正常层纹理名（对象自身的材质纹理）
    public let baseTexture: String?
    /// X-Ray 层纹理名（effect pass 里引用的纹理）
    public let xrayTextures: [String]
    public let effectFile: String
}

public struct XRayLabelSummary: Sendable, Equatable {
    public var layers: [XRayLayer] = []
    /// 转换后纹理在 materials/ 下的相对路径；包根纹理以 ./ 标记。
    public var cleanFiles: [String] = []
    public var xrayFiles: [String] = []
    public var warnings: [String] = []
    public internal(set) var missingTextureWarnings: [String] = []
    var packageRootPaths: [String: String] = [:]

    public init(layers: [XRayLayer] = [], cleanFiles: [String] = [], xrayFiles: [String] = []) {
        self.layers = layers
        self.cleanFiles = cleanFiles
        self.xrayFiles = xrayFiles
    }

    public var isEmpty: Bool { layers.isEmpty }

    public var shortDescription: String? {
        guard !xrayFiles.isEmpty else { return nil }
        let clean = cleanFiles.first ?? "—"
        let xray = xrayFiles.first ?? "—"
        return "正常层 \(clean) · X-Ray 层 \(xray)"
    }
}

/// 从解包结果里识别 X-Ray 图层。
///
/// 判定依据：`scene.json` 的 `objects[].effects[]` 中 `file` 含 "xray" 的节点，
/// 其 `passes[].textures[]` 引用的就是被透出来的那张纹理；
/// 对象自身的纹理则通过 `image → models/*.json → material → materials/*.json` 解析。
public enum XRayAnalyzer {
    public static func analyze(outputDirectory: URL) -> [XRayLayer] {
        let sceneURL = outputDirectory.appendingPathComponent("scene.json")
        guard let data = try? Data(contentsOf: sceneURL),
              let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let objects = root["objects"] as? [[String: Any]] else {
            return []
        }

        var layers: [XRayLayer] = []
        for object in objects {
            if Task.isCancelled { break }
            guard let effects = object["effects"] as? [[String: Any]] else { continue }

            for effect in effects {
                if Task.isCancelled { break }
                guard let file = effect["file"] as? String,
                      file.lowercased().contains("xray") else { continue }

                let textures = effectTextures(effect)
                guard !textures.isEmpty else { continue }

                layers.append(XRayLayer(
                    objectName: (object["name"] as? String) ?? "未命名对象",
                    baseTexture: resolveObjectTexture(object, in: outputDirectory),
                    xrayTextures: textures,
                    effectFile: file
                ))
            }
        }

        return layers
    }

    private static func effectTextures(_ effect: [String: Any]) -> [String] {
        guard let passes = effect["passes"] as? [[String: Any]] else { return [] }

        var names: [String] = []
        for pass in passes {
            guard let textures = pass["textures"] as? [Any] else { continue }
            for item in textures {
                if let name = item as? String, !name.isEmpty, !names.contains(name) {
                    names.append(name)
                }
            }
        }
        return names
    }

    /// 对象 → models/<名>.json → material → materials/<名>.json → passes[0].textures[0]
    private static func resolveObjectTexture(_ object: [String: Any], in directory: URL) -> String? {
        guard let image = object["image"] as? String else { return nil }

        if let modelURL = safePackageRelativeURL(image, in: directory),
           let modelJSON = loadJSON(modelURL),
           let materialPath = modelJSON["material"] as? String,
           let materialURL = safePackageRelativeURL(materialPath, in: directory),
           let materialJSON = loadJSON(materialURL),
           let passes = materialJSON["passes"] as? [[String: Any]],
           let textures = passes.first?["textures"] as? [Any],
           let first = textures.first as? String {
            return first
        }

        // 兜底：models/<名>.json → <名>
        return (image as NSString).lastPathComponent.replacingOccurrences(of: ".json", with: "")
    }

    private static func loadJSON(_ url: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }
}

/// 把导出的图片按图层含义改名，让「正常层」和「X-Ray 层」一眼可辨。
/// 只改转换出来的图片副本，`.tex` 原始文件保持不动。
public enum XRayLabeler {
    public static let cleanSuffix = " [正常]"
    public static let xraySuffix = " [X-Ray]"
    private static let imageExtensions = ["jpg", "jpeg", "png", "gif", "webp", "mp4"]

    public static func label(_ layers: [XRayLayer], in directory: URL, renameFiles: Bool = true) -> XRayLabelSummary {
        var summary = XRayLabelSummary(layers: layers)
        guard !layers.isEmpty else { return summary }

        var renamed: Set<String> = []

        for layer in layers {
            if Task.isCancelled { break }
            if let base = layer.baseTexture, renamed.insert(base).inserted {
                if let name = labelTexture(base, suffix: renameFiles ? cleanSuffix : nil, in: directory, summary: &summary) {
                    summary.cleanFiles.append(name)
                }
            }

            for texture in layer.xrayTextures where texture != layer.baseTexture {
                if Task.isCancelled { break }
                guard renamed.insert(texture).inserted else { continue }
                if let name = labelTexture(texture, suffix: renameFiles ? xraySuffix : nil, in: directory, summary: &summary) {
                    summary.xrayFiles.append(name)
                }
            }
        }

        return summary
    }

    private static func labelTexture(_ texture: String, suffix: String?, in directory: URL,
                                     summary: inout XRayLabelSummary) -> String? {
        let path = texture.replacingOccurrences(of: "\\", with: "/")
        let prefix = "materials/"
        let isExplicitMaterial = path.hasPrefix(prefix)
        if !isExplicitMaterial, let name = applySuffix(suffix, to: path, in: directory, warnings: &summary.warnings) {
            let label = "./\(name)"
            summary.packageRootPaths[label] = name
            return label
        }
        let relative = isExplicitMaterial ? String(path.dropFirst(prefix.count)) : path
        if let materials = safePackageRelativeURL("materials", in: directory),
           let name = applySuffix(suffix, to: relative, in: materials, warnings: &summary.warnings) {
            return name
        }
        summary.missingTextureWarnings.append("未找到 X-Ray 效果引用的转换纹理：\(texture)")
        return nil
    }

    /// 在指定根目录下按精确路径查找，遇到同名项时保留原纹理供导出。
    private static func applySuffix(_ suffix: String?, to relative: String, in root: URL,
                                    warnings: inout [String]) -> String? {
        guard let base = safePackageRelativeURL(relative, in: root) else { return nil }
        let fileManager = FileManager.default
        var alreadyLabeled: String?
        for ext in imageExtensions {
            let source = base.appendingPathExtension(ext)
            // 图片导出只给最终副本命名，避免移动被整图直出引用的原始纹理。
            guard let suffix else {
                if (try? fileManager.attributesOfItem(atPath: source.path)[.type]) as? FileAttributeType == .typeRegular {
                    return "\(relative).\(ext)"
                }
                continue
            }
            let target = URL(fileURLWithPath: base.path + suffix + "." + ext)
            let targetPath = "\(relative)\(suffix).\(ext)"
            let sourceAttributes = try? fileManager.attributesOfItem(atPath: source.path)
            let targetAttributes = try? fileManager.attributesOfItem(atPath: target.path)
            guard sourceAttributes?[.type] as? FileAttributeType == .typeRegular else {
                if alreadyLabeled == nil, targetAttributes?[.type] as? FileAttributeType == .typeRegular {
                    alreadyLabeled = targetPath
                }
                continue
            }
            let sourcePath = "\(relative).\(ext)"
            if targetAttributes != nil {
                warnings.append("无法重命名 \(sourcePath)：\(targetPath) 已存在")
                return sourcePath
            }
            do {
                try fileManager.moveItem(at: source, to: target)
                return targetPath
            } catch {
                warnings.append("无法重命名 \(sourcePath)：\(error.localizedDescription)")
                return sourcePath
            }
        }
        return alreadyLabeled
    }
}
