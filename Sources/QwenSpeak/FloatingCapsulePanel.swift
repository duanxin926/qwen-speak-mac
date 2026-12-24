import AppKit
import QwenSpeakCore
import SwiftUI

/// Observable state driving the Floating HUD Capsule.
@MainActor
final class CapsuleViewModel: ObservableObject {
    @Published var playbackState: PlaybackState = .idle
    @Published var speed: Double = 1.0
    @Published var barHeights: [CGFloat] = [0.28, 0.45, 0.62, 0.42, 0.28]

    var onCycleSpeed: (() -> Void)?
    var onTogglePause: (() -> Void)?
    var onStop: (() -> Void)?

    private var pulsePhase: Double = 0
    private var animationTask: Task<Void, Never>?
    private var targetLevel: Float = 0

    func updateAudioLevel(_ rms: Float) {
        targetLevel = max(0, min(1, rms))
        if case .playing = playbackState {
            let weights: [Float] = [0.58, 0.92, 1.0, 0.85, 0.54]
            let jitter: [Float] = [
                Float(sin(pulsePhase * 1.9 + 0.2) * 0.14),
                Float(sin(pulsePhase * 2.4 + 1.1) * 0.16),
                Float(sin(pulsePhase * 2.1 + 2.3) * 0.12),
                Float(sin(pulsePhase * 2.7 + 3.4) * 0.15),
                Float(sin(pulsePhase * 2.0 + 4.5) * 0.13)
            ]
            pulsePhase += 0.35
            var next = [CGFloat]()
            next.reserveCapacity(5)
            for i in 0..<5 {
                let raw = max(0.18, min(1.0, 0.18 + targetLevel * weights[i] * 0.88 + jitter[i] * max(0.18, targetLevel)))
                let smoothed = barHeights[i] * 0.45 + CGFloat(raw) * 0.55
                next.append(smoothed)
            }
            barHeights = next
        }
    }

    func startPulseIfNeeded() {
        stopPulse()
        animationTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 41_666_667) // ~24 fps
                guard !Task.isCancelled, let self else { break }
                self.tickIdleOrLoadingAnimation()
            }
        }
    }

    func stopPulse() {
        animationTask?.cancel()
        animationTask = nil
    }

    private func tickIdleOrLoadingAnimation() {
        pulsePhase += 0.18
        switch playbackState {
        case .loading:
            barHeights = (0..<5).map { idx in
                let wave = sin(pulsePhase - Double(idx) * 0.55)
                return CGFloat(0.28 + 0.36 * (wave * 0.5 + 0.5))
            }
        case .paused:
            barHeights = [0.22, 0.28, 0.34, 0.28, 0.22]
        case .playing:
            // Gentle decay if no fresh RMS packet arrived yet
            targetLevel *= 0.88
            if targetLevel < 0.04 {
                barHeights = (0..<5).map { idx in
                    let wave = sin(pulsePhase * 0.8 + Double(idx) * 0.7)
                    return CGFloat(0.22 + 0.14 * (wave * 0.5 + 0.5))
                }
            }
        case .idle, .notice:
            barHeights = [0.22, 0.22, 0.22, 0.22, 0.22]
        }
    }
}

/// Visual Effect wrapper for dark frosted glass background.
struct VisualEffectBlur: NSViewRepresentable {
    let material: NSVisualEffectView.Material
    let blendingMode: NSVisualEffectView.BlendingMode
    let appearanceName: NSAppearance.Name?

    init(
        material: NSVisualEffectView.Material = .hudWindow,
        blendingMode: NSVisualEffectView.BlendingMode = .behindWindow,
        appearanceName: NSAppearance.Name? = .vibrantDark
    ) {
        self.material = material
        self.blendingMode = blendingMode
        self.appearanceName = appearanceName
    }

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blendingMode
        view.state = .active
        if let appearanceName {
            view.appearance = NSAppearance(named: appearanceName)
        }
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
        nsView.blendingMode = blendingMode
        nsView.state = .active
        if let appearanceName {
            nsView.appearance = NSAppearance(named: appearanceName)
        }
    }
}

/// Native SwiftUI view inside the Floating HUD Capsule (height: 40pt, cornerRadius: 20pt).
struct FloatingCapsuleView: View {
    @ObservedObject var model: CapsuleViewModel
    var solidDarkBacking: Bool = false

    private var isNotice: Bool {
        if case .notice = model.playbackState { return true }
        return false
    }

    private var isPaused: Bool {
        if case .paused = model.playbackState { return true }
        return false
    }

    private var isLoading: Bool {
        if case .loading = model.playbackState { return true }
        return false
    }

    private var isSpeedHighlighted: Bool {
        abs(model.speed - 1.0) > 0.01
    }

    var body: some View {
        HStack(spacing: 10) {
            // Left: 5 rounded waveform bars (or info badge during notice)
            if isNotice {
                Image(systemName: "text.cursor")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color(red: 0.45, green: 0.78, blue: 1.0))
                    .frame(width: 24, height: 18)
            } else {
                HStack(alignment: .center, spacing: 2.5) {
                    ForEach(0..<5, id: \.self) { idx in
                        Capsule(style: .continuous)
                            .fill(barGradient)
                            .frame(width: 3, height: max(4, model.barHeights[idx] * 18))
                            .animation(.easeOut(duration: 0.08), value: model.barHeights[idx])
                    }
                }
                .frame(width: 26, height: 20, alignment: .center)
            }

            // Center: Single-line sentence preview (~22 chars)
            Text(model.playbackState.previewText)
                .font(.system(size: 13, weight: .medium, design: .default))
                .foregroundStyle(Color.white.opacity(0.93))
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)

            // Right: Compact control cluster (hidden during brief notice)
            if !isNotice {
                HStack(spacing: 6) {
                    // Speed pill button
                    Button(action: { model.onCycleSpeed?() }) {
                        Text(PlaybackSpeed.label(for: model.speed))
                            .font(.system(size: 11, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(isSpeedHighlighted ? Color(red: 0.56, green: 0.87, blue: 1.0) : Color.white.opacity(0.86))
                            .padding(.horizontal, 8)
                            .frame(height: 24)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(
                                        isSpeedHighlighted
                                            ? Color(red: 0.22, green: 0.56, blue: 0.96).opacity(0.32)
                                            : Color.white.opacity(0.11)
                                    )
                            )
                            .overlay(
                                Capsule(style: .continuous)
                                    .strokeBorder(
                                        isSpeedHighlighted
                                            ? Color(red: 0.46, green: 0.78, blue: 1.0).opacity(0.55)
                                            : Color.white.opacity(0.10),
                                        lineWidth: 0.5
                                    )
                            )
                    }
                    .buttonStyle(.plain)
                    .help("点击切换语速（不变调实时生效）")

                    // Pause / Resume circle button
                    Button(action: { model.onTogglePause?() }) {
                        Image(systemName: isPaused ? "play.fill" : "pause.fill")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(Color.white.opacity(isLoading ? 0.45 : 0.92))
                            .frame(width: 24, height: 24)
                            .background(
                                Circle().fill(Color.white.opacity(0.12))
                            )
                    }
                    .buttonStyle(.plain)
                    .disabled(isLoading)
                    .help(isPaused ? "继续朗读" : "暂停朗读")

                    // Stop / Close circle button
                    Button(action: { model.onStop?() }) {
                        Image(systemName: "xmark")
                            .font(.system(size: 10.5, weight: .bold))
                            .foregroundStyle(Color.white.opacity(0.85))
                            .frame(width: 24, height: 24)
                            .background(
                                Circle().fill(Color.white.opacity(0.12))
                            )
                    }
                    .buttonStyle(.plain)
                    .help("停止朗读")
                }
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, 10)
        .frame(width: isNotice ? 260 : 396, height: 40)
        .background(
            ZStack {
                if solidDarkBacking {
                    Color(red: 0.11, green: 0.12, blue: 0.14).opacity(0.92)
                } else {
                    VisualEffectBlur(material: .hudWindow, blendingMode: .behindWindow, appearanceName: .vibrantDark)
                    Color(red: 0.08, green: 0.09, blue: 0.11).opacity(0.52)
                }
            }
            .clipShape(Capsule(style: .continuous))
        )
        .overlay(
            Capsule(style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [Color.white.opacity(0.24), Color.white.opacity(0.08)],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 0.75
                )
        )
    }

    private var barGradient: LinearGradient {
        if isPaused {
            return LinearGradient(
                colors: [Color.white.opacity(0.45), Color.white.opacity(0.32)],
                startPoint: .top,
                endPoint: .bottom
            )
        }
        return LinearGradient(
            colors: [
                Color(red: 0.45, green: 0.86, blue: 1.0),
                Color(red: 0.35, green: 0.56, blue: 1.0)
            ],
            startPoint: .top,
            endPoint: .bottom
        )
    }
}

/// Non-activating borderless NSPanel that floats centered 12pt below the top menu bar,
/// visible over full-screen apps and spaces without ever stealing keyboard focus or text selection.
@MainActor
final class FloatingCapsulePanel: NSPanel {
    let viewModel = CapsuleViewModel()
    private var hostingView: NSHostingView<FloatingCapsuleView>!
    private var hasUserDragged = false
    private var noticeDismissTask: Task<Void, Never>?

    init() {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 396, height: 40),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        self.level = .statusBar
        self.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .stationary]
        self.isOpaque = false
        self.backgroundColor = .clear
        self.hasShadow = true
        self.isMovableByWindowBackground = true
        self.hidesOnDeactivate = false
        self.ignoresMouseEvents = false
        self.animationBehavior = .none

        let rootView = FloatingCapsuleView(model: viewModel)
        let hosting = NSHostingView(rootView: rootView)
        hosting.wantsLayer = true
        hosting.layer?.backgroundColor = NSColor.clear.cgColor
        self.hostingView = hosting
        self.contentView = hosting
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    override func mouseDragged(with event: NSEvent) {
        super.mouseDragged(with: event)
        hasUserDragged = true
    }

    func show(state: PlaybackState, speed: Double) {
        noticeDismissTask?.cancel()
        viewModel.speed = speed
        viewModel.playbackState = state

        let targetWidth: CGFloat
        if case .notice = state {
            targetWidth = 260
        } else {
            targetWidth = 396
        }

        if !hasUserDragged || !isVisible {
            positionTopCenter(width: targetWidth, height: 40)
        } else {
            var frame = self.frame
            let centerX = frame.midX
            frame.size = NSSize(width: targetWidth, height: 40)
            frame.origin.x = centerX - targetWidth / 2
            setFrame(frame, display: true)
        }

        if case .notice = state {
            viewModel.stopPulse()
        } else {
            viewModel.startPulseIfNeeded()
        }

        if !isVisible {
            alphaValue = 0
            orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.18
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                self.animator().alphaValue = 1.0
            }
        } else {
            alphaValue = 1.0
            orderFrontRegardless()
        }
    }

    func flashNotice(_ message: String, duration: TimeInterval = 1.3) {
        show(state: .notice(message), speed: viewModel.speed)
        noticeDismissTask?.cancel()
        noticeDismissTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(duration * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.hideSmoothly()
        }
    }

    func updatePreview(_ text: String) {
        switch viewModel.playbackState {
        case .loading:
            viewModel.playbackState = .loading(preview: text)
        case .playing:
            viewModel.playbackState = .playing(preview: text)
        case .paused:
            viewModel.playbackState = .paused(preview: text)
        case .idle, .notice:
            break
        }
    }

    func updateSpeed(_ speed: Double) {
        viewModel.speed = speed
    }

    func updateAudioLevel(_ level: Float) {
        viewModel.updateAudioLevel(level)
    }

    func hideSmoothly() {
        noticeDismissTask?.cancel()
        viewModel.stopPulse()
        guard isVisible else {
            viewModel.playbackState = .idle
            return
        }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.20
            ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
            self.animator().alphaValue = 0.0
        }, completionHandler: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.alphaValue < 0.05 {
                    self.orderOut(nil)
                    self.viewModel.playbackState = .idle
                    self.hasUserDragged = false
                }
            }
        })
    }

    private func positionTopCenter(width: CGFloat, height: CGFloat) {
        let mouseLoc = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { NSMouseInRect(mouseLoc, $0.frame, false) })
            ?? NSScreen.main
            ?? NSScreen.screens.first
        guard let screen else { return }

        let visible = screen.visibleFrame
        let x = round(visible.midX - width / 2.0)
        let y = round(visible.maxY - height - 12.0)
        setFrame(NSRect(x: x, y: y, width: width, height: height), display: true)
    }
}
