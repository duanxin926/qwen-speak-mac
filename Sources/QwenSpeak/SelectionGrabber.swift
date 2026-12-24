import AppKit
import ApplicationServices
import Carbon
import Foundation

enum SelectionGrabResult: Sendable {
    case text(String)
    case noSelection
    case accessibilityPermissionRequired
}

/// Dual-channel zero-friction text selection grabber:
/// - Channel 1: Direct AXUIElement read (`kAXSelectedTextAttribute`) — 0ms, leaves clipboard completely untouched.
/// - Channel 2: Universal synthetic Cmd+C fallback for Chrome/Arc/Feishu/Obsidian/Cursor/PDF with full lossless
///   pasteboard backup & restore, explicitly stripping `.maskAlternate` so holding Option from `⌥R` never fires `⌥⌘C`.
enum SelectionGrabber {
    private static let kVK_ANSI_C: CGKeyCode = 0x08

    static func isAccessibilityTrusted(prompt: Bool = false) -> Bool {
        if prompt {
            let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
            return AXIsProcessTrustedWithOptions(options)
        }
        return AXIsProcessTrusted()
    }

    @MainActor
    static func grabSelectedText() async -> SelectionGrabResult {
        guard isAccessibilityTrusted(prompt: false) else {
            return .accessibilityPermissionRequired
        }

        // Channel 1: AXUIElement direct read (0ms, zero clipboard touch)
        if let direct = readSelectedTextViaAccessibility(), !direct.isEmpty {
            return .text(direct)
        }

        // Channel 2: Synthetic Cmd+C fallback with lossless clipboard backup & restore
        return await grabViaSyntheticCopy()
    }

    private static func readSelectedTextViaAccessibility() -> String? {
        let systemWide = AXUIElementCreateSystemWide()
        var focusedObj: CFTypeRef?
        let focusStatus = AXUIElementCopyAttributeValue(
            systemWide,
            kAXFocusedUIElementAttribute as CFString,
            &focusedObj
        )
        guard focusStatus == .success, let focusedElement = focusedObj else {
            return nil
        }

        let axElement = focusedElement as! AXUIElement
        var selectedObj: CFTypeRef?
        let textStatus = AXUIElementCopyAttributeValue(
            axElement,
            kAXSelectedTextAttribute as CFString,
            &selectedObj
        )
        if textStatus == .success, let text = selectedObj as? String {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return trimmed
            }
        }
        return nil
    }

    @MainActor
    private static func grabViaSyntheticCopy() async -> SelectionGrabResult {
        let pasteboard = NSPasteboard.general
        let backup = snapshotPasteboard(pasteboard)
        let oldChangeCount = pasteboard.changeCount

        // Briefly wait (up to 70ms) if user is still holding Option from `⌥R` so target app sees a clean Cmd+C
        for _ in 0..<7 {
            let currentFlags = CGEventSource.flagsState(.hidSystemState)
            if !currentFlags.contains(.maskAlternate) && !currentFlags.contains(.maskControl) {
                break
            }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }

        // Synthesize Cmd+C on an isolated private event source with flags explicitly set to `.maskCommand`
        // (clearing `.maskAlternate` so Chrome/Arc never interpret it as `⌥⌘C` DevTools!)
        postCleanCommandC()

        // Poll pasteboard changeCount every 10ms up to 150ms
        var copiedText: String?
        for _ in 0..<15 {
            try? await Task.sleep(nanoseconds: 10_000_000)
            if pasteboard.changeCount != oldChangeCount {
                if let str = pasteboard.string(forType: .string) {
                    let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty {
                        copiedText = trimmed
                    }
                }
                break
            }
        }

        // Restore original clipboard contents cleanly after 40ms
        let changed = pasteboard.changeCount != oldChangeCount
        if changed {
            try? await Task.sleep(nanoseconds: 40_000_000)
            restorePasteboard(pasteboard, items: backup)
        }

        if let copiedText {
            return .text(copiedText)
        }
        return .noSelection
    }

    private static func postCleanCommandC() {
        guard let source = CGEventSource(stateID: .privateState) else { return }
        source.localEventsSuppressionInterval = 0.0

        guard let keyDown = CGEvent(keyboardEventSource: source, virtualKey: kVK_ANSI_C, keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: source, virtualKey: kVK_ANSI_C, keyDown: false) else {
            return
        }

        // Explicitly overwrite modifier flags to ONLY Command — never carry physical Option/Alt!
        keyDown.flags = .maskCommand
        keyUp.flags = .maskCommand

        keyDown.post(tap: .cgSessionEventTap)
        keyUp.post(tap: .cgSessionEventTap)
    }

    private struct PasteboardItemSnapshot {
        let payloads: [(NSPasteboard.PasteboardType, Data)]
    }

    private static func snapshotPasteboard(_ pasteboard: NSPasteboard) -> [PasteboardItemSnapshot] {
        guard let items = pasteboard.pasteboardItems else { return [] }
        return items.compactMap { item in
            var pairs: [(NSPasteboard.PasteboardType, Data)] = []
            for type in item.types {
                if let data = item.data(forType: type) {
                    pairs.append((type, data))
                }
            }
            return pairs.isEmpty ? nil : PasteboardItemSnapshot(payloads: pairs)
        }
    }

    private static func restorePasteboard(_ pasteboard: NSPasteboard, items: [PasteboardItemSnapshot]) {
        pasteboard.clearContents()
        guard !items.isEmpty else { return }
        let restored: [NSPasteboardItem] = items.map { snapshot in
            let pbItem = NSPasteboardItem()
            for (type, data) in snapshot.payloads {
                pbItem.setData(data, forType: type)
            }
            return pbItem
        }
        pasteboard.writeObjects(restored)
    }
}
