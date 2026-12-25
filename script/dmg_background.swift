#!/usr/bin/env swift
// [INPUT]: App icon, Maple Mono font, and optional version string.
// [OUTPUT]: Blueprint & Dot Grid DMG backgrounds (1x/@2x) and light/dark UpdateOffer hero assets.
// [POS]: Single visual source shared by the macOS DMG installer and Sparkle update sheet.
import AppKit
import CoreText
import Foundation

struct Palette {
    let background: NSColor
    let dot: NSColor
    let frame: NSColor
    let crop: NSColor
    let accent: NSColor
    let accentFill: NSColor
    let reticleStroke: NSColor
    let reticleFill: NSColor
    let footer: NSColor
}

let lightPalette = Palette(
    background: NSColor(srgbRed: 0.961, green: 0.965, blue: 0.973, alpha: 1),       // #F5F6F8
    dot: NSColor(srgbRed: 0.118, green: 0.165, blue: 0.267, alpha: 0.145),
    frame: NSColor(srgbRed: 0.180, green: 0.341, blue: 0.620, alpha: 0.15),
    crop: NSColor(srgbRed: 0.180, green: 0.341, blue: 0.620, alpha: 0.44),
    accent: NSColor(srgbRed: 0.180, green: 0.341, blue: 0.620, alpha: 1),            // #2E579E
    accentFill: NSColor(srgbRed: 0.180, green: 0.341, blue: 0.620, alpha: 0.085),
    reticleStroke: NSColor(srgbRed: 0.937, green: 0.514, blue: 0.196, alpha: 0.56), // #EF8332
    reticleFill: NSColor(srgbRed: 0.937, green: 0.514, blue: 0.196, alpha: 0.065),
    footer: NSColor(srgbRed: 0.118, green: 0.165, blue: 0.267, alpha: 0.44)
)

let darkPalette = Palette(
    background: NSColor(srgbRed: 0.082, green: 0.063, blue: 0.118, alpha: 1),       // #15101E
    dot: NSColor(srgbRed: 0.667, green: 0.608, blue: 0.855, alpha: 0.175),
    frame: NSColor(srgbRed: 0.667, green: 0.608, blue: 0.855, alpha: 0.14),
    crop: NSColor(srgbRed: 0.667, green: 0.608, blue: 0.855, alpha: 0.34),
    accent: NSColor(srgbRed: 0.471, green: 0.600, blue: 0.808, alpha: 1),            // #7899CE
    accentFill: NSColor(srgbRed: 0.471, green: 0.600, blue: 0.808, alpha: 0.14),
    reticleStroke: NSColor(srgbRed: 0.937, green: 0.514, blue: 0.196, alpha: 0.62),
    reticleFill: NSColor(srgbRed: 0.937, green: 0.514, blue: 0.196, alpha: 0.10),
    footer: NSColor(srgbRed: 0.780, green: 0.745, blue: 0.875, alpha: 0.44)
)

let scriptURL = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
let rootURL = scriptURL.deletingLastPathComponent().deletingLastPathComponent()
let fontURL = rootURL.appendingPathComponent("macos/Tokenory/Resources/Fonts/MapleMono-NF-CN-SemiBold.ttf")
let iconURL = rootURL.appendingPathComponent("assets/brand/app-icon.png")

let mapleDescriptor: CTFontDescriptor? = {
    (CTFontManagerCreateFontDescriptorsFromURL(fontURL as CFURL) as? [CTFontDescriptor])?.first
}()

func monoFont(size: CGFloat) -> NSFont {
    if let descriptor = mapleDescriptor {
        return CTFontCreateWithFontDescriptor(descriptor, size, nil) as NSFont
    }
    return .monospacedSystemFont(ofSize: size, weight: .semibold)
}

func makeBitmap(width: Int, height: Int, scale: Int, draw: (CGContext) -> Void) -> NSBitmapImageRep {
    let pixelW = width * scale
    let pixelH = height * scale
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: pixelW,
        pixelsHigh: pixelH,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .calibratedRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    )!
    rep.size = NSSize(width: width, height: height)

    let graphics = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = graphics
    let ctx = graphics.cgContext
    // Use top-left origin in points so coordinates match Finder and SwiftUI directly.
    ctx.translateBy(x: 0, y: CGFloat(height))
    ctx.scaleBy(x: 1, y: -1)
    ctx.setShouldAntialias(true)
    ctx.setAllowsAntialiasing(true)
    draw(ctx)
    NSGraphicsContext.restoreGraphicsState()
    return rep
}

func savePNG(_ rep: NSBitmapImageRep, to url: URL) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    guard let data = rep.representation(using: .png, properties: [:]) else {
        throw NSError(domain: "dmg_background", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed to encode PNG"])
    }
    try data.write(to: url)
}

func drawDotGrid(in ctx: CGContext, width: CGFloat, height: CGFloat, step: CGFloat, radius: CGFloat, color: NSColor) {
    ctx.saveGState()
    ctx.setFillColor(color.cgColor)
    var y = step * 0.5
    while y < height {
        var x = step * 0.5
        while x < width {
            ctx.fillEllipse(in: CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2))
            x += step
        }
        y += step
    }
    ctx.restoreGState()
}

func drawCropMarks(in ctx: CGContext, rect: CGRect, arm: CGFloat, color: NSColor, bottom: Bool = true) {
    ctx.saveGState()
    ctx.setStrokeColor(color.cgColor)
    ctx.setLineWidth(1.5)
    ctx.setLineCap(.square)
    let corners: [(CGFloat, CGFloat, CGFloat, CGFloat)] = bottom ? [
        (rect.minX, rect.minY, 1, 1),
        (rect.maxX, rect.minY, -1, 1),
        (rect.minX, rect.maxY, 1, -1),
        (rect.maxX, rect.maxY, -1, -1)
    ] : [
        (rect.minX, rect.minY, 1, 1),
        (rect.maxX, rect.minY, -1, 1)
    ]
    for (x, y, dx, dy) in corners {
        ctx.move(to: CGPoint(x: x, y: y + dy * arm))
        ctx.addLine(to: CGPoint(x: x, y: y))
        ctx.addLine(to: CGPoint(x: x + dx * arm, y: y))
    }
    ctx.strokePath()
    ctx.restoreGState()
}

func drawText(_ text: String, at point: CGPoint, font: NSFont, color: NSColor, alignment: NSTextAlignment = .left, in ctx: CGContext) {
    let attrs: [NSAttributedString.Key: Any] = [
        .font: font,
        .foregroundColor: color
    ]
    let attrStr = NSAttributedString(string: text, attributes: attrs)
    let size = attrStr.size()
    let drawX: CGFloat
    switch alignment {
    case .center: drawX = point.x - size.width / 2
    case .right: drawX = point.x - size.width
    default: drawX = point.x
    }
    let drawY = point.y - size.height / 2
    ctx.saveGState()
    // Flip back locally for NSAttributedString drawing.
    ctx.translateBy(x: drawX, y: drawY + size.height)
    ctx.scaleBy(x: 1, y: -1)
    attrStr.draw(at: .zero)
    ctx.restoreGState()
}

func renderDMG(scale: Int, version: String?) -> NSBitmapImageRep {
    let W = 600, H = 380
    let p = lightPalette
    return makeBitmap(width: W, height: H, scale: scale) { ctx in
        let full = CGRect(x: 0, y: 0, width: W, height: H)
        ctx.setFillColor(p.background.cgColor)
        ctx.fill(full)

        drawDotGrid(in: ctx, width: CGFloat(W), height: CGFloat(H), step: 16, radius: 0.85, color: p.dot)

        // Subtle inset engineering border + corner crop marks (sized for Finder's ~352 pt content area).
        let visibleH: CGFloat = 352
        let frameRect = CGRect(x: 16, y: 14, width: CGFloat(W) - 32, height: visibleH - 28)
        let framePath = CGPath(roundedRect: frameRect, cornerWidth: 10, cornerHeight: 10, transform: nil)
        ctx.saveGState()
        ctx.setStrokeColor(p.frame.cgColor)
        ctx.setLineWidth(1)
        ctx.addPath(framePath)
        ctx.strokePath()
        ctx.restoreGState()

        drawCropMarks(in: ctx, rect: CGRect(x: 11, y: 9, width: CGFloat(W) - 22, height: visibleH - 18), arm: 9, color: p.crop)

        // Icon bay centers aligned with create-dmg (--icon Tokenory.app 168 148, --app-drop-link 432 148).
        let cy: CGFloat = 148
        let slotSize: CGFloat = 116

        // Left slot: Tokenory.app bay
        let leftRect = CGRect(x: 168 - slotSize / 2, y: cy - slotSize / 2, width: slotSize, height: slotSize)
        let leftPath = CGPath(roundedRect: leftRect, cornerWidth: 26, cornerHeight: 26, transform: nil)
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -6), blur: 18, color: NSColor(srgbRed: 0.06, green: 0.09, blue: 0.16, alpha: 0.07).cgColor)
        ctx.setFillColor(NSColor(white: 1, alpha: 0.78).cgColor)
        ctx.addPath(leftPath)
        ctx.fillPath()
        ctx.restoreGState()

        ctx.saveGState()
        ctx.setStrokeColor(NSColor(srgbRed: 0.10, green: 0.14, blue: 0.22, alpha: 0.09).cgColor)
        ctx.setLineWidth(1)
        ctx.addPath(leftPath)
        ctx.strokePath()
        ctx.restoreGState()

        // Right slot: Applications drop target
        let rightRect = CGRect(x: 432 - slotSize / 2, y: cy - slotSize / 2, width: slotSize, height: slotSize)
        let rightPath = CGPath(roundedRect: rightRect, cornerWidth: 26, cornerHeight: 26, transform: nil)
        ctx.saveGState()
        ctx.setFillColor(NSColor(srgbRed: 0.180, green: 0.341, blue: 0.620, alpha: 0.055).cgColor)
        ctx.addPath(rightPath)
        ctx.fillPath()
        ctx.setStrokeColor(NSColor(srgbRed: 0.180, green: 0.341, blue: 0.620, alpha: 0.36).cgColor)
        ctx.setLineWidth(1.5)
        ctx.setLineDash(phase: 0, lengths: [5.5, 4.5])
        ctx.addPath(rightPath)
        ctx.strokePath()
        ctx.restoreGState()

        // Center connector: .install() pill + crisp blueprint arrow.
        let pillRect = CGRect(x: 300 - 41, y: cy - 26, width: 82, height: 22)
        let pillPath = CGPath(roundedRect: pillRect, cornerWidth: 11, cornerHeight: 11, transform: nil)
        ctx.saveGState()
        ctx.setFillColor(p.accentFill.cgColor)
        ctx.addPath(pillPath)
        ctx.fillPath()
        ctx.restoreGState()
        drawText(".install()", at: CGPoint(x: 300, y: cy - 15), font: monoFont(size: 11), color: p.accent, alignment: .center, in: ctx)

        ctx.saveGState()
        ctx.setStrokeColor(p.accent.cgColor)
        ctx.setLineWidth(1.8)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        let arrowY = cy + 10
        ctx.move(to: CGPoint(x: 266, y: arrowY))
        ctx.addLine(to: CGPoint(x: 332, y: arrowY))
        ctx.move(to: CGPoint(x: 325, y: arrowY - 5.5))
        ctx.addLine(to: CGPoint(x: 332, y: arrowY))
        ctx.addLine(to: CGPoint(x: 325, y: arrowY + 5.5))
        ctx.strokePath()
        ctx.restoreGState()

        // Bottom engineering spec footer.
        let leftSpec = version.map { "TOKENORY \($0)" } ?? "TOKENORY"
        drawText(leftSpec, at: CGPoint(x: 32, y: 318), font: monoFont(size: 10), color: p.footer, alignment: .left, in: ctx)
        drawText("APPLE SILICON · MACOS 15+", at: CGPoint(x: 568, y: 318), font: monoFont(size: 10), color: p.footer, alignment: .right, in: ctx)
    }
}

func renderUpdateHero(dark: Bool) -> NSBitmapImageRep {
    let W = 464, H = 132
    let p = dark ? darkPalette : lightPalette
    let icon = NSImage(contentsOf: iconURL)
    return makeBitmap(width: W, height: H, scale: 2) { ctx in
        let full = CGRect(x: 0, y: 0, width: W, height: H)
        ctx.setFillColor(p.background.cgColor)
        ctx.fill(full)

        drawDotGrid(in: ctx, width: CGFloat(W), height: CGFloat(H), step: 14, radius: 0.8, color: p.dot)

        // Centered dashed reticle framing the real Tokenory icon.
        let reticle = CGRect(x: (CGFloat(W) - 86) / 2, y: (CGFloat(H) - 86) / 2, width: 86, height: 86)
        let reticlePath = CGPath(roundedRect: reticle, cornerWidth: 22, cornerHeight: 22, transform: nil)
        ctx.saveGState()
        ctx.setFillColor(p.reticleFill.cgColor)
        ctx.addPath(reticlePath)
        ctx.fillPath()
        ctx.setStrokeColor(p.reticleStroke.cgColor)
        ctx.setLineWidth(1.25)
        ctx.setLineDash(phase: 0, lengths: [4.5, 3.5])
        ctx.addPath(reticlePath)
        ctx.strokePath()
        ctx.restoreGState()

        if let icon, let cgImage = icon.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            let iconRect = CGRect(x: (CGFloat(W) - 68) / 2, y: (CGFloat(H) - 68) / 2, width: 68, height: 68)
            ctx.saveGState()
            ctx.setShadow(
                offset: CGSize(width: 0, height: -6),
                blur: dark ? 22 : 16,
                color: (dark
                    ? NSColor(srgbRed: 0.937, green: 0.514, blue: 0.196, alpha: 0.28)
                    : NSColor(srgbRed: 0.05, green: 0.08, blue: 0.15, alpha: 0.22)).cgColor
            )
            // Flip locally so CGContext.draw renders the image right-side up in our flipped canvas.
            ctx.translateBy(x: iconRect.minX, y: iconRect.maxY)
            ctx.scaleBy(x: 1, y: -1)
            ctx.draw(cgImage, in: CGRect(origin: .zero, size: iconRect.size))
            ctx.restoreGState()
        }
    }
}

// CLI argument parsing:
//   dmg_background.swift <output.png> [--version 0.5.1]
//   dmg_background.swift --update-assets <path/to/UpdateOfferHero.imageset>
let args = Array(CommandLine.arguments.dropFirst())
if args.first == "--update-assets", args.count >= 2 {
    let dir = URL(fileURLWithPath: args[1])
    try savePNG(renderUpdateHero(dark: false), to: dir.appendingPathComponent("UpdateOfferHero-Light@2x.png"))
    try savePNG(renderUpdateHero(dark: true), to: dir.appendingPathComponent("UpdateOfferHero-Dark@2x.png"))
    let contents = """
    {
      "images" : [
        {
          "filename" : "UpdateOfferHero-Light@2x.png",
          "idiom" : "mac",
          "scale" : "2x"
        },
        {
          "appearances" : [
            {
              "appearance" : "luminosity",
              "value" : "dark"
            }
          ],
          "filename" : "UpdateOfferHero-Dark@2x.png",
          "idiom" : "mac",
          "scale" : "2x"
        }
      ],
      "info" : {
        "author" : "xcode",
        "version" : 1
      }
    }
    """
    try contents.write(to: dir.appendingPathComponent("Contents.json"), atomically: true, encoding: .utf8)
    print("Wrote UpdateOfferHero.imageset to \(dir.path)")
} else if let outArg = args.first {
    var version: String?
    if let idx = args.firstIndex(of: "--version"), idx + 1 < args.count {
        version = args[idx + 1]
    }
    let outURL = URL(fileURLWithPath: outArg)
    let stem = outURL.deletingPathExtension().lastPathComponent
    let ext = outURL.pathExtension.isEmpty ? "png" : outURL.pathExtension
    let dir = outURL.deletingLastPathComponent()
    try savePNG(renderDMG(scale: 1, version: version), to: dir.appendingPathComponent("\(stem).\(ext)"))
    try savePNG(renderDMG(scale: 2, version: version), to: dir.appendingPathComponent("\(stem)@2x.\(ext)"))
    print("Wrote DMG backgrounds to \(dir.path)")
} else {
    fputs("usage: dmg_background.swift <output.png> [--version X.Y.Z] | --update-assets <imageset-dir>\n", stderr)
    exit(2)
}
