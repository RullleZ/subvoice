import Foundation

public struct MacBridgeStatus: Decodable, Sendable {
    public let status: String
    public let version: Int?
    public let hostname: String?
    public let ip: String?
    public let port: Int?
    public let lmsAvailable: Bool?
    public let lmsRunning: Bool?
    public let ollamaAvailable: Bool?
    public let ollamaRunning: Bool?
    public let ttsRunning: Bool?
    public let ok: Bool?
    public let message: String?

    enum CodingKeys: String, CodingKey {
        case status, version, hostname, ip, port, ok, message
        case lmsAvailable = "lms_available"
        case lmsRunning = "lms_running"
        case ollamaAvailable = "ollama_available"
        case ollamaRunning = "ollama_running"
        case ttsRunning = "tts_running"
    }
}

public enum MacBridgeClient {
    public static let defaultPort = 18945
    private static let launchAgentLabel = "com.antigravity.subvoice.bridge"

    private static let session: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.waitsForConnectivity = false
        cfg.timeoutIntervalForRequest = 6.0
        cfg.timeoutIntervalForResource = 25.0
        cfg.urlCache = nil
        cfg.connectionProxyDictionary = [:]
        return URLSession(configuration: cfg)
    }()

    /// Derives `http://<host>:18945` from an LLM Base URL (e.g. `http://192.168.1.10:1234/v1`).
    public static func deriveBridgeURL(from llmBaseURL: String) -> String {
        let trimmed = llmBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let comps = URLComponents(string: trimmed.contains("://") ? trimmed : "http://\(trimmed)"),
              let host = comps.host, !host.isEmpty else {
            return "http://127.0.0.1:\(defaultPort)"
        }
        return "http://\(host):\(defaultPort)"
    }

    private static func normalizedBase(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let withScheme = trimmed.contains("://") ? trimmed : "http://\(trimmed)"
        return withScheme.hasSuffix("/") ? String(withScheme.dropLast()) : withScheme
    }

    public static func checkHealth(
        bridgeURL: String,
        token: String = ""
    ) async -> (ok: Bool, status: MacBridgeStatus?, message: String) {
        let base = normalizedBase(bridgeURL)
        guard let url = URL(string: "\(base)/health") else {
            return (false, nil, "❌ Некорректный URL моста: \(bridgeURL)")
        }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.timeoutInterval = 3.0
        req.assumesHTTP3Capable = false
        let t = token.trimmingCharacters(in: .whitespacesAndNewlines)
        if !t.isEmpty {
            req.setValue(t, forHTTPHeaderField: "X-SubVoice-Token")
        }

        let started = Date()
        do {
            let (data, resp) = try await session.data(for: req)
            let ms = Int(Date().timeIntervalSince(started) * 1000)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            if code == 401 {
                return (false, nil, "❌ Неверный токен Mac Bridge (HTTP 401)")
            }
            guard code == 200,
                  let decoded = try? JSONDecoder().decode(MacBridgeStatus.self, from: data),
                  decoded.status == "ok" else {
                return (false, nil, "❌ Mac Bridge ответил HTTP \(code) (\(ms) мс)")
            }
            let lmsText = (decoded.lmsRunning == true) ? "LM Studio: вкл" : "LM Studio: выкл"
            let ollamaText = (decoded.ollamaRunning == true) ? "Ollama: вкл" : "Ollama: выкл"
            let ipText = decoded.ip.map { " (\($0):\(decoded.port ?? defaultPort))" } ?? ""
            return (true, decoded, "✅ Связка работает за \(ms) мс\(ipText) • \(lmsText) • \(ollamaText)")
        } catch {
            let ms = Int(Date().timeIntervalSince(started) * 1000)
            return (false, nil, "❌ Нет связи с Mac Bridge (\(ms) мс): \(error.localizedDescription)")
        }
    }

    public static func controlLLM(
        bridgeURL: String,
        action: String, // "start" or "stop"
        engine: String = "auto",
        model: String = "",
        token: String = ""
    ) async -> (ok: Bool, status: MacBridgeStatus?, message: String) {
        let base = normalizedBase(bridgeURL)
        let path = (action == "stop") ? "llm/stop" : "llm/start"
        guard let url = URL(string: "\(base)/\(path)") else {
            return (false, nil, "❌ Некорректный URL моста: \(bridgeURL)")
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = (action == "stop") ? 12.0 : 25.0
        req.assumesHTTP3Capable = false
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let t = token.trimmingCharacters(in: .whitespacesAndNewlines)
        if !t.isEmpty {
            req.setValue(t, forHTTPHeaderField: "X-SubVoice-Token")
        }
        let body: [String: Any] = ["engine": engine, "model": model]
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)

        do {
            let (data, resp) = try await session.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            if code == 401 {
                return (false, nil, "❌ Неверный токен Mac Bridge (HTTP 401)")
            }
            if let decoded = try? JSONDecoder().decode(MacBridgeStatus.self, from: data) {
                let ok = (code == 200) && (decoded.ok ?? true)
                let msg = decoded.message ?? (ok ? "Готово" : "Ошибка HTTP \(code)")
                return (ok, decoded, ok ? "✅ \(msg)" : "❌ \(msg)")
            }
            return (code == 200, nil, code == 200 ? "✅ Выполнено" : "❌ HTTP \(code)")
        } catch {
            return (false, nil, "❌ Ошибка команды: \(error.localizedDescription)")
        }
    }

#if os(macOS)
    /// Locates `mac_bridge_server.py` inside the app bundle or repository.
    public static func locateBridgeScript() -> String? {
        if let bundlePath = Bundle.main.path(forResource: "mac_bridge_server", ofType: "py") {
            return bundlePath
        }
        let candidates = [
            "/Applications/SubVoice.app/Contents/Resources/mac_bridge_server.py",
            FileManager.default.currentDirectoryPath + "/Sources/SubVoice/Resources/mac_bridge_server.py"
        ]
        return candidates.first { FileManager.default.fileExists(atPath: $0) }
    }

    private static var launchAgentURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/\(launchAgentLabel).plist")
    }

    private static var installedScriptURL: URL {
        let dir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/SubVoice", isDirectory: true)
        return dir.appendingPathComponent("mac_bridge_server.py")
    }

    /// Installs & starts the lightweight background LaunchAgent (works even when SubVoice.app is closed!).
    public static func installAndStartDaemon(token: String = "") -> (ok: Bool, message: String) {
        guard let srcScript = locateBridgeScript() else {
            return (false, "❌ Не найден mac_bridge_server.py")
        }
        let dstURL = installedScriptURL
        do {
            try FileManager.default.createDirectory(at: dstURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            if FileManager.default.fileExists(atPath: dstURL.path) {
                try FileManager.default.removeItem(at: dstURL)
            }
            try FileManager.default.copyItem(at: URL(fileURLWithPath: srcScript), to: dstURL)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dstURL.path)
        } catch {
            return (false, "❌ Не удалось скопировать скрипт: \(error.localizedDescription)")
        }

        let plistURL = launchAgentURL
        let escapedToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
        let envBlock = escapedToken.isEmpty ? "" : """
        <key>EnvironmentVariables</key>
        <dict>
            <key>SUBVOICE_BRIDGE_TOKEN</key>
            <string>\(escapedToken)</string>
        </dict>
"""
        let plist = """
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>\(launchAgentLabel)</string>
    <key>ProgramArguments</key>
    <array>
        <string>/usr/bin/python3</string>
        <string>\(dstURL.path)</string>
    </array>
    <key>RunAtLoad</key>
    <true/>
    <key>KeepAlive</key>
    <true/>
    \(envBlock)
    <key>StandardOutPath</key>
    <string>/tmp/subvoice_mac_bridge.log</string>
    <key>StandardErrorPath</key>
    <string>/tmp/subvoice_mac_bridge.err</string>
</dict>
</plist>
"""
        do {
            try FileManager.default.createDirectory(at: plistURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try plist.write(to: plistURL, atomically: true, encoding: .utf8)
        } catch {
            return (false, "❌ Не удалось создать LaunchAgent: \(error.localizedDescription)")
        }

        _ = runShell("/bin/launchctl", ["unload", plistURL.path])
        let ok = runShell("/bin/launchctl", ["load", "-w", plistURL.path])
        return ok
            ? (true, "✅ Фоновая служба Mac Bridge запущена (порт \(defaultPort))")
            : (false, "❌ Не удалось запустить через launchctl")
    }

    /// Stops and disables the background LaunchAgent.
    public static func stopDaemon() -> (ok: Bool, message: String) {
        let plistURL = launchAgentURL
        if FileManager.default.fileExists(atPath: plistURL.path) {
            _ = runShell("/bin/launchctl", ["unload", "-w", plistURL.path])
        }
        _ = runShell("/usr/bin/pkill", ["-f", "mac_bridge_server.py"])
        return (true, "🛑 Фоновая служба Mac Bridge остановлена")
    }

    @discardableResult
    private static func runShell(_ path: String, _ args: [String]) -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        p.standardOutput = Pipe()
        p.standardError = Pipe()
        do {
            try p.run()
            p.waitUntilExit()
            return p.terminationStatus == 0
        } catch {
            return false
        }
    }
#endif
}
