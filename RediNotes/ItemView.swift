import SwiftUI
import PDFKit
#if os(macOS)
import AppKit
#else
import UIKit
import QuickLook
#endif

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
    @State private var previewURL: URL?
    @Environment(\.openURL) private var openURL

    private var isActive: Bool { hovering || focused.wrappedValue == item.id }
    private var fileURL: URL { folderURL.appendingPathComponent(item.fileName ?? "") }

    var body: some View {
        VStack(spacing: 0) {
            handle
            content
        }
        .background(item.kind == .text && !isActive ? Color.clear : Color.pageBackground)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10)
            .stroke(flash ? Color.yellow : (item.kind != .text || isActive ? Color.secondary.opacity(0.35) : Color.clear),
                    lineWidth: flash ? 4 : 1))
        .shadow(color: .black.opacity(item.kind == .text ? 0 : 0.12), radius: 3, y: 1)
        .onHover { hovering = $0 }
        .contextMenu {
            if item.kind == .file {
                Button("Open") { openFile() }
                #if os(macOS)
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([fileURL]) }
                #endif
            }
            if item.kind == .link, let url = URL(string: item.text) {
                Button("Open link") { openURL(url) }
            }
            Button("Make wider") { item.width = min(900, item.width + 60); onChange() }
            Button("Make narrower") { item.width = max(90, item.width - 60); onChange() }
            Divider()
            Button("Delete", role: .destructive, action: onDelete)
        }
        #if os(iOS)
        .quickLookPreview($previewURL)
        #endif
    }

    private func openFile() {
        #if os(macOS)
        NSWorkspace.shared.open(fileURL)
        #else
        previewURL = fileURL
        #endif
    }

    /// On the iPad there is no mouse to hover with, so text boxes keep a faint bar to grab.
    private var handleOpacity: Double {
        if item.kind != .text || isActive { return 0.18 }
        return Platform.isTouch ? 0.07 : 0
    }

    private var handle: some View {
        Rectangle()
            .fill(Color.secondary.opacity(handleOpacity))
            .frame(width: item.kind == .file ? item.width : item.width + 20, height: Platform.isTouch ? 24 : 14)
            .contentShape(Rectangle())
            .dragGesture(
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
            FileCardContent(item: $item, fileURL: fileURL, onChange: onChange, onOpen: openFile)
        }
    }
}

/// A file shown as a picture of its first page, with its name underneath.
struct FileCardContent: View {
    @Binding var item: PageItem
    let fileURL: URL
    let onChange: () -> Void
    let onOpen: () -> Void

    @State private var thumb: PlatformImage?
    @State private var thumbDone = false
    @State private var resizeStart: Double?

    var body: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .bottomTrailing) {
                Group {
                    if let thumb {
                        Image(platformImage: thumb)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                    } else if thumbDone {
                        VStack(spacing: 6) {
                            Image(systemName: "doc.fill").font(.system(size: 40)).foregroundColor(.gray)
                            Text(fileURL.pathExtension.uppercased()).font(.caption.bold()).foregroundColor(.gray)
                        }
                    } else {
                        ProgressView().controlSize(.small)
                    }
                }
                .frame(width: item.width, height: item.width * 1.3)
                .background(Color.white)
                .contentShape(Rectangle())
                .onTapGesture(count: Platform.isTouch ? 1 : 2) { onOpen() }
                .help("Double-click to open")

                Image(systemName: "arrow.up.left.and.arrow.down.right")
                    .font(.system(size: 11, weight: .bold))
                    .padding(Platform.isTouch ? 9 : 5)
                    .background(Circle().fill(Color.secondary.opacity(0.25)))
                    .padding(4)
                    .contentShape(Rectangle())
                    .dragGesture(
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
            thumbDone = true
        }
    }
}

enum Thumbnailer {
    static func image(for url: URL) async -> PlatformImage? {
        await Task.detached(priority: .userInitiated) { make(url) }.value
    }

    static func make(_ url: URL) -> PlatformImage? {
        let ext = url.pathExtension.lowercased()
        let found: PlatformImage? = Store.withReadable(url) { readable in
            if ext == "pdf", let doc = PDFDocument(url: readable), let page = doc.page(at: 0) {
                return page.thumbnail(of: CGSize(width: 600, height: 780), for: .mediaBox)
            }
            #if os(macOS)
            if let image = NSImage(contentsOf: readable), image.isValid { return image }
            #else
            if let image = UIImage(contentsOfFile: readable.path) { return image }
            #endif
            return nil
        }
        if let found { return found }
        #if os(macOS)
        return NSWorkspace.shared.icon(forFile: url.path)
        #else
        return nil
        #endif
    }
}
