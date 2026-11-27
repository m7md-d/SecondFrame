#!/usr/bin/env swift
// Unified icon generator for SecondFrame (macOS .iconset + Android mipmaps & adaptive icons).
// Usage:
//   scripts/generate_icons.swift --macos   <output.iconset>
//   scripts/generate_icons.swift --android <android/app/src/main/res>
import AppKit
import CoreGraphics
import Foundation

enum Mode {
    case macos(String)
    case android(String)
    case both(String, String)
}

func parseArgs() -> Mode {
    var macOut: String?
    var androidOut: String?
    var it = CommandLine.arguments.dropFirst().makeIterator()
    while let a = it.next() {
        switch a {
        case "--macos": macOut = it.next()
        case "--android": androidOut = it.next()
        default: break
        }
    }
    switch (macOut, androidOut) {
    case let (m?, a?): return .both(m, a)
    case let (m?, nil): return .macos(m)
    case let (nil, a?): return .android(a)
    default:
        fputs("Usage: generate_icons.swift [--macos <out.iconset>] [--android <res_dir>]\n", stderr)
        exit(1)
    }
}

// MARK: - Core Drawing

let cs = CGColorSpaceCreateDeviceRGB()

func makeCanvas(size: Int, draw: (CGContext, CGFloat) -> Void) -> Data? {
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    ) else { return nil }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    if let ctx = NSGraphicsContext.current?.cgContext {
        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)
        draw(ctx, CGFloat(size))
    }
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])
}

func drawBackground(ctx: CGContext, rect: CGRect, s: CGFloat) {
    let bgColors = [
        CGColor(colorSpace: cs, components: [0.07, 0.11, 0.24, 1.0])!,
        CGColor(colorSpace: cs, components: [0.04, 0.06, 0.14, 1.0])!,
    ] as CFArray
    if let grad = CGGradient(colorsSpace: cs, colors: bgColors, locations: [0, 1]) {
        ctx.drawLinearGradient(grad, start: CGPoint(x: rect.minX, y: rect.maxY),
                               end: CGPoint(x: rect.maxX, y: rect.minY), options: [])
    }
    let glowColors = [
        CGColor(colorSpace: cs, components: [0.22, 0.65, 1.0, 0.28])!,
        CGColor(colorSpace: cs, components: [0.22, 0.65, 1.0, 0.0])!,
    ] as CFArray
    if let glow = CGGradient(colorsSpace: cs, colors: glowColors, locations: [0, 1]) {
        ctx.drawRadialGradient(glow,
                               startCenter: CGPoint(x: rect.minX + rect.width * 0.25, y: rect.minY + rect.height * 0.80),
                               startRadius: 0,
                               endCenter: CGPoint(x: rect.minX + rect.width * 0.25, y: rect.minY + rect.height * 0.80),
                               endRadius: s * 0.55, options: [])
    }
}

/// Draws the overlapping Mac + Tablet frames inside `box` (normalized to `box.width`).
func drawForeground(ctx: CGContext, box: CGRect, monochrome: Bool = false) {
    let s = box.width
    let ox = box.minX
    let oy = box.minY

    let backRect = CGRect(x: ox + s * 0.12, y: oy + s * 0.38, width: s * 0.56, height: s * 0.40)
    let backPath = CGPath(roundedRect: backRect, cornerWidth: s * 0.055, cornerHeight: s * 0.055, transform: nil)

    let frontRect = CGRect(x: ox + s * 0.30, y: oy + s * 0.20, width: s * 0.56, height: s * 0.40)
    let frontPath = CGPath(roundedRect: frontRect, cornerWidth: s * 0.06, cornerHeight: s * 0.06, transform: nil)

    if monochrome {
        // Clean white-on-transparent themed icon silhouette for Android 13+
        ctx.setStrokeColor(CGColor(colorSpace: cs, components: [1, 1, 1, 0.85])!)
        ctx.setLineWidth(max(1.5, s * 0.032))
        ctx.addPath(backPath)
        ctx.strokePath()

        ctx.setFillColor(CGColor(colorSpace: cs, components: [1, 1, 1, 1])!)
        ctx.addPath(frontPath)
        ctx.fillPath()
        return
    }

    // Back display (Mac)
    ctx.setFillColor(CGColor(colorSpace: cs, components: [0.16, 0.24, 0.42, 0.94])!)
    ctx.addPath(backPath)
    ctx.fillPath()
    ctx.setStrokeColor(CGColor(colorSpace: cs, components: [0.55, 0.78, 1.0, 0.60])!)
    ctx.setLineWidth(max(1, s * 0.017))
    ctx.addPath(backPath)
    ctx.strokePath()

    // Front display (Tablet — vivid cyan/blue gradient)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.022), blur: s * 0.065,
                  color: NSColor.black.withAlphaComponent(0.45).cgColor)
    ctx.addPath(frontPath)
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(frontPath)
    ctx.clip()
    let frontColors = [
        CGColor(colorSpace: cs, components: [0.15, 0.76, 1.0, 1.0])!,
        CGColor(colorSpace: cs, components: [0.24, 0.42, 0.98, 1.0])!,
    ] as CFArray
    if let fGrad = CGGradient(colorsSpace: cs, colors: frontColors, locations: [0, 1]) {
        ctx.drawLinearGradient(fGrad, start: CGPoint(x: frontRect.minX, y: frontRect.maxY),
                               end: CGPoint(x: frontRect.maxX, y: frontRect.minY), options: [])
    }
    let highlight = CGRect(x: frontRect.minX + s * 0.035, y: frontRect.midY,
                           width: frontRect.width - s * 0.07, height: frontRect.height * 0.42)
    ctx.setFillColor(CGColor(colorSpace: cs, components: [1, 1, 1, 0.16])!)
    ctx.addPath(CGPath(roundedRect: highlight, cornerWidth: s * 0.035, cornerHeight: s * 0.035, transform: nil))
    ctx.fillPath()
    ctx.restoreGState()

    ctx.setStrokeColor(CGColor(colorSpace: cs, components: [0.85, 0.96, 1.0, 0.88])!)
    ctx.setLineWidth(max(1, s * 0.019))
    ctx.addPath(frontPath)
    ctx.strokePath()

    // Touch indicator ring
    let dotCenter = CGPoint(x: frontRect.maxX - s * 0.12, y: frontRect.minY + s * 0.12)
    ctx.setStrokeColor(CGColor(colorSpace: cs, components: [1, 1, 1, 0.58])!)
    ctx.setLineWidth(max(1, s * 0.014))
    ctx.addArc(center: dotCenter, radius: s * 0.06, startAngle: 0, endAngle: .pi * 2, clockwise: false)
    ctx.strokePath()
    ctx.setFillColor(CGColor(colorSpace: cs, components: [1, 1, 1, 0.96])!)
    ctx.addArc(center: dotCenter, radius: s * 0.028, startAngle: 0, endAngle: .pi * 2, clockwise: false)
    ctx.fillPath()
}

/// Full squircle icon (used for macOS .icns and Android legacy square icon).
func renderSquircleIcon(size: Int, padRatio: CGFloat = 0.08, circle: Bool = false) -> Data? {
    makeCanvas(size: size) { ctx, s in
        let pad = s * padRatio
        let rect = CGRect(x: pad, y: pad, width: s - pad * 2, height: s - pad * 2)
        let corner = circle ? rect.width * 0.5 : rect.width * 0.225
        let bgPath = CGPath(roundedRect: rect, cornerWidth: corner, cornerHeight: corner, transform: nil)

        if padRatio > 0.02 {
            ctx.saveGState()
            ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.015), blur: s * 0.04,
                          color: NSColor.black.withAlphaComponent(0.35).cgColor)
            ctx.addPath(bgPath)
            ctx.fillPath()
            ctx.restoreGState()
        }

        ctx.saveGState()
        ctx.addPath(bgPath)
        ctx.clip()
        drawBackground(ctx: ctx, rect: rect, s: s)
        let inset = rect.width * 0.07
        drawForeground(ctx: ctx, box: rect.insetBy(dx: inset, dy: inset))
        ctx.setStrokeColor(CGColor(colorSpace: cs, components: [1, 1, 1, 0.14])!)
        ctx.setLineWidth(max(1, s * 0.012))
        ctx.addPath(bgPath)
        ctx.strokePath()
        ctx.restoreGState()
    }
}

// MARK: - Generators

func generateMacOS(to dirPath: String) throws {
    let dir = URL(fileURLWithPath: dirPath)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let entries: [(String, Int)] = [
        ("icon_16x16.png", 16), ("icon_16x16@2x.png", 32),
        ("icon_32x32.png", 32), ("icon_32x32@2x.png", 64),
        ("icon_128x128.png", 128), ("icon_128x128@2x.png", 256),
        ("icon_256x256.png", 256), ("icon_256x256@2x.png", 512),
        ("icon_512x512.png", 512), ("icon_512x512@2x.png", 1024),
    ]
    for (name, px) in entries {
        if let data = renderSquircleIcon(size: px, padRatio: 0.08) {
            try data.write(to: dir.appendingPathComponent(name))
        }
    }
    print("Generated macOS iconset (\(entries.count) sizes) at \(dirPath)")
}

func generateAndroid(to resPath: String) throws {
    let res = URL(fileURLWithPath: resPath)
    let fm = FileManager.default

    // (density, legacyPx, adaptiveLayerPx)
    let buckets: [(String, Int, Int)] = [
        ("mdpi", 48, 108),
        ("hdpi", 72, 162),
        ("xhdpi", 96, 216),
        ("xxhdpi", 144, 324),
        ("xxxhdpi", 192, 432),
    ]

    for (density, legacyPx, adaptivePx) in buckets {
        let dir = res.appendingPathComponent("mipmap-\(density)")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)

        // Legacy square & round launcher icons
        if let sq = renderSquircleIcon(size: legacyPx, padRatio: 0.04, circle: false) {
            try sq.write(to: dir.appendingPathComponent("ic_launcher.png"))
        }
        if let rd = renderSquircleIcon(size: legacyPx, padRatio: 0.04, circle: true) {
            try rd.write(to: dir.appendingPathComponent("ic_launcher_round.png"))
        }

        // Adaptive background (full-bleed 108dp canvas)
        if let bg = makeCanvas(size: adaptivePx, draw: { ctx, s in
            drawBackground(ctx: ctx, rect: CGRect(x: 0, y: 0, width: s, height: s), s: s)
        }) {
            try bg.write(to: dir.appendingPathComponent("ic_launcher_background.png"))
        }

        // Adaptive foreground (centered inside 66/108 safe zone so masks never clip it)
        let safeInset = CGFloat(adaptivePx) * (22.0 / 108.0)
        let safeBox = CGRect(x: safeInset, y: safeInset,
                             width: CGFloat(adaptivePx) - safeInset * 2,
                             height: CGFloat(adaptivePx) - safeInset * 2)
        if let fg = makeCanvas(size: adaptivePx, draw: { ctx, _ in
            drawForeground(ctx: ctx, box: safeBox, monochrome: false)
        }) {
            try fg.write(to: dir.appendingPathComponent("ic_launcher_foreground.png"))
        }

        // Android 13+ themed monochrome icon
        if let mono = makeCanvas(size: adaptivePx, draw: { ctx, _ in
            drawForeground(ctx: ctx, box: safeBox, monochrome: true)
        }) {
            try mono.write(to: dir.appendingPathComponent("ic_launcher_monochrome.png"))
        }
    }

    // Adaptive icon XML (API 26+)
    let anydpi = res.appendingPathComponent("mipmap-anydpi-v26")
    try fm.createDirectory(at: anydpi, withIntermediateDirectories: true)
    let adaptiveXML = """
    <?xml version="1.0" encoding="utf-8"?>
    <adaptive-icon xmlns:android="http://schemas.android.com/apk/res/android">
        <background android:drawable="@mipmap/ic_launcher_background" />
        <foreground android:drawable="@mipmap/ic_launcher_foreground" />
        <monochrome android:drawable="@mipmap/ic_launcher_monochrome" />
    </adaptive-icon>
    """
    try adaptiveXML.write(to: anydpi.appendingPathComponent("ic_launcher.xml"), atomically: true, encoding: .utf8)
    try adaptiveXML.write(to: anydpi.appendingPathComponent("ic_launcher_round.xml"), atomically: true, encoding: .utf8)
    print("Generated Android icons (mdpi..xxxhdpi + adaptive + monochrome) at \(resPath)")
}

switch parseArgs() {
case .macos(let m):
    try generateMacOS(to: m)
case .android(let a):
    try generateAndroid(to: a)
case .both(let m, let a):
    try generateMacOS(to: m)
    try generateAndroid(to: a)
}
