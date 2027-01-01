import Foundation
import CryptoKit

public enum GeminiError: LocalizedError {
    case missingApiKey
    case invalidApiKey
    case billingRequired(String)
    case rateLimitExceeded
    case serverError(String)
    case invalidAudioData
    
    public var errorDescription: String? {
        switch self {
        case .missingApiKey:
            return "Не указан API-ключ Google AI Studio. Вставьте ключ в настройках."
        case .invalidApiKey:
            return "Неверный API-ключ Google AI Studio (403 Permission Denied)."
        case .billingRequired:
            return "Бесплатный тариф недоступен для проекта этого ключа (403). Включите биллинг в Google AI Studio (Billing) или используйте другой проект."
        case .rateLimitExceeded:
            return "Превышен лимит запросов (429 Rate Limit Exceeded)."
        case .serverError(let msg):
            return "Ошибка Gemini API: \(msg)"
        case .invalidAudioData:
            return "Ответ Gemini не содержит аудиоданных."
        }
    }
}

internal final class ChunkEmitTracker: @unchecked Sendable {
    private let lock = NSLock()
    private var emitted = false
    
    func markEmitted() {
        lock.lock()
        emitted = true
        lock.unlock()
    }
    
    var hasEmitted: Bool {
        lock.lock()
        defer { lock.unlock() }
        return emitted
    }
}

public actor GeminiBridge {
    public static let shared = GeminiBridge()
    
    /// Ordered fallback chain across Google's active free-tier-compatible TTS/Live audio models.
    /// All share the same 30 prebuilt studio voices (Kore, Aoede, Leda, Puck, Charon, Fenrir, Orus, Algenib, etc.).
    public static let defaultTTSFallbackChain: [String] = [
        "gemini-3.8-flash-lite-tts",
        "gemini-3.8-flash-tts",
        "gemini-live-1",
        "gemini-3.8-live",
        "gemini-3.8-live-extended-thinking",
        "gemini-3.1-flash-tts-preview",
        "gemini-2.5-flash-preview-tts",
        "gemini-2.5-pro-preview-tts"
    ]
    
    /// Returns true if the given model ID uses the Gemini Live bidirectional WebSocket API.
    public static func isLiveModel(_ model: String) -> Bool {
        model.contains("-live")
    }
    
    private let cacheDir: URL
    private let session = URLSession(configuration: .default)
    private var modelCooldownUntil: [String: Date] = [:]
    
    private init() {
        let temp = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("subvoice_gemini_cache", isDirectory: true)
        try? FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        self.cacheDir = temp
    }
    
    private func candidateModels(startingWith preferred: String) -> [String] {
        let now = Date()
        var ordered: [String] = [preferred]
        for model in Self.defaultTTSFallbackChain where model != preferred {
            ordered.append(model)
        }
        return ordered.filter { model in
            guard let until = modelCooldownUntil[model] else { return true }
            return now >= until
        }
    }
    
    private func markCooldown(for model: String, seconds: TimeInterval) {
        modelCooldownUntil[model] = Date().addingTimeInterval(seconds)
        print("⏳ [GeminiBridge] Model '\(model)' cooled down for \(Int(seconds))s")
    }
    
    private func clearCooldown(for model: String) {
        modelCooldownUntil.removeValue(forKey: model)
    }
    
    /// Returns MD5 hex cache key for audio
    private func cacheKey(for text: String, voice: String, model: String) -> String {
        let raw = "\(model)_\(voice)_\(text.trimmingCharacters(in: .whitespacesAndNewlines))"
        let digest = Insecure.MD5.hash(data: Data(raw.utf8))
        return digest.map { String(format: "%02hhx", $0) }.joined()
    }
    
    /// Prepares WAV header if raw PCM is returned
    private func ensureWavFormat(data: Data, sampleRate: Int = 24000, channels: Int = 1, bitDepth: Int = 16) -> Data {
        if data.count >= 4,
           let magic = String(data: data.prefix(4), encoding: .ascii),
           magic == "RIFF" {
            return data
        }
        
        var header = Data()
        let byteRate = sampleRate * channels * (bitDepth / 8)
        let blockAlign = channels * (bitDepth / 8)
        let dataSize = UInt32(data.count)
        let chunkSize = UInt32(36 + data.count)
        
        header.append("RIFF".data(using: .ascii)!)
        withUnsafeBytes(of: chunkSize.littleEndian) { header.append(contentsOf: $0) }
        header.append("WAVE".data(using: .ascii)!)
        header.append("fmt ".data(using: .ascii)!)
        withUnsafeBytes(of: UInt32(16).littleEndian) { header.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt16(1).littleEndian) { header.append(contentsOf: $0) } // PCM = 1
        withUnsafeBytes(of: UInt16(channels).littleEndian) { header.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt32(sampleRate).littleEndian) { header.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt32(byteRate).littleEndian) { header.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt16(blockAlign).littleEndian) { header.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt16(bitDepth).littleEndian) { header.append(contentsOf: $0) }
        header.append("data".data(using: .ascii)!)
        withUnsafeBytes(of: dataSize.littleEndian) { header.append(contentsOf: $0) }
        
        var fullWav = header
        fullWav.append(data)
        return fullWav
    }
    
    /// Synthesizes speech using the selected Gemini model with automatic fallback across Google TTS/Live models
    /// and per-model cooldowns (circuit breaker) on 429/errors to avoid repeated timeouts.
    public func synthesize(
        text: String,
        voice: String,
        apiKey: String,
        model: String = "gemini-3.8-flash-lite-tts",
        bypassCache: Bool = false
    ) async throws -> URL {
        let trimmedText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedText.isEmpty else {
            throw GeminiError.serverError("Текст для озвучки пуст")
        }
        
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else {
            throw GeminiError.missingApiKey
        }
        
        let effectiveModel = (model == "gemini-2.0-flash" || model.isEmpty) ? "gemini-3.8-flash-lite-tts" : model
        let candidates = bypassCache ? [effectiveModel] : Array(candidateModels(startingWith: effectiveModel).prefix(2))
        
        if candidates.isEmpty {
            throw GeminiError.rateLimitExceeded
        }
        
        var lastError: Error = GeminiError.rateLimitExceeded
        
        for candidate in candidates {
            let fileKey = cacheKey(for: trimmedText, voice: voice, model: candidate)
            let cachedFileURL = cacheDir.appendingPathComponent("\(fileKey).wav")
            
            if !bypassCache, FileManager.default.fileExists(atPath: cachedFileURL.path) {
                return cachedFileURL
            }
            
            do {
                if Self.isLiveModel(candidate) {
                    let pcm = try await GeminiLivePool.shared.speakDirectToData(
                        text: trimmedText,
                        voice: voice,
                        apiKey: trimmedKey,
                        model: candidate
                    )
                    let wavData = ensureWavFormat(data: pcm)
                    try wavData.write(to: cachedFileURL)
                    clearCooldown(for: candidate)
                    return cachedFileURL
                }
                
                let audioData = try await synthesizeSingleModel(
                    text: trimmedText,
                    voice: voice,
                    apiKey: trimmedKey,
                    model: candidate
                )
                let wavData = ensureWavFormat(data: audioData)
                try wavData.write(to: cachedFileURL)
                clearCooldown(for: candidate)
                return cachedFileURL
            } catch let err as GeminiError {
                lastError = err
                switch err {
                case .invalidApiKey, .missingApiKey:
                    throw err
                case .billingRequired:
                    markCooldown(for: candidate, seconds: 600)
                case .rateLimitExceeded:
                    markCooldown(for: candidate, seconds: 90)
                case .serverError, .invalidAudioData:
                    markCooldown(for: candidate, seconds: 20)
                }
            } catch {
                lastError = error
                markCooldown(for: candidate, seconds: 20)
            }
        }
        
        throw lastError
    }
    
    /// Streams synthesized PCM chunks in real time with automatic fallback across Google TTS/Live models
    /// and per-model cooldowns (circuit breaker) on 429/errors.
    public func synthesizeStream(
        text: String,
        voice: String,
        apiKey: String,
        model: String = "gemini-3.8-live",
        onChunk: @Sendable (Data) -> Void
    ) async throws -> URL? {
        let trimmedText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedText.isEmpty else {
            throw GeminiError.serverError("Текст для озвучки пуст")
        }
        
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else {
            throw GeminiError.missingApiKey
        }
        
        let effectiveModel = (model == "gemini-2.0-flash" || model.isEmpty) ? "gemini-3.8-flash-lite-tts" : model
        // Limit to at most 2 Google models per subtitle line so latency stays snappy (~4-6s max)
        // instead of stalling through 8 models sequentially; cooled-down models are skipped automatically.
        let candidates = Array(candidateModels(startingWith: effectiveModel).prefix(2))
        
        if candidates.isEmpty {
            throw GeminiError.rateLimitExceeded
        }
        
        var lastError: Error = GeminiError.rateLimitExceeded
        
        let emitTracker = ChunkEmitTracker()
        let trackedOnChunk: @Sendable (Data) -> Void = { data in
            emitTracker.markEmitted()
            onChunk(data)
        }
        
        for candidate in candidates {
            let fileKey = cacheKey(for: trimmedText, voice: voice, model: candidate)
            let cachedFileURL = cacheDir.appendingPathComponent("\(fileKey).wav")
            
            if FileManager.default.fileExists(atPath: cachedFileURL.path) {
                return cachedFileURL
            }
            
            do {
                // Ultra-low latency (~450ms) persistent WebSocket path for Live API models
                if Self.isLiveModel(candidate) {
                    let result = try await GeminiLivePool.shared.synthesizeStream(
                        text: trimmedText,
                        voice: voice,
                        apiKey: trimmedKey,
                        model: candidate,
                        onChunk: trackedOnChunk
                    )
                    clearCooldown(for: candidate)
                    return result
                }
                
                let accumulatedPCM: Data
                if candidate.hasPrefix("gemini-3.8") {
                    do {
                        accumulatedPCM = try await streamInteractionsAudio(
                            text: trimmedText,
                            voice: voice,
                            apiKey: trimmedKey,
                            model: candidate,
                            onChunk: trackedOnChunk
                        )
                    } catch let err as GeminiError {
                        if emitTracker.hasEmitted { throw err }
                        switch err {
                        case .invalidApiKey, .billingRequired, .rateLimitExceeded, .missingApiKey:
                            throw err
                        default:
                            accumulatedPCM = try await streamGenerateContentAudio(
                                text: trimmedText,
                                voice: voice,
                                apiKey: trimmedKey,
                                model: candidate,
                                onChunk: trackedOnChunk
                            )
                        }
                    } catch {
                        if emitTracker.hasEmitted { throw error }
                        accumulatedPCM = try await streamGenerateContentAudio(
                            text: trimmedText,
                            voice: voice,
                            apiKey: trimmedKey,
                            model: candidate,
                            onChunk: trackedOnChunk
                        )
                    }
                } else {
                    accumulatedPCM = try await streamGenerateContentAudio(
                        text: trimmedText,
                        voice: voice,
                        apiKey: trimmedKey,
                        model: candidate,
                        onChunk: trackedOnChunk
                    )
                }
                
                if !accumulatedPCM.isEmpty {
                    let wavData = ensureWavFormat(data: accumulatedPCM)
                    try? wavData.write(to: cachedFileURL)
                }
                clearCooldown(for: candidate)
                return nil
            } catch let err as GeminiError {
                lastError = err
                switch err {
                case .invalidApiKey, .missingApiKey:
                    throw err
                case .billingRequired:
                    markCooldown(for: candidate, seconds: 600)
                case .rateLimitExceeded:
                    markCooldown(for: candidate, seconds: 90)
                case .serverError, .invalidAudioData:
                    markCooldown(for: candidate, seconds: 20)
                }
                // Never splice a second model's audio on top of already-emitted chunks
                if emitTracker.hasEmitted {
                    throw err
                }
            } catch {
                lastError = error
                markCooldown(for: candidate, seconds: 20)
                if emitTracker.hasEmitted {
                    throw error
                }
            }
        }
        
        throw lastError
    }
    
    /// Test connection helper — always hits live Google API (bypasses disk cache)
    public func testConnection(apiKey: String, voice: String = "Puck", model: String = "gemini-3.8-flash-lite-tts") async throws -> URL {
        let testPhrase = "Проверка связи. Голос Gemini успешно подключен и готов к озвучке игры."
        return try await synthesize(
            text: testPhrase,
            voice: voice,
            apiKey: apiKey,
            model: model,
            bypassCache: true
        )
    }
    
    // MARK: - Private API Implementations
    
    private func parseAPIError(statusCode: Int, data: Data) -> GeminiError {
        let rawMessage: String? = {
            if let errorObj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let err = errorObj["error"] as? [String: Any],
               let msg = err["message"] as? String {
                return msg
            }
            return nil
        }()
        
        if statusCode == 403 || statusCode == 401 {
            if let msg = rawMessage {
                let lower = msg.lowercased()
                if lower.contains("free tier is not available") || lower.contains("billing") {
                    return .billingRequired(msg)
                }
                return .serverError("Доступ запрещён (\(statusCode)): \(msg)")
            }
            return .invalidApiKey
        } else if statusCode == 429 {
            return .rateLimitExceeded
        } else if let msg = rawMessage {
            return .serverError("Код \(statusCode): \(msg)")
        }
        return .serverError("Код \(statusCode)")
    }
    
    private func synthesizeSingleModel(text: String, voice: String, apiKey: String, model: String) async throws -> Data {
        if model.hasPrefix("gemini-3.8") {
            // Gemini 3.8 TTS supports Interactions API natively with speech_metadata and WAV output
            do {
                return try await requestInteractionsAudio(text: text, voice: voice, apiKey: apiKey, model: model)
            } catch let err as GeminiError {
                switch err {
                case .invalidApiKey, .billingRequired, .rateLimitExceeded:
                    throw err
                default:
                    print("⚠️ [GeminiBridge] Interactions API fallback to generateContent for \(model): \(err.localizedDescription)")
                    return try await requestGenerateContentAudio(text: text, voice: voice, apiKey: apiKey, model: model)
                }
            } catch {
                print("⚠️ [GeminiBridge] Interactions API fallback to generateContent for \(model): \(error.localizedDescription)")
                return try await requestGenerateContentAudio(text: text, voice: voice, apiKey: apiKey, model: model)
            }
        } else {
            return try await requestGenerateContentAudio(text: text, voice: voice, apiKey: apiKey, model: model)
        }
    }
    
    private func streamGenerateContentAudio(
        text: String,
        voice: String,
        apiKey: String,
        model: String,
        onChunk: @Sendable (Data) -> Void
    ) async throws -> Data {
        guard let url = URL(string: "https://generativelanguage.googleapis.com/v1beta/models/\(model):streamGenerateContent?alt=sse&key=\(apiKey)") else {
            throw GeminiError.serverError("Некорректный URL запроса")
        }
        
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.assumesHTTP3Capable = false
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 4.5
        
        let promptText = model.contains("tts")
            ? text
            : "Read the following subtitle line in Russian naturally with expressive video game dialogue acting. Speak ONLY the exact text verbatim, no preamble:\n\(text)"
        
        let payload: [String: Any] = [
            "contents": [["parts": [["text": promptText]]]],
            "generationConfig": [
                "responseModalities": ["AUDIO"],
                "speechConfig": [
                    "voiceConfig": [
                        "prebuiltVoiceConfig": ["voiceName": voice]
                    ]
                ]
            ]
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)
        
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw GeminiError.serverError("Не получен ответ сервера")
        }
        
        if http.statusCode != 200 {
            var errData = Data()
            for try await b in bytes {
                errData.append(b)
                if errData.count > 4096 { break }
            }
            throw parseAPIError(statusCode: http.statusCode, data: errData)
        }
        
        var fullPCM = Data()
        for try await rawLine in bytes.lines {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard line.hasPrefix("data:") else { continue }
            let jsonStr = String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces)
            if jsonStr.isEmpty || jsonStr == "[DONE]" { continue }
            
            guard let jsonData = jsonStr.data(using: .utf8),
                  let json = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any],
                  let candidates = json["candidates"] as? [[String: Any]],
                  let first = candidates.first,
                  let content = first["content"] as? [String: Any],
                  let parts = content["parts"] as? [[String: Any]] else {
                continue
            }
            
            for part in parts {
                if let inlineData = part["inlineData"] as? [String: Any],
                   let b64 = inlineData["data"] as? String,
                   let chunk = Data(base64Encoded: b64),
                   !chunk.isEmpty {
                    fullPCM.append(chunk)
                    onChunk(chunk)
                }
            }
        }
        
        if fullPCM.isEmpty {
            throw GeminiError.invalidAudioData
        }
        return fullPCM
    }
    
    private func streamInteractionsAudio(
        text: String,
        voice: String,
        apiKey: String,
        model: String,
        onChunk: @Sendable (Data) -> Void
    ) async throws -> Data {
        guard let url = URL(string: "https://generativelanguage.googleapis.com/v1beta/interactions") else {
            throw GeminiError.serverError("Некорректный URL interactions API")
        }
        
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.assumesHTTP3Capable = false
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        request.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        request.timeoutInterval = 4.5
        
        let payload: [String: Any] = [
            "model": model,
            "input": [
                [
                    "type": "user_input",
                    "content": [
                        [
                            "type": "text",
                            "text": text,
                            "annotations": [
                                [
                                    "type": "speech_metadata",
                                    "style": "cinematic and natural"
                                ]
                            ]
                        ]
                    ]
                ]
            ],
            "response_format": [
                "type": "audio",
                "mime_type": "audio/l16"
            ],
            "generation_config": [
                "speech_config": [
                    ["voice": voice.lowercased()]
                ]
            ],
            "stream": true
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)
        
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw GeminiError.serverError("Не получен ответ сервера")
        }
        
        if http.statusCode != 200 {
            var errData = Data()
            for try await b in bytes {
                errData.append(b)
                if errData.count > 4096 { break }
            }
            throw parseAPIError(statusCode: http.statusCode, data: errData)
        }
        
        var fullPCM = Data()
        for try await rawLine in bytes.lines {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard line.hasPrefix("data:") else { continue }
            let jsonStr = String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces)
            if jsonStr.isEmpty || jsonStr == "[DONE]" { continue }
            
            guard let jsonData = jsonStr.data(using: .utf8),
                  let ev = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any] else {
                continue
            }
            
            let evType = ev["event_type"] as? String ?? ""
            if evType == "step.delta",
               let delta = ev["delta"] as? [String: Any],
               delta["type"] as? String == "audio",
               let b64 = delta["data"] as? String,
               let chunk = Data(base64Encoded: b64),
               !chunk.isEmpty {
                fullPCM.append(chunk)
                onChunk(chunk)
            }
        }
        
        if fullPCM.isEmpty {
            throw GeminiError.invalidAudioData
        }
        return fullPCM
    }
    
    private func requestGenerateContentAudio(text: String, voice: String, apiKey: String, model: String) async throws -> Data {
        let effectiveModel = (model == "gemini-2.0-flash" || model.isEmpty) ? "gemini-3.8-flash-lite-tts" : model
        guard let url = URL(string: "https://generativelanguage.googleapis.com/v1beta/models/\(effectiveModel):generateContent?key=\(apiKey)") else {
            throw GeminiError.serverError("Некорректный URL запроса")
        }
        
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.assumesHTTP3Capable = false
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 4.5
        
        let promptText = effectiveModel.contains("tts")
            ? text
            : "Read the following subtitle line in Russian naturally with expressive video game dialogue acting. Speak ONLY the exact text verbatim, no preamble:\n\(text)"
        
        let payload: [String: Any] = [
            "contents": [
                [
                    "parts": [
                        [
                            "text": promptText
                        ]
                    ]
                ]
            ],
            "generationConfig": [
                "responseModalities": ["AUDIO"],
                "speechConfig": [
                    "voiceConfig": [
                        "prebuiltVoiceConfig": [
                            "voiceName": voice
                        ]
                    ]
                ]
            ]
        ]
        
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)
        
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw GeminiError.serverError("Не получен ответ сервера")
        }
        
        if http.statusCode != 200 {
            throw parseAPIError(statusCode: http.statusCode, data: data)
        }
        
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let candidates = json["candidates"] as? [[String: Any]],
              let firstCandidate = candidates.first,
              let content = firstCandidate["content"] as? [String: Any],
              let parts = content["parts"] as? [[String: Any]] else {
            throw GeminiError.invalidAudioData
        }
        
        for part in parts {
            if let inlineData = part["inlineData"] as? [String: Any],
               let base64String = inlineData["data"] as? String,
               let audioBytes = Data(base64Encoded: base64String) {
                return audioBytes
            }
        }
        
        throw GeminiError.invalidAudioData
    }
    
    private func requestInteractionsAudio(text: String, voice: String, apiKey: String, model: String) async throws -> Data {
        guard let url = URL(string: "https://generativelanguage.googleapis.com/v1beta/interactions") else {
            throw GeminiError.serverError("Некорректный URL interactions API")
        }
        
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        request.timeoutInterval = 4.5
        
        let interactionModel = model.contains("tts") ? model : "gemini-3.8-flash-tts"
        
        let payload: [String: Any] = [
            "model": interactionModel,
            "input": [
                [
                    "type": "user_input",
                    "content": [
                        [
                            "type": "text",
                            "text": text,
                            "annotations": [
                                [
                                    "type": "speech_metadata",
                                    "style": "cinematic and natural"
                                ]
                            ]
                        ]
                    ]
                ]
            ],
            "response_format": [
                "type": "audio"
            ],
            "generation_config": [
                "speech_config": [
                    [
                        "voice": voice.lowercased()
                    ]
                ]
            ]
        ]
        
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)
        
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw GeminiError.serverError("Не получен ответ сервера")
        }
        
        if http.statusCode != 200 {
            throw parseAPIError(statusCode: http.statusCode, data: data)
        }
        
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw GeminiError.invalidAudioData
        }
        
        // Check output_audio convenience or steps
        if let outputAudio = json["output_audio"] as? [String: Any],
           let b64 = outputAudio["data"] as? String,
           let bytes = Data(base64Encoded: b64) {
            return bytes
        }
        
        if let steps = json["steps"] as? [[String: Any]] {
            for step in steps {
                if let contents = step["content"] as? [[String: Any]] {
                    for c in contents {
                        if c["type"] as? String == "audio",
                           let b64 = c["data"] as? String,
                           let bytes = Data(base64Encoded: b64) {
                            return bytes
                        }
                    }
                }
            }
        }
        
        throw GeminiError.invalidAudioData
    }
}
