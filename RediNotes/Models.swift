import SwiftUI

enum ItemKind: String, Codable {
    case text, file, link
}

/// One thing placed on a folder's page.
struct PageItem: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var kind: ItemKind
    var x: Double
    var y: Double
    var width: Double
    /// Text box contents, or the address for a link.
    var text: String = ""
    /// Display name for a file or link.
    var title: String = ""
    /// Name of the stored file inside the folder (files only).
    var fileName: String? = nil
}

struct PageData: Codable {
    var items: [PageItem] = []
}

struct ShelfMeta: Codable {
    var color: String = "#3b7d4f"
    var order: Int = 0
}

struct FolderRef: Hashable {
    let shelf: String
    let name: String
    var id: String { shelf + "/" + name }
}

struct FolderMeta: Codable {
    /// Name of a built-in icon, or nil for the plain folder.
    var symbol: String? = nil
    /// True when the folder uses its own picture (stored as ".icon.png").
    var hasImage: Bool = false
}

struct FolderIcon: Hashable {
    var symbol: String?
    var imageURL: URL?
}

struct Shelf: Identifiable, Hashable {
    let name: String
    var color: String
    var order: Int
    var folders: [String]
    var icons: [String: FolderIcon] = [:]
    var id: String { name }
}

let folderSymbols: [String] = [
    "folder.fill", "house.fill", "building.columns.fill", "car.fill", "bus.fill", "airplane",
    "tent.fill", "map.fill", "dollarsign.circle.fill", "creditcard.fill", "banknote.fill", "cart.fill",
    "heart.fill", "cross.case.fill", "pills.fill", "fork.knife", "cup.and.saucer.fill", "gift.fill",
    "wrench.and.screwdriver.fill", "hammer.fill", "bolt.fill", "drop.fill", "leaf.fill", "pawprint.fill",
    "person.2.fill", "phone.fill", "envelope.fill", "doc.text.fill", "book.fill", "graduationcap.fill",
    "briefcase.fill", "calendar", "camera.fill", "photo.fill", "music.note", "gamecontroller.fill",
    "star.fill", "lock.fill", "key.fill", "shield.fill", "flag.fill", "tv.fill", "desktopcomputer", "wifi"
]

enum Route: Equatable {
    case home
    case shelf(String)
    case folder(FolderRef, UUID?)
}

struct ShelfColor: Hashable {
    let name: String
    let hex: String
}

let shelfColors: [ShelfColor] = [
    ShelfColor(name: "Green", hex: "#3b7d4f"), ShelfColor(name: "Blue", hex: "#2f6fde"),
    ShelfColor(name: "Orange", hex: "#b5562b"), ShelfColor(name: "Purple", hex: "#8e44ad"),
    ShelfColor(name: "Red", hex: "#c0392b"), ShelfColor(name: "Gold", hex: "#b8860b"),
    ShelfColor(name: "Gray", hex: "#7f8c8d")
]

extension Color {
    init(hex: String) {
        let s = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        let v = UInt64(s, radix: 16) ?? 0x3b7d4f
        self.init(red: Double((v >> 16) & 0xff) / 255,
                  green: Double((v >> 8) & 0xff) / 255,
                  blue: Double(v & 0xff) / 255)
    }
}
