import AppKit
import Foundation
import QwenSpeakCore
import ServiceManagement

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let settings = SettingsStore()
    private let daemonManager = DaemonManager()
    private lazy var audioPlayer = AudioStreamPlayer(initialSpeed: settings.speed)
    private let hotkeyManager = HotkeyManager()
    private let capsulePanel = FloatingCapsulePanel()
    private let statusBar = StatusBarController()
    private var prefsController: PreferencesWindowController?

    private var playbackState: PlaybackState = .idle {
        didSet {
            statusBar.update(playbackState: playbackState)
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Stay accessory / menu-bar-only (no Dock icon)
        NSApp.setActivationPolicy(.accessory)

        // Handle --dump-ui-preview <path> headless rendering mode for visual verification
        let args = CommandLine.arguments
        if let idx = args.firstIndex(of: "--dump-ui-preview"), idx + 1 < args.count {
            let outputPath = args[idx + 1]
            let ok = UIPreviewRenderer.dumpPreview(to: outputPath)
            exit(ok ? 0 : 1)
        }

        // Handle --self-test-audio real end-to-end audio playback & interruption stress test
        if args.contains("--self-test-audio") {
            wireCallbacks()
            runAudioSelfTest()
            return
        }

        wireCallbacks()

        // Sync initial UI state
        statusBar.update(
            engineState: daemonManager.state,
            playbackState: .idle,
            voice: settings.voice,
            speed: settings.speed,
            idlePolicy: settings.idleUnloadPolicy,
            hotkey: settings.hotkey
        )

        // Register global shortcut (default ⌥R)
        hotkeyManager.register(settings.hotkey)

        // Start local Python MLX Qwen3-TTS daemon (auto-bootstraps venv if needed & preloads model)
        daemonManager.start(idleUnloadMinutes: settings.idleUnloadPolicy.rawValue)
    }

    func applicationWillTerminate(_ notification: Notification) {
        hotkeyManager.unregister()
        audioPlayer.stop()
        daemonManager.terminate()
    }

    // MARK: - Wiring

    private func wireCallbacks() {
        daemonManager.onStateChanged = { [weak self] newState in
            guard let self else { return }
            self.statusBar.update(engineState: newState)
            self.prefsController?.viewModel.engineState = newState
        }

        hotkeyManager.onHotkeyPressed = { [weak self] in
            self?.handleGlobalHotkey()
        }

        capsulePanel.viewModel.onCycleSpeed = { [weak self] in
            guard let self else { return }
            let next = PlaybackSpeed.nextCycled(after: self.settings.speed)
            self.applySpeed(next)
        }
        capsulePanel.viewModel.onTogglePause = { [weak self] in
            self?.togglePauseResume()
        }
        capsulePanel.viewModel.onStop = { [weak self] in
            self?.stopSpeaking()
        }

        statusBar.onSpeakSelection = { [weak self] in
            self?.triggerSpeakSelection()
        }
        statusBar.onSpeakClipboard = { [weak self] in
            self?.triggerSpeakClipboard()
        }
        statusBar.onStopSpeaking = { [weak self] in
            self?.stopSpeaking()
        }
        statusBar.onSelectVoice = { [weak self] voice in
            self?.applyVoice(voice, audition: true)
        }
        statusBar.onSelectSpeed = { [weak self] speed in
            self?.applySpeed(speed)
        }
        statusBar.onSelectIdlePolicy = { [weak self] policy in
            self?.applyIdlePolicy(policy)
        }
        statusBar.onUnloadNow = { [weak self] in
            guard let self else { return }
            self.stopSpeaking()
            Task { await self.daemonManager.unloadModel() }
        }
        statusBar.onOpenPreferences = { [weak self] in
            self?.openPreferencesWindow()
        }
        statusBar.onQuit = {
            NSApp.terminate(nil)
        }

        audioPlayer.onFirstAudioFrame = { [weak self] _ in
            guard let self else { return }
            let preview = self.playbackState.previewText
            self.playbackState = .playing(preview: preview)
            self.capsulePanel.show(state: .playing(preview: preview), speed: self.settings.speed)
        }
        audioPlayer.onSentencePreviewChanged = { [weak self] preview in
            guard let self else { return }
            switch self.playbackState {
            case .loading:
                self.playbackState = .loading(preview: preview)
            case .playing:
                self.playbackState = .playing(preview: preview)
            case .paused:
                self.playbackState = .paused(preview: preview)
            case .idle, .notice:
                break
            }
            self.capsulePanel.updatePreview(preview)
        }
        audioPlayer.onAudioLevelChanged = { [weak self] level in
            self?.capsulePanel.updateAudioLevel(level)
        }
        audioPlayer.onPlaybackFinished = { [weak self] in
            guard let self else { return }
            self.playbackState = .idle
            self.capsulePanel.hideSmoothly()
        }
        audioPlayer.onError = { [weak self] message in
            guard let self else { return }
            self.playbackState = .idle
            self.capsulePanel.flashNotice(message, duration: 2.0)
        }
    }

    // MARK: - Actions

    private func handleGlobalHotkey() {
        // Toggle behavior: if already speaking or synthesizing, stop immediately!
        if playbackState.isActive {
            stopSpeaking()
            return
        }
        triggerSpeakSelection()
    }

    private func triggerSpeakSelection() {
        Task { [weak self] in
            guard let self else { return }
            let result = await SelectionGrabber.grabSelectedText()
            switch result {
            case .text(let selected):
                self.speakText(selected)
            case .noSelection:
                self.capsulePanel.flashNotice("请先选中要朗读的文字", duration: 1.2)
            case .accessibilityPermissionRequired:
                self.promptAccessibilityPermission()
            }
        }
    }

    private func triggerSpeakClipboard() {
        if let text = NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !text.isEmpty {
            speakText(text)
        } else {
            capsulePanel.flashNotice("剪贴板中没有可朗读的文字", duration: 1.4)
        }
    }

    private func speakText(_ text: String, voiceOverride: VoiceOption? = nil) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            capsulePanel.flashNotice("请先选中要朗读的文字", duration: 1.2)
            return
        }

        let voice = voiceOverride ?? settings.voice
        let preview = TextFormatting.capsulePreview(trimmed)
        let requestID = UUID().uuidString

        playbackState = .loading(preview: preview)
        capsulePanel.show(state: .loading(preview: preview), speed: settings.speed)

        do {
            let request = try daemonManager.makeSpeakRequest(text: trimmed, voice: voice, requestID: requestID)
            audioPlayer.setSpeed(settings.speed)
            audioPlayer.startStreaming(request: request, requestID: requestID, initialPreview: preview)
        } catch {
            playbackState = .idle
            capsulePanel.flashNotice("无法连接本地语音引擎", duration: 1.8)
        }
    }

    private func togglePauseResume() {
        switch playbackState {
        case .playing(let preview):
            audioPlayer.pause()
            playbackState = .paused(preview: preview)
            capsulePanel.show(state: .paused(preview: preview), speed: settings.speed)
        case .paused(let preview):
            audioPlayer.resume()
            playbackState = .playing(preview: preview)
            capsulePanel.show(state: .playing(preview: preview), speed: settings.speed)
        default:
            break
        }
    }

    private func stopSpeaking() {
        audioPlayer.stop()
        daemonManager.sendStop()
        playbackState = .idle
        capsulePanel.hideSmoothly()
    }

    private func applyVoice(_ voice: VoiceOption, audition: Bool) {
        settings.voice = voice
        statusBar.update(voice: voice)
        prefsController?.viewModel.voice = voice
        if audition {
            speakText(voice.auditionSampleText, voiceOverride: voice)
        }
    }

    private func applySpeed(_ speed: Double) {
        let clamped = PlaybackSpeed.clamped(speed)
        settings.speed = clamped
        audioPlayer.setSpeed(clamped) // 0ms instant update mid-speech!
        statusBar.update(speed: clamped)
        capsulePanel.updateSpeed(clamped)
        prefsController?.viewModel.speed = clamped
    }

    private func applyIdlePolicy(_ policy: IdleUnloadPolicy) {
        settings.idleUnloadPolicy = policy
        statusBar.update(idlePolicy: policy)
        prefsController?.viewModel.idleUnloadPolicy = policy
        Task { await daemonManager.updateIdleUnloadPolicy(policy) }
    }

    private func applyHotkey(_ descriptor: HotkeyDescriptor) {
        settings.hotkey = descriptor
        hotkeyManager.register(descriptor)
        statusBar.update(hotkey: descriptor)
        prefsController?.viewModel.hotkey = descriptor
    }

    private func applyLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            // Reflect actual system status if registration fails (e.g., running unsigned debug binary)
            prefsController?.viewModel.launchAtLogin = (SMAppService.mainApp.status == .enabled)
        }
    }

    private func openPreferencesWindow() {
        if let existing = prefsController {
            existing.viewModel.engineState = daemonManager.state
            existing.viewModel.voice = settings.voice
            existing.viewModel.speed = settings.speed
            existing.viewModel.hotkey = settings.hotkey
            existing.viewModel.idleUnloadPolicy = settings.idleUnloadPolicy
            existing.viewModel.launchAtLogin = (SMAppService.mainApp.status == .enabled)
            existing.showAndActivate()
            return
        }

        let vm = PreferencesViewModel(
            hotkey: settings.hotkey,
            voice: settings.voice,
            speed: settings.speed,
            idleUnloadPolicy: settings.idleUnloadPolicy,
            engineState: daemonManager.state,
            isAccessibilityGranted: SelectionGrabber.isAccessibilityTrusted(prompt: false),
            launchAtLogin: SMAppService.mainApp.status == .enabled
        )
        vm.onHotkeyChanged = { [weak self] hk in self?.applyHotkey(hk) }
        vm.onVoiceChanged = { [weak self] v in self?.applyVoice(v, audition: false) }
        vm.onAuditionVoice = { [weak self] v in self?.speakText(v.auditionSampleText, voiceOverride: v) }
        vm.onSpeedChanged = { [weak self] sp in self?.applySpeed(sp) }
        vm.onIdlePolicyChanged = { [weak self] p in self?.applyIdlePolicy(p) }
        vm.onUnloadNow = { [weak self] in
            self?.stopSpeaking()
            Task { await self?.daemonManager.unloadModel() }
        }
        vm.onPreloadNow = { [weak self] in
            Task { await self?.daemonManager.preload() }
        }
        vm.onLaunchAtLoginChanged = { [weak self] enabled in
            self?.applyLaunchAtLogin(enabled)
        }

        let controller = PreferencesWindowController(viewModel: vm)
        prefsController = controller
        controller.showAndActivate()
    }

    private func promptAccessibilityPermission() {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = "需要开启「辅助功能」权限以支持全局划词"
        alert.informativeText = "请在「系统设置 → 隐私与安全性 → 辅助功能」中勾选 QwenSpeak.app，之后即可在任意 App 中选中文字按 \(settings.hotkey.displayString) 一键朗读。"
        alert.addButton(withTitle: "打开系统设置")
        alert.addButton(withTitle: "稍后")

        if alert.runModal() == .alertFirstButtonReturn {
            _ = SelectionGrabber.isAccessibilityTrusted(prompt: true)
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                NSWorkspace.shared.open(url)
            }
        }
    }

    // MARK: - End-to-End Audio Stress Test (--self-test-audio)

    private func runAudioSelfTest() {
        Task { [weak self] in
            guard let self else { exit(1) }
            let originalSpeed = self.settings.speed
            defer {
                self.settings.speed = originalSpeed
                self.daemonManager.terminate()
            }

            // Lower output volume during automated audio hardware stress test
            self.audioPlayer.setOutputVolume(0.05)

            // 1. Start daemon and wait until model is hot-loaded
            self.daemonManager.start(idleUnloadMinutes: 0)
            let loadDeadline = Date().addingTimeInterval(45)
            while !self.daemonManager.state.isReady && Date() < loadDeadline {
                if case .error(let msg) = self.daemonManager.state {
                    fputs("[self-test-audio] FAIL: daemon error: \(msg)\n", stderr)
                    exit(1)
                }
                try? await Task.sleep(nanoseconds: 250_000_000)
            }
            guard self.daemonManager.state.isReady else {
                fputs("[self-test-audio] FAIL: daemon did not become ready in time\n", stderr)
                exit(1)
            }

            // Capture first-frame latency & finish events
            var firstFrameLatencyMs: Double?
            var didFinish = false
            var lastError: String?

            let origFirst = self.audioPlayer.onFirstAudioFrame
            let origFinish = self.audioPlayer.onPlaybackFinished
            let origError = self.audioPlayer.onError

            self.audioPlayer.onFirstAudioFrame = { ms in
                firstFrameLatencyMs = ms
                origFirst?(ms)
            }
            self.audioPlayer.onPlaybackFinished = {
                didFinish = true
                origFinish?()
            }
            self.audioPlayer.onError = { err in
                lastError = err
                origError?(err)
            }

            // Phase 1: Full streaming playback + mid-speech rate switch (1.0x -> 1.25x)
            self.audioPlayer.setSpeed(1.0)
            self.speakText("就绪，实时流式音频与变速测试。", voiceOverride: .vivian)
            let p1Start = Date()
            var switchedSpeed = false
            while !didFinish && lastError == nil && Date().timeIntervalSince(p1Start) < 20 {
                if firstFrameLatencyMs != nil && !switchedSpeed {
                    switchedSpeed = true
                    self.applySpeed(1.25)
                }
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
            guard didFinish, lastError == nil, let lat1 = firstFrameLatencyMs else {
                fputs("[self-test-audio] FAIL Phase 1: didFinish=\(didFinish) err=\(lastError ?? "none")\n", stderr)
                exit(1)
            }
            let tapsAfterP1 = self.audioPlayer.tapCallbackCount
            let completionsAfterP1 = self.audioPlayer.bufferCompletionCount
            print(String(format: "[self-test-audio] Phase 1 PASS: first_frame=%.1fms, speed_switched=1.25x, tap_callbacks=%d, buffer_completions=%d", lat1, tapsAfterP1, completionsAfterP1))
            guard tapsAfterP1 > 0 && completionsAfterP1 > 0 else {
                fputs("[self-test-audio] FAIL: expected live tap & buffer completion callbacks\n", stderr)
                exit(1)
            }

            // Phase 2: Rapid interrupt mid-speech (simulates pressing Option+R twice within 250ms)
            firstFrameLatencyMs = nil
            didFinish = false
            lastError = nil
            self.speakText("这是一段用于模拟快捷键二次按下即时打断停止的长文本，确认中断与回收过程零崩溃。", voiceOverride: .vivian)
            let p2WaitStart = Date()
            while firstFrameLatencyMs == nil && lastError == nil && Date().timeIntervalSince(p2WaitStart) < 10 {
                try? await Task.sleep(nanoseconds: 25_000_000)
            }
            guard firstFrameLatencyMs != nil else {
                fputs("[self-test-audio] FAIL Phase 2: no first frame before interrupt\n", stderr)
                exit(1)
            }
            try? await Task.sleep(nanoseconds: 250_000_000)
            self.stopSpeaking()
            try? await Task.sleep(nanoseconds: 350_000_000)
            print("[self-test-audio] Phase 2 PASS: interrupted cleanly after 250ms with zero crash")

            // Phase 3: Fresh utterance right after interrupt to verify clean engine recovery
            firstFrameLatencyMs = nil
            didFinish = false
            lastError = nil
            self.applySpeed(1.0)
            self.speakText("就绪。", voiceOverride: .vivian)
            let p3Start = Date()
            while !didFinish && lastError == nil && Date().timeIntervalSince(p3Start) < 15 {
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
            guard didFinish, lastError == nil, let lat3 = firstFrameLatencyMs else {
                fputs("[self-test-audio] FAIL Phase 3: didFinish=\(didFinish) err=\(lastError ?? "none")\n", stderr)
                exit(1)
            }
            let axTrusted = SelectionGrabber.isAccessibilityTrusted(prompt: false)
            print(String(format: "[self-test-audio] Phase 3 PASS: recovery_first_frame=%.1fms, total_tap_callbacks=%d, total_buffer_completions=%d, ax_trusted=%@", lat3, self.audioPlayer.tapCallbackCount, self.audioPlayer.bufferCompletionCount, axTrusted ? "true" : "false"))
            fflush(stdout)
            exit(0)
        }
    }
}
