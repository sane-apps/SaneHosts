#!/usr/bin/env swift
// swiftlint:disable all

// Generates the SaneHosts app icon set.
//
// Variant B: the same SF Symbol "network.badge.shield.half.filled" on the same navy
// gradient, recoloured to the bright cyan SaneClip uses (#4DE6FF, from SaneClip
// scripts/generate_icon.swift) with a SaneClip-style soft glow: a wide deep-cyan
// halo (#1A80B3) plus a tighter bright-cyan halo under the crisp symbol. Same convention as SaneClip and SaneBar:
// opaque full-square PNGs with no alpha and no baked-in squircle, because macOS
// applies its own squircle mask. The Setapp icon (squircle with transparent margin)
// is made from the 1024 PNG by SaneProcess scripts/setapp_icon_tool.swift.
//
// Every size is drawn from vectors at its own pixel size (nothing is scaled up).
// Small sizes (16 to 64 px) draw the globe layer in SaneClip's mid cyan (#33B3D9)
// and the shield layer in the bright cyan, with little or no glow, so the grid
// recedes and the shield reads; heavier weights were tried and closed the grid
// into a spotted disc. The symbol and its two layers are unchanged.
//
// Run from anywhere: swift scripts/generate_icon.swift

import AppKit
import CoreGraphics
import Foundation

let symbolName = "network.badge.shield.half.filled"

// Background (unchanged from variant A)
let bgTop = CGColor(srgbRed: 0x1A / 255.0, green: 0x27 / 255.0, blue: 0x44 / 255.0, alpha: 1)
let bgBottom = CGColor(srgbRed: 0x0D / 255.0, green: 0x15 / 255.0, blue: 0x25 / 255.0, alpha: 1)
// Cyan family from SaneClip scripts/generate_icon.swift (cyanBright, cyanDeep).
let iconColor = NSColor(srgbRed: 0x4D / 255.0, green: 0xE6 / 255.0, blue: 0xFF / 255.0, alpha: 1)
let globeSmallColor = NSColor(srgbRed: 0x33 / 255.0, green: 0xB3 / 255.0, blue: 0xD9 / 255.0, alpha: 1) // SaneClip cyanMid
let glowWide = CGColor(srgbRed: 0x1A / 255.0, green: 0x80 / 255.0, blue: 0xB3 / 255.0, alpha: 1)
let glowTight = CGColor(srgbRed: 0x4D / 255.0, green: 0xE6 / 255.0, blue: 0xFF / 255.0, alpha: 1)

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
    ("icon_512x512@2x.png", 1024),
]

let env = ProcessInfo.processInfo.environment
let weightNames: [String: NSFont.Weight] = [
    "ultralight": .ultraLight, "thin": .thin, "light": .light, "regular": .regular, "medium": .medium, "semibold": .semibold,
    "bold": .bold, "heavy": .heavy, "black": .black,
]

/// Symbol weight per pixel size: thin strokes blur into mush below 128 px.
/// Tested 16 Dec 2026 (light to black): at 32 px and up, heavier weights close the
/// grid's gaps into a spotted disc, so B keeps moderate weights and lets colour do the
/// work (see globeColor). ICON_WEIGHT_<px> overrides, for tests.
func weight(for px: Int) -> NSFont.Weight {
    if let name = env["ICON_WEIGHT_\(px)"], let w = weightNames[name] { return w }
    switch px {
    case ...16: return .semibold
    case ...32: return .regular
    case ...64: return .medium
    default: return .regular
    }
}

/// Globe layer colour per size. Below 128 px the globe drops to SaneClip's mid cyan so its
/// grid recedes and the bright shield carries the icon. ICON_TWOTONE_<px>=0/1 overrides.
func globeColor(for px: Int) -> NSColor {
    let twoTone = env["ICON_TWOTONE_\(px)"].map { $0 == "1" } ?? (px <= 64)
    return twoTone ? globeSmallColor : iconColor
}

/// Glow strength per pixel size: full at 128 px and up, fainter below so the halo
/// does not wash the small grid lines into the background.
func glowStrength(for px: Int) -> CGFloat {
    if let v = env["ICON_GLOW_\(px)"], let d = Double(v) { return CGFloat(d) }
    switch px {
    case ...16: return 0.0
    case ...32: return 0.2
    case ...64: return 0.4
    default: return 1.0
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
    for row in 0 ..< ph {
        for col in 0 ..< pw where buf[(row * pw + col) * 4 + 3] > 8 {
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
        .applying(NSImage.SymbolConfiguration(paletteColors: [iconColor, globeColor(for: px)]))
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

    // Draw the symbol once, as vectors, into its own transparent layer at this pixel size.
    guard let layerCtx = CGContext(
        data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else { return nil }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: layerCtx, flipped: false)
    symbol.draw(in: NSRect(x: x, y: y, width: w, height: h), from: .zero, operation: .sourceOver, fraction: 1)
    NSGraphicsContext.restoreGraphicsState()
    guard let symbolLayer = layerCtx.makeImage() else { return nil }
    let full = CGRect(x: 0, y: 0, width: s, height: s)

    // Glow, SaneClip style: a wide soft deep-cyan halo, then a tighter bright-cyan halo.
    // Only the shadow is painted: the layer itself is drawn far off-canvas and its
    // shadow is offset back onto the icon, so the crisp symbol is composited once.
    let g = glowStrength(for: px)
    if g > 0 {
        let away = s * 4
        let halos: [(blur: CGFloat, color: CGColor, alpha: CGFloat)] = [
            (s * 0.090, glowWide, 0.85),
            (s * 0.045, glowWide, 0.70),
            (s * 0.018, glowTight, 0.45)
        ]
        for halo in halos {
            ctx.saveGState()
            ctx.setShadow(offset: CGSize(width: -away, height: 0), blur: halo.blur,
                          color: halo.color.copy(alpha: halo.alpha * g))
            ctx.draw(symbolLayer, in: full.offsetBy(dx: away, dy: 0))
            ctx.restoreGState()
        }
    }

    // Crisp symbol on top, pixel for pixel.
    ctx.draw(symbolLayer, in: full)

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
