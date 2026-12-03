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
                    exportControls
                }

                if !activeJobs.isEmpty {
                    Button("取消") { model.queue.cancelAll() }
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.capsule)
                        .controlSize(.small)
                        .accessibilityLabel("取消全部任务")
                }

                queueButton
            }
            .padding(.leading, 14)
            .padding(.trailing, 8)
            .frame(height: 58)
            .frame(maxWidth: 668)
            .pkdGlass(in: Capsule())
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
                .foregroundStyle(Color.accentColor)
                .frame(width: 30)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                if let item = model.focusedItem, count == 1 {
                    Text(item.title)
                    Text("已选 1 张壁纸")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text(count == 0 ? "选择壁纸后即可导出" : "已选 \(count) 张壁纸")
                }
            }
            .font(.callout.weight(.medium))
            .lineLimit(1)
        }
    }

    private var exportControls: some View {
        let count = model.extractableSelection.count
        let action = model.extractionActionTitle
        return HStack(spacing: 4) {
            Button(count == 0 ? action : "\(action) · \(count) 项") {
                model.requestExtraction()
            }
            .buttonStyle(PKDPillStyle(prominent: true))
            .help("执行默认操作（⌘↩）")

            Menu {
                ForEach(SceneImageContent.allCases, id: \.self) { content in
                    Button(content.actionTitle) {
                        model.requestExtraction(imageOnly: true, sceneImageContent: content)
                    }
                }
                Divider()
                Button("完整解包") { model.requestExtraction(imageOnly: false) }
            } label: {
                Label("选择本次导出方式", systemImage: "chevron.down")
                    .labelStyle(.iconOnly)
                    .font(.system(size: 12, weight: .semibold))
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .frame(width: 34, height: 34)
            .background(PKD.Palette.controlFill, in: Circle())
            .help("选择本次导出方式")
        }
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
                .frame(width: 34, height: 34)
                .background(PKD.Palette.controlFill, in: Circle())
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
                    .foregroundStyle(.secondary)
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
                    .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 3, lineCap: .round))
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
