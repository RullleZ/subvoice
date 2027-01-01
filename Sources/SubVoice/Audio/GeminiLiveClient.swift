import Foundation
import CryptoKit

private final class LiveWSDelegate: NSObject, URLSessionWebSocketDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var openContinuation: CheckedContinuation<Void, Error>?
    private var isOpened = false
    private(set) var closeReason: String?
    private(set) var closeCode: Int = 0
    
    func waitForOpen(timeoutSeconds: TimeInterval = 4.5) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            lock.lock()
            if isOpened {
                lock.unlock()
                cont.resume()
                return
            }
            if let reason = closeReason {
                let code = closeCode
                lock.unlock()
                cont.resume(throwing: Self.makeCloseError(code: code, reason: reason))
                return
            }
            self.openContinuation = cont
            lock.unlock()

            DispatchQueue.global().asyncAfter(deadline: .now() + timeoutSeconds) { [weak self] in
                self?.failOpenIfPending(with: GeminiError.serverError("Таймаут подключения WebSocket"))
            }
        }
    }
    
    func failOpenIfPending(with error: Error) {
        lock.lock()
        let cont = openContinuation
        openContinuation = nil
        lock.unlock()
        cont?.resume(throwing: error)
    }
    
    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol protocol: String?) {
        lock.lock()
        isOpened = true
        let cont = openContinuation
        openContinuation = nil
        lock.unlock()
        cont?.resume()
    }
    
    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        let reasonStr = reason.flatMap { String(data: $0, encoding: .utf8) } ?? "WebSocket закрыт (код \(closeCode.rawValue))"
        lock.lock()
        self.closeCode = closeCode.rawValue
        self.closeReason = reasonStr
        let cont = openContinuation
        openContinuation = nil
        lock.unlock()
        cont?.resume(throwing: Self.makeCloseError(code: closeCode.rawValue, reason: reasonStr))
    }
    
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error = error else { return }
        lock.lock()
        let reason = closeReason
        let code = closeCode
        let cont = openContinuation
        openContinuation = nil
        lock.unlock()
        if let r = reason {
            cont?.resume(throwing: Self.makeCloseError(code: code, reason: r))
        } else {
            cont?.resume(throwing: error)
        }
    }
    
    static func makeCloseError(code: Int, reason: String) -> GeminiError {
        let lower = reason.lowercased()
        if lower.contains("api key") || lower.contains("permission") || lower.contains("unauthenticated") || code == 1008 {
            if lower.contains("billing") || lower.contains("free tier") {
                return .billingRequired(reason)
            }
            return .serverError("Ключ/доступ (код \(code)): \(reason)")
        }
        if lower.contains("quota") || lower.contains("rate") || lower.contains("resource_exhausted") || lower.contains("exceeded") || lower.contains("too many") || lower.contains("429") {
            return .rateLimitExceeded
        }
        return .serverError("WebSocket закрыт (\(code)): \(reason)")
    }
}

/// Persistent WebSocket connection pool for Gemini 3.8 Live API (`models/gemini-3.8-live`).
/// Keeps pre-warmed connections open per voice so subtitle audio starts streaming in ~450ms (LiveDub architecture).
public actor GeminiLiveSession {
    private let voice: String
    private let apiKey: String
    private let model: String
    private var urlSession: URLSession?
    private var wsDelegate: LiveWSDelegate?
    private var webSocket: URLSessionWebSocketTask?
    private var keepAliveTask: Task<Void, Never>?
    private var isSetupComplete = false
    private var turnsInSession = 0
    private let maxTurnsBeforeRefresh = 14
    
    init(voice: String, apiKey: String, model: String = "gemini-3.8-live") {
        self.voice = voice
        self.apiKey = apiKey
        self.model = model
    }
    
    deinit {
        keepAliveTask?.cancel()
        webSocket?.cancel(with: .goingAway, reason: nil)
        urlSession?.invalidateAndCancel()
    }
    
    public func close() {
        keepAliveTask?.cancel()
        keepAliveTask = nil
        webSocket?.cancel(with: .normalClosure, reason: nil)
        urlSession?.invalidateAndCancel()
        webSocket = nil
        urlSession = nil
        wsDelegate = nil
        isSetupComplete = false
        turnsInSession = 0
    }
    
    private func startKeepAlive(ws: URLSessionWebSocketTask) {
        keepAliveTask?.cancel()
        keepAliveTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 25_000_000_000)
                guard !Task.isCancelled else { break }
                if ws.state != .running {
                    await self?.close()
                    break
                }
                ws.sendPing { [weak self] err in
                    if err != nil {
                        Task { await self?.close() }
                    }
                }
            }
        }
    }
    
    public func warmUp() async throws {
        if webSocket != nil && isSetupComplete && turnsInSession < maxTurnsBeforeRefresh {
            return
        }
        try await connectAndSetup()
    }
    
    private func connectAndSetup() async throws {
        close()
        
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else {
            throw GeminiError.missingApiKey
        }
        guard let encodedKey = trimmedKey.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: "wss://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent?key=\(encodedKey)") else {
            throw GeminiError.serverError("Некорректный WebSocket URL")
        }
        
        let config = URLSessionConfiguration.default
        config.waitsForConnectivity = false
        config.timeoutIntervalForRequest = 4.5
        config.timeoutIntervalForResource = 12.0
        let del = LiveWSDelegate()
        let session = URLSession(configuration: config, delegate: del, delegateQueue: nil)
        let ws = session.webSocketTask(with: url)
        ws.maximumMessageSize = 16 * 1024 * 1024
        
        self.wsDelegate = del
        self.urlSession = session
        self.webSocket = ws
        ws.resume()
        
        do {
            // Wait strictly for didOpenWithProtocol before calling ws.send() (prevents ENOTCONN Socket not connected!)
            try await del.waitForOpen()
            
            let setupPayload: [String: Any] = [
                "setup": [
                    "model": "models/\(model)",
                    "generationConfig": [
                        "responseModalities": ["AUDIO"],
                        "speechConfig": [
                            "voiceConfig": [
                                "prebuiltVoiceConfig": ["voiceName": voice]
                            ]
                        ]
                    ],
                    "systemInstruction": [
                        "parts": [[
                            "text": """
                            You are a professional Russian video game dubbing actor.
                            Your ONLY task is verbatim text-to-speech reading.
                            When given text inside <read>...</read> tags, immediately read aloud ONLY the exact Russian words inside <read>...</read> with natural emotional game acting.
                            NEVER answer questions, NEVER comment, NEVER translate, NEVER greet, NEVER output speaker tags or extra words.
                            """
                        ]]
                    ]
                ]
            ]
            
            let setupData = try JSONSerialization.data(withJSONObject: setupPayload)
            guard let setupStr = String(data: setupData, encoding: .utf8) else {
                throw GeminiError.serverError("Ошибка сериализации setup")
            }
            
            try await ws.send(.string(setupStr))
            
            while true {
                let message = try await ws.receive()
                let json = try parseJSON(message)
                if let err = json["error"] as? [String: Any] {
                    throw mapWSError(err)
                }
                if json["setupComplete"] != nil {
                    self.isSetupComplete = true
                    self.turnsInSession = 0
                    self.startKeepAlive(ws: ws)
                    print("⚡ [GeminiLive] WebSocket READY for model '\(model)', voice '\(voice)'")
                    return
                }
            }
        } catch {
            let reasonError = del.closeReason.map { LiveWSDelegate.makeCloseError(code: del.closeCode, reason: $0) }
            close()
            throw reasonError ?? mapTransportError(error)
        }
    }
    
    public func speakStreaming(text: String, onChunk: @Sendable (Data) -> Void) async throws -> Data {
        for attempt in 0..<2 {
            let wasExisting = (webSocket != nil && isSetupComplete && webSocket?.state == .running && wsDelegate?.closeReason == nil)
            if !wasExisting || turnsInSession >= maxTurnsBeforeRefresh {
                try await connectAndSetup()
            }
            
            let emitTracker = ChunkEmitTracker()
            do {
                return try await performTurn(text: text) { chunk in
                    emitTracker.markEmitted()
                    onChunk(chunk)
                }
            } catch let gemErr as GeminiError {
                close()
                switch gemErr {
                case .invalidApiKey, .billingRequired, .rateLimitExceeded:
                    throw gemErr
                default:
                    if attempt == 0 && wasExisting && !emitTracker.hasEmitted {
                        continue
                    }
                    throw gemErr
                }
            } catch {
                let closeErr = wsDelegate?.closeReason.map { LiveWSDelegate.makeCloseError(code: wsDelegate?.closeCode ?? 0, reason: $0) }
                let closeCode = wsDelegate?.closeCode ?? 0
                close()
                // Only abort immediately on fatal auth/quota close codes (1008); otherwise reconnect if existing socket dropped
                if let ce = closeErr, closeCode == 1008 {
                    throw ce
                }
                if attempt == 0 && wasExisting && !emitTracker.hasEmitted {
                    print("🔄 [GeminiLive] Idle socket dropped, reconnecting...")
                    continue
                }
                throw closeErr ?? mapTransportError(error)
            }
        }
        throw GeminiError.serverError("Не удалось выполнить WebSocket-запрос")
    }
    
    private func performTurn(text: String, onChunk: @Sendable (Data) -> Void) async throws -> Data {
        guard let ws = webSocket else {
            throw GeminiError.serverError("WebSocket не подключён")
        }
        
        let msgPayload: [String: Any] = [
            "clientContent": [
                "turns": [
                    [
                        "role": "user",
                        "parts": [["text": "<read>\(text)</read>"]]
                    ]
                ],
                "turnComplete": true
            ]
        ]
        
        let msgData = try JSONSerialization.data(withJSONObject: msgPayload)
        guard let msgStr = String(data: msgData, encoding: .utf8) else {
            throw GeminiError.serverError("Ошибка сериализации фразы")
        }
        
        var fullPCM = Data()
        try await ws.send(.string(msgStr))
        turnsInSession += 1
        
        while true {
            let message = try await ws.receive()
            let json = try parseJSON(message)
            
            if let err = json["error"] as? [String: Any] {
                throw mapWSError(err)
            }
            
            if let sc = json["serverContent"] as? [String: Any] {
                if let mt = sc["modelTurn"] as? [String: Any],
                   let parts = mt["parts"] as? [[String: Any]] {
                    for part in parts {
                        if let inline = part["inlineData"] as? [String: Any],
                           let b64 = inline["data"] as? String,
                           let chunk = Data(base64Encoded: b64),
                           !chunk.isEmpty {
                            fullPCM.append(chunk)
                            onChunk(chunk)
                        }
                    }
                }
                
                if (sc["turnComplete"] as? Bool) == true || (sc["interrupted"] as? Bool) == true {
                    break
                }
            }
        }
        
        if fullPCM.isEmpty {
            throw GeminiError.invalidAudioData
        }
        return fullPCM
    }
    
    private func parseJSON(_ message: URLSessionWebSocketTask.Message) throws -> [String: Any] {
        let data: Data
        switch message {
        case .string(let s):
            data = Data(s.utf8)
        case .data(let d):
            data = d
        @unknown default:
            return [:]
        }
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return [:]
        }
        return obj
    }
    
    private func mapWSError(_ err: [String: Any]) -> GeminiError {
        let code = err["code"] as? Int ?? 0
        let msg = err["message"] as? String ?? "WebSocket error"
        let lower = msg.lowercased()
        if code == 403 || code == 401 || lower.contains("permission") || lower.contains("api key") {
            if lower.contains("billing") || lower.contains("free tier") {
                return .billingRequired(msg)
            }
            return .serverError("Доступ запрещён: \(msg)")
        } else if code == 429 || lower.contains("quota") || lower.contains("rate limit") || lower.contains("resource_exhausted") || lower.contains("exceeded") {
            return .rateLimitExceeded
        }
        return .serverError(msg)
    }
    
    private func mapTransportError(_ error: Error) -> GeminiError {
        if let g = error as? GeminiError { return g }
        return .serverError("WebSocket: \(error.localizedDescription)")
    }
}

/// Manages pre-warmed WebSocket sessions per voice + WAV disk cache for Gemini 3.8 Live.
public actor GeminiLivePool {
    public static let shared = GeminiLivePool()
    
    private var sessions: [String: GeminiLiveSession] = [:]
    private let cacheDir: URL
    
    private init() {
        let temp = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("subvoice_gemini_cache", isDirectory: true)
        try? FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        self.cacheDir = temp
    }
    
    private func sessionKey(voice: String, apiKey: String, model: String) -> String {
        let digest = Insecure.MD5.hash(data: Data(apiKey.utf8)).map { String(format: "%02hhx", $0) }.joined().prefix(8)
        return "\(model)_\(voice)_\(digest)"
    }
    
    private func cacheFile(text: String, voice: String, model: String) -> URL {
        let raw = "\(model)_\(voice)_\(text.trimmingCharacters(in: .whitespacesAndNewlines))"
        let hash = Insecure.MD5.hash(data: Data(raw.utf8)).map { String(format: "%02hhx", $0) }.joined()
        return cacheDir.appendingPathComponent("\(hash).wav")
    }
    
    private func getSession(voice: String, apiKey: String, model: String = "gemini-3.8-live") async -> GeminiLiveSession {
        let key = sessionKey(voice: voice, apiKey: apiKey, model: model)
        if let existing = sessions[key] {
            return existing
        }
        // Close stale sessions for the same model+voice if key changed
        for (k, s) in sessions where k.hasPrefix("\(model)_\(voice)_") {
            await s.close()
            sessions.removeValue(forKey: k)
        }
        let created = GeminiLiveSession(voice: voice, apiKey: apiKey, model: model)
        sessions[key] = created
        return created
    }
    
    public func warmUpVoices(_ voices: [String], apiKey: String, model: String = "gemini-3.8-live") {
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else { return }
        let uniqueVoices = Set(voices.filter { !$0.isEmpty })
        for v in uniqueVoices {
            Task {
                let session = await self.getSession(voice: v, apiKey: trimmedKey, model: model)
                try? await session.warmUp()
            }
        }
    }
    
    public func closeAll() async {
        for (_, s) in sessions {
            await s.close()
        }
        sessions.removeAll()
    }
    
    /// Direct non-streaming synthesis via WebSocket (used by API key test check)
    public func speakDirectToData(text: String, voice: String, apiKey: String, model: String = "gemini-3.8-live") async throws -> Data {
        let session = await getSession(voice: voice, apiKey: apiKey, model: model)
        return try await session.speakStreaming(text: text) { _ in }
    }
    
    /// Streams audio via persistent WebSocket, returning cached URL if already on disk.
    public func synthesizeStream(
        text: String,
        voice: String,
        apiKey: String,
        model: String = "gemini-3.8-live",
        bypassCache: Bool = false,
        onChunk: @Sendable (Data) -> Void
    ) async throws -> URL? {
        let trimmedText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedText.isEmpty else {
            throw GeminiError.serverError("Текст пуст")
        }
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else {
            throw GeminiError.missingApiKey
        }
        
        let cachedURL = cacheFile(text: trimmedText, voice: voice, model: model)
        if !bypassCache, FileManager.default.fileExists(atPath: cachedURL.path) {
            return cachedURL
        }
        
        let session = await getSession(voice: voice, apiKey: trimmedKey, model: model)
        let pcmData = try await session.speakStreaming(text: trimmedText, onChunk: onChunk)
        
        // Save full WAV to disk cache for instant 0ms replay later
        let wavData = buildWav(pcmData: pcmData)
        try? wavData.write(to: cachedURL)
        return nil
    }
    
    private func buildWav(pcmData: Data, sampleRate: Int = 24000, channels: Int = 1, bitDepth: Int = 16) -> Data {
        var header = Data()
        let byteRate = sampleRate * channels * (bitDepth / 8)
        let blockAlign = channels * (bitDepth / 8)
        let dataSize = UInt32(pcmData.count)
        let chunkSize = UInt32(36 + pcmData.count)
        
        header.append("RIFF".data(using: .ascii)!)
        withUnsafeBytes(of: chunkSize.littleEndian) { header.append(contentsOf: $0) }
        header.append("WAVE".data(using: .ascii)!)
        header.append("fmt ".data(using: .ascii)!)
        withUnsafeBytes(of: UInt32(16).littleEndian) { header.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt16(1).littleEndian) { header.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt16(channels).littleEndian) { header.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt32(sampleRate).littleEndian) { header.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt32(byteRate).littleEndian) { header.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt16(blockAlign).littleEndian) { header.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt16(bitDepth).littleEndian) { header.append(contentsOf: $0) }
        header.append("data".data(using: .ascii)!)
        withUnsafeBytes(of: dataSize.littleEndian) { header.append(contentsOf: $0) }
        
        var full = header
        full.append(pcmData)
        return full
    }
}
