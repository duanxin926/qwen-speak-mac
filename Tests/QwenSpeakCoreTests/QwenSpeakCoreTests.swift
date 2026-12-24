import Foundation
import XCTest
@testable import QwenSpeakCore

final class QwenSpeakCoreTests: XCTestCase {
    func testFragmentedQPCMDecoding() throws {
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

        // Feed in irregular small slices (3 bytes at a time)
        var parser = QPCMFrameParser()
        var decoded: [QPCMFrame] = []
        var offset = 0
        while offset < combined.count {
            let end = min(combined.count, offset + 3)
            let chunk = combined.subdata(in: offset..<end)
            decoded.append(contentsOf: try parser.append(chunk))
            offset = end
        }

        XCTAssertEqual(decoded.count, 2)
        XCTAssertEqual(decoded[0].sampleRate, 24_000)
        XCTAssertEqual(decoded[0].sentenceIndex, 0)
        XCTAssertEqual(decoded[0].samples, frame1.samples)
        XCTAssertGreaterThan(decoded[0].rms, 0.5)
        XCTAssertFalse(decoded[0].isStreamEnd)

        XCTAssertEqual(decoded[1].sentenceIndex, 1)
        XCTAssertEqual(decoded[1].samples, frame2.samples)
        XCTAssertTrue(decoded[1].isSentenceEnd)
        XCTAssertTrue(decoded[1].isStreamEnd)
    }

    func testInvalidMagicThrows() {
        var parser = QPCMFrameParser()
        let bad = Data("NOPE0123456789AB".utf8)
        XCTAssertThrowsError(try parser.append(bad)) { err in
            XCTAssertTrue(err is QPCMParserError)
        }
    }

    func testHotkeyFormatting() {
        let def = HotkeyDescriptor.defaultShortcut
        XCTAssertEqual(def.keyCode, 15)
        XCTAssertEqual(def.carbonModifiers, HotkeyDescriptor.optionMask)
        XCTAssertEqual(def.displayString, "⌥R")
        XCTAssertTrue(def.hasModifier)

        let combo = HotkeyDescriptor(
            keyCode: 1,
            carbonModifiers: HotkeyDescriptor.cmdMask | HotkeyDescriptor.shiftMask
        )
        XCTAssertEqual(combo.displayString, "⇧⌘S")
    }

    func testPlaybackSpeedCycling() {
        XCTAssertEqual(PlaybackSpeed.nextCycled(after: 1.0), 1.25)
        XCTAssertEqual(PlaybackSpeed.nextCycled(after: 1.25), 1.5)
        XCTAssertEqual(PlaybackSpeed.nextCycled(after: 1.5), 1.75)
        XCTAssertEqual(PlaybackSpeed.nextCycled(after: 1.75), 2.0)
        XCTAssertEqual(PlaybackSpeed.nextCycled(after: 2.0), 0.8)
        XCTAssertEqual(PlaybackSpeed.nextCycled(after: 0.8), 1.0)
        XCTAssertEqual(PlaybackSpeed.label(for: 1.25), "1.25x")
        XCTAssertEqual(PlaybackSpeed.label(for: 1.0), "1.0x")
    }

    func testSettingsPersistence() {
        let suiteName = "com.qwenspeak.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = SettingsStore(defaults: defaults)
        XCTAssertEqual(store.voice, .vivian)
        XCTAssertEqual(store.speed, 1.0)
        XCTAssertEqual(store.idleUnloadPolicy, .never)
        XCTAssertEqual(store.hotkey, .defaultShortcut)

        store.voice = .ryan
        store.speed = 1.5
        store.idleUnloadPolicy = .minutes15
        let customHK = HotkeyDescriptor(keyCode: 14, carbonModifiers: HotkeyDescriptor.optionMask)
        store.hotkey = customHK

        let reloaded = SettingsStore(defaults: defaults)
        XCTAssertEqual(reloaded.voice, .ryan)
        XCTAssertEqual(reloaded.speed, 1.5)
        XCTAssertEqual(reloaded.idleUnloadPolicy, .minutes15)
        XCTAssertEqual(reloaded.hotkey, customHK)
    }

    func testTextFormatting() {
        let preview = TextFormatting.capsulePreview("  你好\n世界   Swift 6  ", maxLength: 24)
        XCTAssertEqual(preview, "你好 世界 Swift 6")

        let longPreview = TextFormatting.capsulePreview("这是一段非常非常长的中文句子用来测试悬浮胶囊单行截断效果", maxLength: 10)
        XCTAssertEqual(longPreview, "这是一段非常非常长的…")

        let json = try! JSONEncoder().encode(["第一句。", "Second sentence."])
        let decoded = TextFormatting.decodeSentenceHeader(json.base64EncodedString())
        XCTAssertEqual(decoded, ["第一句。", "Second sentence."])
    }
}
