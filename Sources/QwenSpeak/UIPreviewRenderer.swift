import AppKit
import QwenSpeakCore
import SwiftUI

/// Renders pixel-accurate `@2x` native SwiftUI/AppKit views (FloatingCapsuleView + PreferencesView)
/// using `NSView.bitmapImageRepForCachingDisplay(in:)` so preview screenshots work reliably without
/// macOS Screen Recording permissions.
@MainActor
enum UIPreviewRenderer {
    static func dumpPreview(to outputPath: String) -> Bool {
        // 1. Render real FloatingCapsuleView in active speaking state
        let capsuleVM = CapsuleViewModel()
        capsuleVM.playbackState = .playing(preview: "正在流式朗读：Qwen3-TTS 0.6B 本地引擎…")
        capsuleVM.speed = 1.25
        capsuleVM.barHeights = [0.42, 0.86, 0.96, 0.68, 0.38]

        let capsuleView = FloatingCapsuleView(model: capsuleVM, solidDarkBacking: true)
            .padding(24)
        guard let capsuleImage = renderSwiftUIView(capsuleView, appearanceName: .darkAqua) else {
            return false
        }

        // 2. Render real PreferencesView
        let prefsVM = PreferencesViewModel(
            hotkey: .defaultShortcut,
            voice: .vivian,
            speed: 1.25,
            idleUnloadPolicy: .never,
            engineState: .ready(memoryMB: 1380),
            isAccessibilityGranted: SelectionGrabber.isAccessibilityTrusted(prompt: false),
            launchAtLogin: false
        )
        let prefsView = PreferencesView(model: prefsVM)
        guard let prefsImage = renderSwiftUIView(prefsView, appearanceName: .aqua) else {
            return false
        }

        // 3. Composite both native views onto a crisp macOS presentation canvas at @2x
        let canvasWidth: CGFloat = 620
        let topBarHeight: CGFloat = 28
        let capsuleSectionHeight: CGFloat = 104
        let prefsSize = prefsImage.size
        let canvasHeight: CGFloat = topBarHeight + capsuleSectionHeight + prefsSize.height + 56

        let scale: CGFloat = 2.0
        let pixelW = Int(canvasWidth * scale)
        let pixelH = Int(canvasHeight * scale)

        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pixelW,
            pixelsHigh: pixelH,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            return false
        }
        rep.size = NSSize(width: canvasWidth, height: canvasHeight)

        NSGraphicsContext.saveGraphicsState()
        guard let ctx = NSGraphicsContext(bitmapImageRep: rep) else {
            NSGraphicsContext.restoreGraphicsState()
            return false
        }
        NSGraphicsContext.current = ctx
        let cg = ctx.cgContext

        // Subtle macOS Sonoma/Sequoia ambient backdrop gradient
        let bgColors = [
            NSColor(calibratedRed: 0.12, green: 0.16, blue: 0.25, alpha: 1.0).cgColor,
            NSColor(calibratedRed: 0.08, green: 0.11, blue: 0.18, alpha: 1.0).cgColor
        ] as CFArray
        if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: bgColors, locations: [0.0, 1.0]) {
            cg.drawLinearGradient(
                gradient,
                start: CGPoint(x: 0, y: canvasHeight),
                end: CGPoint(x: canvasWidth, y: 0),
                options: []
            )
        }

        // Top simulated macOS menu bar strip
        let menuBarRect = NSRect(x: 0, y: canvasHeight - topBarHeight, width: canvasWidth, height: topBarHeight)
        NSColor(calibratedWhite: 0.10, alpha: 0.78).setFill()
        menuBarRect.fill()

        // Menu bar text + waveform icon on right
        let menuAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12.5, weight: .semibold),
            .foregroundColor: NSColor.white.withAlphaComponent(0.9)
        ]
        ("   Safari   文件   编辑   显示" as NSString).draw(
            at: NSPoint(x: 16, y: canvasHeight - 21),
            withAttributes: menuAttrs
        )
        if let waveImg = NSImage(systemSymbolName: "waveform.circle.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .semibold)) {
            let tinted = waveImg.copy() as! NSImage
            tinted.lockFocus()
            NSColor.systemBlue.set()
            NSRect(origin: .zero, size: tinted.size).fill(using: .sourceAtop)
            tinted.unlockFocus()
            tinted.draw(in: NSRect(x: canvasWidth - 118, y: canvasHeight - 22, width: 16, height: 16))
        }
        ("14:30" as NSString).draw(
            at: NSPoint(x: canvasWidth - 52, y: canvasHeight - 21),
            withAttributes: menuAttrs
        )

        // Draw FloatingCapsuleView centered right below menu bar (12pt margin)
        let capSize = capsuleImage.size
        let capX = round((canvasWidth - capSize.width) / 2.0)
        let capY = round(canvasHeight - topBarHeight - 12 - capSize.height + 24)
        cg.saveGState()
        cg.setShadow(offset: CGSize(width: 0, height: -8), blur: 20, color: NSColor.black.withAlphaComponent(0.45).cgColor)
        capsuleImage.draw(in: NSRect(x: capX, y: capY, width: capSize.width, height: capSize.height))
        cg.restoreGState()

        // Subtle label above Preferences Window
        let prefsOriginX = round((canvasWidth - prefsSize.width) / 2.0)
        let prefsOriginY: CGFloat = 28

        // Draw macOS window chrome around PreferencesView
        let titleBarH: CGFloat = 28
        let winRect = NSRect(x: prefsOriginX, y: prefsOriginY, width: prefsSize.width, height: prefsSize.height + titleBarH)
        let winPath = NSBezierPath(roundedRect: winRect, xRadius: 12, yRadius: 12)

        cg.saveGState()
        cg.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: NSColor.black.withAlphaComponent(0.45).cgColor)
        NSColor(calibratedWhite: 0.96, alpha: 1.0).setFill()
        winPath.fill()
        cg.restoreGState()

        cg.saveGState()
        winPath.addClip()

        // Titlebar
        let tbRect = NSRect(x: winRect.minX, y: winRect.maxY - titleBarH, width: winRect.width, height: titleBarH)
        NSColor(calibratedWhite: 0.94, alpha: 1.0).setFill()
        tbRect.fill()

        // Traffic lights
        let lightColors: [NSColor] = [
            NSColor(calibratedRed: 1.0, green: 0.37, blue: 0.34, alpha: 1.0),
            NSColor(calibratedRed: 1.0, green: 0.74, blue: 0.18, alpha: 1.0),
            NSColor(calibratedRed: 0.15, green: 0.79, blue: 0.25, alpha: 1.0)
        ]
        for (idx, color) in lightColors.enumerated() {
            let dot = NSRect(x: winRect.minX + 14 + CGFloat(idx) * 20, y: winRect.maxY - 19, width: 11, height: 11)
            color.setFill()
            NSBezierPath(ovalIn: dot).fill()
        }

        let titleAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12.5, weight: .semibold),
            .foregroundColor: NSColor.black.withAlphaComponent(0.82)
        ]
        let titleStr = "QwenSpeak 偏好设置" as NSString
        let titleSize = titleStr.size(withAttributes: titleAttrs)
        titleStr.draw(
            at: NSPoint(x: winRect.midX - titleSize.width / 2, y: winRect.maxY - 21),
            withAttributes: titleAttrs
        )

        // Preferences content
        prefsImage.draw(in: NSRect(x: prefsOriginX, y: prefsOriginY, width: prefsSize.width, height: prefsSize.height))
        cg.restoreGState()

        // Crisp hairline border on window
        NSColor.white.withAlphaComponent(0.28).setStroke()
        winPath.lineWidth = 1.0
        winPath.stroke()

        NSGraphicsContext.restoreGraphicsState()

        guard let pngData = rep.representation(using: .png, properties: [:]) else {
            return false
        }
        do {
            try pngData.write(to: URL(fileURLWithPath: outputPath))
            return true
        } catch {
            return false
        }
    }

    private static func renderSwiftUIView<V: View>(_ view: V, appearanceName: NSAppearance.Name) -> NSImage? {
        let hosting = NSHostingView(rootView: view)
        hosting.appearance = NSAppearance(named: appearanceName)
        let size = hosting.fittingSize
        hosting.frame = NSRect(origin: .zero, size: size)

        // Attach temporarily to an offscreen window so SwiftUI completes full AppKit layout
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.appearance = NSAppearance(named: appearanceName)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()

        guard let bitmapRep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else {
            return nil
        }
        hosting.cacheDisplay(in: hosting.bounds, to: bitmapRep)

        let image = NSImage(size: size)
        image.addRepresentation(bitmapRep)
        return image
    }
}
