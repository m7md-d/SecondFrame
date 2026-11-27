#!/usr/bin/env swift
import AppKit
import CoreGraphics
import Foundation

guard CommandLine.arguments.count == 2 else {
    fputs("Usage: make_icon.swift <output.iconset>\n", stderr)
    exit(1)
}

let iconsetURL = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: iconsetURL, withIntermediateDirectories: true)

func renderIcon(size: Int) -> Data? {
    let s = CGFloat(size)
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    ) else { return nil }

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    guard let ctx = NSGraphicsContext.current?.cgContext else { return nil }
    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)

    let pad = s * 0.08
    let rect = CGRect(x: pad, y: pad, width: s - pad * 2, height: s - pad * 2)
    let corner = rect.width * 0.225

    // Background squircle with subtle drop shadow
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.015), blur: s * 0.04, color: NSColor.black.withAlphaComponent(0.35).cgColor)
    let bgPath = CGPath(roundedRect: rect, cornerWidth: corner, cornerHeight: corner, transform: nil)
    ctx.addPath(bgPath)
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(bgPath)
    ctx.clip()

    let cs = CGColorSpaceCreateDeviceRGB()
    let bgColors = [
        CGColor(colorSpace: cs, components: [0.07, 0.11, 0.24, 1.0])!,
        CGColor(colorSpace: cs, components: [0.04, 0.06, 0.14, 1.0])!,
    ] as CFArray
    if let grad = CGGradient(colorsSpace: cs, colors: bgColors, locations: [0, 1]) {
        ctx.drawLinearGradient(grad, start: CGPoint(x: rect.minX, y: rect.maxY), end: CGPoint(x: rect.maxX, y: rect.minY), options: [])
    }

    // Subtle top-left glow
    let glowColors = [
        CGColor(colorSpace: cs, components: [0.22, 0.65, 1.0, 0.28])!,
        CGColor(colorSpace: cs, components: [0.22, 0.65, 1.0, 0.0])!,
    ] as CFArray
    if let glow = CGGradient(colorsSpace: cs, colors: glowColors, locations: [0, 1]) {
        ctx.drawRadialGradient(glow, startCenter: CGPoint(x: s * 0.28, y: s * 0.78), startRadius: 0,
                               endCenter: CGPoint(x: s * 0.28, y: s * 0.78), endRadius: s * 0.55, options: [])
    }

    // Back screen (Mac display)
    let backRect = CGRect(x: s * 0.19, y: s * 0.40, width: s * 0.48, height: s * 0.34)
    let backPath = CGPath(roundedRect: backRect, cornerWidth: s * 0.045, cornerHeight: s * 0.045, transform: nil)
    ctx.setFillColor(CGColor(colorSpace: cs, components: [0.16, 0.24, 0.42, 0.92])!)
    ctx.addPath(backPath)
    ctx.fillPath()
    ctx.setStrokeColor(CGColor(colorSpace: cs, components: [0.55, 0.78, 1.0, 0.55])!)
    ctx.setLineWidth(max(1, s * 0.014))
    ctx.addPath(backPath)
    ctx.strokePath()

    // Front screen (Secondary tablet frame — vivid cyan/blue gradient)
    let frontRect = CGRect(x: s * 0.34, y: s * 0.24, width: s * 0.48, height: s * 0.34)
    let frontPath = CGPath(roundedRect: frontRect, cornerWidth: s * 0.05, cornerHeight: s * 0.05, transform: nil)

    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.02), blur: s * 0.06, color: NSColor.black.withAlphaComponent(0.45).cgColor)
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
    // Inner glass highlight
    let innerHighlight = CGRect(x: frontRect.minX + s * 0.03, y: frontRect.midY, width: frontRect.width - s * 0.06, height: frontRect.height * 0.42)
    ctx.setFillColor(CGColor(colorSpace: cs, components: [1, 1, 1, 0.16])!)
    ctx.addPath(CGPath(roundedRect: innerHighlight, cornerWidth: s * 0.03, cornerHeight: s * 0.03, transform: nil))
    ctx.fillPath()
    ctx.restoreGState()

    ctx.setStrokeColor(CGColor(colorSpace: cs, components: [0.85, 0.96, 1.0, 0.85])!)
    ctx.setLineWidth(max(1, s * 0.016))
    ctx.addPath(frontPath)
    ctx.strokePath()

    // Touch indicator ring on front tablet
    let dotCenter = CGPoint(x: frontRect.maxX - s * 0.105, y: frontRect.minY + s * 0.105)
    ctx.setStrokeColor(CGColor(colorSpace: cs, components: [1, 1, 1, 0.55])!)
    ctx.setLineWidth(max(1, s * 0.012))
    ctx.addArc(center: dotCenter, radius: s * 0.052, startAngle: 0, endAngle: .pi * 2, clockwise: false)
    ctx.strokePath()
    ctx.setFillColor(CGColor(colorSpace: cs, components: [1, 1, 1, 0.95])!)
    ctx.addArc(center: dotCenter, radius: s * 0.024, startAngle: 0, endAngle: .pi * 2, clockwise: false)
    ctx.fillPath()

    // Subtle border on outer squircle
    ctx.setStrokeColor(CGColor(colorSpace: cs, components: [1, 1, 1, 0.14])!)
    ctx.setLineWidth(max(1, s * 0.012))
    ctx.addPath(bgPath)
    ctx.strokePath()

    ctx.restoreGState()
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])
}

let entries: [(String, Int)] = [
    ("icon_16x16.png", 16), ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32), ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128), ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256), ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512), ("icon_512x512@2x.png", 1024),
]

for (name, px) in entries {
    guard let data = renderIcon(size: px) else { continue }
    try data.write(to: iconsetURL.appendingPathComponent(name))
}
