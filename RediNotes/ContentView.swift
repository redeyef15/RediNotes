import SwiftUI
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#endif

struct ContentView: View {
    @EnvironmentObject var store: Store
    @State private var route: Route = .home
    @State private var query = ""
    @State private var hits: [SearchHit] = []
    @State private var searching = false
    @State private var searchTask: Task<Void, Never>?
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        if store.needsFolder {
            FolderSetupView()
        } else {
            mainView
        }
    }

    private var mainView: some View {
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
                #if os(iOS)
                Button { store.reload() } label: {
                    Image(systemName: "arrow.clockwise").font(.system(size: 18))
                }
                #endif
            }
            .padding(12)
            Divider()
            HStack(spacing: 0) {
                Sidebar(route: $route, query: $query)
                    .frame(width: Platform.isTouch ? 200 : 220)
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
        #if os(macOS)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            store.reload()
        }
        #else
        .onChange(of: scenePhase) { phase in
            if phase == .active { store.reload() }
        }
        #endif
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
    @State private var pickingFolder = false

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
            #if os(macOS)
            Button {
                NSWorkspace.shared.open(store.root)
            } label: {
                Label("Show in Finder", systemImage: "folder").font(.system(size: 14))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            #else
            Button {
                pickingFolder = true
            } label: {
                Label("Change folder…", systemImage: "folder").font(.system(size: 14))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            #endif
        }
        .padding(14)
        .sheet(item: $prompt) { NameSheet(prompt: $0) }
        #if os(iOS)
        .fileImporter(isPresented: $pickingFolder, allowedContentTypes: [.folder]) { result in
            if case .success(let url) = result { store.chooseFolder(url) }
        }
        #endif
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

#if os(iOS)
/// First screen on the iPad: pick the RediNotes folder in iCloud Drive once.
struct FolderSetupView: View {
    @EnvironmentObject var store: Store
    @State private var picking = false

    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: "books.vertical.fill").font(.system(size: 60)).foregroundColor(.accentColor)
            Text("Welcome to RediNotes").font(.largeTitle.bold())
            Text("Show RediNotes where your notes are. Tap the button, go to iCloud Drive, open Documents, tap the RediNotes folder once, then tap Open.")
                .font(.system(size: 18))
                .multilineTextAlignment(.center)
                .frame(maxWidth: 520)
            Button {
                picking = true
            } label: {
                Label("Choose the RediNotes folder", systemImage: "folder")
                    .font(.system(size: 20, weight: .semibold))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent)
        }
        .padding(30)
        .fileImporter(isPresented: $picking, allowedContentTypes: [.folder]) { result in
            if case .success(let url) = result { store.chooseFolder(url) }
        }
    }
}
#else
struct FolderSetupView: View {
    var body: some View { EmptyView() }
}
#endif
