import Foundation
import QwenSpeakCore

@main
struct QwenSpeakCoreSelfTest {
    static func assertTrue(_ cond: Bool, _ msg: String, file: StaticString = #file, line: UInt = #line) {
        if !cond {
            fputs("FAIL [\(file):\(line)]: \(msg)\n", stderr)
            exit(1)
        }
    }

    static func main() throws {
        // 1. Fragmented QPCM decoding
        let frame1 = QPCMFrame(
            sampleRate: 24_000,
            samples: [0.0, 0.25, -0.5, 0.75, -1.0],
            sentenceIndex: 0,
            flags: QPCMFrame.flagNone
        )
        let frame2 = QPCMFrame(
            sampleRate: 24_000,
            samples: [0.1, -0.2, 0.3],
            sentenceIndex: 1,
            flags: QPCMFrame.flagSentenceEnd | QPCMFrame.flagStreamEnd
        )

        var combined = Data()
        combined.append(QPCMFrameParser.encode(frame1))
        combined.append(QPCMFrameParser.encode(frame2))

        var parser = QPCMFrameParser()
        var decoded: [QPCMFrame] = []
        var offset = 0
        while offset < combined.count {
            let end = min(combined.count, offset + 3)
            decoded.append(contentsOf: try parser.append(combined.subdata(in: offset..<end)))
            offset = end
        }
        assertTrue(decoded.count == 2, "Expected 2 frames")
        assertTrue(decoded[0].sampleRate == 24_000, "Expected 24000 Hz")
        assertTrue(decoded[0].samples == frame1.samples, "Frame 1 samples mismatch")
        assertTrue(decoded[0].rms > 0.5, "Frame 1 RMS too low")
        assertTrue(decoded[1].isSentenceEnd && decoded[1].isStreamEnd, "Frame 2 flags mismatch")

        // 2. Invalid magic error
        var badParser = QPCMFrameParser()
        var didThrow = false
        do {
            _ = try badParser.append(Data("NOPE0123456789AB".utf8))
        } catch is QPCMParserError {
            didThrow = true
        }
        assertTrue(didThrow, "Expected QPCMParserError on invalid magic")

        // 3. Hotkey formatting
        let def = HotkeyDescriptor.defaultShortcut
        assertTrue(def.displayString == "⌥R", "Expected default ⌥R, got \(def.displayString)")
        let combo = HotkeyDescriptor(keyCode: 1, carbonModifiers: HotkeyDescriptor.cmdMask | HotkeyDescriptor.shiftMask)
        assertTrue(combo.displayString == "⇧⌘S", "Expected ⇧⌘S, got \(combo.displayString)")

        // 4. Playback speed cycling
        assertTrue(PlaybackSpeed.nextCycled(after: 1.0) == 1.25, "1.0 -> 1.25")
        assertTrue(PlaybackSpeed.nextCycled(after: 2.0) == 0.8, "2.0 -> 0.8")
        assertTrue(PlaybackSpeed.nextCycled(after: 0.8) == 1.0, "0.8 -> 1.0")
        assertTrue(PlaybackSpeed.label(for: 1.25) == "1.25x", "1.25x label")

        // 5. Settings persistence
        let suiteName = "com.qwenspeak.selftest.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = SettingsStore(defaults: defaults)
        assertTrue(store.voice == .vivian && store.speed == 1.0 && store.hotkey == .defaultShortcut, "Default settings")
        store.voice = .ryan
        store.speed = 1.75
        store.idleUnloadPolicy = .minutes30
        store.hotkey = combo

        let reloaded = SettingsStore(defaults: defaults)
        assertTrue(reloaded.voice == .ryan, "Persisted voice")
        assertTrue(reloaded.speed == 1.75, "Persisted speed")
        assertTrue(reloaded.idleUnloadPolicy == .minutes30, "Persisted idle policy")
        assertTrue(reloaded.hotkey == combo, "Persisted hotkey")

        // 6. Text formatting & sentence header decoding
        assertTrue(TextFormatting.capsulePreview("  你好\n世界   Swift 6  ") == "你好 世界 Swift 6", "Capsule whitespace collapse")
        assertTrue(TextFormatting.capsulePreview("这是一段非常非常长的中文句子", maxLength: 5) == "这是一段非…", "Capsule truncation")
        let encodedHeader = try JSONEncoder().encode(["第一句。", "Second."]).base64EncodedString()
        assertTrue(TextFormatting.decodeSentenceHeader(encodedHeader) == ["第一句。", "Second."], "Sentence header decode")

        print("QwenSpeakCoreSelfTest: all 6 test suites PASSED.")
    }
}
