import SwiftUI
import AppKit

struct ContentView: View {
    @EnvironmentObject var store: Store
    @State private var route: Route = .home
    @State private var query = ""
    @State private var hits: [SearchHit] = []
    @State private var searching = false
    @State private var searchTask: Task<Void, Never>?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                Label("RediNotes", systemImage: "books.vertical.fill")
                    .font(.system(size: 22, weight: .bold))
                TextField("Search everything…", text: $query)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 18))
                if !query.isEmpty {
                    Button("Clear") { query = "" }
                }
            }
            .padding(12)
            Divider()
            HStack(spacing: 0) {
                Sidebar(route: $route, query: $query)
                    .frame(width: 220)
                Divider()
                Group {
                    if !query.trimmingCharacters(in: .whitespaces).isEmpty {
                        SearchResultsView(query: query, hits: hits, searching: searching) { ref, id in
                            query = ""
                            route = .folder(ref, id)
                        }
                    } else {
                        switch route {
                        case .home:
                            ShelvesView(shelfFilter: nil, route: $route)
                        case .shelf(let name):
                            ShelvesView(shelfFilter: name, route: $route)
                        case .folder(let ref, let highlight):
                            FolderPageView(ref: ref, highlight: highlight, route: $route)
                                .id(ref.id)
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onChange(of: query) { newValue in runSearch(newValue) }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            store.reload()
        }
    }

    private func runSearch(_ term: String) {
        searchTask?.cancel()
        let t = term.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else {
            hits = []
            searching = false
            return
        }
        searching = true
        let root = store.root
        searchTask = Task {
            try? await Task.sleep(nanoseconds: 250_000_000)
            if Task.isCancelled { return }
            let result = await Task.detached(priority: .userInitiated) {
                SearchEngine.shared.search(t, root: root)
            }.value
            if Task.isCancelled { return }
            hits = result
            searching = false
        }
    }
}

struct NamePrompt: Identifiable {
    let id = UUID()
    let title: String
    let initial: String
    let onSave: (String) -> Void
}

struct NameSheet: View {
    let prompt: NamePrompt
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(prompt.title).font(.title2.bold())
            TextField("Name", text: $text)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 17))
                .onSubmit(save)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save", action: save)
                    .keyboardShortcut(.defaultAction)
                    .disabled(text.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 380)
        .onAppear { text = prompt.initial }
    }

    private func save() {
        let t = text.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { return }
        prompt.onSave(t)
        dismiss()
    }
}

struct PendingDelete {
    let message: String
    let action: () -> Void
}

struct Sidebar: View {
    @EnvironmentObject var store: Store
    @Binding var route: Route
    @Binding var query: String
    @State private var prompt: NamePrompt?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("SHELVES").font(.caption.bold()).foregroundStyle(.secondary).padding(.bottom, 4)
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    navButton("All shelves", icon: "house", selected: route == .home) { route = .home }
                    ForEach(store.shelves) { shelf in
                        navButton(shelf.name, icon: "books.vertical", selected: isSelected(shelf.name)) {
                            route = .shelf(shelf.name)
                        }
                    }
                    Button {
                        prompt = NamePrompt(title: "New shelf", initial: "") { store.addShelf($0) }
                    } label: {
                        Label("New shelf", systemImage: "plus").font(.system(size: 16))
                    }
                    .buttonStyle(.plain)
                    .foregroundColor(.accentColor)
                    .padding(.top, 6)
                    .padding(.horizontal, 10)
                }
            }
            Spacer(minLength: 8)
            Button {
                NSWorkspace.shared.open(store.root)
            } label: {
                Label("Show in Finder", systemImage: "folder").font(.system(size: 14))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
        }
        .padding(14)
        .sheet(item: $prompt) { NameSheet(prompt: $0) }
    }

    private func isSelected(_ name: String) -> Bool {
        switch route {
        case .shelf(let s): return s == name
        case .folder(let r, _): return r.shelf == name
        case .home: return false
        }
    }

    private func navButton(_ title: String, icon: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button {
            query = ""
            action()
        } label: {
            Label(title, systemImage: icon)
                .font(.system(size: 16))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 6)
                .padding(.horizontal, 10)
                .background(RoundedRectangle(cornerRadius: 8).fill(selected ? Color.accentColor : Color.clear))
                .foregroundColor(selected ? .white : .primary)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
