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
                Text("队列已暂停。点击「继续」启动等候中的任务。").font(.callout).padding(.horizontal)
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

            if model.queue.jobs.isEmpty && model.queue.recoveryCount > 0 {
                Spacer()
            } else if model.queue.jobs.isEmpty {
                ContentUnavailableView {
                    Label("队列为空", systemImage: "tray")
                } description: {
                    Text("在素材库选中壁纸，点击「导出」或按 ⌘↩。")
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
            if model.queue.isPaused || model.queue.canPause {
                Button(model.queue.isPaused ? "继续" : "暂停队列") {
                    if model.queue.isPaused { model.queue.resume() } else { model.queue.pause() }
                }
                .help("暂停等候中的任务，当前任务继续完成")
            }
            if model.queue.retryableFailedCount > 0 {
                Button("重试失败项") { model.queue.retryAllFailed() }
            }
            if model.queue.jobs.contains(where: { $0.state.isTerminal }) {
                Button("清除已结束") { model.queue.removeFinished() }
                    .help("仅移除队列记录，保留已导出的文件")
            }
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
                    .font(.callout)
                    .foregroundStyle(PKD.Palette.secondary)

                Spacer()

                Text(job.queueStatus)
                    .fixedSize()
                    .font(.callout.weight(.medium))
                    .foregroundStyle(PKD.Palette.ink)
            }

            if job.state.isRunning {
                progressRow
            } else if let summary = job.resultSummary {
                Text(summary).font(.callout).foregroundStyle(PKD.Palette.secondary)
            }
            if let note = job.queueNote {
                Text(note).font(.callout).foregroundStyle(PKD.Palette.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !job.exportDetails.isEmpty {
                DisclosureGroup("查看详情") {
                    Text(job.exportDetails.joined(separator: "\n"))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                }.font(.callout)
            }

            HStack(spacing: PKD.Space.xs) {
                if job.state.canCancel {
                    Button("取消") { model.queue.cancel(job.id) }
                        .font(.callout)
                } else if job.canRetry {
                    Button("重试") { model.queue.retry(job.id) }
                        .font(.callout)
                }

                if let directory = job.resultDirectory {
                    Button("查看图片") {
                        model.exportGallery = ExportGalleryRequest(title: job.item.title, directory: directory)
                    }
                    .font(.callout)
                    // 这里只做「在 Finder 中定位」，与详情页的「打开输出」区分开
                    Button("在 Finder 中显示") {
                        model.revealInFinder(directory)
                    }
                    .font(.callout)

                    if job.imageExportDestination == nil, model.canExportSceneImages(for: job.item) {
                        Button(model.settings.sceneImageContent.actionTitle) {
                            model.requestExtraction(for: [job.item])
                        }
                        .font(.callout)
                    }
                }

                Spacer()

                if job.startedAt != nil {
                    Text(job.durationText).font(.callout).foregroundStyle(PKD.Palette.secondary)
                }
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
        guard state == .succeeded, let sceneReport, !sceneReport.originalPassthrough,
              let result = exportedImages, let filename = result.sceneFilename,
              result.files.contains(filename) else { return nil }
        if sceneReport.tileSummary != nil { return "拼接位置由接缝推断，请核对画面。" }
        return "静态图保留所选画面，不播放动画或交互效果。"
    }

    var outputSummary: String? {
        guard state == .succeeded, let output = exportedImages, output.isEmpty else { return nil }
        if output.duplicateCount > 0 { return "已去重" }
        if output.filteredCount > 0 { return "无匹配图片" }
        return nil
    }

    var queueStatus: String {
        switch state {
        case .inspecting: return "准备中"
        case .running: return imageExportDestination == nil ? "解包中" : "导出中"
        case .partial: return "部分完成"
        case .failed: return "失败"
        case .succeeded:
            if let outputSummary { return outputSummary }
            return staticImageNote == nil ? "已完成" : "已完成 · 静态图"
        default: return state.label
        }
    }

    /// Keep actionable information in the row, put engine diagnostics behind disclosure.
    var queueNote: String? {
        switch state {
        case .failed:
            if missingScene { return "无法生成整图。请在包预览中查看可用素材。" }
            return canRetry ? "导出失败。请检查文件和保存位置后重试。" : "无法处理此壁纸包，请查看详情。"
        case .partial:
            if missingScene { return "未生成整图。已保存可用的图片散件。" }
            if let count = report?.missingEntries.count, count > 0 { return "包内有 \(count) 项未保存，请查看详情。" }
            return canRetry ? "部分文件未保存，可以重试。" : "部分内容未能保存，请查看详情。"
        case .succeeded:
            if let output = exportedImages, outputSummary == nil,
               output.sceneFilename != nil, sceneImageContent == .both,
               output.files.count + output.skippedFiles.count == 1 {
                return "包内没有其他可导出的图片散件。"
            }
            if sceneReport?.tileSummary != nil { return staticImageNote }
            if previewComparison?.status == .different { return previewComparison?.summary }
            return nil
        default: return nil
        }
    }

    var resultSummary: String? {
        guard resultDirectory != nil else { return nil }
        guard let result = exportedImages else { return report.map { "输出 \($0.outputFileCount) 个文件" } }
        var parts = [String]()
        if result.sceneFilename != nil {
            parts.append("已保存 1 张整图")
            if result.files.count > 1 { parts.append("\(result.files.count - 1) 张散件") }
        } else if !result.files.isEmpty {
            parts.append("已保存 \(result.files.count) 张图片")
        }
        if !result.skippedFiles.isEmpty { parts.append("已跳过 \(result.skippedFiles.count) 张") }
        if result.sceneFilename != nil, let sceneReport, sceneReport.outputWidth > 0 {
            parts.append("\(sceneReport.outputWidth) × \(sceneReport.outputHeight)")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    var exportDetails: [String] {
        guard state.isTerminal else { return [] }
        var lines: [String] = []
        if let report = sceneReport { lines.append(report.summary) }
        if let note = staticImageNote, sceneReport?.tileSummary == nil { lines.append(note) }
        if let comparison = previewComparison, comparison.status != .unavailable {
            lines.append(comparison.summary + " · " + comparison.detail)
        }
        if !xray.isEmpty { lines.append("已分离 X-Ray 图片") }
        if let result = exportedImages {
            if result.filteredCount > 0 { lines.append("筛除 \(result.filteredCount) 张") }
            if result.duplicateCount > 0 { lines.append("去重 \(result.duplicateCount) 张") }
        }
        if let report {
            if report.entriesSkipped > 0 { lines.append("解包时跳过 \(report.entriesSkipped) 项") }
            if !report.missingEntries.isEmpty { lines.append("未保存：\(report.missingEntries.prefix(5).joined(separator: "、"))") }
        }
        if automaticRetryCount > 0 { lines.append("自动重试 \(automaticRetryCount) 次") }
        if case .failed(let cause) = state { lines.append(cause) }
        for warning in warnings.prefix(5) where !lines.contains(warning) && warning != queueNote {
            lines.append(warning)
        }
        if warnings.count > 5 { lines.append("另有 \(warnings.count - 5) 条提示，请查看日志。") }
        return lines
    }
}
