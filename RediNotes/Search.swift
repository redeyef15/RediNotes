import SwiftUI
import PDFKit

struct SearchHit: Identifiable {
    let id = UUID()
    let ref: FolderRef
    let itemID: UUID?
    let icon: String
    let title: String
    let snippet: String
}

/// Looks through shelf and folder names, text boxes, links, file names
/// and the text inside PDFs.
final class SearchEngine: @unchecked Sendable {
    static let shared = SearchEngine()
    private var pdfCache: [String: (Date, String)] = [:]
    private let lock = NSLock()

    private func pdfText(_ url: URL) -> String {
        let mod = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
        lock.lock()
        if let cached = pdfCache[url.path], cached.0 == mod {
            lock.unlock()
            return cached.1
        }
        lock.unlock()
        let text = Store.withReadable(url) { PDFDocument(url: $0)?.string } ?? ""
        lock.lock()
        pdfCache[url.path] = (mod, text)
        lock.unlock()
        return text
    }

    func search(_ term: String, root: URL) -> [SearchHit] {
        let t = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return [] }
        func match(_ s: String) -> Bool {
            s.range(of: t, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        }
        var hits: [SearchHit] = []
        for shelf in Store.subfolders(of: root) {
            let shelfDir = root.appendingPathComponent(shelf)
            for folder in Store.subfolders(of: shelfDir) {
                let ref = FolderRef(shelf: shelf, name: folder)
                let dir = shelfDir.appendingPathComponent(folder)
                if match(folder) || match(shelf) {
                    hits.append(SearchHit(ref: ref, itemID: nil, icon: "folder.fill", title: folder,
                                          snippet: "Folder on the \(shelf) shelf"))
                }
                for item in Store.readPage(at: dir).items {
                    switch item.kind {
                    case .text:
                        if match(item.text) {
                            let first = item.text.split(separator: "\n").first.map(String.init) ?? item.text
                            hits.append(SearchHit(ref: ref, itemID: item.id, icon: "text.alignleft",
                                                  title: String(first.prefix(80)),
                                                  snippet: SearchEngine.snippet(item.text, t)))
                        }
                    case .link:
                        if match(item.text) || match(item.title) {
                            hits.append(SearchHit(ref: ref, itemID: item.id, icon: "link",
                                                  title: item.title.isEmpty ? item.text : item.title,
                                                  snippet: item.text))
                        }
                    case .file:
                        let name = item.fileName ?? ""
                        if match(item.title) || match(name) {
                            hits.append(SearchHit(ref: ref, itemID: item.id, icon: "doc.fill",
                                                  title: item.title.isEmpty ? name : item.title, snippet: name))
                        } else if name.lowercased().hasSuffix(".pdf") {
                            let text = pdfText(dir.appendingPathComponent(name))
                            if match(text) {
                                hits.append(SearchHit(ref: ref, itemID: item.id, icon: "doc.text.magnifyingglass",
                                                      title: item.title.isEmpty ? name : item.title,
                                                      snippet: "Inside the PDF: " + SearchEngine.snippet(text, t)))
                            }
                        }
                    }
                }
            }
        }
        return hits
    }

    static func snippet(_ s: String, _ t: String) -> String {
        guard let r = s.range(of: t, options: [.caseInsensitive, .diacriticInsensitive]) else {
            return String(s.prefix(140))
        }
        let start = s.index(r.lowerBound, offsetBy: -50, limitedBy: s.startIndex) ?? s.startIndex
        let end = s.index(r.upperBound, offsetBy: 80, limitedBy: s.endIndex) ?? s.endIndex
        let middle = String(s[start..<end]).replacingOccurrences(of: "\n", with: " ")
        return (start > s.startIndex ? "…" : "") + middle + (end < s.endIndex ? "…" : "")
    }
}

func highlighted(_ s: String, _ term: String) -> AttributedString {
    var a = AttributedString(s)
    let t = term.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !t.isEmpty else { return a }
    var from = a.startIndex
    while from < a.endIndex,
          let r = a[from...].range(of: t, options: [.caseInsensitive, .diacriticInsensitive]) {
        a[r].backgroundColor = Color.yellow.opacity(0.45)
        from = r.upperBound
    }
    return a
}

struct SearchResultsView: View {
    let query: String
    let hits: [SearchHit]
    let searching: Bool
    let open: (FolderRef, UUID?) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(hits.isEmpty
                         ? (searching ? "Searching…" : "Nothing found for “\(query)”. Try another word.")
                         : "\(hits.count) result\(hits.count == 1 ? "" : "s") for “\(query)”")
                        .font(.title2.bold())
                    if searching { ProgressView().controlSize(.small) }
                }
                ForEach(hits) { hit in
                    Button { open(hit.ref, hit.itemID) } label: {
                        HStack(alignment: .top, spacing: 12) {
                            Image(systemName: hit.icon).font(.system(size: 22)).frame(width: 30)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(highlighted(hit.title, query)).font(.system(size: 17, weight: .semibold))
                                if !hit.snippet.isEmpty {
                                    Text(highlighted(hit.snippet, query)).font(.system(size: 15)).foregroundStyle(.secondary)
                                }
                                Text("Found in \(hit.ref.shelf) › \(hit.ref.name)")
                                    .font(.system(size: 14)).foregroundColor(.accentColor)
                            }
                            Spacer()
                        }
                        .padding(12)
                        .background(RoundedRectangle(cornerRadius: 10).fill(Color.cardBackground))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
