import Foundation
#if canImport(SherpaOnnx)
import SherpaOnnx
#endif

public enum KokoroVoice: String, CaseIterable, Identifiable, Sendable {
    case sveta = "kokoro:sveta"
    case masha = "kokoro:masha"
    case dima = "kokoro:dima"

    public var id: String { rawValue }

    public var speakerID: Int {
        switch self {
        case .sveta: return 0
        case .masha: return 1
        case .dima: return 2
        }
    }

    public var displayName: String {
        switch self {
        case .sveta: return "Света (Kokoro-RU Женский)"
        case .masha: return "Маша (Kokoro-RU Женский)"
        case .dima: return "Дима (Kokoro-RU Мужской)"
        }
    }

    public var gender: String {
        switch self {
        case .dima: return "Мужской"
        default: return "Женский"
        }
    }
}

public enum KokoroError: LocalizedError, Sendable {
    case runtimeNotLinked
    case modelNotDownloaded
    case invalidURL
    case downloadFailed(String)
    case synthesisFailed(String)

    public var errorDescription: String? {
        switch self {
        case .runtimeNotLinked:
            return "Рантайм sherpa-onnx не подключён в этой iOS-сборке. Используется системный голос iOS."
        case .modelNotDownloaded:
            return "Модель Kokoro-RU не скачана. Загрузите файлы model.onnx, tokens.txt и voices.bin в разделе Kokoro."
        case .invalidURL:
            return "Некорректный URL модели Kokoro-RU"
        case .downloadFailed(let msg):
            return "Ошибка загрузки Kokoro-RU: \(msg)"
        case .synthesisFailed(let msg):
            return "Ошибка синтеза Kokoro-RU: \(msg)"
        }
    }
}

public final class KokoroLocalEngine: @unchecked Sendable {
    public static let shared = KokoroLocalEngine()

    public let modelsDirectory: URL
    private let cacheDirectory: URL
    private let lock = NSLock()
    private var downloadTask: URLSessionDownloadTask?

#if canImport(SherpaOnnx)
    private var ttsWrapper: SherpaOnnxOfflineTtsWrapper?
    private var loadedModelPath: String?
#endif

    private init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        self.modelsDirectory = docs
            .appendingPathComponent("SubVoiceModels", isDirectory: true)
            .appendingPathComponent("kokoro", isDirectory: true)
        try? FileManager.default.createDirectory(at: modelsDirectory, withIntermediateDirectories: true)

        self.cacheDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("SubVoiceKokoroCache", isDirectory: true)
        try? FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
    }

    public static var isRuntimeAvailable: Bool {
#if canImport(SherpaOnnx)
        return true
#else
        return false
#endif
    }

    public var modelFileURL: URL { modelsDirectory.appendingPathComponent("model.onnx") }
    public var tokensFileURL: URL { modelsDirectory.appendingPathComponent("tokens.txt") }
    public var voicesFileURL: URL { modelsDirectory.appendingPathComponent("voices.bin") }
    public var espeakDataDirURL: URL { modelsDirectory.appendingPathComponent("espeak-ng-data", isDirectory: true) }

    public var isModelReady: Bool {
        let fm = FileManager.default
        return fm.fileExists(atPath: modelFileURL.path)
            && fm.fileExists(atPath: tokensFileURL.path)
            && fm.fileExists(atPath: voicesFileURL.path)
    }

    public var downloadedSizeMB: Double {
        let fm = FileManager.default
        var bytes: Int64 = 0
        for url in [modelFileURL, tokensFileURL, voicesFileURL] {
            if let attrs = try? fm.attributesOfItem(atPath: url.path),
               let size = attrs[.size] as? NSNumber {
                bytes += size.int64Value
            }
        }
        return Double(bytes) / (1024.0 * 1024.0)
    }

    public func deleteModelFiles() {
        lock.withLock {
#if canImport(SherpaOnnx)
            ttsWrapper = nil
            loadedModelPath = nil
#endif
        }
        try? FileManager.default.removeItem(at: modelsDirectory)
        try? FileManager.default.createDirectory(at: modelsDirectory, withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: cacheDirectory)
        try? FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
    }

    public func downloadFiles(
        modelURLString: String,
        tokensURLString: String,
        voicesURLString: String,
        onProgress: @escaping @Sendable (Double, String) -> Void
    ) async throws {
        let items: [(String, URL, String)] = [
            (modelURLString.trimmingCharacters(in: .whitespacesAndNewlines), modelFileURL, "model.onnx"),
            (tokensURLString.trimmingCharacters(in: .whitespacesAndNewlines), tokensFileURL, "tokens.txt"),
            (voicesURLString.trimmingCharacters(in: .whitespacesAndNewlines), voicesFileURL, "voices.bin")
        ]

        for (raw, _, _) in items {
            guard URL(string: raw) != nil, raw.hasPrefix("http") else {
                throw KokoroError.invalidURL
            }
        }

        let totalCount = Double(items.count)
        for (idx, item) in items.enumerated() {
            guard let remoteURL = URL(string: item.0) else {
                throw KokoroError.invalidURL
            }
            onProgress(Double(idx) / totalCount, "Скачиваю \(item.2)...")
            let (tmpURL, response) = try await URLSession.shared.download(from: remoteURL)
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                throw KokoroError.downloadFailed("\(item.2): HTTP \(http.statusCode)")
            }
            try? FileManager.default.removeItem(at: item.1)
            try FileManager.default.moveItem(at: tmpURL, to: item.1)
            onProgress(Double(idx + 1) / totalCount, "Сохранено: \(item.2)")
        }

        lock.withLock {
#if canImport(SherpaOnnx)
            ttsWrapper = nil
            loadedModelPath = nil
#endif
        }
    }

    public func synthesizeToWAVFile(
        text: String,
        voiceID: String,
        speed: Float = 1.0
    ) async throws -> URL {
        guard Self.isRuntimeAvailable else {
            throw KokoroError.runtimeNotLinked
        }
        guard isModelReady else {
            throw KokoroError.modelNotDownloaded
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw KokoroError.synthesisFailed("Пустой текст")
        }

#if canImport(SherpaOnnx)
        let speaker = KokoroVoice(rawValue: voiceID)?.speakerID ?? 0
        let outURL = cacheDirectory.appendingPathComponent("kokoro_\(UUID().uuidString).wav")
        let clampedSpeed = max(0.7, min(1.6, speed))

        return try await Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { throw KokoroError.synthesisFailed("Движок выгружен") }
            let wrapper = try self.ensureLoadedWrapper()
            let audio = wrapper.generate(text: trimmed, sid: speaker, speed: clampedSpeed)
            let samples = audio.samples
            guard !samples.isEmpty else {
                throw KokoroError.synthesisFailed("Пустой аудиовыход")
            }
            let ok = audio.save(filename: outURL.path)
            guard ok else {
                throw KokoroError.synthesisFailed("Не удалось сохранить WAV")
            }
            return outURL
        }.value
#else
        throw KokoroError.runtimeNotLinked
#endif
    }

#if canImport(SherpaOnnx)
    private func ensureLoadedWrapper() throws -> SherpaOnnxOfflineTtsWrapper {
        return try lock.withLock {
            if let existing = ttsWrapper, loadedModelPath == modelFileURL.path {
                return existing
            }
            let dataDir = FileManager.default.fileExists(atPath: espeakDataDirURL.path) ? espeakDataDirURL.path : ""
            let kokoro = sherpaOnnxOfflineTtsKokoroModelConfig(
                model: modelFileURL.path,
                voices: voicesFileURL.path,
                tokens: tokensFileURL.path,
                dataDir: dataDir
            )
            let modelConfig = sherpaOnnxOfflineTtsModelConfig(
                kokoro: kokoro,
                numThreads: 2,
                debug: 0,
                provider: "cpu"
            )
            var ttsConfig = sherpaOnnxOfflineTtsConfig(model: modelConfig)
            let wrapper = SherpaOnnxOfflineTtsWrapper(config: &ttsConfig)
            self.ttsWrapper = wrapper
            self.loadedModelPath = modelFileURL.path
            return wrapper
        }
    }
#endif
}
