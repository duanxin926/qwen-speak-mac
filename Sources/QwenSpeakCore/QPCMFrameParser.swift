import Foundation

public struct QPCMFrame: Sendable, Equatable {
    public static let flagNone: UInt16 = 0x0000
    public static let flagSentenceEnd: UInt16 = 0x0001
    public static let flagStreamEnd: UInt16 = 0x0002

    public let sampleRate: UInt32
    public let samples: [Float]
    public let sentenceIndex: UInt16
    public let flags: UInt16
    public let rms: Float

    public var isSentenceEnd: Bool { (flags & Self.flagSentenceEnd) != 0 }
    public var isStreamEnd: Bool { (flags & Self.flagStreamEnd) != 0 }

    public init(sampleRate: UInt32, samples: [Float], sentenceIndex: UInt16, flags: UInt16) {
        self.sampleRate = sampleRate
        self.samples = samples
        self.sentenceIndex = sentenceIndex
        self.flags = flags
        self.rms = Self.computeRMS(samples)
    }

    public static func computeRMS(_ samples: [Float]) -> Float {
        guard !samples.isEmpty else { return 0 }
        var sum: Float = 0
        for s in samples {
            sum += s * s
        }
        return sqrt(sum / Float(samples.count))
    }
}

public enum QPCMParserError: Error, Equatable, Sendable {
    case invalidMagic(Data)
    case sampleCountTooLarge(UInt32)
}

/// Incremental parser for binary QPCM frames streamed over HTTP chunked transfer.
///
/// Header (16 bytes, little-endian):
/// - 0..3:   "QPCM"
/// - 4..7:   UInt32 sampleRate
/// - 8..11:  UInt32 numSamples
/// - 12..13: UInt16 sentenceIndex
/// - 14..15: UInt16 flags
/// Payload:
/// - numSamples * 4 bytes IEEE 754 little-endian Float32 mono PCM
public struct QPCMFrameParser: Sendable {
    public static let headerSize = 16
    public static let magicBytes: [UInt8] = [0x51, 0x50, 0x43, 0x4D] // "QPCM"
    private static let maxSamplesPerFrame: UInt32 = 24_000 * 60 // 60s safety cap

    private var buffer = Data()

    public init() {}

    public mutating func reset() {
        buffer.removeAll(keepingCapacity: false)
    }

    public mutating func append(_ chunk: Data) throws -> [QPCMFrame] {
        if !chunk.isEmpty {
            buffer.append(chunk)
        }

        var frames: [QPCMFrame] = []
        var cursor = 0

        while buffer.count - cursor >= Self.headerSize {
            let magicSlice = buffer.subdata(in: cursor..<(cursor + 4))
            guard magicSlice.elementsEqual(Self.magicBytes) else {
                throw QPCMParserError.invalidMagic(magicSlice)
            }

            let sampleRate = readUInt32LE(at: cursor + 4)
            let numSamples = readUInt32LE(at: cursor + 8)
            let sentenceIndex = readUInt16LE(at: cursor + 12)
            let flags = readUInt16LE(at: cursor + 14)

            guard numSamples <= Self.maxSamplesPerFrame else {
                throw QPCMParserError.sampleCountTooLarge(numSamples)
            }

            let payloadBytes = Int(numSamples) * MemoryLayout<Float>.size
            let totalFrameBytes = Self.headerSize + payloadBytes
            guard buffer.count - cursor >= totalFrameBytes else {
                break // Wait for more bytes from the stream
            }

            let payloadStart = cursor + Self.headerSize
            var samples = [Float](repeating: 0, count: Int(numSamples))
            if numSamples > 0 {
                buffer.withUnsafeBytes { rawBuf in
                    let base = rawBuf.baseAddress!.advanced(by: payloadStart)
                    for i in 0..<Int(numSamples) {
                        let bits = base.loadUnaligned(fromByteOffset: i * 4, as: UInt32.self).littleEndian
                        let val = Float(bitPattern: bits)
                        samples[i] = val.isFinite ? max(-1.0, min(1.0, val)) : 0.0
                    }
                }
            }

            frames.append(
                QPCMFrame(
                    sampleRate: sampleRate,
                    samples: samples,
                    sentenceIndex: sentenceIndex,
                    flags: flags
                )
            )
            cursor += totalFrameBytes
        }

        if cursor > 0 {
            buffer.removeSubrange(0..<cursor)
        }

        return frames
    }

    private func readUInt32LE(at offset: Int) -> UInt32 {
        buffer.withUnsafeBytes { rawBuf in
            rawBuf.loadUnaligned(fromByteOffset: offset, as: UInt32.self).littleEndian
        }
    }

    private func readUInt16LE(at offset: Int) -> UInt16 {
        buffer.withUnsafeBytes { rawBuf in
            rawBuf.loadUnaligned(fromByteOffset: offset, as: UInt16.self).littleEndian
        }
    }

    /// Utility for encoding a frame (useful in tests).
    public static func encode(_ frame: QPCMFrame) -> Data {
        var data = Data(capacity: headerSize + frame.samples.count * 4)
        data.append(contentsOf: magicBytes)
        var sr = frame.sampleRate.littleEndian
        var count = UInt32(frame.samples.count).littleEndian
        var idx = frame.sentenceIndex.littleEndian
        var fl = frame.flags.littleEndian
        withUnsafeBytes(of: &sr) { data.append(contentsOf: $0) }
        withUnsafeBytes(of: &count) { data.append(contentsOf: $0) }
        withUnsafeBytes(of: &idx) { data.append(contentsOf: $0) }
        withUnsafeBytes(of: &fl) { data.append(contentsOf: $0) }
        for sample in frame.samples {
            var bits = sample.bitPattern.littleEndian
            withUnsafeBytes(of: &bits) { data.append(contentsOf: $0) }
        }
        return data
    }
}
