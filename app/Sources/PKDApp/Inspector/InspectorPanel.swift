import SwiftUI

/// 右侧详情面板。开发副本可在同一区域查看诊断日志。
struct InspectorPanel: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        Group {
            if DevelopmentEnvironment.isDevelopment,
               UserDefaults.standard.string(forKey: "pkd.debug.inspectorTab") == "logs" {
                developmentPanel
            } else {
                DetailInspector()
            }
        }
        .pkdWorkspacePanel()
        .padding(PKD.Space.xxs)
    }

    private var developmentPanel: some View {
        VStack(spacing: 0) {
            header
            Divider()

            switch model.inspectorTab {
            case .detail:
                DetailInspector()
            case .logs:
                LogInspector()
            }
        }
    }

    private var header: some View {
        HStack(spacing: PKD.Space.xs) {
            PKDChoicePicker(title: "面板", selection: $model.inspectorTab,
                            options: [.detail, .logs], label: { $0 == .detail ? "详情" : "日志" }, showsTitle: false)
            .fixedSize()

            Spacer(minLength: PKD.Space.xs)

            if model.inspectorTab == .logs {
                Button {
                    model.logController.clear()
                } label: {
                    Label("清空", systemImage: "trash")
                }
                .labelStyle(.iconOnly)
                .pkdPillButton()
                .controlSize(.small)
                .disabled(!model.logController.hasContent)
                .help("清空日志显示")
            }
        }
        .padding(.horizontal, PKD.Space.s)
        .padding(.vertical, PKD.Space.xs)
    }
}
