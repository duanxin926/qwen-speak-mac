import Foundation

public enum VoiceOption: String, CaseIterable, Codable, Sendable, Identifiable {
    case vivian = "vivian"
    case serena = "serena"
    case dylan = "dylan"
    case eric = "eric"
    case ryan = "ryan"
    case uncleFu = "uncle_fu"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .vivian: return "Vivian · 自然女声（默认）"
        case .serena: return "Serena · 温润女声"
        case .dylan: return "Dylan · 清朗男声"
        case .eric: return "Eric · 沉稳男声"
        case .ryan: return "Ryan · 双语男声"
        case .uncleFu: return "Uncle Fu · 浑厚男声"
        }
    }

    public var shortName: String {
        switch self {
        case .vivian: return "Vivian"
        case .serena: return "Serena"
        case .dylan: return "Dylan"
        case .eric: return "Eric"
        case .ryan: return "Ryan"
        case .uncleFu: return "Uncle Fu"
        }
    }

    public var auditionSampleText: String {
        switch self {
        case .vivian: return "你好，我是 Vivian，已准备好为你流畅朗读选中内容。"
        case .serena: return "你好，我是 Serena，祝你阅读愉快，随时按快捷键开始朗读。"
        case .dylan: return "你好，我是 Dylan，本地 MLX 语音引擎已经准备就绪。"
        case .eric: return "你好，我是 Eric，沉稳清晰，适合长时间技术文档听读。"
        case .ryan: return "Hello, I'm Ryan. 支持中英文自然混排，随时随地一键朗读。"
        case .uncleFu: return "你好，我是 Uncle Fu，浑厚自然，为你朗读每一段文字。"
        }
    }
}

public enum IdleUnloadPolicy: Int, CaseIterable, Codable, Sendable, Identifiable {
    case never = 0
    case minutes15 = 15
    case minutes30 = 30

    public var id: Int { rawValue }

    public var displayName: String {
        switch self {
        case .never: return "始终热常驻（~120ms 秒响，占 ~0.7GB）"
        case .minutes15: return "空闲 15 分钟自动释放显存"
        case .minutes30: return "空闲 30 分钟自动释放显存"
        }
    }

    public var shortName: String {
        switch self {
        case .never: return "始终热常驻"
        case .minutes15: return "空闲 15 分钟释放"
        case .minutes30: return "空闲 30 分钟释放"
        }
    }
}

public enum PlaybackSpeed {
    public static let supported: [Double] = [0.8, 1.0, 1.25, 1.5, 1.75, 2.0]
    public static let cycleOrder: [Double] = [1.0, 1.25, 1.5, 1.75, 2.0, 0.8]

    public static func clamped(_ speed: Double) -> Double {
        let clamped = max(0.8, min(2.0, speed))
        return supported.min(by: { abs($0 - clamped) < abs($1 - clamped) }) ?? 1.0
    }

    public static func nextCycled(after current: Double) -> Double {
        let normalized = clamped(current)
        guard let idx = cycleOrder.firstIndex(where: { abs($0 - normalized) < 0.01 }) else {
            return 1.25
        }
        return cycleOrder[(idx + 1) % cycleOrder.count]
    }

    public static func label(for speed: Double) -> String {
        let normalized = clamped(speed)
        if abs(normalized - 0.8) < 0.01 { return "0.8x" }
        if abs(normalized - 1.0) < 0.01 { return "1.0x" }
        if abs(normalized - 1.25) < 0.01 { return "1.25x" }
        if abs(normalized - 1.5) < 0.01 { return "1.5x" }
        if abs(normalized - 1.75) < 0.01 { return "1.75x" }
        if abs(normalized - 2.0) < 0.01 { return "2.0x" }
        return String(format: "%.2fx", normalized)
    }
}

public final class SettingsStore {
    private enum Keys {
        static let voice = "qwenspeak.voice"
        static let speed = "qwenspeak.speed"
        static let idleUnloadMinutes = "qwenspeak.idleUnloadMinutes"
        static let hotkey = "qwenspeak.hotkey"
    }

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public var voice: VoiceOption {
        get {
            guard let raw = defaults.string(forKey: Keys.voice),
                  let parsed = VoiceOption(rawValue: raw) else {
                return .vivian
            }
            return parsed
        }
        set {
            defaults.set(newValue.rawValue, forKey: Keys.voice)
        }
    }

    public var speed: Double {
        get {
            guard defaults.object(forKey: Keys.speed) != nil else {
                return 1.0
            }
            return PlaybackSpeed.clamped(defaults.double(forKey: Keys.speed))
        }
        set {
            defaults.set(PlaybackSpeed.clamped(newValue), forKey: Keys.speed)
        }
    }

    public var idleUnloadPolicy: IdleUnloadPolicy {
        get {
            guard defaults.object(forKey: Keys.idleUnloadMinutes) != nil else {
                return .never
            }
            return IdleUnloadPolicy(rawValue: defaults.integer(forKey: Keys.idleUnloadMinutes)) ?? .never
        }
        set {
            defaults.set(newValue.rawValue, forKey: Keys.idleUnloadMinutes)
        }
    }

    public var hotkey: HotkeyDescriptor {
        get {
            guard let data = defaults.data(forKey: Keys.hotkey),
                  let decoded = try? JSONDecoder().decode(HotkeyDescriptor.self, from: data) else {
                return .defaultShortcut
            }
            return decoded
        }
        set {
            if let encoded = try? JSONEncoder().encode(newValue) {
                defaults.set(encoded, forKey: Keys.hotkey)
            }
        }
    }
}
