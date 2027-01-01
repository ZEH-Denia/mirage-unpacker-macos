import Foundation
import PKDKit

// Offscreen integration: real JobQueue + TemporaryOutputs leases.
// Usage: fault-jobqueue-temp-tests <scratch-dir> <fake-engine>

@main
struct JobQueueTempTests {
    static var failures: [String] = []
    static func check(_ name: String, _ condition: @autoclosure () -> Bool, _ detail: @autoclosure () -> String = "") {
        if condition() { print("  PASS \(name)") }
        else { print("  FAIL \(name)\(detail().isEmpty ? "" : " — \(detail())")"); failures.append(name) }
    }
    static func item(pkg: URL) -> WallpaperItem {
        let size = (try? pkg.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
        return WallpaperItem(id: "verify-temp", folderURL: pkg.deletingLastPathComponent(),
                             title: "临时目录验证", type: "scene", previewURL: nil,
                             pkgURL: pkg, contentRating: "", tags: [], pkgSize: size, issue: nil)
    }
    static func sleep(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1_000_000_000)) }

    @MainActor
    static func main() async {
        let args = CommandLine.arguments
        guard args.count >= 5 else { print("usage: <scratch> <fake-engine> <pkg> <single-tex>"); exit(2) }
        let base = URL(fileURLWithPath: args[1], isDirectory: true)
        let engine = URL(fileURLWithPath: args[2])
        let pkg = URL(fileURLWithPath: args[3])
        let tempRoot = TemporaryOutputs.root(base: base)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }

        let suite = "verify.temp.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let settings = SettingsStore(defaults: defaults)
        settings.outputRoot = base.appendingPathComponent("out")
        settings.exportImagesOnly = true
        settings.openFinderWhenDone = false
        settings.confirmBeforeStart = false
        let log = LogSink(logDirectory: base.appendingPathComponent("logs"))
        let queue = JobQueue(engineURL: nil, log: log, temporaryBase: base)
        queue.concurrency = 1
        let jobs = queue.enqueue(items: [item(pkg: pkg)], settings: settings,
                                 imageExportDestination: base.appendingPathComponent("images"))
        guard let job = jobs.first else { check("enqueue", false); exit(1) }

        let firstDirectory = job.outputDirectory
        check("captured root is the image destination", job.capturedOutputRoot == base.appendingPathComponent("images"))
        for _ in 0..<50 {
            if job.state.isTerminal { break }
            await sleep(0.1)
        }
        check("first attempt fails without engine", queue.failedCount == 1)
        check("failure releases temp lease", !FileManager.default.fileExists(atPath: firstDirectory.path))

        check("failure and partial completion can be retried",
              job.state.canRetry && JobState.partial(warningCount: 1).canRetry && !JobState.succeeded.canRetry)
        queue.engineURL = engine
        queue.retry(job.id)

        queue.concurrency = 2
        let pending = queue.enqueue(items: Array(repeating: item(pkg: pkg), count: 31), settings: settings,
                                    imageExportDestination: base.appendingPathComponent("images"))
        check("queued jobs can be cancelled and have no leases",
              pending.count == 31 && pending.allSatisfy { $0.state == .queued && $0.state.canCancel && $0.temporaryOutput == nil })
        check("one target has one active lease despite concurrency",
              queue.activeCount == 1 && (try? FileManager.default.contentsOfDirectory(atPath: tempRoot.path).count) == 1)
        queue.cancel(pending[0].id)
        check("cancel just one pending job", pending[0].state == .cancelled && pending[1].state == .queued)
        var waited = 0.0
        while waited < 5 {
            if let entries = try? FileManager.default.contentsOfDirectory(atPath: tempRoot.path),
               let dir = entries.first {
                let dirURL = tempRoot.appendingPathComponent(dir)
                let marker = dirURL.appendingPathComponent(TemporaryOutputs.markerName)
                let lock = dirURL.appendingPathComponent(TemporaryOutputs.lockName)
                check("retry uses fresh temp directory", job.outputDirectory != firstDirectory && job.outputDirectory.path == dirURL.appendingPathComponent("payload").path)
                check("retried job has owner marker", FileManager.default.fileExists(atPath: marker.path))
                check("retried job has lock file", FileManager.default.fileExists(atPath: lock.path))
                let owner = (try? Data(contentsOf: marker)).flatMap { try? JSONDecoder().decode(TemporaryOutputs.Owner.self, from: $0) }
                check("owner marker instance", owner?.instanceID == queue.instanceID && owner?.pid == getpid())
                break
            }
            await sleep(0.1); waited += 0.1
        }
        check("active temp dir observed", !((try? FileManager.default.contentsOfDirectory(atPath: tempRoot.path)) ?? []).isEmpty)
        check("job active before cancel", !job.state.isTerminal, "state \(job.state.label)")

        queue.cancelAll()
        var cancelWait = 0.0
        while !job.state.isTerminal, cancelWait < 10 {
            await sleep(0.1); cancelWait += 0.1
        }
        check("cancel terminal", job.state == .cancelled, "state \(job.state.label)")
        let residual = (try? FileManager.default.contentsOfDirectory(atPath: tempRoot.path)) ?? []
        check("cancel releases temp lease", residual.isEmpty, "residual \(residual)")
        // 使用随仓库提供的合成场景与实际引擎，先阻挡目标目录再重试。
        let fm = FileManager.default
        let real = pkg.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("bin/repkg")
        queue.engineURL = real
        let images = base.appendingPathComponent("blocked")
        let target = images.appendingPathComponent(OutputLayout.folderName(for: job.item, sceneImages: .parts))
        do {
            try fm.createDirectory(at: images, withIntermediateDirectories: true)
            try Data("occupied".utf8).write(to: target)
            let blocked = queue.enqueue(items: [job.item], settings: settings,
                                        imageExportDestination: images, sceneImageContent: .parts)[0]
            for _ in 0..<200 where !blocked.state.isTerminal { await sleep(0.05) }
            let failed: Bool
            if case .failed = blocked.state { failed = true } else { failed = false }
            check("zero usable images is failure even after successful extraction",
                  failed && blocked.report?.verdict.isSuccess == true && blocked.resultDirectory == nil)
            try fm.removeItem(at: target)
            queue.retry(blocked.id)
            for _ in 0..<200 where !blocked.state.isTerminal { await sleep(0.05) }
            check("retry saves both fixture textures", blocked.exportedImages?.files.count == 2)
            check("private lease files excluded from images", (try? fm.contentsOfDirectory(atPath: target.path).count) == 2)
        } catch {
            check("blocked export fixture", false, error.localizedDescription)
        }
        settings.convertTextures = false
        let single = queue.enqueue(items: [item(pkg: URL(fileURLWithPath: args[4]))], settings: settings,
                                   imageExportDestination: base.appendingPathComponent("single"), sceneImageContent: .both)[0]
        for _ in 0..<200 where !single.state.isTerminal { await sleep(0.05) }
        check("single TEX is converted in both mode even when full extraction keeps TEX",
              single.state == .succeeded && single.exportedImages?.files.contains("simple.png") == true &&
              single.exportedImages?.sceneFilename != nil && single.exportedImages?.files.count == 2 && !settings.convertTextures,
              single.state.label)
        defaults.removePersistentDomain(forName: suite)
        if failures.isEmpty { print("ALL JOBQUEUE TEMP TESTS PASSED") }
        else { print("FAILURES: \(failures.joined(separator: ", "))"); exit(1) }
    }
}
