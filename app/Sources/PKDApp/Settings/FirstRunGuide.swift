import AppKit
import PKDKit
import SwiftUI

@MainActor
struct FirstRunGuide: View {
    @ObservedObject var model: AppModel
    @EnvironmentObject private var appearance: AppearanceSettings

    private var showsSettings: Bool { model.firstRunStep == .setup }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: PKD.Space.l) {
                    header
                    if showsSettings { setupChoices } else { accessDetails }
                }
                .frame(maxWidth: 640, alignment: .leading)
                .padding(PKD.Space.xl)
                .frame(maxWidth: .infinity)
            }
            Divider()
            footer
                .frame(maxWidth: 640)
                .padding(.horizontal, PKD.Space.xl)
                .padding(.vertical, PKD.Space.m)
                .frame(maxWidth: .infinity)
        }
        .tint(appearance.accentColor)
        .frame(minWidth: 620, minHeight: 500)
    }

    private var header: some View {
        HStack(spacing: PKD.Space.m) {
            Image(systemName: showsSettings ? "slider.horizontal.3" : "lock.shield")
                .font(.system(size: 30, weight: .medium))
                .foregroundStyle(appearance.accentColor ?? Color.accentColor)
                .frame(width: 44)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: PKD.Space.xs) {
                Text(showsSettings ? "选择导出设置" : "开始使用 PKD")
                    .font(.largeTitle.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                Text(showsSettings ? "可以在设置里随时修改这些选择。" : "请先了解 PKD 需要访问的本机文件。")
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var accessDetails: some View {
        VStack(alignment: .leading, spacing: PKD.Space.m) {
            accessRow("素材目录与壁纸包", icon: "folder") {
                Text("PKD 读取素材目录和你导入的壁纸包，包括项目文件 `project.json`、项目指定的预览图和 `.pkg`。解包时会读取场景描述、贴图、模型及包内音视频。")
                Text("项目指定的预览可以在其他目录。遇到符号链接时，PKD 会访问链接指向的位置。")
                Text(model.firstRunChoices.libraryRoot.path)
                    .font(.caption.monospaced())
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
            }
            Divider()
            accessRow("导出目录与临时文件", icon: "photo.on.rectangle") {
                Text("PKD 在选定的目录保存产物，并读取已有文件名、图片信息和占用空间，用于重名处理、预览和存储管理。图片导出会使用临时目录。")
            }
            Divider()
            accessRow("本机记录", icon: "internaldrive") {
                Text("PKD 在本机保存设置、导出历史、缓存和任务日志。原始壁纸文件只读，素材在本机处理。")
            }
        }
    }

    private func accessRow<Detail: View>(_ title: String, icon: String, @ViewBuilder detail: () -> Detail) -> some View {
        HStack(alignment: .top, spacing: PKD.Space.m) {
            Image(systemName: icon)
                .foregroundStyle(.secondary)
                .frame(width: 24)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: PKD.Space.xs) {
                Text(title).font(.headline)
                detail()
                    .foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var setupChoices: some View {
        VStack(alignment: .leading, spacing: PKD.Space.m) {
            Picker("导出模式", selection: $model.firstRunChoices.exportImagesOnly) {
                Text("完整解包").tag(false)
                Text("仅导出图片").tag(true)
            }
            .pickerStyle(.segmented)
            Text(model.firstRunChoices.exportImagesOnly ? "将所选图片保存到图片目录。" : "保留贴图、模型及其他包内文件。")
                .font(.callout)
                .foregroundStyle(.secondary)

            Picker("场景导出内容", selection: $model.firstRunChoices.sceneImageContent) {
                ForEach(SceneImageContent.allCases, id: \.self) { content in
                    Text(content.title).tag(content)
                }
            }
            .pickerStyle(.segmented)
            Text("用于「仅导出图片」模式和场景导出按钮。整图采用静态拼接。")
                .font(.callout)
                .foregroundStyle(.secondary)

            Picker("重复图片", selection: $model.firstRunChoices.imageConflictPolicy) {
                ForEach(ImageConflictPolicy.allCases, id: \.self) { policy in
                    Text(policy.title).tag(policy)
                }
            }
            Divider()
            directoryRow("素材目录", choice: $model.firstRunChoices.libraryRoot)
            directoryRow("完整解包目录", choice: $model.firstRunChoices.outputRoot)
            directoryRow("图片目录", choice: $model.firstRunChoices.imageExportRoot)
        }
    }

    private func directoryRow(_ title: String, choice: Binding<URL>) -> some View {
        HStack(spacing: PKD.Space.m) {
            VStack(alignment: .leading, spacing: PKD.Space.xxs) {
                Text(title).font(.headline)
                Text(choice.wrappedValue.path)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .truncationMode(.middle)
            }
            Spacer(minLength: PKD.Space.s)
            Button("选择…") {
                let panel = NSOpenPanel()
                panel.canChooseDirectories = true
                panel.canChooseFiles = false
                panel.canCreateDirectories = true
                panel.allowsMultipleSelection = false
                panel.directoryURL = choice.wrappedValue
                panel.prompt = "选择\(title)"
                if panel.runModal() == .OK, let url = panel.url { choice.wrappedValue = url }
            }
            .accessibilityLabel("选择\(title)")
        }
    }

    private var footer: some View {
        HStack {
            if showsSettings {
                Button("返回") { model.returnToFileAccess() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("完成并打开素材库") { model.completeFirstRun() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            } else {
                Button("不同意并退出") { NSApplication.shared.terminate(nil) }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("同意并继续") { model.agreeToFileAccess() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
        }
    }
}
