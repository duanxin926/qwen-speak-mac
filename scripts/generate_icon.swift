#!/usr/bin/env swift
import AppKit
import Foundation

guard CommandLine.arguments.count >= 2 else {
    fputs("Usage: swift generate_icon.swift <output_icns_path>\n", stderr)
    exit(1)
}

let outputICNSPath = CommandLine.arguments[1]
let tempDir = FileManager.default.temporaryDirectory
    .appendingPathComponent("QwenSpeakIcon-\(UUID().uuidString)")
let iconsetDir = tempDir.appendingPathComponent("AppIcon.iconset")

try FileManager.default.createDirectory(at: iconsetDir, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: tempDir) }

func renderIcon(pixelSize: Int) -> Data {
    let size = CGFloat(pixelSize)
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: pixelSize,
        pixelsHigh: pixelSize,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    )!
    rep.size = NSSize(width: size, height: size)

    NSGraphicsContext.saveGraphicsState()
    let ctx = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.current = ctx
    let cg = ctx.cgContext
    cg.setAllowsAntialiasing(true)
    cg.setShouldAntialias(true)

    // macOS icon safe inset (~10% padding) and squircle-like rounded rect
    let inset = size * 0.085
    let rect = CGRect(x: inset, y: inset, width: size - inset * 2, height: size - inset * 2)
    let cornerRadius = rect.width * 0.225
    let roundedPath = CGPath(roundedRect: rect, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)

    // Outer drop shadow
    cg.saveGState()
    cg.setShadow(
        offset: CGSize(width: 0, height: -size * 0.018),
        blur: size * 0.04,
        color: NSColor(calibratedWhite: 0, alpha: 0.28).cgColor
    )
    cg.addPath(roundedPath)
    cg.setFillColor(NSColor(calibratedRed: 0.14, green: 0.36, blue: 0.94, alpha: 1.0).cgColor)
    cg.fillPath()
    cg.restoreGState()

    // Gradient background fill clipped to squircle
    cg.saveGState()
    cg.addPath(roundedPath)
    cg.clip()

    let colors = [
        NSColor(calibratedRed: 0.16, green: 0.62, blue: 1.00, alpha: 1.0).cgColor,
        NSColor(calibratedRed: 0.20, green: 0.36, blue: 0.95, alpha: 1.0).cgColor,
        NSColor(calibratedRed: 0.34, green: 0.19, blue: 0.86, alpha: 1.0).cgColor
    ] as CFArray
    let gradient = CGGradient(
        colorsSpace: CGColorSpaceCreateDeviceRGB(),
        colors: colors,
        locations: [0.0, 0.52, 1.0]
    )!
    cg.drawLinearGradient(
        gradient,
        start: CGPoint(x: rect.minX, y: rect.maxY),
        end: CGPoint(x: rect.maxX, y: rect.minY),
        options: []
    )

    // Soft radial top-left ambient glow
    let glowColors = [
        NSColor(calibratedWhite: 1.0, alpha: 0.28).cgColor,
        NSColor(calibratedWhite: 1.0, alpha: 0.0).cgColor
    ] as CFArray
    let glow = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: glowColors, locations: [0.0, 1.0])!
    cg.drawRadialGradient(
        glow,
        startCenter: CGPoint(x: rect.minX + rect.width * 0.28, y: rect.maxY - rect.height * 0.22),
        startRadius: 0,
        endCenter: CGPoint(x: rect.minX + rect.width * 0.28, y: rect.maxY - rect.height * 0.22),
        endRadius: rect.width * 0.68,
        options: []
    )

    // Subtle crisp inner highlight border
    cg.addPath(roundedPath)
    cg.setStrokeColor(NSColor(calibratedWhite: 1.0, alpha: 0.25).cgColor)
    cg.setLineWidth(max(1.0, size * 0.012))
    cg.strokePath()

    // Centered 5-bar waveform motif
    let heights: [CGFloat] = [0.22, 0.42, 0.58, 0.38, 0.20]
    let barWidth = rect.width * 0.088
    let spacing = rect.width * 0.062
    let totalWidth = CGFloat(heights.count) * barWidth + CGFloat(heights.count - 1) * spacing
    let startX = rect.midX - totalWidth / 2.0

    cg.saveGState()
    cg.setShadow(
        offset: CGSize(width: 0, height: -size * 0.012),
        blur: size * 0.032,
        color: NSColor(calibratedRed: 0.05, green: 0.10, blue: 0.35, alpha: 0.35).cgColor
    )

    for (idx, hRatio) in heights.enumerated() {
        let barH = rect.height * hRatio
        let bx = startX + CGFloat(idx) * (barWidth + spacing)
        let by = rect.midY - barH / 2.0
        let barRect = CGRect(x: bx, y: by, width: barWidth, height: barH)
        let barPath = CGPath(
            roundedRect: barRect,
            cornerWidth: barWidth / 2.0,
            cornerHeight: barWidth / 2.0,
            transform: nil
        )
        cg.addPath(barPath)
        cg.setFillColor(NSColor.white.withAlphaComponent(idx == 2 ? 0.98 : 0.92).cgColor)
        cg.fillPath()
    }
    cg.restoreGState()
    cg.restoreGState()

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

let entries: [(String, Int)] = [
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

for (filename, px) in entries {
    let data = renderIcon(pixelSize: px)
    try data.write(to: iconsetDir.appendingPathComponent(filename))
}

let proc = Process()
proc.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
proc.arguments = ["-c", "icns", iconsetDir.path, "-o", outputICNSPath]
try proc.run()
proc.waitUntilExit()
if proc.terminationStatus != 0 {
    fputs("iconutil failed with exit code \(proc.terminationStatus)\n", stderr)
    exit(proc.terminationStatus)
}
print("Generated \(outputICNSPath)")
