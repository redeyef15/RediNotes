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
            return Shelf(name: name, color: meta.color, order: meta.order,
                         folders: Store.subfolders(of: shelfURL(name)))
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
