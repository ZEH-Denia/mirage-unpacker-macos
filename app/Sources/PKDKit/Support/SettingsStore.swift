import Foundation
import Combine

public extension SceneImageContent {
    /// New exports always include a complete image. The old .parts case is
    /// retained only for reading interrupted tasks and legacy command-line use.
    static let exportChoices: [Self] = [.complete, .both]
    var exportChoice: Self { self == .parts ? .both : self }
    var shortLabel: String { self == .complete ? "只要整图" : "整图＋全部散件" }
}

@MainActor
public final class SettingsStore: ObservableObject {
    public struct FirstRunChoices {
        public var libraryRoot: URL
        public var outputRoot: URL
        public var imageExportRoot: URL
        public var exportImagesOnly: Bool
        public var sceneImageContent: SceneImageContent
        public var imageConflictPolicy: ImageConflictPolicy

        @MainActor
        public init(settings: SettingsStore) {
            libraryRoot = settings.libraryRoot
            outputRoot = settings.outputRoot
            imageExportRoot = settings.imageExportRoot
            exportImagesOnly = settings.exportImagesOnly
            sceneImageContent = settings.sceneImageContent
            imageConflictPolicy = settings.imageConflictPolicy
        }
    }

    @Published public var libraryRoot: URL {
        didSet { defaults.set(libraryRoot.path, forKey: Keys.libraryRoot) }
    }

    @Published public var outputRoot: URL {
        didSet { defaults.set(outputRoot.path, forKey: Keys.outputRoot) }
    }

    @Published public var overwrite: Bool {
        didSet { defaults.set(overwrite, forKey: Keys.overwrite) }
    }

    @Published public var convertTextures: Bool {
        didSet { defaults.set(convertTextures, forKey: Keys.convertTextures) }
    }

    @Published public var copyProjectFiles: Bool {
        didSet { defaults.set(copyProjectFiles, forKey: Keys.copyProjectFiles) }
    }

    @Published public var flattenOutput: Bool {
        didSet { defaults.set(flattenOutput, forKey: Keys.flattenOutput) }
    }

    @Published public var openFinderWhenDone: Bool {
        didSet { defaults.set(openFinderWhenDone, forKey: Keys.openFinderWhenDone) }
    }

    @Published public var maxConcurrentJobs: Int {
        didSet { defaults.set(maxConcurrentJobs, forKey: Keys.maxConcurrentJobs) }
    }

    @Published public var onlySceneType: Bool {
        didSet { defaults.set(onlySceneType, forKey: Keys.onlySceneType) }
    }

    @Published public var confirmBeforeStart: Bool {
        didSet { defaults.set(confirmBeforeStart, forKey: Keys.confirmBeforeStart) }
    }

    /// 仅导出图片模式：解包到临时目录，只把正常层 / X-Ray 层复制到 imageExportRoot，然后清理临时文件
    @Published public var exportImagesOnly: Bool {
        didSet { defaults.set(exportImagesOnly, forKey: Keys.exportImagesOnly) }
    }

    @Published public var imageExportRoot: URL {
        didSet { defaults.set(imageExportRoot.path, forKey: Keys.imageExportRoot) }
    }

    @Published public var sceneImageContent: SceneImageContent {
        didSet { defaults.set(sceneImageContent.rawValue, forKey: Keys.sceneImageContent) }
    }

    private let defaults: UserDefaults
    @Published public var imageConflictPolicy: ImageConflictPolicy {
        didSet { defaults.set(imageConflictPolicy.rawValue, forKey: Keys.imageConflictPolicy) }
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        imageConflictPolicy = defaults.string(forKey: Keys.imageConflictPolicy).flatMap(ImageConflictPolicy.init(rawValue:)) ?? .keepBoth
        let saved = defaults.string(forKey: Keys.sceneImageContent).flatMap(SceneImageContent.init(rawValue:))
        // Preserve sessions that used the old implicit default of both. Reading
        // defaults must not write a value or bypass the first-run consent screen.
        let upgraded = defaults.object(forKey: Keys.exportImagesOnly) != nil ||
            defaults.bool(forKey: Keys.completedFirstRun)
        sceneImageContent = saved?.exportChoice ?? (upgraded ? .both : .complete)

        let home = FileManager.default.homeDirectoryForCurrentUser

        libraryRoot = defaults.string(forKey: Keys.libraryRoot).map { URL(fileURLWithPath: $0) }
            ?? LibraryScanner.defaultRoot
        outputRoot = defaults.string(forKey: Keys.outputRoot).map { URL(fileURLWithPath: $0) }
            ?? home.appendingPathComponent("Pictures/MirageExtracted", isDirectory: true)

        overwrite = defaults.object(forKey: Keys.overwrite) as? Bool ?? false
        convertTextures = defaults.object(forKey: Keys.convertTextures) as? Bool ?? true
        copyProjectFiles = defaults.object(forKey: Keys.copyProjectFiles) as? Bool ?? true
        flattenOutput = defaults.object(forKey: Keys.flattenOutput) as? Bool ?? false
        openFinderWhenDone = defaults.object(forKey: Keys.openFinderWhenDone) as? Bool ?? false
        maxConcurrentJobs = defaults.object(forKey: Keys.maxConcurrentJobs) as? Int ?? 1
        onlySceneType = defaults.object(forKey: Keys.onlySceneType) as? Bool ?? false
        confirmBeforeStart = defaults.object(forKey: Keys.confirmBeforeStart) as? Bool ?? true
        exportImagesOnly = true
        imageExportRoot = defaults.string(forKey: Keys.imageExportRoot).map { URL(fileURLWithPath: $0) }
            ?? home.appendingPathComponent("Pictures/MirageImages", isDirectory: true)
    }

    public var hasCompletedFirstRun: Bool { defaults.bool(forKey: Keys.completedFirstRun) }

    public func needsFirstRunGuide(hasUseHistory: Bool = false) -> Bool {
        guard !hasCompletedFirstRun, !hasUseHistory else { return false }
        // 已使用旧版的用户保留现有流程。只有实际保存的设置才参与判断。
        return ![Keys.libraryRoot, Keys.outputRoot, Keys.imageExportRoot, Keys.exportImagesOnly,
                 Keys.sceneImageContent, Keys.imageConflictPolicy].contains { defaults.object(forKey: $0) != nil }
    }

    public func completeFirstRun(with choices: FirstRunChoices) {
        libraryRoot = choices.libraryRoot
        outputRoot = choices.outputRoot
        imageExportRoot = choices.imageExportRoot
        exportImagesOnly = true
        sceneImageContent = choices.sceneImageContent.exportChoice
        imageConflictPolicy = choices.imageConflictPolicy
        defaults.set(true, forKey: Keys.completedFirstRun)
    }

    public func makeRequest(for item: WallpaperItem) -> ExtractRequest? {
        guard let pkg = item.pkgURL else { return nil }
        return ExtractRequest(
            input: pkg,
            outputDirectory: OutputLayout.outputDirectory(for: item, root: outputRoot),
            overwrite: overwrite,
            convertTextures: convertTextures,
            copyProjectFiles: copyProjectFiles && !flattenOutput,
            flatten: flattenOutput
        )
    }

    private enum Keys {
        static let libraryRoot = "pkd.libraryRoot"
        static let outputRoot = "pkd.outputRoot"
        static let overwrite = "pkd.overwrite"
        static let convertTextures = "pkd.convertTextures"
        static let copyProjectFiles = "pkd.copyProjectFiles"
        static let flattenOutput = "pkd.flattenOutput"
        static let openFinderWhenDone = "pkd.openFinderWhenDone"
        static let maxConcurrentJobs = "pkd.maxConcurrentJobs"
        static let onlySceneType = "pkd.onlySceneType"
        static let confirmBeforeStart = "pkd.confirmBeforeStart"
        static let exportImagesOnly = "pkd.exportImagesOnly"
        static let imageExportRoot = "pkd.imageExportRoot"
        static let sceneImageContent = "pkd.sceneImageContent"
        static let imageConflictPolicy = "pkd.imageConflictPolicy"
        static let completedFirstRun = "pkd.completedFirstRun"
    }
}
