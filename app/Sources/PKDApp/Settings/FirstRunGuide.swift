import AppKit
import PKDKit
import SwiftUI

@MainActor
struct FirstRunGuide: View {
    @ObservedObject var model: AppModel
    @AccessibilityFocusState private var headingFocused: Bool

    private var showsSettings: Bool { model.firstRunStep == .setup }

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 8) {
                Image(systemName: showsSettings ? "photo.on.rectangle.angled" : "lock.shield")
                    .font(.system(size: 40, weight: .medium))
                    .foregroundStyle(.tint)
                    .accessibilityHidden(true)
                Text(showsSettings ? "设置素材库与导出" : "允许访问本机文件")
                    .font(.largeTitle.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityFocused($headingFocused)
                Text(showsSettings ? "以后可以在「设置」中更改这些选项。" : "壁纸在本机处理，原始文件只读。")
                    .foregroundStyle(.secondary)
            }
            .multilineTextAlignment(.center)
            .padding(.top, 24)

            Form {
                if showsSettings {
                    Section("文件夹") {
                        directoryRow(.library, choice: $model.firstRunChoices.libraryRoot)
                        directoryRow(.images, choice: $model.firstRunChoices.imageExportRoot)
                    }
                    Section("每张壁纸的导出内容") {
                        ExportContentPicker(selection: $model.firstRunChoices.sceneImageContent)
                    }
                } else {
                    Section {
                        accessRow("素材库", icon: "folder",
                                  detail: "读取所选目录中的壁纸、预览图和壁纸引用的其他文件。")
                        accessRow("导出与临时文件", icon: "square.and.arrow.down",
                                  detail: "将图片写入保存位置，导出时使用临时目录。读取已有文件名、图片信息和占用空间，用于处理同名图片、预览和管理存储空间。")
                        accessRow("本机记录", icon: "internaldrive",
                                  detail: "在本机保存设置、导出历史、缓存和任务日志。")
                    }
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)

            HStack {
                if showsSettings {
                    Button("返回") { model.returnToFileAccess() }
                        .keyboardShortcut(.cancelAction)
                    Spacer()
                    Button("完成并打开素材库") { model.completeFirstRun() }
                        .keyboardShortcut(.defaultAction)
                } else {
                    Button("不同意并退出") { NSApplication.shared.terminate(nil) }
                    Spacer()
                    Button("同意并继续") { model.agreeToFileAccess() }
                        .keyboardShortcut(.defaultAction)
                }
            }
            .controlSize(.large)
            .padding(.horizontal, 20)
            .padding(.bottom, 24)
        }
        .frame(maxWidth: 620, maxHeight: 504)
        .frame(minWidth: 600, maxWidth: .infinity, minHeight: 472, maxHeight: .infinity)
        .onChange(of: showsSettings) { _, _ in headingFocused = true }
    }

    private func accessRow(_ title: String, icon: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon)
                .font(.title3)
                .foregroundStyle(.tint)
                .frame(width: 24)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                Text(detail)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 3)
        .accessibilityElement(children: .combine)
    }

    private func directoryRow(_ type: SettingsActions.Folder, choice: Binding<URL>) -> some View {
        LabeledContent(type.title) {
            HStack(spacing: 12) {
                SettingsFolderLabel(type: type, url: choice.wrappedValue)
                Button("选择…") {
                    if let url = SettingsActions.chooseFolder(type, current: choice.wrappedValue) {
                        choice.wrappedValue = url
                    }
                }
                .accessibilityLabel("选择\(type.title)")
                .fixedSize()
            }
        }
    }
}
