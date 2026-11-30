import SwiftUI

struct ShelvesView: View {
    @EnvironmentObject var store: Store
    let shelfFilter: String?
    @Binding var route: Route
    @State private var prompt: NamePrompt?
    @State private var pendingDelete: PendingDelete?

    private var visibleShelves: [Shelf] {
        store.shelves.filter { shelfFilter == nil || $0.name == shelfFilter }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if store.shelves.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("No shelves yet").font(.title2.bold())
                        Text("Click “New shelf” on the left to make your first shelf, then add folders to it.")
                            .font(.system(size: 16)).foregroundStyle(.secondary)
                    }
                    .padding(.top, 20)
                }
                ForEach(visibleShelves) { shelf in
                    shelfRow(shelf)
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .sheet(item: $prompt) { NameSheet(prompt: $0) }
        .confirmationDialog(pendingDelete?.message ?? "",
                            isPresented: Binding(get: { pendingDelete != nil },
                                                 set: { if !$0 { pendingDelete = nil } }),
                            titleVisibility: .visible) {
            Button("Move to Trash", role: .destructive) {
                pendingDelete?.action()
                pendingDelete = nil
            }
            Button("Cancel", role: .cancel) { pendingDelete = nil }
        }
    }

    private func shelfRow(_ shelf: Shelf) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text(shelf.name).font(.system(size: 17, weight: .semibold)).foregroundStyle(.secondary)
                Menu {
                    Button("Rename shelf…") {
                        prompt = NamePrompt(title: "Rename shelf", initial: shelf.name) { newName in
                            let renamed = store.renameShelf(shelf.name, to: newName)
                            if shelfFilter == shelf.name { route = .shelf(renamed) }
                        }
                    }
                    Menu("Color") {
                        ForEach(shelfColors, id: \.hex) { c in
                            Button(c.name) { store.setColor(shelf.name, c.hex) }
                        }
                    }
                    Divider()
                    Button("Move shelf to Trash…") {
                        pendingDelete = PendingDelete(message: "Move the shelf “\(shelf.name)” and all its folders to the Trash?") {
                            store.deleteShelf(shelf.name)
                            if shelfFilter == shelf.name { route = .home }
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 100, maximum: 110), spacing: 6)],
                      alignment: .leading, spacing: 6) {
                ForEach(shelf.folders, id: \.self) { name in
                    FolderTile(name: name, color: Color(hex: shelf.color))
                        .onTapGesture { route = .folder(FolderRef(shelf: shelf.name, name: name), nil) }
                        .contextMenu {
                            Button("Open") { route = .folder(FolderRef(shelf: shelf.name, name: name), nil) }
                            Button("Rename…") {
                                prompt = NamePrompt(title: "Rename folder", initial: name) {
                                    store.renameFolder(shelf: shelf.name, from: name, to: $0)
                                }
                            }
                            Divider()
                            Button("Move to Trash…") {
                                pendingDelete = PendingDelete(message: "Move the folder “\(name)” and everything in it to the Trash?") {
                                    store.deleteFolder(shelf: shelf.name, name: name)
                                }
                            }
                        }
                }
                FolderTile(name: "New", color: Color.gray.opacity(0.5), isNew: true)
                    .onTapGesture {
                        prompt = NamePrompt(title: "New folder on \(shelf.name)", initial: "") {
                            store.addFolder(shelf: shelf.name, name: $0)
                        }
                    }
            }
            .padding(.horizontal, 8)
            RoundedRectangle(cornerRadius: 3)
                .fill(LinearGradient(colors: [Color(hex: "#8a5a2b"), Color(hex: "#6d4520")],
                                     startPoint: .top, endPoint: .bottom))
                .frame(height: 10)
                .shadow(color: .black.opacity(0.2), radius: 2, y: 3)
        }
    }
}

struct FolderTile: View {
    let name: String
    let color: Color
    var isNew = false

    var body: some View {
        VStack(spacing: 2) {
            Image(systemName: isNew ? "folder.badge.plus" : "folder.fill")
                .font(.system(size: 46))
                .foregroundStyle(color)
            Text(isNew ? "New" : name)
                .font(.system(size: 13, weight: .semibold))
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .foregroundColor(isNew ? .secondary : .primary)
        }
        .frame(width: 100, height: 92)
        .contentShape(Rectangle())
    }
}
