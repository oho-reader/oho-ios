import OhoCore
import SwiftUI

// MARK: - Favorite Order View

/// Drag-and-drop reorder list for favorite folders or comics inside a folder.
struct FavoriteOrderView: View {
    @Environment(\.dismiss) private var dismiss

    let title: String
    @State private var items: [(id: String, title: String)]
    let onSave: ([String]) -> Void

    init(title: String, items: [(id: String, title: String)], onSave: @escaping ([String]) -> Void) {
        self.title = title
        self._items = State(initialValue: items)
        self.onSave = onSave
    }

    var body: some View {
        NavigationStack {
            List {
                ForEach(items, id: \.id) { item in
                    HStack {
                        Image(systemName: "line.3.horizontal")
                            .foregroundStyle(.secondary)
                        Text(item.title)
                    }
                }
                .onMove { source, destination in
                    items.move(fromOffsets: source, toOffset: destination)
                }
            }
            .environment(\.editMode, .constant(.active))
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        onSave(items.map(\.id))
                        dismiss()
                    }
                }
            }
        }
    }
}
