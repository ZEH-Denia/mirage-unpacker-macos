import SwiftUI
import PKDKit

struct NavigationSidebar: View {
    @EnvironmentObject private var model: AppModel

    private enum Destination: Hashable {
        case route(NavItem)
        case location(String)
    }

    private var destination: Binding<Destination?> {
        Binding {
            if model.nav.isLibrary, let id = model.libraryFocus { return .location(id) }
            if model.nav.isLibrary && model.filteringSource { return nil }
            return .route(model.nav)
        } set: { value in
            switch value {
            case .route(.library(let filter)): model.navigateLibrary(filter)
            case .route(let route): model.nav = route
            case .location(let id): model.showLibrary(id)
            case nil: break
            }
        }
    }

    var body: some View {
        List(selection: destination) {
            Section("素材库") {
                ForEach(NavItem.libraryItems) { item in
                    Label(item.title, systemImage: item.icon).tag(Destination.route(item))
                }
            }
            Section {
                ForEach(model.librarySections) { section in
                    Label(section.title, systemImage: section.issue == nil ? "folder" : "folder.badge.questionmark")
                        .lineLimit(1)
                        .tag(Destination.location(section.id))
                        .help(section.issue ?? section.root.path)
                        .contextMenu {
                            Button("在 Finder 中显示") { model.revealInFinder(section.root) }
                                .disabled(section.issue != nil)
                            Button("管理素材库…") { model.openLibraryManagement() }
                        }
                }
                if model.importedCount > 0 {
                    Label("本地壁纸", systemImage: "folder")
                        .tag(Destination.route(.library(.local)))
                }
            } header: {
                HStack {
                    Text("位置")
                    Spacer()
                    Button { model.openLibraryManagement() } label: {
                        Label("管理素材库", systemImage: "plus")
                    }
                    .buttonStyle(.borderless)
                    .labelStyle(.iconOnly)
                    .help("添加或管理素材库")
                }
            }
            Section("工具") {
                Label(NavItem.queue.title, systemImage: NavItem.queue.icon)
                    .badge(model.queueBadgeCount)
                    .tag(Destination.route(.queue))
                Label(NavItem.storage.title, systemImage: NavItem.storage.icon)
                    .tag(Destination.route(.storage))
                SettingsLink {
                    Label("设置", systemImage: "gearshape")
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("打开设置 (⌘,)")
            }
        }
        .listStyle(.sidebar)
        .accessibilityLabel("边栏")
    }
}
