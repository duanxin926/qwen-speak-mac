import AVFoundation
import Foundation
import QwenSpeakCore

/// Real-time streaming PCM audio player built on AVAudioEngine + AVAudioPlayerNode + AVAudioUnitTimePitch.
/// - Preserves natural vocal pitch (`pitch = 0`) while supporting instant 0ms speed changes (`0.8x - 2.0x`) mid-speech.
/// - Consumes HTTP chunked QPCM frames incrementally and starts speaking on the very first frame.
/// - Computes live synchronized RMS audio levels via a tap on the timePitch output node.
///
/// Concurrency note (Swift 6 strict concurrency):
/// All Objective-C / CoreAudio / AVFAudio closures (`installTap`, `scheduleBuffer`, `URLSessionDataDelegate`
/// bridges) MUST be constructed inside `nonisolated static` helpers so Swift 6 never attaches an implicit
/// `@MainActor` runtime executor assertion (`_swift_task_checkIsolatedSwift`) to a background-queue callback.
@MainActor
final class AudioStreamPlayer {
    var onFirstAudioFrame: ((Double) -> Void)?
    var onSentencePreviewChanged: ((String) -> Void)?
    var onAudioLevelChanged: ((Float) -> Void)?
    var onPlaybackFinished: (() -> Void)?
    var onError: ((String) -> Void)?

    private let engine = AVAudioEngine()
    private let playerNode = AVAudioPlayerNode()
    private let timePitch = AVAudioUnitTimePitch()

    private var streamSession: URLSession?
    private var streamDelegate: StreamDelegateProxy?
    private var activeTask: URLSessionDataTask?

    private var currentRequestID: String?
    private var currentSampleRate: Double = 24_000
    private var sentencePreviews: [String] = []
    private var currentSentenceIndex: Int = -1
    private var scheduledBuffers: Int = 0
    private var streamCompleted = false
    private var hasReceivedFirstAudio = false
    private var requestStartTime: CFAbsoluteTime = 0
    private var tapInstalled = false

    private(set) var isPaused = false
    private(set) var isPlaying = false
    private(set) var playbackSpeed: Double = 1.0
    private(set) var tapCallbackCount: Int = 0
    private(set) var bufferCompletionCount: Int = 0

    init(initialSpeed: Double = 1.0) {
        self.playbackSpeed = PlaybackSpeed.clamped(initialSpeed)
        setupAudioGraph(sampleRate: 24_000)
    }

    func setOutputVolume(_ volume: Float) {
        engine.mainMixerNode.outputVolume = max(0.0, min(1.0, volume))
    }

    private func setupAudioGraph(sampleRate: Double) {
        if engine.isRunning {
            engine.stop()
        }
        if tapInstalled {
            timePitch.removeTap(onBus: 0)
            tapInstalled = false
        }
        engine.reset()

        if !engine.attachedNodes.contains(playerNode) {
            engine.attach(playerNode)
        }
        if !engine.attachedNodes.contains(timePitch) {
            engine.attach(timePitch)
        }

        timePitch.pitch = 0 // Keep natural voice pitch at all playback rates
        timePitch.rate = Float(playbackSpeed)

        let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1)!
        engine.connect(playerNode, to: timePitch, format: format)
        engine.connect(timePitch, to: engine.mainMixerNode, format: format)
        currentSampleRate = sampleRate

        // Construct the AVAudioNodeTapBlock in a nonisolated static factory so Swift 6 does NOT
        // insert a @MainActor isolation check on RealtimeMessenger.mServiceQueue!
        let tapBlock = Self.makeAudioLevelTapBlock { [weak self] level in
            self?.handleLiveAudioLevel(level)
        }
        timePitch.installTap(onBus: 0, bufferSize: 1024, format: format, block: tapBlock)
        tapInstalled = true
        engine.prepare()
    }

    private func handleLiveAudioLevel(_ normalized: Float) {
        tapCallbackCount += 1
        guard isPlaying, !isPaused else { return }
        onAudioLevelChanged?(normalized)
    }

    private func ensureEngineRunning(sampleRate: Double) throws {
        if abs(sampleRate - currentSampleRate) > 1.0 {
            setupAudioGraph(sampleRate: sampleRate)
        }
        if !engine.isRunning {
            try engine.start()
        }
    }

    func setSpeed(_ speed: Double) {
        let clamped = PlaybackSpeed.clamped(speed)
        playbackSpeed = clamped
        timePitch.rate = Float(clamped)
    }

    func startStreaming(request: URLRequest, requestID: String, initialPreview: String) {
        stopInternal(notifyFinish: false)

        currentRequestID = requestID
        sentencePreviews = [initialPreview]
        currentSentenceIndex = -1
        scheduledBuffers = 0
        streamCompleted = false
        hasReceivedFirstAudio = false
        isPaused = false
        isPlaying = true
        requestStartTime = CFAbsoluteTimeGetCurrent()

        let proxy = Self.makeStreamDelegateProxy(
            requestID: requestID,
            onResponseMain: { [weak self] response in
                self?.handleHTTPResponse(response, requestID: requestID)
            },
            onFramesMain: { [weak self] frames in
                self?.handleFrames(frames, requestID: requestID)
            },
            onCompleteMain: { [weak self] error in
                self?.handleStreamComplete(error: error, requestID: requestID)
            }
        )

        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 300
        config.timeoutIntervalForResource = 600
        config.requestCachePolicy = .reloadIgnoringLocalCacheData

        let session = URLSession(configuration: config, delegate: proxy, delegateQueue: nil)
        let task = session.dataTask(with: request)

        self.streamDelegate = proxy
        self.streamSession = session
        self.activeTask = task
        task.resume()
    }

    func pause() {
        guard isPlaying, !isPaused else { return }
        isPaused = true
        playerNode.pause()
        onAudioLevelChanged?(0)
    }

    func resume() {
        guard isPlaying, isPaused else { return }
        isPaused = false
        if !engine.isRunning {
            try? engine.start()
        }
        playerNode.play()
    }

    func stop() {
        stopInternal(notifyFinish: false)
    }

    private func stopInternal(notifyFinish: Bool) {
        currentRequestID = nil
        activeTask?.cancel()
        activeTask = nil
        streamSession?.invalidateAndCancel()
        streamSession = nil
        streamDelegate = nil

        playerNode.stop()
        playerNode.reset()

        scheduledBuffers = 0
        streamCompleted = false
        hasReceivedFirstAudio = false
        isPaused = false
        isPlaying = false
        onAudioLevelChanged?(0)

        if notifyFinish {
            onPlaybackFinished?()
        }
    }

    private func handleHTTPResponse(_ response: URLResponse, requestID: String) {
        guard currentRequestID == requestID else { return }
        guard let http = response as? HTTPURLResponse else { return }
        if http.statusCode != 200 {
            let msg = http.statusCode == 400 ? "选中内容没有可朗读的文字" : "合成服务返回状态 \(http.statusCode)"
            stopInternal(notifyFinish: false)
            onError?(msg)
            return
        }
        let headerVal = http.value(forHTTPHeaderField: "X-QwenSpeak-Sentences-B64")
        let decoded = TextFormatting.decodeSentenceHeader(headerVal)
        if !decoded.isEmpty {
            sentencePreviews = decoded
            onSentencePreviewChanged?(TextFormatting.capsulePreview(decoded[0]))
        }
    }

    private func handleFrames(_ frames: [QPCMFrame], requestID: String) {
        guard currentRequestID == requestID else { return }

        for frame in frames {
            if frame.samples.isEmpty {
                continue
            }

            let sr = Double(frame.sampleRate > 0 ? frame.sampleRate : 24_000)
            do {
                try ensureEngineRunning(sampleRate: sr)
            } catch {
                stopInternal(notifyFinish: false)
                onError?("音频输出初始化失败：\(error.localizedDescription)")
                return
            }

            guard let format = AVAudioFormat(standardFormatWithSampleRate: sr, channels: 1),
                  let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frame.samples.count)) else {
                continue
            }

            buffer.frameLength = AVAudioFrameCount(frame.samples.count)
            if let dst = buffer.floatChannelData?[0] {
                frame.samples.withUnsafeBufferPointer { src in
                    dst.update(from: src.baseAddress!, count: frame.samples.count)
                }
            }

            let sentenceIdx = Int(frame.sentenceIndex)
            scheduledBuffers += 1

            let activeReqID = requestID
            // Construct AVAudioPlayerNodeCompletionHandler in a nonisolated static factory
            // so CoreAudio's background completion queue never triggers @MainActor isolation traps!
            let completion = Self.makeBufferCompletionHandler { [weak self] in
                self?.handleBufferPlayed(requestID: activeReqID)
            }
            playerNode.scheduleBuffer(
                buffer,
                completionCallbackType: .dataPlayedBack,
                completionHandler: completion
            )

            if !hasReceivedFirstAudio {
                hasReceivedFirstAudio = true
                let latencyMs = (CFAbsoluteTimeGetCurrent() - requestStartTime) * 1000.0
                if !isPaused {
                    playerNode.play()
                }
                onFirstAudioFrame?(latencyMs)
            } else if !isPaused && !playerNode.isPlaying {
                playerNode.play()
            }

            if sentenceIdx != currentSentenceIndex {
                currentSentenceIndex = sentenceIdx
                if sentenceIdx >= 0 && sentenceIdx < sentencePreviews.count {
                    onSentencePreviewChanged?(TextFormatting.capsulePreview(sentencePreviews[sentenceIdx]))
                }
            }
        }
    }

    private func handleBufferPlayed(requestID: String) {
        bufferCompletionCount += 1
        guard currentRequestID == requestID else { return }
        scheduledBuffers = max(0, scheduledBuffers - 1)
        checkIfFinished(requestID: requestID)
    }

    private func handleStreamComplete(error: Error?, requestID: String) {
        guard currentRequestID == requestID else { return }

        if let error {
            let nsErr = error as NSError
            if nsErr.domain == NSURLErrorDomain && nsErr.code == NSURLErrorCancelled {
                return
            }
            stopInternal(notifyFinish: false)
            onError?("语音流中断：\(error.localizedDescription)")
            return
        }

        streamCompleted = true
        checkIfFinished(requestID: requestID)
    }

    private func checkIfFinished(requestID: String) {
        guard currentRequestID == requestID else { return }
        if streamCompleted && scheduledBuffers == 0 {
            stopInternal(notifyFinish: true)
        }
    }

    // MARK: - Nonisolated Callback Factories (Swift 6 Background-Queue Safe)

    private nonisolated static func makeAudioLevelTapBlock(
        onLevelMain: @escaping @MainActor @Sendable (Float) -> Void
    ) -> AVAudioNodeTapBlock {
        return { buffer, _ in
            guard let channelData = buffer.floatChannelData?[0] else { return }
            let count = Int(buffer.frameLength)
            guard count > 0 else { return }
            var sum: Float = 0
            for i in 0..<count {
                let v = channelData[i]
                sum += v * v
            }
            let rms = sqrt(sum / Float(count))
            let normalized = min(1.0, rms * 4.5)
            DispatchQueue.main.async {
                onLevelMain(normalized)
            }
        }
    }

    private nonisolated static func makeBufferCompletionHandler(
        onPlayedMain: @escaping @MainActor @Sendable () -> Void
    ) -> @Sendable (AVAudioPlayerNodeCompletionCallbackType) -> Void {
        return { _ in
            DispatchQueue.main.async {
                onPlayedMain()
            }
        }
    }

    private nonisolated static func makeStreamDelegateProxy(
        requestID: String,
        onResponseMain: @escaping @MainActor @Sendable (URLResponse) -> Void,
        onFramesMain: @escaping @MainActor @Sendable ([QPCMFrame]) -> Void,
        onCompleteMain: @escaping @MainActor @Sendable (Error?) -> Void
    ) -> StreamDelegateProxy {
        StreamDelegateProxy(
            requestID: requestID,
            onResponse: { response in
                DispatchQueue.main.async {
                    onResponseMain(response)
                }
            },
            onFrames: { frames in
                DispatchQueue.main.async {
                    onFramesMain(frames)
                }
            },
            onComplete: { error in
                DispatchQueue.main.async {
                    onCompleteMain(error)
                }
            }
        )
    }
}

/// Thread-safe URLSessionDataDelegate proxy running on URLSession's serial delegate queue.
private final class StreamDelegateProxy: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let requestID: String
    private var parser = QPCMFrameParser()
    private let onResponse: @Sendable (URLResponse) -> Void
    private let onFrames: @Sendable ([QPCMFrame]) -> Void
    private let onComplete: @Sendable (Error?) -> Void
    private var isHTTP200 = true

    init(
        requestID: String,
        onResponse: @escaping @Sendable (URLResponse) -> Void,
        onFrames: @escaping @Sendable ([QPCMFrame]) -> Void,
        onComplete: @escaping @Sendable (Error?) -> Void
    ) {
        self.requestID = requestID
        self.onResponse = onResponse
        self.onFrames = onFrames
        self.onComplete = onComplete
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        if let http = response as? HTTPURLResponse {
            isHTTP200 = (http.statusCode == 200)
        }
        onResponse(response)
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard isHTTP200 else { return }
        do {
            let frames = try parser.append(data)
            if !frames.isEmpty {
                onFrames(frames)
            }
        } catch {
            dataTask.cancel()
            onComplete(error)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        onComplete(error)
    }
}
