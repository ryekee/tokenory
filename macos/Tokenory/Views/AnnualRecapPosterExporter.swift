// [INPUT]: Merged AnnualRecapReport, target aspect ratio (16:9 or 9:16), and interface language.
// [OUTPUT]: Offscreen SwiftUI high-resolution PNG poster (1600x900 and 1080x1920), a shared preview and share image, and background PNG export after destination selection.
// [POS]: Export and share engine for P7 of the Tokenory Annual Recap window.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
import AppKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

enum RecapPosterRatio: String, CaseIterable, Sendable {
    case landscape16x9 = "16:9"
    case portrait9x16 = "9:16"

    var pixelSize: CGSize {
        switch self {
        case .landscape16x9: CGSize(width: 1600, height: 900)
        case .portrait9x16: CGSize(width: 1080, height: 1920)
        }
    }

    var fileTag: String {
        switch self {
        case .landscape16x9: "desktop-16x9"
        case .portrait9x16: "story-9x16"
        }
    }
}

@MainActor
enum AnnualRecapPosterExporter {
    struct Poster {
        let year: Int
        let ratio: RecapPosterRatio
        let pixels: CGImage
        let preview: NSImage
    }

    static func render(report: AnnualRecapReport, ratio: RecapPosterRatio) -> Poster? {
        let view = AnnualRecapPoster(report: report, tokens: compactTokens(report.totalTokens),
                                    chinese: RecapFormat.isZh, wide: ratio == .landscape16x9)
        let renderer = ImageRenderer(content: view)
        renderer.scale = ratio == .landscape16x9 ? 2 : 3
        guard let pixels = renderer.cgImage else { return nil }
        return Poster(year: report.year, ratio: ratio, pixels: pixels,
                      preview: NSImage(cgImage: pixels, size: ratio.pixelSize))
    }

    // Only the immutable rendered pixels cross the actor boundary. No panel, window,
    // SwiftUI view or ledger data is retained while encoding the file.
    static func writePNG(_ pixels: CGImage, to url: URL) async throws {
        try await Task.detached(priority: .userInitiated) {
            try autoreleasepool {
                let fileManager = FileManager.default
                let staging = try fileManager.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                                   appropriateFor: url, create: true)
                defer { try? fileManager.removeItem(at: staging) }
                let temporary = staging.appendingPathComponent(url.lastPathComponent)
                guard let destination = CGImageDestinationCreateWithURL(temporary as CFURL, UTType.png.identifier as CFString, 1, nil)
                else { throw CocoaError(.fileWriteUnknown) }
                CGImageDestinationAddImage(destination, pixels, nil)
                guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
                if fileManager.fileExists(atPath: url.path) {
                    _ = try fileManager.replaceItemAt(url, withItemAt: temporary)
                } else {
                    try fileManager.moveItem(at: temporary, to: url)
                }
            }
        }.value
    }

    static func savePNG(_ poster: Poster, from window: NSWindow?) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = "tokenory-\(poster.year)-recap-\(poster.ratio.fileTag).png"
        panel.title = RecapFormat.text("导出年度总结海报", "Export Annual Recap Poster")

        let handle: (NSApplication.ModalResponse) -> Void = { [pixels = poster.pixels] response in
            guard response == .OK, let url = panel.url else { return }
            Task {
                do { try await writePNG(pixels, to: url) }
                catch { NSApp.presentError(error) }
            }
        }
        if let window {
            panel.beginSheetModal(for: window, completionHandler: handle)
        } else {
            handle(panel.runModal())
        }
    }

    static func sharePNG(_ poster: Poster, relativeTo view: NSView) {
        let picker = NSSharingServicePicker(items: [poster.preview])
        picker.show(relativeTo: view.bounds, of: view, preferredEdge: .minY)
    }
}
