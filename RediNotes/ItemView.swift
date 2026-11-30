import SwiftUI
import AppKit
import PDFKit

/// One item on a folder page, with a bar along its top for moving it.
struct ItemView: View {
    @Binding var item: PageItem
    let folderURL: URL
    var focused: FocusState<UUID?>.Binding
    let flash: Bool
    let onChange: () -> Void
    let onDelete: () -> Void

    @State private var dragStart: CGPoint?
    @State private var hovering = false

    private var isActive: Bool { hovering || focused.wrappedValue == item.id }
    private var fileURL: URL { folderURL.appendingPathComponent(item.fileName ?? "") }

    var body: some View {
        VStack(spacing: 0) {
            handle
            content
        }
        .background(item.kind == .text && !isActive ? Color.clear : Color(nsColor: .textBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10)
            .stroke(flash ? Color.yellow : (item.kind != .text || isActive ? Color.secondary.opacity(0.35) : Color.clear),
                    lineWidth: flash ? 4 : 1))
        .shadow(color: .black.opacity(item.kind == .text ? 0 : 0.12), radius: 3, y: 1)
        .onHover { hovering = $0 }
        .contextMenu {
            if item.kind == .file {
                Button("Open") { NSWorkspace.shared.open(fileURL) }
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([fileURL]) }
            }
            if item.kind == .link, let url = URL(string: item.text) {
                Button("Open link") { NSWorkspace.shared.open(url) }
            }
            Button("Make wider") { item.width = min(900, item.width + 60); onChange() }
            Button("Make narrower") { item.width = max(90, item.width - 60); onChange() }
            Divider()
            Button("Delete", role: .destructive, action: onDelete)
        }
    }

    private var handle: some View {
        Rectangle()
            .fill(Color.secondary.opacity(item.kind != .text || isActive ? 0.18 : 0))
            .frame(width: item.kind == .file ? item.width : item.width + 20, height: 14)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 2, coordinateSpace: .global)
                    .onChanged { g in
                        if dragStart == nil { dragStart = CGPoint(x: item.x, y: item.y) }
                        guard let start = dragStart else { return }
                        item.x = max(0, start.x + g.translation.width)
                        item.y = max(0, start.y + g.translation.height)
                    }
                    .onEnded { _ in
                        dragStart = nil
                        onChange()
                    }
            )
            .help("Drag to move")
    }

    @ViewBuilder
    private var content: some View {
        switch item.kind {
        case .text:
            TextField("Type here…", text: $item.text, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 16))
                .focused(focused, equals: item.id)
                .frame(width: item.width, alignment: .leading)
                .padding(.horizontal, 10)
                .padding(.top, 2)
                .padding(.bottom, 8)
                .onChange(of: item.text) { _ in onChange() }
        case .link:
            VStack(alignment: .leading, spacing: 4) {
                TextField("Name", text: $item.title)
                    .textFieldStyle(.plain)
                    .font(.system(size: 16, weight: .semibold))
                    .onChange(of: item.title) { _ in onChange() }
                if let url = URL(string: item.text) {
                    Link(destination: url) {
                        Label(item.text, systemImage: "link")
                            .font(.system(size: 14))
                            .lineLimit(2)
                    }
                } else {
                    Text(item.text).font(.system(size: 14)).foregroundStyle(.secondary)
                }
            }
            .frame(width: item.width, alignment: .leading)
            .padding(.horizontal, 10)
            .padding(.bottom, 8)
        case .file:
            FileCardContent(item: $item, fileURL: fileURL, onChange: onChange)
        }
    }
}

/// A file shown as a picture of its first page, with its name underneath.
struct FileCardContent: View {
    @Binding var item: PageItem
    let fileURL: URL
    let onChange: () -> Void

    @State private var thumb: NSImage?
    @State private var resizeStart: Double?

    var body: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .bottomTrailing) {
                Group {
                    if let thumb {
                        Image(nsImage: thumb)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                    } else {
                        ProgressView().controlSize(.small)
                    }
                }
                .frame(width: item.width, height: item.width * 1.3)
                .background(Color.white)
                .contentShape(Rectangle())
                .onTapGesture(count: 2) { NSWorkspace.shared.open(fileURL) }
                .help("Double-click to open")

                Image(systemName: "arrow.up.left.and.arrow.down.right")
                    .font(.system(size: 11, weight: .bold))
                    .padding(5)
                    .background(Circle().fill(Color.secondary.opacity(0.25)))
                    .padding(4)
                    .gesture(
                        DragGesture(minimumDistance: 1)
                            .onChanged { g in
                                if resizeStart == nil { resizeStart = item.width }
                                guard let start = resizeStart else { return }
                                item.width = min(800, max(90, start + g.translation.width))
                            }
                            .onEnded { _ in
                                resizeStart = nil
                                onChange()
                            }
                    )
                    .help("Drag to make bigger or smaller")
            }
            TextField("Name", text: $item.title)
                .textFieldStyle(.plain)
                .multilineTextAlignment(.center)
                .font(.system(size: 15, weight: .semibold))
                .padding(6)
                .frame(width: item.width)
                .onChange(of: item.title) { _ in onChange() }
        }
        .task(id: fileURL) {
            thumb = await Thumbnailer.image(for: fileURL)
        }
    }
}

enum Thumbnailer {
    static func image(for url: URL) async -> NSImage {
        await Task.detached(priority: .userInitiated) { make(url) }.value
    }

    static func make(_ url: URL) -> NSImage {
        let ext = url.pathExtension.lowercased()
        if ext == "pdf", let doc = PDFDocument(url: url), let page = doc.page(at: 0) {
            return page.thumbnail(of: NSSize(width: 600, height: 780), for: .mediaBox)
        }
        if let image = NSImage(contentsOf: url), image.isValid {
            return image
        }
        return NSWorkspace.shared.icon(forFile: url.path)
    }
}
