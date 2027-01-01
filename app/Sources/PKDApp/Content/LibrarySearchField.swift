import SwiftUI
import AppKit

/// Keep search immediately before Info and Export, even when a sidebar is visible.
struct LibrarySearchField: View {
    @EnvironmentObject private var model: AppModel
    @State private var presented = false

    var body: some View {
        if model.layout == .narrow {
            Button { presented = true } label: {
                Label("搜索壁纸", systemImage: model.searchText.isEmpty ? "magnifyingglass" : "magnifyingglass.circle.fill")
            }
            .help(model.searchText.isEmpty ? "搜索壁纸 (⌘F)" : "正在搜索“\(model.searchText)”")
            .popover(isPresented: $presented) {
                MacSearchField(text: $model.searchText, focusRequest: model.searchFocusRequest, focusOnOpen: true)
                    .frame(width: 244)
                    .padding(12)
            }
            .onChange(of: model.searchFocusRequest) { presented = true }
        } else {
            MacSearchField(text: $model.searchText, focusRequest: model.searchFocusRequest)
                .frame(width: model.layout == .wide ? 208 : 152)
        }
    }
}

private struct MacSearchField: NSViewRepresentable {
    @Binding var text: String
    let focusRequest: UInt64
    var focusOnOpen = false

    final class Coordinator: NSObject, NSSearchFieldDelegate {
        var text: Binding<String>
        var focusRequest: UInt64

        init(text: Binding<String>, focusRequest: UInt64) {
            self.text = text
            self.focusRequest = focusRequest
        }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSSearchField, (field.currentEditor() as? NSTextView)?.hasMarkedText() != true else { return }
            commit(field)
        }

        @objc func commit(_ sender: NSSearchField) {
            guard (sender.currentEditor() as? NSTextView)?.hasMarkedText() != true,
                  text.wrappedValue != sender.stringValue else { return }
            text.wrappedValue = sender.stringValue
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(text: $text, focusRequest: focusRequest) }

    func makeNSView(context: Context) -> NSSearchField {
        let field = NSSearchField()
        field.controlSize = .large
        field.font = .systemFont(ofSize: NSFont.systemFontSize)
        field.placeholderString = "搜索壁纸"
        field.setAccessibilityLabel("搜索壁纸")
        field.toolTip = "搜索壁纸 (⌘F)"
        field.delegate = context.coordinator
        field.target = context.coordinator
        field.action = #selector(Coordinator.commit(_:))
        if focusOnOpen { focus(field) }
        return field
    }

    func updateNSView(_ field: NSSearchField, context: Context) {
        context.coordinator.text = $text
        if field.stringValue != text, (field.currentEditor() as? NSTextView)?.hasMarkedText() != true { field.stringValue = text }
        if context.coordinator.focusRequest != focusRequest {
            context.coordinator.focusRequest = focusRequest
            focus(field)
        }
    }

    private func focus(_ field: NSSearchField) {
        DispatchQueue.main.async { [weak field] in
            guard let field, let window = field.window else { return }
            window.makeFirstResponder(field)
            field.selectText(nil)
        }
    }
}
