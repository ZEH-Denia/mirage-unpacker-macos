import SwiftUI
import PKDKit

struct LibraryFilterBar: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var appearance: AppearanceSettings
    @EnvironmentObject private var accessibility: AccessibilitySettings

    var body: some View {
        VStack(alignment: .leading, spacing: PKD.Space.xs) {
            HStack(spacing: PKD.Space.xs) {
                sortMenu
                    .disabled(model.filter == .recent)

                Picker("导出状态", selection: $model.exportFilter) {
                    ForEach(AppModel.ExportFilter.allCases) { status in Text(status.title).tag(status) }
                }.labelsHidden().fixedSize()
                Toggle(isOn: $model.onlyXRay) {
                    Label("仅看 X-Ray", systemImage: model.onlyXRay ? "eye.fill" : "eye")
                        .font(.callout.weight(.medium))
                        .padding(.horizontal, PKD.Control.hPadding)
                        .frame(height: PKD.Control.height)
                        .background {
                            if model.onlyXRay { Capsule().fill(PKD.Palette.accent.opacity(0.10)) }
                        }
                        .pkdGlass(in: Capsule(), interactive: true, clear: true)
                        .contentShape(Capsule())
                }
                .toggleStyle(.button)
                .buttonStyle(.plain)
                .fixedSize()

                Spacer(minLength: 0)
                Button { appearance.showThumbnails.toggle() } label: {
                    Label(appearance.showThumbnails ? "切换为列表" : "切换为网格",
                          systemImage: appearance.showThumbnails ? "list.bullet" : "square.grid.2x2")
                }.labelStyle(.iconOnly)
                if appearance.showThumbnails && model.layout == .wide { densityButton }
            }

            if model.onlyXRay {
                xrayScanNotice
            }
        }
        .padding(.horizontal, PKD.Layout.libraryInset)
        .padding(.vertical, PKD.Space.xs)
    }

    @ViewBuilder
    private var xrayScanNotice: some View {
        switch model.engineStatus {
        case .missing, .broken:
            Text("暂时无法检查 X-Ray 壁纸。")
                .font(.caption).foregroundStyle(PKD.Palette.secondary)
        case .unknown, .ok:
            if model.isScanning || model.xrayStatus.values.contains(where: XRayFilter.pending.matches) {
                Label("正在检查 X-Ray 壁纸…", systemImage: "hourglass")
                    .font(.caption).foregroundStyle(PKD.Palette.secondary)
            } else if model.xrayStatus.values.contains(where: XRayFilter.failed.matches) {
                Text("部分壁纸无法检查，已显示可识别的结果。")
                    .font(.caption).foregroundStyle(PKD.Palette.secondary)
            }
        }
    }

    private var sortMenu: some View {
        Menu {
            ForEach(LibrarySort.allCases) { sort in
                Button {
                    let animation = appearance.reducesMotion(system: accessibility.reduceMotion)
                        ? nil : Animation.snappy(duration: 0.24)
                    withAnimation(animation) { model.sort = sort }
                } label: {
                    if model.sort == sort {
                        Label(sort.label, systemImage: "checkmark")
                    } else {
                        Text(sort.label)
                    }
                }
            }
        } label: {
            Label("排序：\(model.sort.shortLabel)", systemImage: "arrow.up.arrow.down")
                .font(.callout.weight(.medium))
        }
        .menuStyle(.borderlessButton)
        .controlSize(.large)
        .fixedSize()
        .padding(.horizontal, PKD.Control.hPadding)
        .frame(height: PKD.Control.height)
        .pkdGlass(in: Capsule(), interactive: true, clear: true)
        .help("排序方式（会记住，下次启动沿用）")
    }

    private var densityButton: some View {
        let standard = appearance.density == .standard
        return Button {
            appearance.density = standard ? .compact : .standard
        } label: {
            Label("网格密度", systemImage: standard ? "square.grid.2x2" : "square.grid.3x3")
                .labelStyle(.iconOnly)
                .font(.system(size: 14, weight: .medium))
                .frame(width: PKD.Control.height, height: PKD.Control.height)
                .pkdGlass(in: Circle(), interactive: true, clear: true)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(appearance.density.label)
        .help(standard ? "切换到紧凑网格" : "切换到标准网格")
    }
}
