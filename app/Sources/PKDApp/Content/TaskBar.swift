import SwiftUI
import PKDKit

/// 素材库的导出入口与任务进度共用一个浮动操作栏。
struct TaskBar: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        let activeJobs = model.queue.jobs.filter { !$0.state.isTerminal }
        let isLibrary = model.nav.isLibrary
        if isLibrary || !activeJobs.isEmpty {
            HStack(spacing: PKD.Space.xs) {
                if let job = activeJobs.first {
                    TaskProgress(job: job, count: activeJobs.count)
                } else {
                    selectionSummary
                }

                Spacer(minLength: 0)

                if isLibrary {
                    Picker("每张壁纸的导出内容", selection: Binding(
                        get: { model.settings.sceneImageContent.exportChoice },
                        set: { model.setExportChoice($0) }
                    )) {
                        ForEach(SceneImageContent.exportChoices, id: \.self) { content in
                            Text(content.shortLabel).tag(content).help(content.title)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .accessibilityLabel("每张壁纸的导出内容")
                    .fixedSize()
                    .disabled(model.pendingConfirm != nil)
                    exportButton
                } else {
                    Button("取消") { model.queue.cancelAll() }
                        .pkdPillButton()
                        .controlSize(.regular)
                        .accessibilityLabel("取消全部任务")
                    queueButton
                }
            }
            .padding(.leading, 14)
            .padding(.trailing, 8)
            .frame(height: 58)
            .frame(maxWidth: 668)
            .background {
                // 压低下层图片和标题的干扰，让操作栏保持清晰。
                Capsule().fill(PKD.Palette.card.opacity(0.84)).allowsHitTesting(false)
            }
            .pkdGlass(in: Capsule(), clear: true)
            .padding(.horizontal, PKD.Layout.pageInset)
            .padding(.top, PKD.Space.xs)
            .padding(.bottom, PKD.Space.s)
            .frame(maxWidth: .infinity)
        }
    }

    private var selectionSummary: some View {
        let count = model.extractableSelection.count
        return HStack(spacing: PKD.Space.xs) {
            Image(systemName: "photo.stack")
                .font(.system(size: 19, weight: .medium))
                .foregroundStyle(PKD.Palette.accent)
                .frame(width: 30)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                if let item = model.focusedItem, count == 1 {
                    Text(item.title)
                    Text("已选 1 张壁纸")
                        .font(.caption)
                        .foregroundStyle(PKD.Palette.secondary)
                } else {
                    Text(count == 0 ? "选择壁纸后即可导出" : "已选 \(count) 张壁纸")
                }
            }
            .font(.callout.weight(.medium))
            .lineLimit(1)
        }
    }

    private var exportButton: some View {
        let count = model.extractableSelection.count
        let none = model.visibleExportSelection.isEmpty ? "导出" : "已入队"
        return Button(count == 0 ? none : "导出 \(count) 张") {
            model.requestExtraction()
        }
        .pkdPillButton(prominent: true)
        .help("按选定的方式导出（⌘↩）")
        .fixedSize()
        .disabled(count == 0)
    }

    private var queueButton: some View {
        Button {
            model.nav = .queue
        } label: {
            Label("查看队列", systemImage: "tray.full")
                .labelStyle(.iconOnly)
                .font(.system(size: 15, weight: .medium))
                .frame(width: PKD.Control.height, height: PKD.Control.height)
                .pkdGlass(in: Circle(), interactive: true, clear: true)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help("查看队列")
    }
}

/// 进度由当前任务刷新，网格和操作栏的其他控件保持稳定。
private struct TaskProgress: View {
    @ObservedObject var job: ExtractJob
    let count: Int

    var body: some View {
        HStack(spacing: PKD.Space.xs) {
            indicator.frame(width: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text("正在处理 \(count) 项")
                    .font(.callout.weight(.semibold))
                Text(job.item.title)
                    .font(.caption)
                    .foregroundStyle(PKD.Palette.secondary)
                    .lineLimit(1)
            }
        }
    }

    @ViewBuilder
    private var indicator: some View {
        if let fraction = job.progress.fraction {
            ZStack {
                Circle().strokeBorder(PKD.Palette.hairline, lineWidth: 3)
                Circle()
                    .trim(from: 0, to: max(0.02, fraction))
                    .stroke(PKD.Palette.accent, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            .frame(width: 22, height: 22)
            .accessibilityLabel("当前任务进度")
            .accessibilityValue(fraction.formatted(.percent.precision(.fractionLength(0))))
        } else {
            ProgressView().controlSize(.small)
        }
    }
}
