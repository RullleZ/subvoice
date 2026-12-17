import Foundation
import AVFoundation
import Network
import Combine

@MainActor
public final class IOSVoiceCoordinator: ObservableObject, TTSEngineDelegate {
    @Published public var isListeningForBroadcast = false
    @Published public var lastReceivedText = ""
    @Published public var recentLines: [String] = []
    @Published public var statusMessage = "Готов к запуску ReplayKit"
    @Published public var useGemini: Bool = false {
        didSet {
            UserDefaults.standard.set(useGemini, forKey: "ios_useGemini")
            syncTTSSettings()
        }
    }
    @Published public var geminiApiKey: String = "" {
        didSet {
            UserDefaults.standard.set(geminiApiKey, forKey: "ios_geminiApiKey")
            syncTTSSettings()
        }
    }
    @Published public var selectedVoiceID: String = "" {
        didSet {
            UserDefaults.standard.set(selectedVoiceID, forKey: "ios_selectedVoiceID")
            syncTTSSettings()
        }
    }
    @Published public var speechRate: Float = 1.05 {
        didSet {
            UserDefaults.standard.set(speechRate, forKey: "ios_speechRate")
            syncTTSSettings()
        }
    }
    @Published public var availableVoices: [VoiceOption] = []

    public let ttsEngine = TTSEngine()
    private let deduplicator = Deduplicator(historyRetentionSeconds: 12.0)
    private var listener: NWListener?
    private let networkQueue = DispatchQueue(label: "subvoice.ios.broadcast.receiver")
    private let port: NWEndpoint.Port = 19876

    public init() {
        self.useGemini = UserDefaults.standard.bool(forKey: "ios_useGemini")
        self.geminiApiKey = UserDefaults.standard.string(forKey: "ios_geminiApiKey") ?? ""
        self.selectedVoiceID = UserDefaults.standard.string(forKey: "ios_selectedVoiceID") ?? ""
        let savedRate = UserDefaults.standard.float(forKey: "ios_speechRate")
        self.speechRate = savedRate > 0 ? savedRate : 1.05

        ttsEngine.delegate = self
        ttsEngine.allowCloudFallbackToLocal = true
        ttsEngine.cloudFallbackLocalModel = .system
        ttsEngine.multiSpeakerMode = .sequential

        reloadVoices()
        syncTTSSettings()
        startLocalReceiver()
    }

    public func reloadVoices() {
        ttsEngine.reloadVoices()
        var list = ttsEngine.getAvailableRussianVoices()
        if list.isEmpty {
            list = AVSpeechSynthesisVoice.speechVoices().map {
                VoiceOption(
                    id: $0.identifier,
                    name: "\($0.name) (\($0.language))",
                    engine: "iOS",
                    gender: $0.gender == .female ? "Женский" : "Мужской",
                    isEnhanced: $0.quality == .enhanced || $0.quality == .premium
                )
            }
        }
        availableVoices = list
        if selectedVoiceID.isEmpty, let first = list.first {
            selectedVoiceID = first.id
        }
    }

    public func syncTTSSettings() {
        ttsEngine.geminiApiKey = geminiApiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        ttsEngine.useSileroNeuralTTS = false
        ttsEngine.maleSpeed = speechRate
        ttsEngine.femaleSpeed = speechRate
        ttsEngine.narratorSpeed = speechRate

        if useGemini && !ttsEngine.geminiApiKey.isEmpty {
            ttsEngine.maleVoiceID = "gemini:Charon"
            ttsEngine.femaleVoiceID = "gemini:Kore"
            ttsEngine.narratorVoiceID = "gemini:Charon"
        } else {
            let voice = selectedVoiceID
            ttsEngine.maleVoiceID = voice
            ttsEngine.femaleVoiceID = voice
            ttsEngine.narratorVoiceID = voice
        }
    }

    public func activateBackgroundAudioSession() {
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .spokenAudio, options: [.mixWithOthers, .duckOthers])
            try session.setActive(true)
        } catch {
            statusMessage = "Ошибка аудиосессии: \(error.localizedDescription)"
        }
    }

    public func speakTestPhrase() {
        activateBackgroundAudioSession()
        syncTTSSettings()
        handleIncomingSubtitle("Привет! SubVoice готов озвучивать субтитры на iPhone.")
    }

    public func stopSpeaking() {
        ttsEngine.stop()
        statusMessage = "Озвучка остановлена"
    }

    public func startLocalReceiver() {
        guard listener == nil else { return }
        do {
            let params = NWParameters.tcp
            params.allowLocalEndpointReuse = true
            let newListener = try NWListener(using: params, on: port)
            newListener.stateUpdateHandler = { [weak self] state in
                Task { @MainActor in
                    switch state {
                    case .ready:
                        self?.isListeningForBroadcast = true
                    case .failed(let error):
                        self?.isListeningForBroadcast = false
                        self?.statusMessage = "Порт 19876: \(error.localizedDescription)"
                    default:
                        break
                    }
                }
            }
            newListener.newConnectionHandler = { [weak self] connection in
                self?.handleConnection(connection)
            }
            newListener.start(queue: networkQueue)
            self.listener = newListener
        } catch {
            statusMessage = "Не удалось открыть локальный канал: \(error.localizedDescription)"
        }
    }

    nonisolated private func handleConnection(_ connection: NWConnection) {
        connection.start(queue: networkQueue)
        receiveNextChunk(on: connection, buffer: Data())
    }

    nonisolated private func receiveNextChunk(on connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            var current = buffer
            if let data {
                current.append(data)
            }
            while let newlineIndex = current.firstIndex(of: 0x0A) {
                let lineData = current.subdata(in: 0..<newlineIndex)
                current.removeSubrange(0...newlineIndex)
                if let text = String(data: lineData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !text.isEmpty {
                    Task { @MainActor in
                        self.handleIncomingSubtitle(text)
                    }
                }
            }
            if isComplete || error != nil {
                connection.cancel()
            } else {
                self.receiveNextChunk(on: connection, buffer: current)
            }
        }
    }

    public func handleIncomingSubtitle(_ rawText: String) {
        let cleaned = SpeechCleaner.cleanForSpeech(rawText)
        guard !cleaned.isEmpty else { return }
        guard !deduplicator.isDuplicate(cleaned) else { return }
        deduplicator.markAsSpoken(cleaned)

        activateBackgroundAudioSession()
        lastReceivedText = cleaned
        recentLines.insert(cleaned, at: 0)
        if recentLines.count > 30 {
            recentLines.removeLast(recentLines.count - 30)
        }

        let role = SubtitleRole.actionHint(text: cleaned)
        ttsEngine.speakMultiple(subtitles: [StabilizedSubtitle(role: role, isClean: true)])
    }

    // MARK: - TTSEngineDelegate
    nonisolated public func ttsEngineDidStartSpeaking(text: String, role: SubtitleRole) {
        Task { @MainActor in
            self.statusMessage = "Озвучиваю: \(text.prefix(40))..."
        }
    }

    nonisolated public func ttsEngineDidFinishSpeaking(text: String) {
        Task { @MainActor in
            self.statusMessage = "Ожидаю субтитры..."
        }
    }

    nonisolated public func ttsEngineQueueDidChange(count: Int) {}

    nonisolated public func ttsEngineDidEncounterError(_ message: String) {
        Task { @MainActor in
            self.statusMessage = message
        }
    }
}
