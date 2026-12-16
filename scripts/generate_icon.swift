#!/usr/bin/env swift
// swiftlint:disable all

// Generates the SaneHosts app icon set.
//
// Same artwork as before: the SF Symbol "network.badge.shield.half.filled" in the
// SaneHosts blue on the navy gradient. Same convention as SaneClip and SaneBar:
// opaque full-square PNGs with no alpha and no baked-in squircle, because macOS
// applies its own squircle mask. The Setapp icon (squircle with transparent margin)
// is made from the 1024 PNG by SaneProcess scripts/setapp_icon_tool.swift.
//
// Every size is drawn from vectors at its own pixel size (nothing is scaled up).
// Small sizes use a heavier symbol weight and a slightly larger symbol so the
// globe lines stay readable at 16 and 32 px.
//
// Run from anywhere: swift scripts/generate_icon.swift

import AppKit
import CoreGraphics
import Foundation

let symbolName = "network.badge.shield.half.filled"

// Brand colors (unchanged)
let bgTop = CGColor(srgbRed: 0x1A / 255.0, green: 0x27 / 255.0, blue: 0x44 / 255.0, alpha: 1)
let bgBottom = CGColor(srgbRed: 0x0D / 255.0, green: 0x15 / 255.0, blue: 0x25 / 255.0, alpha: 1)
let iconColor = NSColor(srgbRed: 0x5F / 255.0, green: 0xA8 / 255.0, blue: 0xD3 / 255.0, alpha: 1)

let outputDir = "SaneHosts/Assets.xcassets/AppIcon.appiconset"

let sizes: [(String, Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024)
]

/// Symbol weight per pixel size: thin strokes blur into mush below 128 px.
func weight(for px: Int) -> NSFont.Weight {
    switch px {
    case ...16: .heavy
    case ...32: .semibold
    case ...64: .medium
    default: .regular
    }
}

/// Share of the canvas the symbol's longest side fills (SaneClip art spans ~55% x 66%, old SaneHosts ~60%).
func artShare(for px: Int) -> CGFloat {
    switch px {
    case ...16: 0.84
    case ...32: 0.74
    case ...64: 0.68
    default: 0.62
    }
}

/// Bounds of the symbol's non-transparent pixels, in the symbol's own point space.
func inkBounds(of symbol: NSImage) -> CGRect {
    let size = symbol.size
    let k: CGFloat = 4
    let pw = Int((size.width * k).rounded(.up)), ph = Int((size.height * k).rounded(.up))
    let ctx = CGContext(data: nil, width: pw, height: ph, bitsPerComponent: 8, bytesPerRow: pw * 4,
                        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
    symbol.draw(in: NSRect(x: 0, y: 0, width: CGFloat(pw), height: CGFloat(ph)))
    NSGraphicsContext.restoreGraphicsState()
    let buf = ctx.data!.assumingMemoryBound(to: UInt8.self)
    var minX = pw, minY = ph, maxX = -1, maxY = -1
    for row in 0..<ph {
        for col in 0..<pw where buf[(row * pw + col) * 4 + 3] > 8 {
            minX = min(minX, col); maxX = max(maxX, col)
            minY = min(minY, row); maxY = max(maxY, row)
        }
    }
    // Row 0 of the buffer is the top of the image.
    return CGRect(x: CGFloat(minX) / k, y: CGFloat(ph - 1 - maxY) / k,
                  width: CGFloat(maxX - minX + 1) / k, height: CGFloat(maxY - minY + 1) / k)
}

func createIcon(px: Int) -> Data? {
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    guard let ctx = CGContext(
        data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
    ) else { return nil }
    ctx.interpolationQuality = .high
    ctx.setShouldAntialias(true)

    let s = CGFloat(px)

    // Background: diagonal navy gradient, top-left lighter (same as before).
    let gradient = CGGradient(colorsSpace: cs, colors: [bgTop, bgBottom] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(gradient, start: CGPoint(x: 0, y: s), end: CGPoint(x: s, y: 0), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])

    // Symbol, drawn as vectors at this exact pixel size.
    let config = NSImage.SymbolConfiguration(pointSize: 200, weight: weight(for: px))
        .applying(NSImage.SymbolConfiguration(paletteColors: [iconColor]))
    guard let symbol = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)?
        .withSymbolConfiguration(config) else { return nil }

    // Fit the visible ink (not the symbol's padded box) to the art share, centered.
    let natural = symbol.size
    let ink = inkBounds(of: symbol)
    if ProcessInfo.processInfo.environment["ICON_DEBUG"] != nil { print("px \(px) natural \(natural) ink \(ink)") }
    let scale = (s * artShare(for: px)) / max(ink.width, ink.height)
    let w = natural.width * scale
    let h = natural.height * scale
    var x = (s - ink.width * scale) / 2 - ink.minX * scale
    var y = (s - ink.height * scale) / 2 - ink.minY * scale
    // Snap to whole pixels at small sizes so edges land on the pixel grid.
    if px <= 64 { x = x.rounded(); y = y.rounded() }

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
    symbol.draw(in: NSRect(x: x, y: y, width: w, height: h), from: .zero, operation: .sourceOver, fraction: 1)
    NSGraphicsContext.restoreGraphicsState()

    guard let image = ctx.makeImage() else { return nil }
    let rep = NSBitmapImageRep(cgImage: image)
    rep.size = NSSize(width: px, height: px)
    return rep.representation(using: .png, properties: [:])
}

let scriptURL = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
let projectDir = scriptURL.deletingLastPathComponent().deletingLastPathComponent().path
let outDir = ProcessInfo.processInfo.environment["ICON_OUTPUT_DIR"] ?? "\(projectDir)/\(outputDir)"

print("Generating SaneHosts app icons (\(symbolName)) into \(outDir)")
for (filename, size) in sizes {
    let path = "\(outDir)/\(filename)"
    guard let data = createIcon(px: size) else {
        FileHandle.standardError.write(Data("Failed: \(filename)\n".utf8))
        exit(1)
    }
    try! data.write(to: URL(fileURLWithPath: path))
    print("  \(filename) \(size)x\(size)")
}

print("Done: \(sizes.count) files.")
