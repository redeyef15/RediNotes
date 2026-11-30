import SwiftUI
import AppKit

/// Reads and writes everything as plain folders and files in ~/Documents/RediNotes.
/// Each shelf is a folder, each shelf folder is a subfolder, and a folder's page
/// layout is kept in a hidden ".page.json" next to the files it holds.
@MainActor
final class Store: ObservableObject {
    @Published private(set) var shelves: [Shelf] = []
    let root: URL
    private let fm = FileManager.default

    init() {
        root = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Documents/RediNotes", isDirectory: true)
        try? fm.createDirectory(at: root, withIntermediateDirectories: true)
        reload()
    }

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

    nonisolated static func readPage(at folder: URL) -> PageData {
        let url = folder.appendingPathComponent(".page.json")
        guard let data = try? Data(contentsOf: url),
              let page = try? JSONDecoder().decode(PageData.self, from: data) else { return PageData() }
        return page
    }

    /// Asks iCloud to keep a local copy of every file so the app works offline.
    nonisolated static func keepDownloaded(_ root: URL) {
        let fm = FileManager.default
        guard let walker = fm.enumerator(at: root, includingPropertiesForKeys: [.ubiquitousItemDownloadingStatusKey]) else { return }
        for case let url as URL in walker {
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

    // MARK: Shelves and folders

    func reload() {
        shelves = Store.subfolders(of: root).map { name in
            let meta = loadMeta(name)
            let folders = Store.subfolders(of: shelfURL(name))
            var icons: [String: FolderIcon] = [:]
            for folder in folders {
                let dir = shelfURL(name).appendingPathComponent(folder)
                let fmeta = loadFolderMeta(dir)
                let image = dir.appendingPathComponent(".icon.png")
                icons[folder] = FolderIcon(symbol: fmeta.symbol,
                                           imageURL: fmeta.hasImage && fm.fileExists(atPath: image.path) ? image : nil)
            }
            return Shelf(name: name, color: meta.color, order: meta.order, folders: folders, icons: icons)
        }
        .sorted { ($0.order, $0.name) < ($1.order, $1.name) }
        let r = root
        DispatchQueue.global(qos: .utility).async { Store.keepDownloaded(r) }
    }

    private func loadMeta(_ shelf: String) -> ShelfMeta {
        let url = shelfURL(shelf).appendingPathComponent(".shelf.json")
        guard let data = try? Data(contentsOf: url),
              let meta = try? JSONDecoder().decode(ShelfMeta.self, from: data) else { return ShelfMeta(order: 999) }
        return meta
    }

    private func saveMeta(_ shelf: String, _ meta: ShelfMeta) {
        if let data = try? JSONEncoder().encode(meta) {
            try? data.write(to: shelfURL(shelf).appendingPathComponent(".shelf.json"), options: .atomic)
        }
    }

    private func loadFolderMeta(_ dir: URL) -> FolderMeta {
        guard let data = try? Data(contentsOf: dir.appendingPathComponent(".folder.json")),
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

    /// Uses a picture from the Mac as a folder's icon. It is shrunk and saved inside the folder.
    func setFolderImage(shelf: String, name: String, from src: URL) {
        let dir = shelfURL(shelf).appendingPathComponent(name)
        guard let image = NSImage(contentsOf: src), image.isValid else { return }
        let side: CGFloat = 256
        let size = image.size
        let scale = max(side / max(size.width, 1), side / max(size.height, 1))
        let drawn = NSSize(width: size.width * scale, height: size.height * scale)
        let out = NSImage(size: NSSize(width: side, height: side))
        out.lockFocus()
        image.draw(in: NSRect(x: (side - drawn.width) / 2, y: (side - drawn.height) / 2,
                              width: drawn.width, height: drawn.height))
        out.unlockFocus()
        guard let tiff = out.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]) else { return }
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
        try? fm.trashItem(at: shelfURL(shelf), resultingItemURL: nil)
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
        try? fm.trashItem(at: shelfURL(shelf).appendingPathComponent(name), resultingItemURL: nil)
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
        let dest = uniqueURL(in: folderURL(ref), name: src.lastPathComponent, keepExtension: true)
        do {
            try fm.copyItem(at: src, to: dest)
            return dest.lastPathComponent
        } catch {
            return nil
        }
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
        try? fm.trashItem(at: folderURL(ref).appendingPathComponent(name), resultingItemURL: nil)
    }
}
