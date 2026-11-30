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

struct Shelf: Identifiable, Hashable {
    let name: String
    var color: String
    var order: Int
    var folders: [String]
    var id: String { name }
}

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
