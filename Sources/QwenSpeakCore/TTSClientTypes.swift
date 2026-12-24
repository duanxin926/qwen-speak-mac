import Foundation

public struct DaemonHealthResponse: Codable, Sendable, Equatable {
    public let ok: Bool
    public let loaded: Bool
    public let loading: Bool?
    public let model: String
    public let sampleRate: Int
    public let memoryMB: Double
    public let idleUnloadMinutes: Int?
    public let lastError: String?

    enum CodingKeys: String, CodingKey {
        case ok
        case loaded
        case loading
        case model
        case sampleRate = "sample_rate"
        case memoryMB = "memory_mb"
        case idleUnloadMinutes = "idle_unload_minutes"
        case lastError = "last_error"
    }
}

public struct DaemonPreloadResponse: Codable, Sendable, Equatable {
    public let ok: Bool
    public let loaded: Bool
    public let alreadyLoaded: Bool?
    public let sampleRate: Int
    public let loadMS: Double?
    public let warmupMS: Double?
    public let memoryMB: Double

    enum CodingKeys: String, CodingKey {
        case ok
        case loaded
        case alreadyLoaded = "already_loaded"
        case sampleRate = "sample_rate"
        case loadMS = "load_ms"
        case warmupMS = "warmup_ms"
        case memoryMB = "memory_mb"
    }
}

public enum EngineState: Equatable, Sendable {
    case starting
    case bootstrappingRuntime
    case loadingModel
    case ready(memoryMB: Double)
    case unloaded
    case error(String)

    public var menuTitle: String {
        switch self {
        case .starting:
            return "◐ 正在启动本地 MLX 引擎…"
        case .bootstrappingRuntime:
            return "◐ 首次初始化 Python MLX 环境…"
        case .loadingModel:
            return "◐ 正在预热 Qwen3-TTS 0.6B 模型…"
        case .ready(let mem):
            if mem > 10 {
                let gb = mem / 1024.0
                if gb >= 0.4 {
                    return String(format: "● Qwen3-TTS 0.6B 已就绪（MLX 热常驻 · %.2f GB）", gb)
                }
                return String(format: "● Qwen3-TTS 0.6B 已就绪（MLX 热常驻 · %.0f MB）", mem)
            }
            return "● Qwen3-TTS 0.6B 已就绪（MLX 热常驻）"
        case .unloaded:
            return "○ Qwen3-TTS 已休眠（省显存 · 按快捷键自动唤醒）"
        case .error(let msg):
            return "✕ 引擎异常：\(msg)"
        }
    }

    public var shortBadgeText: String {
        switch self {
        case .starting: return "启动中…"
        case .bootstrappingRuntime: return "初始化环境中…"
        case .loadingModel: return "预热模型中…"
        case .ready(let mem):
            if mem >= 400 {
                return String(format: "MLX 已就绪 · %.2f GB", mem / 1024.0)
            }
            return "MLX 热常驻已就绪"
        case .unloaded: return "已休眠省显存"
        case .error: return "引擎异常"
        }
    }

    public var isReady: Bool {
        if case .ready = self { return true }
        return false
    }
}

public enum PlaybackState: Equatable, Sendable {
    case idle
    case loading(preview: String)
    case playing(preview: String)
    case paused(preview: String)
    case notice(String)

    public var isActive: Bool {
        switch self {
        case .loading, .playing, .paused:
            return true
        case .idle, .notice:
            return false
        }
    }

    public var previewText: String {
        switch self {
        case .idle: return ""
        case .loading(let text), .playing(let text), .paused(let text): return text
        case .notice(let msg): return msg
        }
    }
}

public enum TextFormatting {
    /// Produce a clean single-line preview for the floating HUD capsule.
    public static func capsulePreview(_ raw: String, maxLength: Int = 24) -> String {
        let collapsed = raw
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\t", with: " ")
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        guard !collapsed.isEmpty else { return "准备朗读…" }
        if collapsed.count <= maxLength {
            return collapsed
        }
        let end = collapsed.index(collapsed.startIndex, offsetBy: maxLength)
        return String(collapsed[..<end]) + "…"
    }

    /// Decode base64 JSON array from X-QwenSpeak-Sentences-B64 header.
    public static func decodeSentenceHeader(_ base64: String?) -> [String] {
        guard let base64, !base64.isEmpty,
              let data = Data(base64Encoded: base64),
              let arr = try? JSONDecoder().decode([String].self, from: data) else {
            return []
        }
        return arr
    }
}
