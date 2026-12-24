import AppKit
import QwenSpeakCore

/// Manages the native macOS menu bar status item and its dynamically updated menu.
@MainActor
final class StatusBarController: NSObject, NSMenuDelegate {
    var onSpeakSelection: (() -> Void)?
    var onSpeakClipboard: (() -> Void)?
    var onStopSpeaking: (() -> Void)?
    var onSelectVoice: ((VoiceOption) -> Void)?
    var onSelectSpeed: ((Double) -> Void)?
    var onSelectIdlePolicy: ((IdleUnloadPolicy) -> Void)?
    var onUnloadNow: (() -> Void)?
    var onOpenPreferences: (() -> Void)?
    var onQuit: (() -> Void)?

    private let statusItem: NSStatusItem
    private let menu = NSMenu()

    private var engineState: EngineState = .starting
    private var playbackState: PlaybackState = .idle
    private var currentVoice: VoiceOption = .vivian
    private var currentSpeed: Double = 1.0
    private var currentIdlePolicy: IdleUnloadPolicy = .never
    private var currentHotkey: HotkeyDescriptor = .defaultShortcut

    override init() {
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()

        menu.delegate = self
        menu.autoenablesItems = false
        statusItem.menu = menu
        updateStatusIcon()
        rebuildMenu()
    }

    func update(
        engineState: EngineState? = nil,
        playbackState: PlaybackState? = nil,
        voice: VoiceOption? = nil,
        speed: Double? = nil,
        idlePolicy: IdleUnloadPolicy? = nil,
        hotkey: HotkeyDescriptor? = nil
    ) {
        if let engineState { self.engineState = engineState }
        if let playbackState { self.playbackState = playbackState }
        if let voice { self.currentVoice = voice }
        if let speed { self.currentSpeed = speed }
        if let idlePolicy { self.currentIdlePolicy = idlePolicy }
        if let hotkey { self.currentHotkey = hotkey }

        updateStatusIcon()
        rebuildMenu()
    }

    func menuWillOpen(_ menu: NSMenu) {
        rebuildMenu()
    }

    private func updateStatusIcon() {
        guard let button = statusItem.button else { return }
        let symbolName = playbackState.isActive ? "waveform.circle.fill" : "waveform"
        let config = NSImage.SymbolConfiguration(pointSize: 14, weight: playbackState.isActive ? .semibold : .medium)
        if let image = NSImage(systemSymbolName: symbolName, accessibilityDescription: "QwenSpeak")?.withSymbolConfiguration(config) {
            if playbackState.isActive {
                // Tinted accent icon while actively speaking
                image.isTemplate = false
                button.contentTintColor = .systemBlue
                button.image = image
            } else {
                image.isTemplate = true
                button.contentTintColor = nil
                button.image = image
            }
        }
        button.toolTip = "QwenSpeak · \(engineState.shortBadgeText) (\(currentHotkey.displayString))"
    }

    private func rebuildMenu() {
        menu.removeAllItems()

        // 1. Engine status line
        let statusItemRow = NSMenuItem(title: engineState.menuTitle, action: nil, keyEquivalent: "")
        statusItemRow.isEnabled = false
        menu.addItem(statusItemRow)

        menu.addItem(.separator())

        // 2. Primary actions
        let speakSelItem = NSMenuItem(
            title: "朗读选中文字  (\(currentHotkey.displayString))",
            action: #selector(handleSpeakSelection),
            keyEquivalent: ""
        )
        speakSelItem.target = self
        menu.addItem(speakSelItem)

        let speakClipItem = NSMenuItem(
            title: "朗读剪贴板文字",
            action: #selector(handleSpeakClipboard),
            keyEquivalent: ""
        )
        speakClipItem.target = self
        menu.addItem(speakClipItem)

        let stopItem = NSMenuItem(
            title: "停止朗读",
            action: #selector(handleStop),
            keyEquivalent: ""
        )
        stopItem.target = self
        stopItem.isEnabled = playbackState.isActive
        menu.addItem(stopItem)

        menu.addItem(.separator())

        // 3. Voice submenu
        let voiceParent = NSMenuItem(title: "音色（Voice）· \(currentVoice.shortName)", action: nil, keyEquivalent: "")
        let voiceMenu = NSMenu()
        for voice in VoiceOption.allCases {
            let item = NSMenuItem(title: voice.displayName, action: #selector(handleSelectVoice(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = voice.rawValue
            item.state = (voice == currentVoice) ? .on : .off
            voiceMenu.addItem(item)
        }
        voiceParent.submenu = voiceMenu
        menu.addItem(voiceParent)

        // 4. Speed submenu
        let speedParent = NSMenuItem(title: "语速（Speed）· \(PlaybackSpeed.label(for: currentSpeed))", action: nil, keyEquivalent: "")
        let speedMenu = NSMenu()
        for sp in PlaybackSpeed.supported {
            let item = NSMenuItem(title: PlaybackSpeed.label(for: sp), action: #selector(handleSelectSpeed(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = sp
            item.state = abs(sp - currentSpeed) < 0.01 ? .on : .off
            speedMenu.addItem(item)
        }
        speedParent.submenu = speedMenu
        menu.addItem(speedParent)

        // 5. Memory residency submenu
        let memParent = NSMenuItem(title: "显存驻留策略", action: nil, keyEquivalent: "")
        let memMenu = NSMenu()
        for policy in IdleUnloadPolicy.allCases {
            let item = NSMenuItem(title: policy.displayName, action: #selector(handleSelectIdlePolicy(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = policy.rawValue
            item.state = (policy == currentIdlePolicy) ? .on : .off
            memMenu.addItem(item)
        }
        memMenu.addItem(.separator())
        let unloadItem = NSMenuItem(title: "立即释放模型显存", action: #selector(handleUnloadNow), keyEquivalent: "")
        unloadItem.target = self
        unloadItem.isEnabled = engineState.isReady
        memMenu.addItem(unloadItem)
        memParent.submenu = memMenu
        menu.addItem(memParent)

        menu.addItem(.separator())

        // 6. Preferences & Quit
        let prefsItem = NSMenuItem(title: "偏好设置与快捷键…", action: #selector(handleOpenPreferences), keyEquivalent: ",")
        prefsItem.target = self
        menu.addItem(prefsItem)

        let quitItem = NSMenuItem(title: "退出 QwenSpeak", action: #selector(handleQuit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)
    }

    @objc private func handleSpeakSelection() { onSpeakSelection?() }
    @objc private func handleSpeakClipboard() { onSpeakClipboard?() }
    @objc private func handleStop() { onStopSpeaking?() }

    @objc private func handleSelectVoice(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String, let voice = VoiceOption(rawValue: raw) {
            onSelectVoice?(voice)
        }
    }

    @objc private func handleSelectSpeed(_ sender: NSMenuItem) {
        if let sp = sender.representedObject as? Double {
            onSelectSpeed?(sp)
        }
    }

    @objc private func handleSelectIdlePolicy(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? Int, let policy = IdleUnloadPolicy(rawValue: raw) {
            onSelectIdlePolicy?(policy)
        }
    }

    @objc private func handleUnloadNow() { onUnloadNow?() }
    @objc private func handleOpenPreferences() { onOpenPreferences?() }
    @objc private func handleQuit() { onQuit?() }
}
