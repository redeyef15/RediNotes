import SwiftUI
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#else
import PhotosUI
#endif

struct ShelvesView: View {
    @EnvironmentObject var store: Store
    let shelfFilter: String?
    @Binding var route: Route
    @State private var prompt: NamePrompt?
    @State private var pendingDelete: PendingDelete?
    @State private var iconTarget: IconTarget?

    private var visibleShelves: [Shelf] {
        store.shelves.filter { shelfFilter == nil || $0.name == shelfFilter }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if store.shelves.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("No shelves yet").font(.title2.bold())
                        Text("\(Platform.isTouch ? "Tap" : "Click") “New shelf” on the left to make your first shelf, then add folders to it.")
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
        .sheet(item: $iconTarget) { IconPickerSheet(target: $0) }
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
                #if os(macOS)
                .menuStyle(.borderlessButton)
                #endif
                .fixedSize()
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 100, maximum: 110), spacing: 6)],
                      alignment: .leading, spacing: 6) {
                ForEach(shelf.folders, id: \.self) { name in
                    FolderTile(name: name, color: Color(hex: shelf.color), icon: shelf.icons[name])
                        .onTapGesture { route = .folder(FolderRef(shelf: shelf.name, name: name), nil) }
                        .contextMenu {
                            Button("Open") { route = .folder(FolderRef(shelf: shelf.name, name: name), nil) }
                            Button("Change icon…") {
                                iconTarget = IconTarget(shelf: shelf.name, folder: name, color: shelf.color)
                            }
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
    var icon: FolderIcon? = nil
    var isNew = false

    var body: some View {
        VStack(spacing: 2) {
            picture
                .frame(width: 60, height: 52)
            Text(isNew ? "New" : name)
                .font(.system(size: 13, weight: .semibold))
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .foregroundColor(isNew ? .secondary : .primary)
        }
        .frame(width: 100, height: 92)
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private var picture: some View {
        if !isNew, let url = icon?.imageURL, let image = Platform.loadImage(url) {
            Image(platformImage: image)
                .resizable()
                .scaledToFill()
                .frame(width: 52, height: 52)
                .clipShape(RoundedRectangle(cornerRadius: 9))
                .overlay(RoundedRectangle(cornerRadius: 9).stroke(color, lineWidth: 2))
        } else {
            Image(systemName: isNew ? "folder.badge.plus" : (icon?.symbol ?? "folder.fill"))
                .font(.system(size: 42))
                .foregroundStyle(color)
        }
    }
}

struct IconTarget: Identifiable {
    let shelf: String
    let folder: String
    let color: String
    var id: String { shelf + "/" + folder }
}

/// Lets you pick a built-in icon or one of your own pictures for a folder.
struct IconPickerSheet: View {
    @EnvironmentObject var store: Store
    let target: IconTarget
    @Environment(\.dismiss) private var dismiss
    #if os(iOS)
    @State private var photo: PhotosPickerItem?
    #endif

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Choose an icon for “\(target.folder)”").font(.title2.bold())
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(52), spacing: 8), count: 8), spacing: 8) {
                ForEach(folderSymbols, id: \.self) { symbol in
                    Button {
                        store.setFolderSymbol(shelf: target.shelf, name: target.folder, symbol: symbol)
                        dismiss()
                    } label: {
                        Image(systemName: symbol)
                            .font(.system(size: 26))
                            .foregroundStyle(Color(hex: target.color))
                            .frame(width: 52, height: 48)
                            .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.1)))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            HStack {
                #if os(macOS)
                Button {
                    choosePhoto()
                } label: {
                    Label("Use a photo…", systemImage: "photo")
                }
                #else
                PhotosPicker(selection: $photo, matching: .images) {
                    Label("Use a photo…", systemImage: "photo")
                }
                #endif
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 520)
        #if os(iOS)
        .onChange(of: photo) { item in
            guard let item else { return }
            Task {
                if let data = try? await item.loadTransferable(type: Data.self),
                   let image = Platform.image(from: data) {
                    store.setFolderImage(shelf: target.shelf, name: target.folder, image: image)
                    dismiss()
                }
            }
        }
        #endif
    }

    #if os(macOS)
    private func choosePhoto() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        panel.prompt = "Use Photo"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        store.setFolderImage(shelf: target.shelf, name: target.folder, from: url)
        dismiss()
    }
    #endif
}
