import SwiftUI
import PKDKit

private final class QueueDisplayOptions: ObservableObject {
    enum Filter: String, CaseIterable {
        case all = "全部", active = "未结束", attention = "需处理", finished = "已结束"
        func matches(_ state: JobState) -> Bool {
            switch self {
            case .all: return true
            case .active: return !state.isTerminal
            case .attention:
                if case .failed = state { return true }
                if case .partial = state { return true }
                return false
            case .finished: return state.isTerminal
            }
        }
    }
    @Published var filter: Filter = .all
}

struct JobQueueView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var appearance: AppearanceSettings
    @StateObject private var display = QueueDisplayOptions()
    private var visibleJobs: [ExtractJob] { model.queue.jobs.filter { display.filter.matches($0.state) } }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            if let message = model.queue.recoveryError {
                Text(message).foregroundStyle(.orange).padding(.horizontal)
            }
            if model.queue.recoveryCount > 0 {
                HStack {
                    Text("有 \(model.queue.recoveryCount) 个中断任务，将从未完成的任务开始。")
                    Button("恢复") { model.queue.restoreInterrupted() }
                    Button("放弃恢复") { model.queue.discardInterrupted() }
                }.padding()
            }
            if model.queue.isPaused {
                Text("已暂停新任务，正在执行的任务会继续完成。").font(.caption).padding(.horizontal)
            }
            if !model.queue.jobs.isEmpty || model.queue.isPaused {
                ViewThatFits(in: .horizontal) {
                    HStack {
                        filterPicker.fixedSize()
                        Spacer()
                        queueActions
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        filterPicker
                        HStack { queueActions; Spacer() }
                    }
                }
                .controlSize(.small)
                .padding(.horizontal, PKD.Layout.pageInset)
                .padding(.bottom, PKD.Space.s)
            }

            if model.queue.jobs.isEmpty {
                ContentUnavailableView {
                    Label("队列为空", systemImage: "tray")
                } description: {
                    Text("在主区选中壁纸，然后按 ⌘↩ 或点工具栏的解包按钮")
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if visibleJobs.isEmpty {
                ContentUnavailableView("没有符合条件的任务", systemImage: "line.3.horizontal.decrease.circle", description: Text("切换任务范围可以查看其他任务。"))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(visibleJobs) { job in
                        JobRow(job: job)
                    }
                }
                .listStyle(.inset)
                .scrollContentBackground(.hidden)
                .scrollIndicators(.hidden)
                .clipShape(RoundedRectangle(cornerRadius: PKD.Radius.panel))
                .pkdWorkspacePanel()
                .padding(.horizontal, PKD.Layout.libraryInset)
                .padding(.bottom, PKD.Space.m)
            }
        }
    }

    private var filterPicker: some View {
        PKDChoicePicker(title: "任务范围", selection: $display.filter,
                        options: QueueDisplayOptions.Filter.allCases, label: \.rawValue, showsTitle: false)
            .frame(maxWidth: 360)
    }

    private var queueActions: some View {
        Group {
            Button(model.queue.isPaused ? "继续" : "暂停队列") {
                if model.queue.isPaused { model.queue.resume() } else { model.queue.pause() }
            }
            Button("重试失败项") { model.queue.retryAllFailed() }
                .disabled(model.queue.failedCount == 0)
            Button("清除已结束") { model.queue.removeFinished() }
                .disabled(!model.queue.jobs.contains { $0.state.isTerminal })
        }
        .pkdPillButton()
    }

    private var header: some View {
        PageHeader(title: "队列", subtitle: summary, titleFont: appearance.pageTitleFont)
    }

    private var summary: String {
        let snapshot = QueueSummary(states: model.queue.jobs.map(\.state))
        return snapshot.total == 0 ? "共 0 个任务" : "共 \(snapshot.total) 项 · " + snapshot.description
    }
}

struct JobRow: View {
    @ObservedObject var job: ExtractJob
    @EnvironmentObject private var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: PKD.Space.xxs) {
            HStack(spacing: PKD.Space.xs) {
                statusIcon
                Text(job.item.title)
                    .font(.body.weight(.medium))
                    .lineLimit(1)
                Text(job.item.sizeText)
                    .font(.caption)
                    .foregroundStyle(PKD.Palette.secondary)

                Spacer()

                Text(statusLabel)
                    .font(.caption)
                    .foregroundStyle(PKD.Palette.ink)
            }

            if job.state.isRunning {
                progressRow
            } else if let report = job.report {
                summaryRow(report)
            }

            if let resultNote {
                Text(resultNote)
                    .font(.caption)
                    .foregroundStyle(PKD.Palette.secondary)
                    .lineLimit(2)
            }

            if !job.exportDetails.isEmpty {
                Text(job.exportDetails.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            }
            if !job.xray.isEmpty {
                StatusTag(
                    symbol: "eye",
                    text: "已分离 X-Ray 图片",
                    tint: .secondary
                )
                .lineLimit(1)
                .truncationMode(.middle)
            }

            if let export = job.exportedImages, !export.isEmpty {
                StatusTag(
                    symbol: "photo.stack",
                    text: "新增 \(export.files.count) 张 · 跳过 \(export.skippedFiles.count) 张",
                    tint: .secondary
                )
                .lineLimit(1)
                .truncationMode(.middle)
            }

            HStack(spacing: PKD.Space.xs) {
                if job.state.canCancel {
                    Button("取消") { model.queue.cancel(job.id) }
                        .font(.caption)
                } else if job.state.canRetry {
                    Button("重试") { model.queue.retry(job.id) }
                        .font(.caption)
                }

                if let directory = job.resultDirectory {
                    Button("查看图片") {
                        model.exportGallery = ExportGalleryRequest(title: job.item.title, directory: directory)
                    }
                    .font(.caption)
                    // 这里只做「在 Finder 中定位」，与详情页的「打开输出」区分开
                    Button("在 Finder 中显示") {
                        model.revealInFinder(directory)
                    }
                    .font(.caption)

                    if job.imageExportDestination == nil, model.canExportSceneImages(for: job.item) {
                        Button(model.settings.sceneImageContent.actionTitle) {
                            model.requestExtraction(for: [job.item])
                        }
                        .font(.caption)
                    }
                }

                Spacer()

                Text(job.durationText)
                    .font(.caption)
                    .foregroundStyle(PKD.Palette.tertiary)
            }
            .pkdPillButton()
            .controlSize(.small)
        }
        .padding(.vertical, PKD.Space.xxs)
        .accessibilityElement(children: .contain)
    }

    private var progressRow: some View {
        VStack(alignment: .leading, spacing: 3) {
            if let fraction = job.progress.fraction {
                ProgressView(value: fraction)
                    .progressViewStyle(.linear)
            } else {
                ProgressView()
                    .progressViewStyle(.linear)
            }

        }
    }

    private func summaryRow(_ report: ExtractReport) -> some View {
        HStack(spacing: PKD.Space.xs) {
            if job.imageExportDestination != nil {
                let count = job.exportedImages.map { $0.files.count + $0.skippedFiles.count } ?? 0
                Text("\(count) 张可用图片")
            } else {
                Text("\(report.outputFileCount) 个文件")
            }
            if report.entriesSkipped > 0 {
                Text("跳过 \(report.entriesSkipped)")
            }
            if !report.missingEntries.isEmpty {
                StatusTag(symbol: "exclamationmark.triangle.fill", text: "缺失 \(report.missingEntries.count)", tint: .orange)
            }
        }
        .font(.caption)
        .foregroundStyle(PKD.Palette.secondary)
    }

    private var statusLabel: String {
        if let output = job.outputSummary { return output }
        switch job.state {
        case .inspecting: return "准备中"
        case .running: return job.imageExportDestination == nil ? "解包中" : "导出中"
        case .partial: return job.staticImageNote == nil ? "部分完成" : "已合成静态图"
        case .failed: return "失败"
        default: return job.state.label
        }
    }

    private var resultNote: String? {
        switch job.state {
        case .failed:
            return job.imageExportDestination == nil ? "解包失败，可以重试。" : "无法导出图片，可以重试。"
        case .partial:
            if let missing = job.warnings.first(where: { $0.contains("未生成整图") }) { return missing }
            if let note = job.staticImageNote { return note }
            return job.resultDirectory == nil ? "部分内容未能保存。" : "部分内容未能保存，可以查看已保存的结果。"
        case .succeeded where job.outputSummary == nil:
            return job.warnings.first
        default:
            return nil
        }
    }

    private var statusIcon: some View {
        Group {
            switch job.state {
            case .queued:
                Image(systemName: "clock").foregroundStyle(PKD.Palette.secondary)
            case .inspecting, .running:
                Image(systemName: "arrow.triangle.2.circlepath").foregroundStyle(.blue)
            case .cancelling:
                Image(systemName: "stop.circle").foregroundStyle(.orange)
            case .succeeded:
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            case .partial:
                Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.yellow)
            case .failed:
                Image(systemName: "xmark.octagon.fill").foregroundStyle(.red)
            case .cancelled:
                Image(systemName: "minus.circle").foregroundStyle(PKD.Palette.secondary)
            }
        }
        .font(.callout)
    }
}

extension ExtractJob {
    var staticImageNote: String? {
        guard case .partial = state, report?.verdict == .success, warnings.count == 1,
              let sceneReport, let result = exportedImages, result.failures.isEmpty,
              let filename = result.sceneFilename, result.files.contains(filename) else { return nil }
        if sceneReport.tileSummary != nil { return "整图已保存。拼接位置由接缝推断，请核对画面。" }
        return "静态整图已保存。脚本、粒子和交互效果不随图片播放。"
    }

    var outputSummary: String? {
        guard case .succeeded = state, let output = exportedImages, output.isEmpty else { return nil }
        if output.duplicateCount > 0 { return "已去重" }
        if output.filteredCount > 0 { return "无匹配图片" }
        return nil
    }

    var exportDetails: [String] {
        var lines: [String] = []
        if let report = sceneReport { lines.append(report.summary) }
        if let comparison = previewComparison { lines.append(comparison.summary + " · " + comparison.detail) }
        if let result = exportedImages {
            if result.filteredCount > 0 { lines.append("筛除 \(result.filteredCount) 张") }
            if result.duplicateCount > 0 { lines.append("去重 \(result.duplicateCount) 张") }
        }
        if automaticRetryCount > 0 { lines.append("自动重试 \(automaticRetryCount) 次") }
        if case .failed(let cause) = state { lines.append(cause) }
        return lines
    }
}
