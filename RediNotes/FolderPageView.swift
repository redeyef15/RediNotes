import SwiftUI
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// The inside of a folder: a free-form page where things go wherever you put them.
struct FolderPageView: View {
    @EnvironmentObject var store: Store
    let ref: FolderRef
    let highlight: UUID?
    @Binding var route: Route

    @State private var page = PageData()
    @FocusState private var focused: UUID?
    @State private var lastFocused: UUID?
    @State private var flash: UUID?
    @State private var dropTargeted = false
    @State private var loaded = false
    @State private var addingFiles = false

    #if os(macOS)
    private let dropTypes: [UTType] = [.fileURL, .url, .image, .plainText]
    #else
    private let dropTypes: [UTType] = [.url, .image, .plainText, .data]
    #endif

    private var canvasSize: CGSize {
        let maxX = page.items.map { $0.x + $0.width }.max() ?? 0
        let maxY = page.items.map { $0.y }.max() ?? 0
        return CGSize(width: max(1600, maxX + 400), height: max(1200, maxY + 600))
    }

    private var nextSpot: CGPoint {
        let bottom = page.items.map { $0.y }.max()
        return CGPoint(x: 40, y: bottom.map { $0 + 160 } ?? 40)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Button("All shelves") { route = .home }.linkButtonStyle()
                Text("›").foregroundStyle(.secondary)
                Button(ref.shelf) { route = .shelf(ref.shelf) }.linkButtonStyle()
                Text("›").foregroundStyle(.secondary)
                Text(ref.name).bold()
                Spacer()
                #if os(macOS)
                Button { pasteFromClipboard() } label: {
                    Label("Paste here", systemImage: "doc.on.clipboard")
                }
                .keyboardShortcut("v", modifiers: [.command, .shift])
                .help("Paste a file, picture, link or text onto this page (⇧⌘V)")
                #else
                PasteButton(supportedContentTypes: dropTypes) { providers in
                    let p = nextSpot
                    DispatchQueue.main.async { handleDrop(providers, at: CGPoint(x: p.x + 40, y: p.y + 40)) }
                }
                .labelStyle(.titleAndIcon)
                #endif
                Button { addFilesWithPanel() } label: {
                    Label("Add file…", systemImage: "paperclip")
                }
            }
            .font(.system(size: 15))

            ScrollView([.horizontal, .vertical]) {
                ZStack(alignment: .topLeading) {
                    CanvasBackground()
                        .frame(width: canvasSize.width, height: canvasSize.height)
                        .contentShape(Rectangle())
                        .onTapGesture(coordinateSpace: .local) { p in addTextBox(at: p) }
                    ForEach($page.items) { $item in
                        ItemView(item: $item,
                                 folderURL: store.folderURL(ref),
                                 focused: $focused,
                                 flash: flash == item.id,
                                 onChange: save,
                                 onDelete: { delete(item.id) })
                            .offset(x: item.x, y: item.y)
                    }
                }
                .frame(width: canvasSize.width, height: canvasSize.height, alignment: .topLeading)
                .onDrop(of: dropTypes, isTargeted: $dropTargeted) { providers, location in
                    handleDrop(providers, at: location)
                    return true
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12)
                .stroke(dropTargeted ? Color.accentColor : Color.secondary.opacity(0.3),
                        lineWidth: dropTargeted ? 3 : 1))

            Text(Platform.isTouch
                 ? "Tap anywhere to type. Use Paste or Add file to bring things in. Move things by the bar along their top. Press and hold an item for more choices."
                 : "Click anywhere to type. Drag files here, or use Paste here. Move things by the bar along their top. Right-click an item to delete it.")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
        }
        .padding(16)
        .onAppear(perform: load)
        .fileImporter(isPresented: $addingFiles, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            guard case .success(let urls) = result else { return }
            let start = nextSpot
            for (i, url) in urls.enumerated() {
                addFile(url, at: CGPoint(x: start.x + Double(i) * 180, y: start.y))
            }
        }
        .onChange(of: focused) { newValue in focusChanged(newValue) }
    }

    // MARK: Loading and saving

    private func load() {
        #if os(iOS)
        // On the iPad the page may still be coming down from iCloud, so read it off the main thread.
        let dir = store.folderURL(ref)
        Task {
            let p = await Task.detached(priority: .userInitiated) { Store.readPage(at: dir) }.value
            page = p
            loaded = true
        }
        #else
        page = store.loadPage(ref)
        loaded = true
        #endif
        if let highlight {
            flash = highlight
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { flash = nil }
        }
    }

    private func save() {
        guard loaded else { return }
        store.savePage(ref, page)
    }

    // MARK: Adding things

    private func addTextBox(at p: CGPoint) {
        let item = PageItem(kind: .text, x: max(0, p.x - 10), y: max(0, p.y - 18), width: 280)
        page.items.append(item)
        focused = item.id
    }

    private func addText(_ text: String, at p: CGPoint) {
        page.items.append(PageItem(kind: .text, x: p.x, y: p.y, width: 320, text: text))
        save()
    }

    private func addLink(_ address: String, at p: CGPoint) {
        let host = URL(string: address)?.host ?? address
        page.items.append(PageItem(kind: .link, x: p.x, y: p.y, width: 300, text: address, title: host))
        save()
    }

    private func addFile(_ url: URL, at p: CGPoint) {
        guard let stored = store.importFile(url, into: ref) else { return }
        page.items.append(PageItem(kind: .file, x: p.x, y: p.y, width: 160,
                                   title: url.deletingPathExtension().lastPathComponent,
                                   fileName: stored))
        save()
    }

    private func addImage(_ image: PlatformImage, at p: CGPoint) {
        guard let png = Platform.pngData(image),
              let stored = store.saveImage(png, into: ref) else { return }
        page.items.append(PageItem(kind: .file, x: p.x, y: p.y, width: 200,
                                   title: "Picture", fileName: stored))
        save()
    }

    private func addFilesWithPanel() {
        #if os(iOS)
        addingFiles = true
        #else
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.prompt = "Add"
        guard panel.runModal() == .OK else { return }
        let start = nextSpot
        for (i, url) in panel.urls.enumerated() {
            addFile(url, at: CGPoint(x: start.x + Double(i) * 180, y: start.y))
        }
        #endif
    }

    #if os(macOS)
    private func pasteFromClipboard() {
        let pb = NSPasteboard.general
        let p = nextSpot
        if let urls = pb.readObjects(forClasses: [NSURL.self],
                                     options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            for (i, url) in urls.enumerated() {
                addFile(url, at: CGPoint(x: p.x + Double(i) * 180, y: p.y))
            }
            return
        }
        if pb.availableType(from: [.png, .tiff]) != nil, let image = NSImage(pasteboard: pb) {
            addImage(image, at: p)
            return
        }
        if let s = pb.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty {
            if isWebAddress(s) { addLink(s, at: p) } else { addText(s, at: p) }
        }
    }
    #endif

    private func isWebAddress(_ s: String) -> Bool {
        guard !s.contains(" "), !s.contains("\n"), let u = URL(string: s), let scheme = u.scheme?.lowercased() else { return false }
        return scheme == "http" || scheme == "https"
    }

    private func handleDrop(_ providers: [NSItemProvider], at location: CGPoint) {
        for (i, provider) in providers.enumerated() {
            let p = CGPoint(x: max(0, location.x - 40 + Double(i) * 30), y: max(0, location.y - 40 + Double(i) * 30))
            #if os(iOS)
            handleTouchDrop(provider, at: p)
            #else
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    guard let url else { return }
                    DispatchQueue.main.async { addFile(url, at: p) }
                }
            } else if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    guard let url else { return }
                    DispatchQueue.main.async { addLink(url.absoluteString, at: p) }
                }
            } else if provider.canLoadObject(ofClass: NSImage.self) {
                _ = provider.loadObject(ofClass: NSImage.self) { obj, _ in
                    guard let image = obj as? NSImage else { return }
                    DispatchQueue.main.async { addImage(image, at: p) }
                }
            } else if provider.canLoadObject(ofClass: String.self) {
                _ = provider.loadObject(ofClass: String.self) { s, _ in
                    guard let s, !s.isEmpty else { return }
                    DispatchQueue.main.async {
                        if isWebAddress(s) { addLink(s, at: p) } else { addText(s, at: p) }
                    }
                }
            }
            #endif
        }
    }

    #if os(iOS)
    /// Pasted or dropped things on the iPad: links, pictures, text, or whole files (like PDFs).
    private func handleTouchDrop(_ provider: NSItemProvider, at p: CGPoint) {
        if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier),
           !provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier),
           !provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                guard let url else { return }
                DispatchQueue.main.async {
                    if url.isFileURL { addFile(url, at: p) } else { addLink(url.absoluteString, at: p) }
                }
            }
        } else if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier),
                  !provider.hasItemConformingToTypeIdentifier(UTType.pdf.identifier),
                  provider.canLoadObject(ofClass: UIImage.self) {
            _ = provider.loadObject(ofClass: UIImage.self) { obj, _ in
                guard let image = obj as? UIImage else { return }
                DispatchQueue.main.async { addImage(image, at: p) }
            }
        } else if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier),
                  provider.canLoadObject(ofClass: String.self) {
            _ = provider.loadObject(ofClass: String.self) { s, _ in
                guard let s, !s.isEmpty else { return }
                DispatchQueue.main.async {
                    if isWebAddress(s) { addLink(s, at: p) } else { addText(s, at: p) }
                }
            }
        } else if let type = provider.registeredTypeIdentifiers.first(where: {
            UTType($0)?.conforms(to: .data) == true
        }) {
            let suggested = provider.suggestedName
            _ = provider.loadFileRepresentation(forTypeIdentifier: type) { tempURL, _ in
                guard let tempURL else { return }
                // The system deletes tempURL when we return, so copy it out first.
                var name = suggested ?? tempURL.lastPathComponent
                if URL(fileURLWithPath: name).pathExtension.isEmpty, !tempURL.pathExtension.isEmpty {
                    name += "." + tempURL.pathExtension
                }
                let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                let copy = dir.appendingPathComponent(name)
                guard (try? FileManager.default.copyItem(at: tempURL, to: copy)) != nil else { return }
                DispatchQueue.main.async {
                    addFile(copy, at: p)
                    try? FileManager.default.removeItem(at: dir)
                }
            }
        }
    }
    #endif

    // MARK: Editing

    private func focusChanged(_ newValue: UUID?) {
        if let old = lastFocused, old != newValue,
           let i = page.items.firstIndex(where: { $0.id == old }),
           page.items[i].kind == .text,
           page.items[i].text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            page.items.remove(at: i)
            save()
        }
        lastFocused = newValue
    }

    private func delete(_ id: UUID) {
        guard let i = page.items.firstIndex(where: { $0.id == id }) else { return }
        if page.items[i].kind == .file, let name = page.items[i].fileName {
            store.trashFile(name, in: ref)
        }
        page.items.remove(at: i)
        save()
    }
}

struct CanvasBackground: View {
    var body: some View {
        Canvas { ctx, size in
            let step: CGFloat = 22
            var x: CGFloat = step
            while x < size.width {
                var y: CGFloat = step
                while y < size.height {
                    ctx.fill(Path(ellipseIn: CGRect(x: x - 1, y: y - 1, width: 2, height: 2)),
                             with: .color(Color.secondary.opacity(0.25)))
                    y += step
                }
                x += step
            }
        }
        .background(Color.pageBackground)
    }
}
