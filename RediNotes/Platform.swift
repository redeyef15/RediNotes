import SwiftUI
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
typealias PlatformImage = NSImage
#else
import UIKit
typealias PlatformImage = UIImage
#endif

/// Small helpers that let the same code run on the Mac and on the iPad.
enum Platform {
    #if os(macOS)
    static let isTouch = false
    #else
    static let isTouch = true
    #endif

    static func loadImage(_ url: URL) -> PlatformImage? {
        #if os(macOS)
        guard let image = NSImage(contentsOf: url), image.isValid else { return nil }
        return image
        #else
        return Store.withReadable(url) { UIImage(contentsOfFile: $0.path) }
        #endif
    }

    static func image(from data: Data) -> PlatformImage? {
        #if os(macOS)
        guard let image = NSImage(data: data), image.isValid else { return nil }
        return image
        #else
        return UIImage(data: data)
        #endif
    }

    static func pngData(_ image: PlatformImage) -> Data? {
        #if os(macOS)
        guard let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) else { return nil }
        return rep.representation(using: .png, properties: [:])
        #else
        return image.pngData()
        #endif
    }

    /// Crops a picture to a square and shrinks it, for folder icons.
    static func squarePNG(_ image: PlatformImage, side: CGFloat = 256) -> Data? {
        let size = image.size
        let scale = max(side / max(size.width, 1), side / max(size.height, 1))
        let drawn = CGSize(width: size.width * scale, height: size.height * scale)
        let rect = CGRect(x: (side - drawn.width) / 2, y: (side - drawn.height) / 2,
                          width: drawn.width, height: drawn.height)
        #if os(macOS)
        let out = NSImage(size: NSSize(width: side, height: side))
        out.lockFocus()
        image.draw(in: rect)
        out.unlockFocus()
        return pngData(out)
        #else
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format)
        return renderer.pngData { _ in image.draw(in: rect) }
        #endif
    }
}

extension Image {
    init(platformImage: PlatformImage) {
        #if os(macOS)
        self.init(nsImage: platformImage)
        #else
        self.init(uiImage: platformImage)
        #endif
    }
}

extension Color {
    static var pageBackground: Color {
        #if os(macOS)
        Color(nsColor: .textBackgroundColor)
        #else
        Color(uiColor: .systemBackground)
        #endif
    }

    static var cardBackground: Color {
        #if os(macOS)
        Color(nsColor: .controlBackgroundColor)
        #else
        Color(uiColor: .secondarySystemBackground)
        #endif
    }
}

extension View {
    /// A button that looks like a link (breadcrumbs).
    @ViewBuilder func linkButtonStyle() -> some View {
        #if os(macOS)
        self.buttonStyle(.link)
        #else
        self.buttonStyle(.borderless)
        #endif
    }

    /// The bar along the top of an item has to win over page scrolling on the iPad.
    @ViewBuilder func dragGesture<G: Gesture>(_ g: G) -> some View {
        #if os(macOS)
        self.gesture(g)
        #else
        self.highPriorityGesture(g)
        #endif
    }
}
