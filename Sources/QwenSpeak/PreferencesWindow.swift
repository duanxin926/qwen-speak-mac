import AppKit
import QwenSpeakCore
import ServiceManagement
import SwiftUI

@MainActor
final class PreferencesViewModel: ObservableObject {
    @Published var hotkey: HotkeyDescriptor
    @Published var voice: VoiceOption
    @Published var speed: Double
    @Published var idleUnloadPolicy: IdleUnloadPolicy
    @Published var engineState: EngineState
    @Published var isAccessibilityGranted: Bool
    @Published var launchAtLogin: Bool
    @Published var isRecordingHotkey: Bool = false

    var onHotkeyChanged: ((HotkeyDescriptor) -> Void)?
    var onVoiceChanged: ((VoiceOption) -> Void)?
    var onAuditionVoice: ((VoiceOption) -> Void)?
    var onSpeedChanged: ((Double) -> Void)?
    var onIdlePolicyChanged: ((IdleUnloadPolicy) -> Void)?
    var onUnloadNow: (() -> Void)?
    var onPreloadNow: (() -> Void)?
    var onLaunchAtLoginChanged: ((Bool) -> Void)?

    init(
        hotkey: HotkeyDescriptor,
        voice: VoiceOption,
        speed: Double,
        idleUnloadPolicy: IdleUnloadPolicy,
        engineState: EngineState,
        isAccessibilityGranted: Bool,
        launchAtLogin: Bool
    ) {
        self.hotkey = hotkey
        self.voice = voice
        self.speed = speed
        self.idleUnloadPolicy = idleUnloadPolicy
        self.engineState = engineState
        self.isAccessibilityGranted = isAccessibilityGranted
        self.launchAtLogin = launchAtLogin
    }

    func refreshAccessibilityStatus() {
        isAccessibilityGranted = SelectionGrabber.isAccessibilityTrusted(prompt: false)
    }

    func openAccessibilitySettings() {
        _ = SelectionGrabber.isAccessibilityTrusted(prompt: true)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }
}

/// Interactive click-to-record global shortcut field using NSEvent local key monitor.
struct ShortcutRecorderButton: View {
    @Binding var hotkey: HotkeyDescriptor
    @Binding var isRecording: Bool
    let onChanged: (HotkeyDescriptor) -> Void

    @State private var eventMonitor: Any?

    var body: some View {
        Button(action: toggleRecording) {
            HStack(spacing: 6) {
                if isRecording {
                    Circle()
                        .fill(Color.accentColor)
                        .frame(width: 7, height: 7)
                    Text("请按下新快捷键…")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(Color.accentColor)
                } else {
                    Text(hotkey.displayString)
                        .font(.system(size: 13.5, weight: .semibold, design: .rounded))
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 4)
                }
            }
            .frame(minWidth: 118, minHeight: 28)
            .padding(.horizontal, 10)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(isRecording ? Color.accentColor.opacity(0.12) : Color(nsColor: .controlBackgroundColor))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(
                        isRecording ? Color.accentColor : Color(nsColor: .separatorColor),
                        lineWidth: isRecording ? 1.5 : 1.0
                    )
            )
        }
        .buttonStyle(.plain)
        .onDisappear { stopMonitoring() }
    }

    private func toggleRecording() {
        if isRecording {
            stopMonitoring()
        } else {
            startMonitoring()
        }
    }

    private func startMonitoring() {
        isRecording = true
        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            // Escape cancels recording
            if event.keyCode == 53 {
                stopMonitoring()
                return nil
            }

            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            var carbonMods: UInt32 = 0
            if flags.contains(.command) { carbonMods |= HotkeyDescriptor.cmdMask }
            if flags.contains(.option) { carbonMods |= HotkeyDescriptor.optionMask }
            if flags.contains(.shift) { carbonMods |= HotkeyDescriptor.shiftMask }
            if flags.contains(.control) { carbonMods |= HotkeyDescriptor.controlMask }

            // Require at least one modifier so we don't hijack normal typing
            guard carbonMods != 0 else {
                NSSound.beep()
                return nil
            }

            let newDescriptor = HotkeyDescriptor(keyCode: UInt32(event.keyCode), carbonModifiers: carbonMods)
            hotkey = newDescriptor
            onChanged(newDescriptor)
            stopMonitoring()
            return nil
        }
    }

    private func stopMonitoring() {
        isRecording = false
        if let monitor = eventMonitor {
            NSEvent.removeMonitor(monitor)
            eventMonitor = nil
        }
    }
}

struct PreferencesView: View {
    @ObservedObject var model: PreferencesViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            // Header banner
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [
                                    Color(red: 0.16, green: 0.45, blue: 0.96),
                                    Color(red: 0.34, green: 0.25, blue: 0.92)
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .frame(width: 44, height: 44)
                        .shadow(color: Color.blue.opacity(0.25), radius: 5, y: 2)
                    Image(systemName: "waveform")
                        .font(.system(size: 21, weight: .semibold))
                        .foregroundStyle(.white)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text("QwenSpeak")
                        .font(.system(size: 16, weight: .semibold))
                    Text("原生划词朗读 · 本地 MLX Qwen3-TTS 0.6B")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }

                Spacer()

                engineStatusPill
            }
            .padding(.bottom, 2)

            // Section 1: Global Shortcut
            sectionCard(title: "全局快捷键") {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("朗读选中文字 / 再次按下立即停止")
                            .font(.system(size: 13, weight: .medium))
                        Text("在任意 App 选中文字后按下即可瞬发流式朗读")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    ShortcutRecorderButton(
                        hotkey: $model.hotkey,
                        isRecording: $model.isRecordingHotkey,
                        onChanged: { model.onHotkeyChanged?($0) }
                    )
                    Button("恢复默认") {
                        model.hotkey = .defaultShortcut
                        model.onHotkeyChanged?(.defaultShortcut)
                    }
                    .controlSize(.small)
                    .disabled(model.hotkey == .defaultShortcut)
                }
            }

            // Section 2: Voice & Playback
            sectionCard(title: "语音与播放") {
                VStack(spacing: 12) {
                    HStack {
                        Text("默认音色")
                            .font(.system(size: 13, weight: .medium))
                        Spacer()
                        Picker("", selection: Binding(
                            get: { model.voice },
                            set: { newVoice in
                                model.voice = newVoice
                                model.onVoiceChanged?(newVoice)
                            }
                        )) {
                            ForEach(VoiceOption.allCases) { v in
                                Text(v.displayName).tag(v)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 225)

                        Button(action: { model.onAuditionVoice?(model.voice) }) {
                            Label("试听", systemImage: "play.fill")
                                .font(.system(size: 12, weight: .medium))
                        }
                        .controlSize(.small)
                    }

                    Divider()

                    HStack {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("播放语速")
                                .font(.system(size: 13, weight: .medium))
                            Text("不变调实时变速，朗读中可随时切换")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Picker("", selection: Binding(
                            get: { PlaybackSpeed.clamped(model.speed) },
                            set: { newSpeed in
                                model.speed = newSpeed
                                model.onSpeedChanged?(newSpeed)
                            }
                        )) {
                            ForEach(PlaybackSpeed.supported, id: \.self) { sp in
                                Text(PlaybackSpeed.label(for: sp)).tag(sp)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .frame(width: 268)
                    }

                    Divider()

                    HStack {
                        Text("显存驻留")
                            .font(.system(size: 13, weight: .medium))
                        Spacer()
                        Picker("", selection: Binding(
                            get: { model.idleUnloadPolicy },
                            set: { newPolicy in
                                model.idleUnloadPolicy = newPolicy
                                model.onIdlePolicyChanged?(newPolicy)
                            }
                        )) {
                            ForEach(IdleUnloadPolicy.allCases) { policy in
                                Text(policy.shortName).tag(policy)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 170)

                        if model.engineState.isReady {
                            Button("释放显存") {
                                model.onUnloadNow?()
                            }
                            .controlSize(.small)
                        } else {
                            Button("立即预热") {
                                model.onPreloadNow?()
                            }
                            .controlSize(.small)
                        }
                    }
                }
            }

            // Section 3: Permissions & Startup
            sectionCard(title: "系统权限与启动") {
                VStack(spacing: 12) {
                    HStack {
                        HStack(spacing: 8) {
                            Circle()
                                .fill(model.isAccessibilityGranted ? Color.green : Color.orange)
                                .frame(width: 9, height: 9)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(model.isAccessibilityGranted ? "辅助功能权限：已授权" : "辅助功能权限：尚未授权")
                                    .font(.system(size: 13, weight: .medium))
                                Text(
                                    model.isAccessibilityGranted
                                        ? "已支持在浏览器、飞书、Obsidian、Cursor 与 PDF 中无感划词"
                                        : "授权后即可在任意 App 选中文字按 \(model.hotkey.displayString) 朗读"
                                )
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        Button(model.isAccessibilityGranted ? "检查设置" : "打开系统设置") {
                            model.openAccessibilitySettings()
                        }
                        .controlSize(.small)
                    }

                    Divider()

                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("登录 macOS 时自动启动")
                                .font(.system(size: 13, weight: .medium))
                            Text("静默常驻右上角菜单栏，不在 Dock 占用图标")
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Toggle("", isOn: Binding(
                            get: { model.launchAtLogin },
                            set: { newValue in
                                model.launchAtLogin = newValue
                                model.onLaunchAtLoginChanged?(newValue)
                            }
                        ))
                        .toggleStyle(.switch)
                        .labelsHidden()
                    }
                }
            }
        }
        .padding(20)
        .frame(width: 516)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var engineStatusPill: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(statusColor)
                .frame(width: 7.5, height: 7.5)
            Text(model.engineState.shortBadgeText)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(
            Capsule(style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            Capsule(style: .continuous)
                .strokeBorder(Color(nsColor: .separatorColor).opacity(0.7), lineWidth: 0.75)
        )
    }

    private var statusColor: Color {
        switch model.engineState {
        case .ready: return .green
        case .starting, .bootstrappingRuntime, .loadingModel: return .orange
        case .unloaded: return .gray
        case .error: return .red
        }
    }

    private func sectionCard<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.leading, 4)

            content()
                .padding(13)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color(nsColor: .controlBackgroundColor).opacity(0.65))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color(nsColor: .separatorColor).opacity(0.55), lineWidth: 0.75)
                )
        }
    }
}

@MainActor
final class PreferencesWindowController: NSWindowController, NSWindowDelegate {
    let viewModel: PreferencesViewModel
    private var axRefreshTask: Task<Void, Never>?

    init(viewModel: PreferencesViewModel) {
        self.viewModel = viewModel
        let hosting = NSHostingView(rootView: PreferencesView(model: viewModel))
        let fittingSize = hosting.fittingSize
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: fittingSize),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = "QwenSpeak 偏好设置"
        window.contentView = hosting
        window.isReleasedWhenClosed = false
        window.center()

        super.init(window: window)
        window.delegate = self
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func showAndActivate() {
        viewModel.refreshAccessibilityStatus()
        startAXRefreshTask()
        window?.center()
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowWillClose(_ notification: Notification) {
        axRefreshTask?.cancel()
        axRefreshTask = nil
    }

    private func startAXRefreshTask() {
        axRefreshTask?.cancel()
        axRefreshTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                guard !Task.isCancelled, let self else { break }
                self.viewModel.refreshAccessibilityStatus()
            }
        }
    }
}
