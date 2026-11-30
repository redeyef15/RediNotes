import SwiftUI
#if os(macOS)
import AppKit
#endif

/// Reads and writes everything as plain folders and files in the RediNotes folder.
/// Each shelf is a folder, each shelf folder is a subfolder, and a folder's page
/// layout is kept in a hidden ".page.json" next to the files it holds.
///
/// On the Mac the folder is ~/Documents/RediNotes. On the iPad the person picks the
/// same folder once in iCloud Drive, and the app remembers it.
@MainActor
final class Store: ObservableObject {
    @Published private(set) var shelves: [Shelf] = []
    @Published private(set) var root: URL
    /// True on the iPad until the RediNotes folder has been chosen.
    @Published private(set) var needsFolder = false
    private let fm = FileManager.default

    init() {
        #if os(macOS)
        root = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Documents/RediNotes", isDirectory: true)
        try? fm.createDirectory(at: root, withIntermediateDirectories: true)
        reload()
        #else
        root = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        restoreFolder()
        #endif
    }

    // MARK: Choosing the folder (iPad)

    #if os(iOS)
    private static let bookmarkKey = "RediNotesFolderBookmark"
    private var scopedURL: URL?

    private func restoreFolder() {
        guard let data = UserDefaults.standard.data(forKey: Store.bookmarkKey) else {
            needsFolder = true
            return
        }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: data, bookmarkDataIsStale: &stale) else {
            needsFolder = true
            return
        }
        useFolder(url, remember: stale)
    }

    /// Called with the folder the person picked in the Files picker.
    func chooseFolder(_ url: URL) {
        useFolder(url, remember: true)
    }

    private func useFolder(_ url: URL, remember: Bool) {
        if let old = scopedURL, old != url { old.stopAccessingSecurityScopedResource() }
        if url.startAccessingSecurityScopedResource() { scopedURL = url }
        if remember, let data = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) {
            UserDefaults.standard.set(data, forKey: Store.bookmarkKey)
        }
        root = url
        needsFolder = false
        reload()
    }
    #endif

    // MARK: Helpers shared with search

    nonisolated static func isHidden(_ name: String) -> Bool {
        name.hasPrefix(".") || name.hasPrefix("_")
    }

    nonisolated static func subfolders(of url: URL) -> [String] {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: url.path) else { return [] }
        return names.filter { name in
            var isDir: ObjCBool = false
            return !isHidden(name)
                && fm.fileExists(atPath: url.appendingPathComponent(name).path, isDirectory: &isDir)
                && isDir.boolValue
        }
        .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    /// Runs `body` with a file that is ready to read. On the iPad this first waits for
    /// iCloud to bring the file down if only a placeholder is there.
    nonisolated static func withReadable<T>(_ url: URL, _ body: (URL) -> T?) -> T? {
        #if os(iOS)
        var result: T?
        var error: NSError?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &error) { readable in
            result = body(readable)
        }
        return result
        #else
        return body(url)
        #endif
    }

    nonisolated static func readData(_ url: URL) -> Data? {
        withReadable(url) { try? Data(contentsOf: $0) }
    }

    /// True if the file is here, or iCloud has a placeholder for it that will download.
    nonisolated static func fileExists(_ url: URL) -> Bool {
        let fm = FileManager.default
        if fm.fileExists(atPath: url.path) { return true }
        let placeholder = url.deletingLastPathComponent()
            .appendingPathComponent("." + url.lastPathComponent + ".icloud")
        return fm.fileExists(atPath: placeholder.path)
    }

    nonisolated static func readPage(at folder: URL) -> PageData {
        guard let data = readData(folder.appendingPathComponent(".page.json")),
              let page = try? JSONDecoder().decode(PageData.self, from: data) else { return PageData() }
        return page
    }

    /// Asks iCloud to keep a local copy of every file so the app works offline.
    nonisolated static func keepDownloaded(_ root: URL) {
        let fm = FileManager.default
        guard let walker = fm.enumerator(at: root, includingPropertiesForKeys: [.ubiquitousItemDownloadingStatusKey]) else { return }
        for case let url as URL in walker {
            let name = url.lastPathComponent
            if name.hasPrefix("."), name.hasSuffix(".icloud") {
                // Older iCloud placeholder: ".Name.pdf.icloud" stands for "Name.pdf".
                let real = String(name.dropFirst().dropLast(".icloud".count))
                try? fm.startDownloadingUbiquitousItem(at: url.deletingLastPathComponent().appendingPathComponent(real))
                continue
            }
            if let status = try? url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]).ubiquitousItemDownloadingStatus,
               status != .current {
                try? fm.startDownloadingUbiquitousItem(at: url)
            }
        }
    }

    // MARK: Paths

    func shelfURL(_ shelf: String) -> URL { root.appendingPathComponent(shelf, isDirectory: true) }
    func folderURL(_ ref: FolderRef) -> URL { shelfURL(ref.shelf).appendingPathComponent(ref.name, isDirectory: true) }

    private func clean(_ name: String) -> String {
        var n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        n = n.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        while n.hasPrefix(".") || n.hasPrefix("_") { n.removeFirst() }
        return n.isEmpty ? "Untitled" : n
    }

    private func uniqueURL(in dir: URL, name: String, keepExtension: Bool) -> URL {
        var url = dir.appendingPathComponent(name)
        let ext = keepExtension ? url.pathExtension : ""
        let base = ext.isEmpty ? name : url.deletingPathExtension().lastPathComponent
        var n = 2
        while fm.fileExists(atPath: url.path) {
            url = dir.appendingPathComponent(ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)")
            n += 1
        }
        return url
    }

    /// Moves something to the Trash. Where there is no Trash (some iPad folders),
    /// it goes into a "_Deleted" folder inside RediNotes instead, so nothing is lost.
    private func trash(_ url: URL) {
        do {
            try fm.trashItem(at: url, resultingItemURL: nil)
        } catch {
            let bin = root.appendingPathComponent("_Deleted", isDirectory: true)
            try? fm.createDirectory(at: bin, withIntermediateDirectories: true)
            try? fm.moveItem(at: url, to: uniqueURL(in: bin, name: url.lastPathComponent, keepExtension: true))
        }
    }

    // MARK: Shelves and folders

    func reload() {
        #if os(iOS)
        if needsFolder { return }
        #endif
        shelves = Store.subfolders(of: root).map { name in
            let meta = loadMeta(name)
            let folders = Store.subfolders(of: shelfURL(name))
            var icons: [String: FolderIcon] = [:]
            for folder in folders {
                let dir = shelfURL(name).appendingPathComponent(folder)
                let fmeta = loadFolderMeta(dir)
                let image = dir.appendingPathComponent(".icon.png")
                icons[folder] = FolderIcon(symbol: fmeta.symbol,
                                           imageURL: fmeta.hasImage && Store.fileExists(image) ? image : nil)
            }
            return Shelf(name: name, color: meta.color, order: meta.order, folders: folders, icons: icons)
        }
        .sorted { ($0.order, $0.name) < ($1.order, $1.name) }
        let r = root
        DispatchQueue.global(qos: .utility).async { Store.keepDownloaded(r) }
    }

    private func loadMeta(_ shelf: String) -> ShelfMeta {
        let url = shelfURL(shelf).appendingPathComponent(".shelf.json")
        guard let data = Store.readData(url),
              let meta = try? JSONDecoder().decode(ShelfMeta.self, from: data) else { return ShelfMeta(order: 999) }
        return meta
    }

    private func saveMeta(_ shelf: String, _ meta: ShelfMeta) {
        if let data = try? JSONEncoder().encode(meta) {
            try? data.write(to: shelfURL(shelf).appendingPathComponent(".shelf.json"), options: .atomic)
        }
    }

    private func loadFolderMeta(_ dir: URL) -> FolderMeta {
        guard let data = Store.readData(dir.appendingPathComponent(".folder.json")),
              let meta = try? JSONDecoder().decode(FolderMeta.self, from: data) else { return FolderMeta() }
        return meta
    }

    private func saveFolderMeta(_ dir: URL, _ meta: FolderMeta) {
        if let data = try? JSONEncoder().encode(meta) {
            try? data.write(to: dir.appendingPathComponent(".folder.json"), options: .atomic)
        }
    }

    /// Uses a built-in icon for a folder (nil means the plain folder).
    func setFolderSymbol(shelf: String, name: String, symbol: String?) {
        let dir = shelfURL(shelf).appendingPathComponent(name)
        try? fm.removeItem(at: dir.appendingPathComponent(".icon.png"))
        saveFolderMeta(dir, FolderMeta(symbol: symbol == "folder.fill" ? nil : symbol, hasImage: false))
        reload()
    }

    /// Uses a picture file as a folder's icon. It is shrunk and saved inside the folder.
    func setFolderImage(shelf: String, name: String, from src: URL) {
        let scoped = src.startAccessingSecurityScopedResource()
        defer { if scoped { src.stopAccessingSecurityScopedResource() } }
        guard let image = Platform.loadImage(src) else { return }
        setFolderImage(shelf: shelf, name: name, image: image)
    }

    /// Uses a picture (for example from Photos) as a folder's icon.
    func setFolderImage(shelf: String, name: String, image: PlatformImage) {
        let dir = shelfURL(shelf).appendingPathComponent(name)
        guard let png = Platform.squarePNG(image) else { return }
        try? png.write(to: dir.appendingPathComponent(".icon.png"), options: .atomic)
        saveFolderMeta(dir, FolderMeta(symbol: nil, hasImage: true))
        reload()
    }

    func addShelf(_ name: String) {
        let url = uniqueURL(in: root, name: clean(name), keepExtension: false)
        try? fm.createDirectory(at: url, withIntermediateDirectories: true)
        let color = shelfColors[shelves.count % shelfColors.count].hex
        saveMeta(url.lastPathComponent, ShelfMeta(color: color, order: (shelves.map(\.order).max() ?? 0) + 1))
        reload()
    }

    @discardableResult
    func renameShelf(_ old: String, to new: String) -> String {
        let dest = uniqueURL(in: root, name: clean(new), keepExtension: false)
        try? fm.moveItem(at: shelfURL(old), to: dest)
        reload()
        return dest.lastPathComponent
    }

    func setColor(_ shelf: String, _ hex: String) {
        var meta = loadMeta(shelf)
        meta.color = hex
        saveMeta(shelf, meta)
        reload()
    }

    func deleteShelf(_ shelf: String) {
        trash(shelfURL(shelf))
        reload()
    }

    func addFolder(shelf: String, name: String) {
        let url = uniqueURL(in: shelfURL(shelf), name: clean(name), keepExtension: false)
        try? fm.createDirectory(at: url, withIntermediateDirectories: true)
        reload()
    }

    func renameFolder(shelf: String, from old: String, to new: String) {
        let dest = uniqueURL(in: shelfURL(shelf), name: clean(new), keepExtension: false)
        try? fm.moveItem(at: shelfURL(shelf).appendingPathComponent(old), to: dest)
        reload()
    }

    func deleteFolder(shelf: String, name: String) {
        trash(shelfURL(shelf).appendingPathComponent(name))
        reload()
    }

    // MARK: Pages and files

    func loadPage(_ ref: FolderRef) -> PageData { Store.readPage(at: folderURL(ref)) }

    func savePage(_ ref: FolderRef, _ page: PageData) {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? enc.encode(page) {
            try? data.write(to: folderURL(ref).appendingPathComponent(".page.json"), options: .atomic)
        }
    }

    /// Copies a file into the folder and returns the stored file name.
    func importFile(_ src: URL, into ref: FolderRef) -> String? {
        let scoped = src.startAccessingSecurityScopedResource()
        defer { if scoped { src.stopAccessingSecurityScopedResource() } }
        let dest = uniqueURL(in: folderURL(ref), name: src.lastPathComponent, keepExtension: true)
        let copied: Bool? = Store.withReadable(src) { readable in
            (try? FileManager.default.copyItem(at: readable, to: dest)) != nil
        }
        return copied == true ? dest.lastPathComponent : nil
    }

    func saveImage(_ png: Data, into ref: FolderRef) -> String? {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd 'at' h.mm.ss a"
        let dest = uniqueURL(in: folderURL(ref), name: "Pasted picture \(f.string(from: Date())).png", keepExtension: true)
        do {
            try png.write(to: dest)
            return dest.lastPathComponent
        } catch {
            return nil
        }
    }

    func trashFile(_ name: String, in ref: FolderRef) {
        trash(folderURL(ref).appendingPathComponent(name))
    }
}
