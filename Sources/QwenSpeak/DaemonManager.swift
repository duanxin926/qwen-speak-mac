import Foundation
import QwenSpeakCore
import Security
import Darwin

/// Manages the local Python MLX Qwen3-TTS daemon lifecycle:
/// - Automatically bootstraps ~/Library/Application Support/QwenSpeak/venv via uv
///   (supports default PyPI with automatic Aliyun mirror fallback for China networks)
/// - Binds strictly to 127.0.0.1 with a random per-launch X-QwenSpeak-Token
/// - Passes parent PID for orphan-proof watchdog cleanup
/// - Terminates child cleanly on app exit
@MainActor
final class DaemonManager {
    private let fallbackPyPIIndex = "https://mirrors.aliyun.com/pypi/simple"
    private let preferredPort: UInt16 = 18765

    private var process: Process?
    private(set) var port: UInt16 = 18765
    private(set) var token: String = ""
    private(set) var state: EngineState = .starting {
        didSet { onStateChanged?(state) }
    }

    var onStateChanged: ((EngineState) -> Void)?

    private var healthPollTask: Task<Void, Never>?
    private var startupTask: Task<Void, Never>?
    private var isShuttingDown = false

    private var appSupportDir: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("QwenSpeak", isDirectory: true)
    }

    private var venvDir: URL {
        appSupportDir.appendingPathComponent("venv", isDirectory: true)
    }

    private var venvPythonURL: URL {
        venvDir.appendingPathComponent("bin/python", isDirectory: false)
    }

    private var daemonInfoFile: URL {
        appSupportDir.appendingPathComponent("daemon.json", isDirectory: false)
    }

    private var daemonLogFile: URL {
        appSupportDir.appendingPathComponent("daemon.log", isDirectory: false)
    }

    func start(idleUnloadMinutes: Int) {
        isShuttingDown = false
        startupTask?.cancel()
        startupTask = Task { [weak self] in
            guard let self else { return }
            await self.launchPipeline(idleUnloadMinutes: idleUnloadMinutes)
        }
    }

    private func launchPipeline(idleUnloadMinutes: Int) async {
        state = .starting
        do {
            try FileManager.default.createDirectory(at: appSupportDir, withIntermediateDirectories: true)

            // 1. Ensure Python MLX virtual environment exists
            if !FileManager.default.isExecutableFile(atPath: venvPythonURL.path) {
                state = .bootstrappingRuntime
                try await bootstrapVenv()
            }

            // 2. Locate daemon script
            guard let daemonScript = locateDaemonScript() else {
                state = .error("未找到 qwen_tts_daemon.py")
                return
            }

            // 3. Pick free loopback port & generate random auth token
            let chosenPort = Self.pickAvailableLoopbackPort(preferred: preferredPort)
            let authToken = Self.generateRandomToken(byteCount: 24)
            self.port = chosenPort
            self.token = authToken

            // 4. Launch Python daemon
            state = .loadingModel
            let proc = Process()
            proc.executableURL = venvPythonURL
            proc.arguments = [
                "-u",
                daemonScript.path,
                "--host", "127.0.0.1",
                "--port", String(chosenPort),
                "--parent-pid", String(getpid()),
                "--idle-unload-minutes", String(idleUnloadMinutes),
                "--preload"
            ]

            var env = ProcessInfo.processInfo.environment
            env["QWENSPEAK_TOKEN"] = authToken
            env["PYTHONUNBUFFERED"] = "1"
            proc.environment = env

            let stdoutPipe = Pipe()
            proc.standardOutput = stdoutPipe

            // Redirect daemon stderr directly to daemon.log file handle (no Swift Pipe readabilityHandler
            // on a background GCD queue and no BrokenPipeError if the host app exits).
            let logURL = daemonLogFile
            FileManager.default.createFile(atPath: logURL.path, contents: nil)
            let logHandle = try? FileHandle(forWritingTo: logURL)
            if let logHandle {
                proc.standardError = logHandle
            }

            // Construct Process.terminationHandler in a nonisolated static factory so Swift 6
            // never attaches a @MainActor executor assertion to Foundation's background wait queue.
            proc.terminationHandler = Self.makeTerminationHandler(logHandle: logHandle) { [weak self] status in
                guard let self else { return }
                if !self.isShuttingDown {
                    self.state = .error("守护进程意外退出 (code \(status))")
                }
            }

            try proc.run()
            self.process = proc

            // 5. Wait for ready line on stdout (or port listening)
            let boundPort = await Self.waitForReadyPort(pipe: stdoutPipe, fallbackPort: chosenPort)
            self.port = boundPort
            writeRuntimeInfo(pid: proc.processIdentifier, port: boundPort, token: authToken)

            // 6. Start health polling until model finishes preloading + periodic status updates
            startHealthPolling()
        } catch {
            if !isShuttingDown {
                state = .error(error.localizedDescription)
            }
        }
    }

    private func bootstrapVenv() async throws {
        guard let uvURL = Self.locateUVBinary() else {
            throw NSError(
                domain: "QwenSpeak.Daemon",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "未找到 uv，请先安装 uv (https://docs.astral.sh/uv/) 或运行 scripts/install.sh"]
            )
        }

        let venvPath = venvDir.path
        let pyPath = venvPythonURL.path
        let customIndex = ProcessInfo.processInfo.environment["QWENSPEAK_PYPI_INDEX"]
        let mirrorIndex = fallbackPyPIIndex

        try await Task.detached(priority: .userInitiated) {
            try Self.runCommand(executable: uvURL, arguments: ["venv", "--python", "3.12", venvPath])
            if let customIndex, !customIndex.isEmpty {
                try Self.runCommand(
                    executable: uvURL,
                    arguments: [
                        "pip", "install",
                        "--python", pyPath,
                        "--default-index", customIndex,
                        "mlx-audio", "modelscope"
                    ]
                )
            } else {
                // Try default PyPI first; automatically fall back to Aliyun mirror on network/TLS failure
                do {
                    try Self.runCommand(
                        executable: uvURL,
                        arguments: ["pip", "install", "--python", pyPath, "mlx-audio", "modelscope"]
                    )
                } catch {
                    try Self.runCommand(
                        executable: uvURL,
                        arguments: [
                            "pip", "install",
                            "--python", pyPath,
                            "--default-index", mirrorIndex,
                            "mlx-audio", "modelscope"
                        ]
                    )
                }
            }
        }.value
    }

    private nonisolated static func makeTerminationHandler(
        logHandle: FileHandle?,
        onTerminatedMain: @escaping @MainActor @Sendable (Int32) -> Void
    ) -> @Sendable (Process) -> Void {
        return { terminatedProc in
            try? logHandle?.close()
            let status = terminatedProc.terminationStatus
            DispatchQueue.main.async {
                onTerminatedMain(status)
            }
        }
    }

    private nonisolated static func runCommand(executable: URL, arguments: [String]) throws {
        let proc = Process()
        proc.executableURL = executable
        proc.arguments = arguments
        let errPipe = Pipe()
        proc.standardError = errPipe
        proc.standardOutput = Pipe()
        try proc.run()
        proc.waitUntilExit()
        if proc.terminationStatus != 0 {
            let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            let errText = String(data: errData, encoding: .utf8) ?? "exit \(proc.terminationStatus)"
            throw NSError(
                domain: "QwenSpeak.Bootstrap",
                code: Int(proc.terminationStatus),
                userInfo: [NSLocalizedDescriptionKey: "环境初始化失败: \(errText.prefix(200))"]
            )
        }
    }

    private func locateDaemonScript() -> URL? {
        var candidates: [URL] = []

        if let resURL = Bundle.main.resourceURL {
            candidates.append(resURL.appendingPathComponent("daemon/qwen_tts_daemon.py"))
        }
        let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        candidates.append(cwd.appendingPathComponent("daemon/qwen_tts_daemon.py"))

        // Also check parent directories relative to executable (for `swift run` in .build/debug)
        let execDir = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
        var probe = execDir
        for _ in 0..<5 {
            candidates.append(probe.appendingPathComponent("daemon/qwen_tts_daemon.py"))
            probe.deleteLastPathComponent()
        }

        for url in candidates {
            if FileManager.default.fileExists(atPath: url.path) {
                return url
            }
        }
        return nil
    }

    private nonisolated static func locateUVBinary() -> URL? {
        if let pathEnv = ProcessInfo.processInfo.environment["PATH"] {
            for dir in pathEnv.split(separator: ":") {
                let candidate = "\(dir)/uv"
                if FileManager.default.isExecutableFile(atPath: candidate) {
                    return URL(fileURLWithPath: candidate)
                }
            }
        }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let candidates = [
            "\(home)/.local/bin/uv",
            "/opt/homebrew/bin/uv",
            "/usr/local/bin/uv"
        ]
        for path in candidates {
            if FileManager.default.isExecutableFile(atPath: path) {
                return URL(fileURLWithPath: path)
            }
        }
        return nil
    }

    private nonisolated static func waitForReadyPort(pipe: Pipe, fallbackPort: UInt16) async -> UInt16 {
        await Task.detached(priority: .userInitiated) {
            let fh = pipe.fileHandleForReading
            var buffer = Data()
            let deadline = Date().addingTimeInterval(15.0)
            while Date() < deadline {
                let chunk = fh.availableData
                if chunk.isEmpty {
                    break
                }
                buffer.append(chunk)
                if let nlIdx = buffer.firstIndex(of: 0x0A) {
                    let lineData = buffer.subdata(in: 0..<nlIdx)
                    if let obj = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any],
                       let boundPort = obj["port"] as? Int, boundPort > 0 && boundPort <= 65535 {
                        return UInt16(boundPort)
                    }
                    break
                }
            }
            return fallbackPort
        }.value
    }

    private func startHealthPolling() {
        healthPollTask?.cancel()
        healthPollTask = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled && !self.isShuttingDown {
                await self.refreshHealth()
                let intervalNs: UInt64 = self.state.isReady ? 10_000_000_000 : 500_000_000
                try? await Task.sleep(nanoseconds: intervalNs)
            }
        }
    }

    func refreshHealth() async {
        do {
            let health = try await fetchHealth()
            if health.loaded {
                state = .ready(memoryMB: health.memoryMB)
            } else if health.loading == true {
                state = .loadingModel
            } else if let err = health.lastError, !err.isEmpty {
                state = .error(err)
            } else {
                state = .unloaded
            }
        } catch {
            // Daemon may still be starting its socket
        }
    }

    // MARK: - HTTP API

    var baseURL: URL {
        URL(string: "http://127.0.0.1:\(port)")!
    }

    func makeRequest(path: String, method: String = "GET", jsonBody: [String: Any]? = nil, timeout: TimeInterval = 30) throws -> URLRequest {
        var request = URLRequest(url: baseURL.appendingPathComponent(path))
        request.httpMethod = method
        request.timeoutInterval = timeout
        request.setValue(token, forHTTPHeaderField: "X-QwenSpeak-Token")
        if let jsonBody {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: jsonBody)
        }
        return request
    }

    func makeSpeakRequest(text: String, voice: VoiceOption, requestID: String) throws -> URLRequest {
        try makeRequest(
            path: "speak",
            method: "POST",
            jsonBody: [
                "text": text,
                "voice": voice.rawValue,
                "request_id": requestID
            ],
            timeout: 600
        )
    }

    func fetchHealth() async throws -> DaemonHealthResponse {
        let req = try makeRequest(path: "health", method: "GET", timeout: 5)
        let (data, _) = try await URLSession.shared.data(for: req)
        return try JSONDecoder().decode(DaemonHealthResponse.self, from: data)
    }

    func preload() async {
        state = .loadingModel
        do {
            let req = try makeRequest(path: "preload", method: "POST", jsonBody: ["warmup": true], timeout: 180)
            let (data, _) = try await URLSession.shared.data(for: req)
            if let resp = try? JSONDecoder().decode(DaemonPreloadResponse.self, from: data), resp.loaded {
                state = .ready(memoryMB: resp.memoryMB)
            } else {
                await refreshHealth()
            }
        } catch {
            state = .error(error.localizedDescription)
        }
    }

    func unloadModel() async {
        do {
            let req = try makeRequest(path: "unload", method: "POST", jsonBody: [:], timeout: 15)
            _ = try await URLSession.shared.data(for: req)
            state = .unloaded
        } catch {
            await refreshHealth()
        }
    }

    func updateIdleUnloadPolicy(_ policy: IdleUnloadPolicy) async {
        do {
            let req = try makeRequest(
                path: "config",
                method: "POST",
                jsonBody: ["idle_unload_minutes": policy.rawValue],
                timeout: 10
            )
            _ = try await URLSession.shared.data(for: req)
        } catch {
            // Ignore transient failures if daemon is still starting
        }
    }

    func sendStop() {
        guard port > 0 else { return }
        guard let req = try? makeRequest(path: "stop", method: "POST", jsonBody: [:], timeout: 3) else {
            return
        }
        Task.detached(priority: .userInitiated) {
            _ = try? await URLSession.shared.data(for: req)
        }
    }

    func terminate() {
        isShuttingDown = true
        healthPollTask?.cancel()
        startupTask?.cancel()

        try? FileManager.default.removeItem(at: daemonInfoFile)

        guard let proc = process, proc.isRunning else {
            process = nil
            return
        }

        proc.terminate()
        let deadline = Date().addingTimeInterval(1.5)
        while proc.isRunning && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.05)
        }
        if proc.isRunning {
            kill(proc.processIdentifier, SIGKILL)
        }
        process = nil
    }

    // MARK: - Helpers

    private func writeRuntimeInfo(pid: Int32, port: UInt16, token: String) {
        let info: [String: Any] = [
            "host": "127.0.0.1",
            "port": Int(port),
            "pid": Int(pid),
            "token": token,
            "started_at": ISO8601DateFormatter().string(from: Date())
        ]
        if let data = try? JSONSerialization.data(withJSONObject: info, options: [.prettyPrinted]) {
            FileManager.default.createFile(
                atPath: daemonInfoFile.path,
                contents: data,
                attributes: [.posixPermissions: 0o600]
            )
        }
    }

    private static func generateRandomToken(byteCount: Int) -> String {
        var bytes = [UInt8](repeating: 0, count: byteCount)
        _ = SecRandomCopyBytes(kSecRandomDefault, byteCount, &bytes)
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    private static func pickAvailableLoopbackPort(preferred: UInt16) -> UInt16 {
        if canBindLoopback(port: preferred) {
            return preferred
        }
        return 0 // Ask OS for an ephemeral free port
    }

    private static func canBindLoopback(port: UInt16) -> Bool {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }

        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))

        let res = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                bind(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        return res == 0
    }
}
