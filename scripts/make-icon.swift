#!/usr/bin/env swift
// Generates the macOS app icon (AppIcon.icns + 1024 preview PNG)
// from the open-source Lucide glyphs in assets/ (monitor + sun, ISC license).
//
// Usage: swift scripts/make-icon.swift [assets-directory]

import AppKit

let fileManager = FileManager.default
let projectRoot = URL(fileURLWithPath: fileManager.currentDirectoryPath)
let assetsDir = CommandLine.arguments.count > 1
    ? URL(fileURLWithPath: CommandLine.arguments[1])
    : projectRoot.appendingPathComponent("assets")

let canvas: CGFloat = 1024
let iconInset: CGFloat = 100
let iconSide: CGFloat = canvas - iconInset * 2   // 824

func rgb(_ hex: UInt32, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: alpha)
}

func svgImage(_ name: String, tint: NSColor, strokeWidth: CGFloat? = nil) -> NSImage {
    let url = assetsDir.appendingPathComponent(name)
    guard var svg = try? String(contentsOf: url, encoding: .utf8) else {
        fatalError("Missing asset: \(url.path)")
    }
    let c = tint.usingColorSpace(.sRGB) ?? tint
    let hex = String(format: "#%02X%02X%02X",
                     Int(round(c.redComponent * 255)),
                     Int(round(c.greenComponent * 255)),
                     Int(round(c.blueComponent * 255)))
    svg = svg.replacingOccurrences(of: "currentColor", with: hex)
    if let sw = strokeWidth {
        svg = svg.replacingOccurrences(of: "stroke-width=\"2\"", with: "stroke-width=\"\(sw)\"")
    }
    guard let img = NSImage(data: Data(svg.utf8)) else {
        fatalError("Could not load SVG: \(name)")
    }
    return img
}

// MARK: - Render the 1024×1024 master

let rep = NSBitmapImageRep(bitmapDataPlanes: nil,
                           pixelsWide: Int(canvas), pixelsHigh: Int(canvas),
                           bitsPerSample: 8, samplesPerPixel: 4,
                           hasAlpha: true, isPlanar: false,
                           colorSpaceName: .calibratedRGB,
                           bitmapFormat: [],
                           bytesPerRow: 0, bitsPerPixel: 0)!

NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

let fullRect = NSRect(x: 0, y: 0, width: canvas, height: canvas)
NSColor.clear.setFill()
fullRect.fill()

// Rounded-rect body with soft drop shadow.
let bodyRect = NSRect(x: iconInset, y: iconInset, width: iconSide, height: iconSide)
let bodyPath = NSBezierPath(roundedRect: bodyRect, xRadius: 185, yRadius: 185)

let dropShadow = NSShadow()
dropShadow.shadowBlurRadius = 36
dropShadow.shadowOffset = NSSize(width: 0, height: -18)
dropShadow.shadowColor = NSColor.black.withAlphaComponent(0.32)
NSGraphicsContext.saveGraphicsState()
dropShadow.set()
NSColor.black.setFill()
bodyPath.fill()
NSGraphicsContext.restoreGraphicsState()

// Background gradient, deep indigo at the bottom to bright blue at the top.
let bgGradient = NSGradient(colors: [rgb(0x1B2F8F), rgb(0x3D63F5), rgb(0x5B8CFF)])!
bgGradient.draw(in: bodyPath, angle: 90)

// Everything else is clipped to the icon body.
NSGraphicsContext.saveGraphicsState()
bodyPath.addClip()

// Soft light bloom behind the monitor.
let bloom = NSGradient(colorsAndLocations:
    (NSColor.white.withAlphaComponent(0.24), 0.0),
    (NSColor.white.withAlphaComponent(0.0), 1.0))!
bloom.draw(fromCenter: NSPoint(x: 512, y: 560), radius: 0,
           toCenter: NSPoint(x: 512, y: 560), radius: 360, options: [])

// Top-edge sheen.
let sheen = NSGradient(colorsAndLocations:
    (NSColor.white.withAlphaComponent(0.20), 0.0),
    (NSColor.white.withAlphaComponent(0.0), 0.45))!
sheen.draw(in: NSRect(x: iconInset, y: iconInset, width: iconSide, height: iconSide), angle: 270)

// Monitor glyph geometry (Lucide monitor viewBox 24×24: screen x 2..22, y 3..17).
let glyphSide: CGFloat = 560
let glyphRect = NSRect(x: (canvas - glyphSide) / 2, y: 232, width: glyphSide, height: glyphSide)
let unit = glyphSide / 24
let screenRect = NSRect(x: glyphRect.minX + 2 * unit,
                        y: glyphRect.minY + (24 - 17) * unit,
                        width: 20 * unit,
                        height: 14 * unit)

// Dark glass screen fill.
let screenPath = NSBezierPath(roundedRect: screenRect.insetBy(dx: 4, dy: 4), xRadius: 43, yRadius: 43)
let screenGradient = NSGradient(colors: [rgb(0x0C1746, 0.86), rgb(0x152C82, 0.86)])!
screenGradient.draw(in: screenPath, angle: 90)

// Screen glass highlight.
NSGraphicsContext.saveGraphicsState()
screenPath.addClip()
let glass = NSGradient(colorsAndLocations:
    (NSColor.white.withAlphaComponent(0.16), 0.0),
    (NSColor.white.withAlphaComponent(0.0), 0.55))!
glass.draw(in: NSRect(x: screenRect.minX, y: screenRect.midY, width: screenRect.width, height: screenRect.height / 2), angle: 270)
NSGraphicsContext.restoreGraphicsState()

// Warm sun glyph inside the screen.
let sunSide: CGFloat = 196
let sunRect = NSRect(x: screenRect.midX - sunSide / 2,
                     y: screenRect.midY - sunSide / 2 - 2,
                     width: sunSide, height: sunSide)
let sunImage = svgImage("lucide-sun.svg", tint: rgb(0xFFD43B))
let sunShadow = NSShadow()
sunShadow.shadowBlurRadius = 30
sunShadow.shadowOffset = .zero
sunShadow.shadowColor = NSColor(calibratedRed: 1.0, green: 0.78, blue: 0.18, alpha: 0.75)
NSGraphicsContext.saveGraphicsState()
sunShadow.set()
sunImage.draw(in: sunRect, from: .zero, operation: .sourceOver, fraction: 1.0)
NSGraphicsContext.restoreGraphicsState()

// Monitor outline + stand in white.
let monitorImage = svgImage("lucide-monitor.svg", tint: rgb(0xFFFFFF))
let monitorShadow = NSShadow()
monitorShadow.shadowBlurRadius = 22
monitorShadow.shadowOffset = NSSize(width: 0, height: -8)
monitorShadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
NSGraphicsContext.saveGraphicsState()
monitorShadow.set()
monitorImage.draw(in: glyphRect, from: .zero, operation: .sourceOver, fraction: 1.0)
NSGraphicsContext.restoreGraphicsState()

// Inner rim light along the body edge.
bodyPath.lineWidth = 10
NSColor.white.withAlphaComponent(0.16).setStroke()
bodyPath.stroke()

NSGraphicsContext.restoreGraphicsState() // end body clip

NSGraphicsContext.restoreGraphicsState() // end current context

// MARK: - Export master PNG + iconset

let masterPNG = rep.representation(using: .png, properties: [:])!
let masterPNGURL = assetsDir.appendingPathComponent("AppIcon-1024.png")
try masterPNG.write(to: masterPNGURL)

// Build the .iconset by high-quality downscaling of the master.
let iconsetDir = fileManager.temporaryDirectory.appendingPathComponent("AppIcon.iconset")
try? fileManager.removeItem(at: iconsetDir)
try fileManager.createDirectory(at: iconsetDir, withIntermediateDirectories: true)

let masterImage = NSImage(size: NSSize(width: canvas, height: canvas))
masterImage.addRepresentation(rep)

func pngData(at side: Int) -> Data {
    if side == Int(canvas) { return masterPNG }
    let scaled = NSImage(size: NSSize(width: side, height: side))
    scaled.lockFocus()
    NSGraphicsContext.current?.imageInterpolation = .high
    masterImage.draw(in: NSRect(x: 0, y: 0, width: side, height: side),
                     from: fullRect, operation: .sourceOver, fraction: 1.0)
    scaled.unlockFocus()
    let tiff = scaled.tiffRepresentation!
    let bitmap = NSBitmapImageRep(data: tiff)!
    let resized = NSBitmapImageRep(bitmapDataPlanes: nil,
                                   pixelsWide: side, pixelsHigh: side,
                                   bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false,
                                   colorSpaceName: .calibratedRGB,
                                   bitmapFormat: [],
                                   bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: resized)
    NSGraphicsContext.current?.imageInterpolation = .high
    bitmap.draw(in: NSRect(x: 0, y: 0, width: side, height: side))
    NSGraphicsContext.restoreGraphicsState()
    return resized.representation(using: .png, properties: [:])!
}

let variants: [(name: String, side: Int)] = [
    ("icon_16x16.png", 16), ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32), ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128), ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256), ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512), ("icon_512x512@2x.png", 1024),
]
for v in variants {
    try pngData(at: v.side).write(to: iconsetDir.appendingPathComponent(v.name))
}

let icnsURL = assetsDir.appendingPathComponent("AppIcon.icns")
let iconutil = Process()
iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
iconutil.arguments = ["-c", "icns", iconsetDir.path, "-o", icnsURL.path]
try iconutil.run()
iconutil.waitUntilExit()
guard iconutil.terminationStatus == 0 else { fatalError("iconutil failed") }
try? fileManager.removeItem(at: iconsetDir)

print("✅ Wrote \(icnsURL.path)")
print("✅ Wrote \(masterPNGURL.path)")
