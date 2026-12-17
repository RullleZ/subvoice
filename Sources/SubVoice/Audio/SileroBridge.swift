import Foundation
#if canImport(AppKit)
import AppKit
#endif

public struct EngineTuningOptions: Sendable {
    public var qwen3Temperature: Double = 0.72
    public var qwen3TopP: Double = 0.88
    public var qwen3Instruct: String = "calm"
    public var edgeRatePercent: Int = 0
    public var edgePitchHz: Int = 0
    public var sileroTrailPadMs: Int = 35
    
    public init(
        qwen3Temperature: Double = 0.72,
        qwen3TopP: Double = 0.88,
        qwen3Instruct: String = "calm",
        edgeRatePercent: Int = 0,
        edgePitchHz: Int = 0,
        sileroTrailPadMs: Int = 35
    ) {
        self.qwen3Temperature = qwen3Temperature
        self.qwen3TopP = qwen3TopP
        self.qwen3Instruct = qwen3Instruct
        self.edgeRatePercent = edgeRatePercent
        self.edgePitchHz = edgePitchHz
        self.sileroTrailPadMs = sileroTrailPadMs
    }
}

public actor SileroBridge {
    public static let shared = SileroBridge()
    
#if os(macOS)
    private var serverProcess: Process?
#endif
    private var serverURL = URL(string: "http://127.0.0.1:18942")!
    private let session: URLSession
    private var isLaunching = false
    private var isServerConfirmedReady = false
    
    // Ultra-fast in-memory WAV cache in Swift (0.05ms repeat playback, zero disk I/O)
    private var ramCache: [String: Data] = [:]
    private var ramCacheOrder: [String] = []
    private let ramCacheLimit = 128
    
    private init() {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.urlCache = nil
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        cfg.httpMaximumConnectionsPerHost = 4
        cfg.timeoutIntervalForRequest = 6.0
        cfg.waitsForConnectivity = false
        // Explicitly bypass any system/VPN proxy for 127.0.0.1 loopback
        cfg.connectionProxyDictionary = [:]
        self.session = URLSession(configuration: cfg)
    }
    
    /// Updates the Silero server URL (e.g. a Mac/server LAN IP on iOS) and resets readiness cache.
    public func setServerURL(_ url: URL) {
        if serverURL != url {
            serverURL = url
            isServerConfirmedReady = false
        }
    }

    public func setServerURLString(_ rawValue: String) {
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let normalized = trimmed.contains("://") ? trimmed : "http://\(trimmed)"
        if let url = URL(string: normalized) {
            setServerURL(url)
        }
    }

    /// Checks if Silero background server is responding and reports its version (0 if unreachable, 1 if legacy, >=2 if turbo).
    private func checkHealthVersion() async -> Int {
        var req = URLRequest(url: serverURL.appendingPathComponent("health"))
        req.timeoutInterval = 0.8
        req.assumesHTTP3Capable = false
        do {
            let (data, response) = try await session.data(for: req)
            if let http = response as? HTTPURLResponse, http.statusCode == 200,
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               json["status"] as? String == "ready" {
                return (json["server_version"] as? Int) ?? 1
            }
        } catch {
            return 0
        }
        return 0
    }
    
    /// Checks if Silero background server is responding
    public func checkHealth() async -> Bool {
        return await checkHealthVersion() >= 1
    }
    
    /// Ensures Silero v2 turbo server is running, upgrading any stale legacy v1 daemon automatically.
    public func ensureServerRunning() async {
        if isServerConfirmedReady {
            return
        }
        
        let ver = await checkHealthVersion()
        if ver >= 4 {
            isServerConfirmedReady = true
            return
        }
        
#if !os(macOS)
        if ver >= 1 {
            isServerConfirmedReady = true
        }
        return
#else
        if isLaunching {
            return
        }
        isLaunching = true
        defer {
            isLaunching = false
        }
        
        // If an older daemon is hogging port 18942, terminate it so v4 server can bind
        if ver >= 1 && ver < 4 {
            print("♻️ [SileroBridge] Upgrading Silero v\(ver) daemon to v4 Streaming server...")
            terminateLegacyDaemon()
            try? await Task.sleep(nanoseconds: 200_000_000)
        }
        
        // Find python3 / venv across bundled, local, conda, Homebrew (Apple Silicon & Intel), and system paths
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let cwd = FileManager.default.currentDirectoryPath
        let appDir = Bundle.main.bundleURL.deletingLastPathComponent().path
        
        let possiblePythons: [String] = [
            Bundle.main.resourcePath.map { "\($0)/silero_env/bin/python3" },
            "\(cwd)/.silero_env/bin/python3",
            "\(appDir)/.silero_env/bin/python3",
            "/Users/m.shapkarin/Documents/Antigravity/Озвучка субтитров/.silero_env/bin/python3",
            "\(home)/.silero_env/bin/python3",
            "\(home)/.venv/bin/python3",
            "\(home)/miniconda3/bin/python3",
            "\(home)/anaconda3/bin/python3",
            "/opt/anaconda3/bin/python3",
            "/opt/homebrew/bin/python3",
            "/opt/homebrew/opt/python@3.12/bin/python3.12",
            "/usr/local/bin/python3",
            "/usr/bin/python3"
        ].compactMap { $0 }
        
        let executablePythons = possiblePythons.filter { FileManager.default.isExecutableFile(atPath: $0) }
        guard let pythonPath = executablePythons.first(where: { Self.supportsTorchAndSoundfile(pythonPath: $0) }) ?? executablePythons.first else {
            print("⚠️ [SileroBridge] Python3 / Silero venv not found on this Mac; Silero TTS disabled.")
            return
        }
        
        let possibleScripts: [String] = [
            Bundle.main.resourcePath.map { "\($0)/silero_server.py" },
            "\(cwd)/Sources/SubVoice/Resources/silero_server.py",
            "\(appDir)/Sources/SubVoice/Resources/silero_server.py",
            "/Users/m.shapkarin/Documents/Antigravity/Озвучка субтитров/Sources/SubVoice/Resources/silero_server.py"
        ].compactMap { $0 }
        
        guard let scriptPath = possibleScripts.first(where: { FileManager.default.fileExists(atPath: $0) }) else {
            print("⚠️ [SileroBridge] silero_server.py not found; Silero TTS disabled.")
            return
        }
        
        let possibleModelsDirs: [String] = [
            "\(home)/Library/Application Support/SubVoice/models",
            "/Library/Application Support/SubVoice/models",
            Bundle.main.resourcePath.map { "\($0)/models" },
            "\(cwd)/Sources/SubVoice/Resources/models",
            "/Users/m.shapkarin/Documents/Antigravity/Озвучка субтитров/Sources/SubVoice/Resources/models"
        ].compactMap { $0 }
        let modelsDir = possibleModelsDirs.first(where: { FileManager.default.fileExists(atPath: $0) })
        
        print("🚀 [SileroBridge] Launching Silero Turbo v2 daemon via \(pythonPath)...")
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: pythonPath)
        proc.arguments = [scriptPath]
        if let modelsDir {
            var env = ProcessInfo.processInfo.environment
            env["SUBVOICE_MODELS_DIR"] = modelsDir
            proc.environment = env
        }
        
        do {
            try proc.run()
            self.serverProcess = proc
            
            // Wait up to 9 seconds for health check (model load + warmup takes ~1.5-3s)
            for _ in 0..<45 {
                if !proc.isRunning {
                    print("❌ [SileroBridge] Silero process exited prematurely with code \(proc.terminationStatus)")
                    self.serverProcess = nil
                    return
                }
                try await Task.sleep(nanoseconds: 200_000_000)
                if await checkHealthVersion() >= 4 {
                    self.isServerConfirmedReady = true
                    print("⚡ [SileroBridge] Silero/Edge/Qwen3-8bit v4 server is READY!")
                    return
                }
            }
        } catch {
            print("❌ [SileroBridge] Failed to launch Silero process: \(error.localizedDescription)")
        }
#endif
    }
    
    /// Ultra-low-latency synthesis directly into RAM WAV bytes (no `/health` ping per call, no disk I/O).
    public func synthesizeWAVData(text: String, speaker: String, tuning: EngineTuningOptions = EngineTuningOptions()) async -> Data? {
        let key = "\(speaker)|\(tuning.sileroTrailPadMs)|\(text)"
        if let cached = ramCache[key] {
            return cached
        }
        
        if !isServerConfirmedReady {
            await ensureServerRunning()
        }
        
        for attempt in 0..<2 {
            var req = URLRequest(url: serverURL.appendingPathComponent("synthesize_wav"))
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue("keep-alive", forHTTPHeaderField: "Connection")
            req.timeoutInterval = 5.0
            req.assumesHTTP3Capable = false
            
            let payload: [String: Any] = [
                "text": text,
                "speaker": speaker,
                "trail_pad_ms": tuning.sileroTrailPadMs
            ]
            guard let body = try? JSONSerialization.data(withJSONObject: payload) else { return nil }
            req.httpBody = body
            
            do {
                let (data, response) = try await session.data(for: req)
                if let http = response as? HTTPURLResponse {
                    if http.statusCode == 200 && data.count > 44 {
                        cacheWAV(data, forKey: key)
                        return data
                    }
                    if http.statusCode == 404 {
                        // Legacy v1 server fallback: read WAV via /synthesize
                        if let url = await synthesize(text: text, speaker: speaker),
                           let fileData = try? Data(contentsOf: url) {
                            cacheWAV(fileData, forKey: key)
                            return fileData
                        }
                        return nil
                    }
                }
            } catch {
                print("⚠️ [SileroBridge] Fast synthesis attempt \(attempt + 1) error: \(error.localizedDescription)")
                isServerConfirmedReady = false
                if attempt == 0 {
                    await ensureServerRunning()
                }
            }
        }
        return nil
    }
    
    /// Streams raw 24kHz 16-bit mono PCM chunks in real time for Edge TTS (`edge:...`) and Qwen3-TTS MLX (`qwen3:...`).
    public func synthesizeStream(
        text: String,
        speaker: String,
        tuning: EngineTuningOptions = EngineTuningOptions(),
        onChunk: @Sendable (Data) -> Void
    ) async -> Bool {
        if !isServerConfirmedReady {
            await ensureServerRunning()
        }
        
        var req = URLRequest(url: serverURL.appendingPathComponent("synthesize_stream"))
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.timeoutInterval = 120.0
        req.assumesHTTP3Capable = false
        
        let payload: [String: Any] = [
            "text": text,
            "speaker": speaker,
            "qwen_temp": tuning.qwen3Temperature,
            "qwen_top_p": tuning.qwen3TopP,
            "qwen_instruct": tuning.qwen3Instruct,
            "edge_rate": tuning.edgeRatePercent,
            "edge_pitch": tuning.edgePitchHz
        ]
        guard let body = try? JSONSerialization.data(withJSONObject: payload) else { return false }
        req.httpBody = body
        
        do {
            let (bytes, response) = try await session.bytes(for: req)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                return false
            }
            
            var chunk = Data()
            chunk.reserveCapacity(4096)
            var receivedAny = false
            
            for try await b in bytes {
                chunk.append(b)
                if chunk.count >= 4096 {
                    // Keep 2-byte alignment for 16-bit PCM samples
                    let evenCount = chunk.count & ~1
                    if evenCount > 0 {
                        onChunk(chunk.prefix(evenCount))
                        chunk.removeFirst(evenCount)
                        receivedAny = true
                    }
                }
            }
            if chunk.count >= 2 {
                let evenCount = chunk.count & ~1
                onChunk(chunk.prefix(evenCount))
                receivedAny = true
            }
            return receivedAny
        } catch {
            print("⚠️ [SileroBridge] Stream synthesis error (\(speaker)): \(error.localizedDescription)")
            return false
        }
    }
    
    /// Legacy file-URL synthesis path (kept for compatibility).
    public func synthesize(text: String, speaker: String) async -> URL? {
        if !isServerConfirmedReady {
            await ensureServerRunning()
        }
        
        var req = URLRequest(url: serverURL.appendingPathComponent("synthesize"))
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.timeoutInterval = 6.0
        req.assumesHTTP3Capable = false
        
        let payload: [String: Any] = [
            "text": text,
            "speaker": speaker
        ]
        
        guard let body = try? JSONSerialization.data(withJSONObject: payload) else { return nil }
        req.httpBody = body
        
        do {
            let (data, response) = try await session.data(for: req)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                return nil
            }
            if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let filePath = json["file"] as? String {
                return URL(fileURLWithPath: filePath)
            }
        } catch {
            print("⚠️ [SileroBridge] Synthesis request error: \(error.localizedDescription)")
            isServerConfirmedReady = false
            return nil
        }
        return nil
    }
    
    public func terminate() {
#if os(macOS)
        serverProcess?.terminate()
        serverProcess = nil
#endif
        isServerConfirmedReady = false
    }
    
    private func cacheWAV(_ data: Data, forKey key: String) {
        ramCache[key] = data
        ramCacheOrder.append(key)
        if ramCacheOrder.count > ramCacheLimit {
            let oldest = ramCacheOrder.removeFirst()
            ramCache.removeValue(forKey: oldest)
        }
    }
    
#if os(macOS)
    private func terminateLegacyDaemon() {
        let killer = Process()
        killer.executableURL = URL(fileURLWithPath: "/usr/bin/pkill")
        killer.arguments = ["-f", "silero_server.py"]
        killer.standardOutput = FileHandle.nullDevice
        killer.standardError = FileHandle.nullDevice
        try? killer.run()
        killer.waitUntilExit()
    }
    
    private static func supportsTorchAndSoundfile(pythonPath: String) -> Bool {
        let probe = Process()
        probe.executableURL = URL(fileURLWithPath: pythonPath)
        probe.arguments = ["-c", "import torch, soundfile"]
        probe.standardOutput = FileHandle.nullDevice
        probe.standardError = FileHandle.nullDevice
        do {
            try probe.run()
            probe.waitUntilExit()
            return probe.terminationStatus == 0
        } catch {
            return false
        }
    }
#endif
}
