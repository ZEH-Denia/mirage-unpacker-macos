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
                    Group {
                        if showsSettings { setupChoices } else { accessDetails }
                    }
                    .padding(PKD.Space.m)
                    .pkdWorkspacePanel()
                }
                .frame(maxWidth: 640, alignment: .leading)
                .padding(PKD.Space.xl)
                .frame(maxWidth: .infinity)
            }
            footer
                .frame(maxWidth: 640)
                .padding(.horizontal, PKD.Space.xl)
                .padding(.vertical, PKD.Space.m)
                .pkdWorkspacePanel()
                .padding(.horizontal, PKD.Space.m)
                .frame(maxWidth: .infinity)
                .padding(.bottom, PKD.Space.m)
        }
        .tint(appearance.accentColor)
        .frame(minWidth: 620, minHeight: 500)
        .background { PKDCanvas().ignoresSafeArea() }
        .toolbar {
            ToolbarItem(placement: .principal) {
                Color.clear.frame(width: 1, height: 1).accessibilityHidden(true)
            }
        }
        .toolbarBackground(.hidden, for: .windowToolbar)
    }

    private var header: some View {
        HStack(spacing: PKD.Space.m) {
            Image(systemName: showsSettings ? "slider.horizontal.3" : "lock.shield")
                .font(.system(size: 30, weight: .medium))
                .foregroundStyle(appearance.accentColor)
                .frame(width: 44)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: PKD.Space.xs) {
                Text(showsSettings ? "选择导出方式" : "开始使用 PKD")
                    .font(.largeTitle.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                Text(showsSettings ? "可以在设置里随时修改这些选择。" : "请先了解 PKD 需要访问的本机文件。")
                    .foregroundStyle(PKD.Palette.secondary)
            }
        }
    }

    private var accessDetails: some View {
        VStack(alignment: .leading, spacing: PKD.Space.m) {
            accessRow("素材目录与壁纸包", icon: "folder") {
                Text("PKD 会读取你选择的壁纸和预览图。有些壁纸会引用其他文件，PKD 也会读取这些文件。")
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
                .foregroundStyle(PKD.Palette.secondary)
                .frame(width: 24)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: PKD.Space.xs) {
                Text(title).font(.headline)
                detail()
                    .foregroundStyle(PKD.Palette.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var setupChoices: some View {
        VStack(alignment: .leading, spacing: PKD.Space.m) {
            Text("每张壁纸的导出内容").font(.headline)
            ExportContentPicker(selection: $model.firstRunChoices.sceneImageContent)
            Divider()
            directoryRow("素材目录", choice: $model.firstRunChoices.libraryRoot)
            directoryRow("图片保存位置", choice: $model.firstRunChoices.imageExportRoot)
        }
    }

    private func directoryRow(_ title: String, choice: Binding<URL>) -> some View {
        HStack(spacing: PKD.Space.m) {
            VStack(alignment: .leading, spacing: PKD.Space.xxs) {
                Text(title).font(.headline)
                Text(FileManager.default.displayName(atPath: choice.wrappedValue.path))
                    .font(.caption)
                    .foregroundStyle(PKD.Palette.secondary)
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
            .pkdPillButton()
        }
    }

    private var footer: some View {
        HStack {
            if showsSettings {
                Button("返回") { model.returnToFileAccess() }
                    .pkdPillButton()
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("完成并打开素材库") { model.completeFirstRun() }
                    .pkdPillButton(prominent: true)
                    .keyboardShortcut(.defaultAction)
            } else {
                Button("不同意并退出") { NSApplication.shared.terminate(nil) }
                    .pkdPillButton()
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("同意并继续") { model.agreeToFileAccess() }
                    .pkdPillButton(prominent: true)
                    .keyboardShortcut(.defaultAction)
            }
        }
    }
}
