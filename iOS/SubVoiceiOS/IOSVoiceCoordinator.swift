import Foundation
import AVFoundation
import Network
import Combine
import UIKit

private final class BroadcastConnectionRegistry: @unchecked Sendable {
    private let lock = NSLock()
    private var connections: [ObjectIdentifier: NWConnection] = [:]

    func add(_ conn: NWConnection) -> ObjectIdentifier {
        let id = ObjectIdentifier(conn)
        lock.withLock { connections[id] = conn }
        return id
    }

    func remove(_ id: ObjectIdentifier) {
        lock.withLock { _ = connections.removeValue(forKey: id) }
    }

    func all() -> [NWConnection] {
        lock.withLock { Array(connections.values) }
    }

    func count() -> Int {
        lock.withLock { connections.count }
    }
}

private enum DarwinCommandBridge {
    private static var isInstalled = false
    private static var observerToken: UInt8 = 0

    static func installIfNeeded() {
        guard !isInstalled else { return }
        isInstalled = true
        withUnsafePointer(to: &observerToken) { ptr in
            let observer = UnsafeRawPointer(ptr)
            SubVoiceCommandNotification.observe(
                SubVoiceCommandNotification.togglePause,
                observer: observer
            ) { _, _, _, _, _ in
                DispatchQueue.main.async {
                    NotificationCenter.default.post(name: .subVoiceTogglePauseRequested, object: nil)
                }
            }
            SubVoiceCommandNotification.observe(
                SubVoiceCommandNotification.stopSpeech,
                observer: observer
            ) { _, _, _, _, _ in
                DispatchQueue.main.async {
                    NotificationCenter.default.post(name: .subVoiceStopSpeechRequested, object: nil)
                }
            }
            SubVoiceCommandNotification.observe(
                SubVoiceCommandNotification.startBroadcast,
                observer: observer
            ) { _, _, _, _, _ in
                DispatchQueue.main.async {
                    NotificationCenter.default.post(name: .subVoiceStartBroadcastRequested, object: nil)
                }
            }
        }
    }
}

public enum VoiceEnginePreset: String, CaseIterable, Identifiable, Sendable {
    case system
    case edge
    case gemini

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .system: return "🍏 iOS"
        case .edge: return "☁️ Edge"
        case .gemini: return "✨ Gemini"
        }
    }
}

public enum VoiceTestKind: Equatable, Sendable {
    case female
    case male
    case narrator
    case dialogue
}

@MainActor
public final class IOSVoiceCoordinator: ObservableObject, TTSEngineDelegate {
    @Published public var isListeningForBroadcast = false
    @Published public var isBroadcastConnected = false
    @Published public var isVoiceoverPaused = false
    @Published public var broadcastPickerTriggerCount = 0
    @Published public var isAppInForeground = true
    @Published public var keepAliveEnabled = true {
        didSet {
            UserDefaults.standard.set(keepAliveEnabled, forKey: "ios_keepAliveEnabled")
            if keepAliveEnabled {
                startBackgroundKeepAlive()
            } else {
                stopBackgroundKeepAlive()
            }
        }
    }
    @Published public var lastReceivedText = ""
    @Published public var recentLines: [String] = []
    @Published public var statusMessage = "Сверни SubVoice и открой игру"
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
    @Published public var geminiModel: String = "gemini-3.8-flash-lite-tts" {
        didSet {
            UserDefaults.standard.set(geminiModel, forKey: "ios_geminiModel")
            syncTTSSettings()
        }
    }
    @Published public var geminiTestStatus: String = ""
    @Published public var isTestingGemini: Bool = false
    @Published public var lastTTSError: String = ""
    @Published public var isSpeaking: Bool = false
    @Published public var speechQueueCount: Int = 0
    @Published public var activeTestKind: VoiceTestKind? = nil
    @Published public var stopJustPressed: Bool = false
    @Published public var maleVoiceID: String = "" {
        didSet {
            UserDefaults.standard.set(maleVoiceID, forKey: "ios_maleVoiceID")
            if !maleVoiceID.isEmpty {
                if maleVoiceID.hasPrefix("gemini:") {
                    UserDefaults.standard.set(maleVoiceID, forKey: "ios_lastGeminiMaleVoiceID")
                } else if isSystemVoiceID(maleVoiceID) {
                    UserDefaults.standard.set(maleVoiceID, forKey: "ios_lastSystemMaleVoiceID")
                }
            }
            syncTTSSettings()
        }
    }
    @Published public var femaleVoiceID: String = "" {
        didSet {
            UserDefaults.standard.set(femaleVoiceID, forKey: "ios_femaleVoiceID")
            if !femaleVoiceID.isEmpty {
                if femaleVoiceID.hasPrefix("gemini:") {
                    UserDefaults.standard.set(femaleVoiceID, forKey: "ios_lastGeminiFemaleVoiceID")
                } else if isSystemVoiceID(femaleVoiceID) {
                    UserDefaults.standard.set(femaleVoiceID, forKey: "ios_lastSystemFemaleVoiceID")
                }
            }
            syncTTSSettings()
        }
    }
    @Published public var narratorVoiceID: String = "" {
        didSet {
            UserDefaults.standard.set(narratorVoiceID, forKey: "ios_narratorVoiceID")
            if !narratorVoiceID.isEmpty {
                if narratorVoiceID.hasPrefix("gemini:") {
                    UserDefaults.standard.set(narratorVoiceID, forKey: "ios_lastGeminiNarratorVoiceID")
                } else if isSystemVoiceID(narratorVoiceID) {
                    UserDefaults.standard.set(narratorVoiceID, forKey: "ios_lastSystemNarratorVoiceID")
                }
            }
            syncTTSSettings()
        }
    }
    @Published public var speechRate: Float = 1.05 {
        didSet {
            UserDefaults.standard.set(speechRate, forKey: "ios_speechRate")
            syncTTSSettings()
        }
    }
    @Published public var edgeRatePercent: Int = 0 {
        didSet {
            UserDefaults.standard.set(edgeRatePercent, forKey: "ios_edgeRatePercent")
            syncTTSSettings()
        }
    }
    @Published public var edgePitchHz: Int = 0 {
        didSet {
            UserDefaults.standard.set(edgePitchHz, forKey: "ios_edgePitchHz")
            syncTTSSettings()
        }
    }
    @Published public var multiSpeakerMode: MultiSpeakerMode = .sequential {
        didSet {
            UserDefaults.standard.set(multiSpeakerMode.rawValue, forKey: "ios_multiSpeakerMode")
            syncTTSSettings()
        }
    }
    @Published public var stereoPanWidth: Double = 0.65 {
        didSet {
            UserDefaults.standard.set(stereoPanWidth, forKey: "ios_stereoPanWidth")
            syncTTSSettings()
        }
    }
    @Published public var softenProfanity: Bool = true {
        didSet {
            UserDefaults.standard.set(softenProfanity, forKey: "ios_softenProfanity")
            syncTTSSettings()
        }
    }
    @Published public var profanityFilterLevel: ProfanityFilterLevel = .standard {
        didSet {
            UserDefaults.standard.set(profanityFilterLevel.rawValue, forKey: "ios_profanityFilterLevel")
            syncTTSSettings()
        }
    }
    @Published public var aiRephraseEnabled: Bool = false {
        didSet {
            UserDefaults.standard.set(aiRephraseEnabled, forKey: "ios_aiRephraseEnabled")
            syncTTSSettings()
        }
    }
    @Published public var aiRephraseStrength: AIRephraseStrength = .light {
        didSet {
            UserDefaults.standard.set(aiRephraseStrength.rawValue, forKey: "ios_aiRephraseStrength")
            syncTTSSettings()
        }
    }
    @Published public var aiRephraseProvider: AIRephraseProvider = .gemini {
        didSet {
            UserDefaults.standard.set(aiRephraseProvider.rawValue, forKey: "ios_aiRephraseProvider")
            syncTTSSettings()
        }
    }
    @Published public var aiRephraseBaseURL: String = "http://192.168.1.10:1234/v1" {
        didSet {
            UserDefaults.standard.set(aiRephraseBaseURL, forKey: "ios_aiRephraseBaseURL")
            syncTTSSettings()
        }
    }
    @Published public var aiRephraseCustomApiKey: String = "" {
        didSet {
            UserDefaults.standard.set(aiRephraseCustomApiKey, forKey: "ios_aiRephraseCustomApiKey")
            syncTTSSettings()
        }
    }
    @Published public var aiRephraseCustomModel: String = "google/gemma-4-e4b" {
        didSet {
            UserDefaults.standard.set(aiRephraseCustomModel, forKey: "ios_aiRephraseCustomModel")
            syncTTSSettings()
        }
    }
    @Published public var aiRephraseTimeoutSeconds: Double = 1.0 {
        didSet {
            UserDefaults.standard.set(aiRephraseTimeoutSeconds, forKey: "ios_aiRephraseTimeoutSeconds")
            syncTTSSettings()
        }
    }
    @Published public var customLLMTestStatus: String = ""
    @Published public var isTestingCustomLLM: Bool = false
    @Published public var macBridgeURL: String = "" {
        didSet { UserDefaults.standard.set(macBridgeURL, forKey: "ios_macBridgeURL") }
    }
    @Published public var macBridgeToken: String = "" {
        didSet { UserDefaults.standard.set(macBridgeToken, forKey: "ios_macBridgeToken") }
    }
    @Published public var macBridgeStatus: String = ""
    @Published public var isBusyMacBridge: Bool = false
    @Published public var customPronunciationDict: String = "" {
        didSet {
            UserDefaults.standard.set(customPronunciationDict, forKey: "ios_customPronunciationDict")
            RussianPronunciationFixer.setCustomDictionary(customPronunciationDict)
        }
    }
    @Published public var cyrillicOnly: Bool = true {
        didSet {
            UserDefaults.standard.set(cyrillicOnly, forKey: "ios_cyrillicOnly")
            pushConfigToBroadcastExtension()
        }
    }
    @Published public var requireSpeakerColon: Bool = true {
        didSet {
            UserDefaults.standard.set(requireSpeakerColon, forKey: "ios_requireSpeakerColon")
            subtitleParser.requireSpeakerColon = requireSpeakerColon
        }
    }
    @Published public var roiBottomOffset: Double = 0.03 {
        didSet {
            UserDefaults.standard.set(roiBottomOffset, forKey: "ios_roiBottomOffset")
            pushConfigToBroadcastExtension()
        }
    }
    @Published public var roiHeight: Double = 0.20 {
        didSet {
            UserDefaults.standard.set(roiHeight, forKey: "ios_roiHeight")
            pushConfigToBroadcastExtension()
        }
    }
    @Published public var roiLeftOffset: Double = 0.15 {
        didSet {
            UserDefaults.standard.set(roiLeftOffset, forKey: "ios_roiLeftOffset")
            pushConfigToBroadcastExtension()
        }
    }
    @Published public var roiWidth: Double = 0.70 {
        didSet {
            UserDefaults.standard.set(roiWidth, forKey: "ios_roiWidth")
            pushConfigToBroadcastExtension()
        }
    }
    @Published public var roiBackgroundOpacity: Double = 0.70 {
        didSet {
            UserDefaults.standard.set(roiBackgroundOpacity, forKey: "ios_roiBackgroundOpacity")
        }
    }
    @Published public var roiBackgroundImageData: Data? = nil
    @Published public var availableVoices: [VoiceOption] = []
    @Published public var femaleVoiceOptions: [VoiceOption] = []
    @Published public var maleVoiceOptions: [VoiceOption] = []
    @Published public var narratorVoiceOptions: [VoiceOption] = []
    @Published public var enginePreset: VoiceEnginePreset = .system

    public let ttsEngine = TTSEngine()
    private var subtitleParser = SubtitleParser()
    private let deduplicator = Deduplicator(historyRetentionSeconds: 12.0)
    private var listener: NWListener?
    private let networkQueue = DispatchQueue(label: "subvoice.ios.broadcast.receiver")
    private let port: NWEndpoint.Port = 19876
    private let connectionRegistry = BroadcastConnectionRegistry()
    private var keepAlivePlayer: AVAudioPlayer?
    private var observers: [NSObjectProtocol] = []
    private var stopFeedbackTask: Task<Void, Never>? = nil

    public init() {
        self.useGemini = UserDefaults.standard.bool(forKey: "ios_useGemini")
        self.geminiApiKey = UserDefaults.standard.string(forKey: "ios_geminiApiKey") ?? ""
        self.geminiModel = UserDefaults.standard.string(forKey: "ios_geminiModel") ?? "gemini-3.8-flash-lite-tts"
        self.maleVoiceID = UserDefaults.standard.string(forKey: "ios_maleVoiceID") ?? ""
        self.femaleVoiceID = UserDefaults.standard.string(forKey: "ios_femaleVoiceID") ?? ""
        self.narratorVoiceID = UserDefaults.standard.string(forKey: "ios_narratorVoiceID") ?? ""
        let savedRate = UserDefaults.standard.float(forKey: "ios_speechRate")
        self.speechRate = savedRate > 0 ? savedRate : 1.05
        if UserDefaults.standard.object(forKey: "ios_edgeRatePercent") != nil {
            self.edgeRatePercent = UserDefaults.standard.integer(forKey: "ios_edgeRatePercent")
        }
        if UserDefaults.standard.object(forKey: "ios_edgePitchHz") != nil {
            self.edgePitchHz = UserDefaults.standard.integer(forKey: "ios_edgePitchHz")
        }
        if let rawMode = UserDefaults.standard.string(forKey: "ios_multiSpeakerMode"),
           let mode = MultiSpeakerMode(rawValue: rawMode) {
            self.multiSpeakerMode = mode
        }
        if UserDefaults.standard.object(forKey: "ios_stereoPanWidth") != nil {
            self.stereoPanWidth = UserDefaults.standard.double(forKey: "ios_stereoPanWidth")
        }
        if UserDefaults.standard.object(forKey: "ios_softenProfanity") != nil {
            self.softenProfanity = UserDefaults.standard.bool(forKey: "ios_softenProfanity")
        }
        if let rawLevel = UserDefaults.standard.string(forKey: "ios_profanityFilterLevel"),
           let level = ProfanityFilterLevel(rawValue: rawLevel) {
            self.profanityFilterLevel = level
        }
        if UserDefaults.standard.object(forKey: "ios_aiRephraseEnabled") != nil {
            self.aiRephraseEnabled = UserDefaults.standard.bool(forKey: "ios_aiRephraseEnabled")
        }
        if let rawStrength = UserDefaults.standard.string(forKey: "ios_aiRephraseStrength"),
           let strength = AIRephraseStrength(rawValue: rawStrength) {
            self.aiRephraseStrength = strength
        }
        if let rawProv = UserDefaults.standard.string(forKey: "ios_aiRephraseProvider"),
           let prov = AIRephraseProvider(rawValue: rawProv) {
            self.aiRephraseProvider = prov
        }
        if let savedURL = UserDefaults.standard.string(forKey: "ios_aiRephraseBaseURL") {
            self.aiRephraseBaseURL = savedURL
        }
        self.aiRephraseCustomApiKey = UserDefaults.standard.string(forKey: "ios_aiRephraseCustomApiKey") ?? ""
        if let savedModel = UserDefaults.standard.string(forKey: "ios_aiRephraseCustomModel") {
            self.aiRephraseCustomModel = savedModel
        }
        let savedTimeout = UserDefaults.standard.double(forKey: "ios_aiRephraseTimeoutSeconds")
        self.aiRephraseTimeoutSeconds = savedTimeout > 0 ? savedTimeout : 1.0
        self.macBridgeURL = UserDefaults.standard.string(forKey: "ios_macBridgeURL") ?? ""
        self.macBridgeToken = UserDefaults.standard.string(forKey: "ios_macBridgeToken") ?? ""
        let savedDict = UserDefaults.standard.string(forKey: "ios_customPronunciationDict") ?? ""
        self.customPronunciationDict = savedDict
        RussianPronunciationFixer.setCustomDictionary(savedDict)
        if UserDefaults.standard.object(forKey: "ios_keepAliveEnabled") != nil {
            self.keepAliveEnabled = UserDefaults.standard.bool(forKey: "ios_keepAliveEnabled")
        }
        if UserDefaults.standard.object(forKey: "ios_cyrillicOnly") != nil {
            self.cyrillicOnly = UserDefaults.standard.bool(forKey: "ios_cyrillicOnly")
        }
        if UserDefaults.standard.object(forKey: "ios_requireSpeakerColon") != nil {
            self.requireSpeakerColon = UserDefaults.standard.bool(forKey: "ios_requireSpeakerColon")
        }
        self.subtitleParser.requireSpeakerColon = self.requireSpeakerColon
        if UserDefaults.standard.object(forKey: "ios_roiBottomOffset") != nil {
            self.roiBottomOffset = UserDefaults.standard.double(forKey: "ios_roiBottomOffset")
        }
        if UserDefaults.standard.object(forKey: "ios_roiHeight") != nil {
            self.roiHeight = UserDefaults.standard.double(forKey: "ios_roiHeight")
        }
        if UserDefaults.standard.object(forKey: "ios_roiLeftOffset") != nil {
            self.roiLeftOffset = UserDefaults.standard.double(forKey: "ios_roiLeftOffset")
        }
        if UserDefaults.standard.object(forKey: "ios_roiWidth") != nil {
            self.roiWidth = UserDefaults.standard.double(forKey: "ios_roiWidth")
        }
        if UserDefaults.standard.object(forKey: "ios_roiBackgroundOpacity") != nil {
            self.roiBackgroundOpacity = UserDefaults.standard.double(forKey: "ios_roiBackgroundOpacity")
        }
        self.roiBackgroundImageData = Self.loadSavedROIBackgroundData()

        ttsEngine.delegate = self
        ttsEngine.allowCloudFallbackToLocal = true
        ttsEngine.cloudFallbackLocalModel = .system
        ttsEngine.multiSpeakerMode = .sequential

        reloadVoices()
        if let rawPreset = UserDefaults.standard.string(forKey: "ios_enginePreset"),
           let preset = VoiceEnginePreset(rawValue: rawPreset) {
            self.enginePreset = preset
        } else {
            self.enginePreset = useGemini ? .gemini : .system
        }
        applyEnginePreset(self.enginePreset, haptic: false)
        syncTTSSettings()
        setupLifecycleObservers()
        setupControlCenterObservers()
        startLocalReceiver()
        if keepAliveEnabled {
            startBackgroundKeepAlive()
        }
        if UserDefaults.standard.bool(forKey: "ios_pendingControlCenterStart") {
            UserDefaults.standard.set(false, forKey: "ios_pendingControlCenterStart")
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 350_000_000)
                self?.startFromControlCenter()
            }
        }
    }

    deinit {
        for obs in observers {
            NotificationCenter.default.removeObserver(obs)
        }
    }

    private func setupLifecycleObservers() {
        let becomeActive = NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.isAppInForeground = true
                self?.statusMessage = "Сверни SubVoice и открой игру (свой экран игнорируется)"
            }
        }
        let resignActive = NotificationCenter.default.addObserver(
            forName: UIApplication.willResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.isAppInForeground = false
                self?.activateBackgroundAudioSession()
                if self?.keepAliveEnabled == true {
                    self?.startBackgroundKeepAlive()
                }
            }
        }
        let interruption = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let info = notification.userInfo,
                  let typeRaw = info[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: typeRaw) else { return }
            if type == .ended {
                Task { @MainActor in
                    self?.activateBackgroundAudioSession()
                    if self?.keepAliveEnabled == true {
                        self?.startBackgroundKeepAlive()
                    }
                }
            }
        }
        observers = [becomeActive, resignActive, interruption]
    }

    private func setupControlCenterObservers() {
        DarwinCommandBridge.installIfNeeded()

        let startObs = NotificationCenter.default.addObserver(
            forName: .subVoiceStartBroadcastRequested,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                UserDefaults.standard.set(false, forKey: "ios_pendingControlCenterStart")
                self?.startFromControlCenter()
            }
        }

        let pauseObs = NotificationCenter.default.addObserver(
            forName: .subVoiceTogglePauseRequested,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.toggleVoiceoverPause()
            }
        }

        let stopObs = NotificationCenter.default.addObserver(
            forName: .subVoiceStopSpeechRequested,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.stopSpeaking()
            }
        }

        observers.append(contentsOf: [startObs, pauseObs, stopObs])
    }

    private var currentLiveActivityState: SubVoiceActivityAttributes.ContentState {
        let engineLabel: String
        switch enginePreset {
        case .system: engineLabel = "iOS"
        case .edge: engineLabel = "Edge"
        case .gemini: engineLabel = "Gemini"
        }
        return SubVoiceActivityAttributes.ContentState(
            status: statusMessage,
            lastText: lastReceivedText,
            engineName: engineLabel,
            isSpeaking: isSpeaking,
            isPaused: isVoiceoverPaused,
            isBroadcastActive: isBroadcastConnected,
            queueCount: speechQueueCount
        )
    }

    private func syncLiveActivity(startIfNeeded: Bool = false) {
        let state = currentLiveActivityState
        if startIfNeeded {
            SubVoiceLiveActivityManager.shared.startOrUpdate(state: state)
        } else {
            SubVoiceLiveActivityManager.shared.update(state: state)
        }
    }

    public func startFromControlCenter() {
        isVoiceoverPaused = false
        activateBackgroundAudioSession()
        if keepAliveEnabled {
            startBackgroundKeepAlive()
        }
        startLocalReceiver()
        statusMessage = isBroadcastConnected ? "Захват уже активен" : "Нажми «Начать вещание»"
        syncLiveActivity(startIfNeeded: true)
        if !isBroadcastConnected {
            broadcastPickerTriggerCount += 1
        }
    }

    public func toggleVoiceoverPause() {
        isVoiceoverPaused.toggle()
        if isVoiceoverPaused {
            ttsEngine.stop()
            isSpeaking = false
            activeTestKind = nil
            speechQueueCount = 0
            statusMessage = "Озвучка на паузе"
        } else {
            statusMessage = isBroadcastConnected ? "Ожидаю субтитры..." : "Готов к озвучке"
        }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        syncLiveActivity()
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

        let supportedEngines: Set<String> = ["Edge", "Gemini", "macOS", "iOS"]
        let fallbackVoices = list
        var femaleOpts = ttsEngine.getFemaleVoiceOptions().filter { supportedEngines.contains($0.engine) }
        var maleOpts = ttsEngine.getMaleVoiceOptions().filter { supportedEngines.contains($0.engine) }
        var narratorOpts = ttsEngine.getNarratorVoiceOptions().filter { supportedEngines.contains($0.engine) }

        if !femaleOpts.contains(where: { $0.engine != "Gemini" }) {
            femaleOpts.append(contentsOf: fallbackVoices)
        }
        if !maleOpts.contains(where: { $0.engine != "Gemini" }) {
            maleOpts.append(contentsOf: fallbackVoices)
        }
        if !narratorOpts.contains(where: { $0.engine != "Gemini" }) {
            narratorOpts.append(contentsOf: fallbackVoices)
        }

        femaleVoiceOptions = femaleOpts
        maleVoiceOptions = maleOpts
        narratorVoiceOptions = narratorOpts

        if useGemini {
            ensureGeminiVoiceIDs()
        } else {
            ensureSystemVoiceIDs()
        }
    }

    private func isSystemVoiceID(_ id: String) -> Bool {
        !id.isEmpty && !id.hasPrefix("gemini:") && !id.hasPrefix("edge:") && !id.hasPrefix("kokoro:")
    }

    private func ensureSystemVoiceIDs() {
        let sysMale = maleVoiceOptions.first(where: { isSystemVoiceID($0.id) && $0.gender == "Мужской" })?.id
            ?? maleVoiceOptions.first(where: { isSystemVoiceID($0.id) })?.id
            ?? availableVoices.first?.id ?? ""
        let sysFemale = femaleVoiceOptions.first(where: { isSystemVoiceID($0.id) && $0.gender == "Женский" })?.id
            ?? femaleVoiceOptions.first(where: { isSystemVoiceID($0.id) })?.id
            ?? availableVoices.first?.id ?? ""

        if !isSystemVoiceID(maleVoiceID) {
            let saved = UserDefaults.standard.string(forKey: "ios_lastSystemMaleVoiceID") ?? ""
            maleVoiceID = isSystemVoiceID(saved) ? saved : sysMale
        }
        if !isSystemVoiceID(femaleVoiceID) {
            let saved = UserDefaults.standard.string(forKey: "ios_lastSystemFemaleVoiceID") ?? ""
            femaleVoiceID = isSystemVoiceID(saved) ? saved : sysFemale
        }
        if !isSystemVoiceID(narratorVoiceID) {
            let saved = UserDefaults.standard.string(forKey: "ios_lastSystemNarratorVoiceID") ?? ""
            narratorVoiceID = isSystemVoiceID(saved) ? saved : sysMale
        }
    }

    private func ensureGeminiVoiceIDs() {
        let validFemale: Set<String> = ["gemini:Kore", "gemini:Aoede", "gemini:Leda"]
        let validMale: Set<String> = ["gemini:Puck", "gemini:Charon", "gemini:Fenrir"]
        let validNarrator: Set<String> = ["gemini:Charon", "gemini:Orus", "gemini:Algenib"]

        if !validFemale.contains(femaleVoiceID) {
            let saved = UserDefaults.standard.string(forKey: "ios_lastGeminiFemaleVoiceID") ?? ""
            femaleVoiceID = validFemale.contains(saved) ? saved : "gemini:Kore"
        }
        if !validMale.contains(maleVoiceID) {
            let saved = UserDefaults.standard.string(forKey: "ios_lastGeminiMaleVoiceID") ?? ""
            maleVoiceID = validMale.contains(saved) ? saved : "gemini:Puck"
        }
        if !validNarrator.contains(narratorVoiceID) {
            let saved = UserDefaults.standard.string(forKey: "ios_lastGeminiNarratorVoiceID") ?? ""
            narratorVoiceID = validNarrator.contains(saved) ? saved : "gemini:Charon"
        }
    }

    private func ensureEdgeVoiceIDs() {
        femaleVoiceID = "edge:svetlana"
        maleVoiceID = "edge:dmitry"
        narratorVoiceID = "edge:dmitry"
    }

    public func applyEnginePreset(_ preset: VoiceEnginePreset, haptic: Bool = true) {
        enginePreset = preset
        UserDefaults.standard.set(preset.rawValue, forKey: "ios_enginePreset")
        switch preset {
        case .system:
            useGemini = false
            ensureSystemVoiceIDs()
        case .edge:
            useGemini = false
            ensureEdgeVoiceIDs()
        case .gemini:
            useGemini = true
            ensureGeminiVoiceIDs()
        }
        if haptic {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        }
        syncTTSSettings()
        syncLiveActivity()
    }

    public func syncTTSSettings() {
        ttsEngine.geminiApiKey = geminiApiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        ttsEngine.geminiModel = geminiModel
        ttsEngine.useSileroNeuralTTS = false
        ttsEngine.multiSpeakerMode = multiSpeakerMode
        ttsEngine.stereoPanWidth = Float(stereoPanWidth)
        ttsEngine.softenProfanity = softenProfanity
        ttsEngine.profanityFilterLevel = profanityFilterLevel
        ttsEngine.aiRephraseEnabled = aiRephraseEnabled
        ttsEngine.aiRephraseStrength = aiRephraseStrength
        ttsEngine.aiRephraseProvider = aiRephraseProvider
        ttsEngine.aiRephraseBaseURL = aiRephraseBaseURL
        ttsEngine.aiRephraseCustomApiKey = aiRephraseCustomApiKey
        ttsEngine.aiRephraseCustomModel = aiRephraseCustomModel
        ttsEngine.aiRephraseTimeoutSeconds = aiRephraseTimeoutSeconds
        ttsEngine.edgeRatePercent = edgeRatePercent
        ttsEngine.edgePitchHz = edgePitchHz
        ttsEngine.maleSpeed = speechRate
        ttsEngine.femaleSpeed = speechRate
        ttsEngine.narratorSpeed = speechRate

        switch enginePreset {
        case .edge:
            ttsEngine.femaleVoiceID = femaleVoiceID.hasPrefix("edge:") ? femaleVoiceID : "edge:svetlana"
            ttsEngine.maleVoiceID = maleVoiceID.hasPrefix("edge:") ? maleVoiceID : "edge:dmitry"
            ttsEngine.narratorVoiceID = narratorVoiceID.hasPrefix("edge:") ? narratorVoiceID : "edge:dmitry"
        case .gemini:
            if !ttsEngine.geminiApiKey.isEmpty {
                ttsEngine.maleVoiceID = maleVoiceID.hasPrefix("gemini:") ? maleVoiceID : "gemini:Puck"
                ttsEngine.femaleVoiceID = femaleVoiceID.hasPrefix("gemini:") ? femaleVoiceID : "gemini:Kore"
                ttsEngine.narratorVoiceID = narratorVoiceID.hasPrefix("gemini:") ? narratorVoiceID : "gemini:Charon"
            } else {
                let fallbackMale = maleVoiceOptions.first(where: { $0.engine == "macOS" || $0.engine == "iOS" })?.id ?? availableVoices.first?.id ?? ""
                let fallbackFemale = femaleVoiceOptions.first(where: { $0.engine == "macOS" || $0.engine == "iOS" })?.id ?? availableVoices.first?.id ?? ""
                ttsEngine.maleVoiceID = fallbackMale
                ttsEngine.femaleVoiceID = fallbackFemale
                ttsEngine.narratorVoiceID = fallbackMale
            }
        case .system:
            let fallbackMale = maleVoiceOptions.first(where: { $0.engine == "macOS" || $0.engine == "iOS" })?.id ?? availableVoices.first?.id ?? ""
            let fallbackFemale = femaleVoiceOptions.first(where: { $0.engine == "macOS" || $0.engine == "iOS" })?.id ?? availableVoices.first?.id ?? ""
            ttsEngine.maleVoiceID = (maleVoiceID.hasPrefix("gemini:") || maleVoiceID.hasPrefix("edge:") || maleVoiceID.hasPrefix("kokoro:")) ? fallbackMale : maleVoiceID
            ttsEngine.femaleVoiceID = (femaleVoiceID.hasPrefix("gemini:") || femaleVoiceID.hasPrefix("edge:") || femaleVoiceID.hasPrefix("kokoro:")) ? fallbackFemale : femaleVoiceID
            ttsEngine.narratorVoiceID = (narratorVoiceID.hasPrefix("gemini:") || narratorVoiceID.hasPrefix("edge:") || narratorVoiceID.hasPrefix("kokoro:")) ? fallbackMale : narratorVoiceID
        }
    }

    public func activateBackgroundAudioSession() {
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try session.setActive(true)
        } catch {
            statusMessage = "Ошибка аудиосессии: \(error.localizedDescription)"
        }
    }

    private func startBackgroundKeepAlive() {
        activateBackgroundAudioSession()
        if let player = keepAlivePlayer {
            if !player.isPlaying { player.play() }
            return
        }
        let silentWAV = Self.makeSilentWAVData(sampleRate: 8000, durationSeconds: 1)
        do {
            let player = try AVAudioPlayer(data: silentWAV)
            player.numberOfLoops = -1
            player.volume = 0.001
            player.prepareToPlay()
            player.play()
            keepAlivePlayer = player
        } catch {
            // Non-fatal
        }
    }

    private func stopBackgroundKeepAlive() {
        keepAlivePlayer?.stop()
        keepAlivePlayer = nil
    }

    private static func makeSilentWAVData(sampleRate: UInt32, durationSeconds: Int) -> Data {
        let numSamples = Int(sampleRate) * durationSeconds
        let dataSize = UInt32(numSamples * 2)
        let chunkSize = UInt32(36) + dataSize
        var data = Data()
        data.append(contentsOf: "RIFF".utf8)
        data.append(contentsOf: withUnsafeBytes(of: chunkSize.littleEndian) { Array($0) })
        data.append(contentsOf: "WAVEfmt ".utf8)
        data.append(contentsOf: withUnsafeBytes(of: UInt32(16).littleEndian) { Array($0) })
        data.append(contentsOf: withUnsafeBytes(of: UInt16(1).littleEndian) { Array($0) })
        data.append(contentsOf: withUnsafeBytes(of: UInt16(1).littleEndian) { Array($0) })
        data.append(contentsOf: withUnsafeBytes(of: sampleRate.littleEndian) { Array($0) })
        data.append(contentsOf: withUnsafeBytes(of: (sampleRate * 2).littleEndian) { Array($0) })
        data.append(contentsOf: withUnsafeBytes(of: UInt16(2).littleEndian) { Array($0) })
        data.append(contentsOf: withUnsafeBytes(of: UInt16(16).littleEndian) { Array($0) })
        data.append(contentsOf: "data".utf8)
        data.append(contentsOf: withUnsafeBytes(of: dataSize.littleEndian) { Array($0) })
        data.append(Data(count: Int(dataSize)))
        return data
    }

    public func testVoice(role: TTSEngine.RoleType) {
        let kind: VoiceTestKind
        switch role {
        case .female: kind = .female
        case .male: kind = .male
        case .narrator: kind = .narrator
        }

        if isSpeaking && activeTestKind == kind {
            stopSpeaking()
            return
        }

        stopFeedbackTask?.cancel()
        stopJustPressed = false
        lastTTSError = ""
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        activateBackgroundAudioSession()
        syncTTSSettings()
        activeTestKind = kind
        isSpeaking = true
        ttsEngine.testRole(role)
    }

    public func speakTestPhrase() {
        if isSpeaking && activeTestKind == .dialogue {
            stopSpeaking()
            return
        }

        stopFeedbackTask?.cancel()
        stopJustPressed = false
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        activateBackgroundAudioSession()
        syncTTSSettings()
        activeTestKind = .dialogue
        isSpeaking = true
        let testDialogue = [
            SubtitleRole.femaleDialogue(speaker: "Лусия", text: "Привет! Женский голос работает."),
            SubtitleRole.maleDialogue(speaker: "Джейсон", text: "Отлично, мужской голос тоже на связи.")
        ]
        ttsEngine.speakMultiple(subtitles: testDialogue.map { StabilizedSubtitle(role: $0, isClean: true) })
    }

    public func stopSpeaking() {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        ttsEngine.stop()
        isSpeaking = false
        activeTestKind = nil
        speechQueueCount = 0
        lastTTSError = ""
        stopJustPressed = true
        statusMessage = "Озвучка остановлена"
        syncLiveActivity()

        stopFeedbackTask?.cancel()
        stopFeedbackTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 900_000_000)
            guard !Task.isCancelled else { return }
            self?.stopJustPressed = false
        }
    }

    public func resolvedMacBridgeURL() -> String {
        let trimmed = macBridgeURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        return MacBridgeClient.deriveBridgeURL(from: aiRephraseBaseURL)
    }

    public func checkMacBridge() {
        guard !isBusyMacBridge else { return }
        isBusyMacBridge = true
        macBridgeStatus = "Проверяю связку с Mac..."
        let url = resolvedMacBridgeURL()
        let token = macBridgeToken
        Task {
            let res = await MacBridgeClient.checkHealth(bridgeURL: url, token: token)
            await MainActor.run {
                self.isBusyMacBridge = false
                self.macBridgeStatus = res.message
            }
        }
    }

    public func controlMacLLM(action: String) {
        guard !isBusyMacBridge else { return }
        isBusyMacBridge = true
        macBridgeStatus = (action == "stop") ? "Останавливаю сервер на Mac..." : "Запускаю сервер на Mac..."
        let url = resolvedMacBridgeURL()
        let token = macBridgeToken
        let model = aiRephraseCustomModel.trimmingCharacters(in: .whitespacesAndNewlines)
        let engine = aiRephraseBaseURL.contains("11434") ? "ollama" : "auto"
        Task {
            let res = await MacBridgeClient.controlLLM(
                bridgeURL: url,
                action: action,
                engine: engine,
                model: model,
                token: token
            )
            await MainActor.run {
                self.isBusyMacBridge = false
                self.macBridgeStatus = res.message
            }
        }
    }

    public func testCustomLLMConnection() {
        guard !isTestingCustomLLM else { return }
        isTestingCustomLLM = true
        customLLMTestStatus = "Проверяю подключение к LLM..."
        let baseURL = aiRephraseBaseURL
        let apiKey = aiRephraseCustomApiKey
        let model = aiRephraseCustomModel
        Task {
            let result = await SpeechCleaner.testOpenAICompatibleConnection(
                baseURL: baseURL,
                apiKey: apiKey,
                model: model
            )
            await MainActor.run {
                self.isTestingCustomLLM = false
                self.customLLMTestStatus = result.message
            }
        }
    }

    public func testGeminiConnection() {
        let key = geminiApiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else {
            geminiTestStatus = "❌ Сначала введи Gemini API Key"
            return
        }
        guard !isTestingGemini else { return }

        isTestingGemini = true
        geminiTestStatus = "Проверяю подключение к Gemini..."

        var components = URLComponents(string: "https://generativelanguage.googleapis.com/v1beta/models")
        components?.queryItems = [URLQueryItem(name: "key", value: key)]
        guard let url = components?.url else {
            isTestingGemini = false
            geminiTestStatus = "❌ Некорректный URL"
            return
        }

        var request = URLRequest(url: url)
        request.timeoutInterval = 8.0

        Task {
            do {
                let (data, response) = try await URLSession.shared.data(for: request)
                let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                await MainActor.run {
                    self.isTestingGemini = false
                    if code == 200 {
                        let count: Int
                        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                           let models = json["models"] as? [Any] {
                            count = models.count
                        } else {
                            count = 0
                        }
                        self.geminiTestStatus = "✅ Подключено! Ключ рабочий (доступно моделей: \(count))"
                    } else if code == 400 || code == 403 {
                        self.geminiTestStatus = "❌ Ошибка HTTP \(code): неверный ключ или регион заблокирован (попробуй VPN)"
                    } else {
                        self.geminiTestStatus = "❌ Ошибка HTTP \(code)"
                    }
                }
            } catch {
                await MainActor.run {
                    self.isTestingGemini = false
                    self.geminiTestStatus = "❌ Нет связи с Gemini: \(error.localizedDescription)"
                }
            }
        }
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

    public func applyROIPreset(left: Double? = nil, bottom: Double, height: Double, width: Double) {
        roiLeftOffset = left ?? max(0.0, (1.0 - width) / 2.0)
        roiBottomOffset = bottom
        roiHeight = height
        roiWidth = width
    }

    private static var roiBackgroundFileURL: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return docs.appendingPathComponent("roi_background.jpg")
    }

    private static func loadSavedROIBackgroundData() -> Data? {
        try? Data(contentsOf: roiBackgroundFileURL)
    }

    public func setROIBackgroundImageData(_ rawData: Data?) {
        guard let rawData else {
            clearROIBackgroundImage()
            return
        }
        if let image = UIImage(data: rawData),
           let jpeg = image.jpegData(compressionQuality: 0.75) {
            roiBackgroundImageData = jpeg
            try? jpeg.write(to: Self.roiBackgroundFileURL, options: .atomic)
        } else {
            roiBackgroundImageData = rawData
            try? rawData.write(to: Self.roiBackgroundFileURL, options: .atomic)
        }
    }

    public func clearROIBackgroundImage() {
        roiBackgroundImageData = nil
        try? FileManager.default.removeItem(at: Self.roiBackgroundFileURL)
    }

    private func buildConfigPayloadData() -> Data? {
        let clampedX = max(0.0, min(1.0 - roiWidth, roiLeftOffset))
        let dict: [String: Any] = [
            "x": clampedX,
            "y": roiBottomOffset,
            "w": roiWidth,
            "h": roiHeight,
            "cyrillicOnly": cyrillicOnly
        ]
        guard var data = try? JSONSerialization.data(withJSONObject: dict) else { return nil }
        data.append(0x0A)
        return data
    }

    public func pushConfigToBroadcastExtension() {
        guard let data = buildConfigPayloadData() else { return }
        for conn in connectionRegistry.all() {
            conn.send(content: data, completion: .contentProcessed { _ in })
        }
    }

    nonisolated private func handleConnection(_ connection: NWConnection) {
        let registry = connectionRegistry
        let id = registry.add(connection)
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready:
                Task { @MainActor in
                    self?.isBroadcastConnected = true
                    self?.statusMessage = "Трансляция активна — ожидаю субтитры"
                    self?.pushConfigToBroadcastExtension()
                    self?.syncLiveActivity(startIfNeeded: true)
                }
            case .failed, .cancelled:
                registry.remove(id)
                let remaining = registry.count()
                Task { @MainActor in
                    if remaining == 0 {
                        self?.isBroadcastConnected = false
                        self?.statusMessage = "Трансляция завершена"
                        SubVoiceLiveActivityManager.shared.end(finalState: self?.currentLiveActivityState)
                    }
                }
            default:
                break
            }
        }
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

    public func handleIncomingSubtitle(_ rawText: String, ignoreForegroundCheck: Bool = false) {
        // Ignore SubVoice's own UI when app is active in foreground
        if !ignoreForegroundCheck && isAppInForeground {
            return
        }

        let cleaned = SpeechCleaner.cleanForSpeech(rawText)
        guard !cleaned.isEmpty else { return }

        subtitleParser.requireSpeakerColon = requireSpeakerColon
        let parsedRoles = subtitleParser.parseMultiLine(rawText: rawText)
        let roles: [SubtitleRole]
        if parsedRoles.isEmpty {
            guard !requireSpeakerColon else { return }
            roles = [.actionHint(text: cleaned)]
        } else {
            roles = parsedRoles
        }

        var freshSubtitles: [StabilizedSubtitle] = []
        for role in roles {
            let spoken = SpeechCleaner.cleanForSpeech(role.spokenText)
            guard !spoken.isEmpty, !deduplicator.isDuplicate(spoken) else { continue }
            deduplicator.markAsSpoken(spoken)

            let prefix: String
            switch role {
            case .femaleDialogue(let speaker, _): prefix = "👩 \(speaker): "
            case .maleDialogue(let speaker, _): prefix = "👨 \(speaker): "
            case .actionHint: prefix = ""
            }
            let logLine = "\(prefix)\(spoken)"
            lastReceivedText = logLine
            recentLines.insert(logLine, at: 0)
            if recentLines.count > 30 {
                recentLines.removeLast(recentLines.count - 30)
            }
            freshSubtitles.append(StabilizedSubtitle(role: role, isClean: true))
        }

        guard !freshSubtitles.isEmpty else { return }
        if isVoiceoverPaused {
            syncLiveActivity()
            return
        }
        activateBackgroundAudioSession()
        syncLiveActivity(startIfNeeded: true)
        ttsEngine.speakMultiple(subtitles: freshSubtitles)
    }

    // MARK: - TTSEngineDelegate
    nonisolated public func ttsEngineDidStartSpeaking(text: String, role: SubtitleRole) {
        Task { @MainActor in
            self.isSpeaking = true
            self.stopJustPressed = false
            self.statusMessage = "Озвучиваю: \(text.prefix(40))..."
            self.syncLiveActivity()
        }
    }

    nonisolated public func ttsEngineDidFinishSpeaking(text: String) {
        Task { @MainActor in
            if self.speechQueueCount == 0 {
                self.isSpeaking = false
                self.activeTestKind = nil
                self.statusMessage = self.isVoiceoverPaused ? "Озвучка на паузе" : "Ожидаю субтитры..."
            }
            self.syncLiveActivity()
        }
    }

    nonisolated public func ttsEngineQueueDidChange(count: Int) {
        Task { @MainActor in
            self.speechQueueCount = count
            if count == 0 {
                self.isSpeaking = false
                self.activeTestKind = nil
            } else {
                self.isSpeaking = true
                self.stopJustPressed = false
            }
            self.syncLiveActivity()
        }
    }

    nonisolated public func ttsEngineDidEncounterError(_ message: String) {
        Task { @MainActor in
            self.lastTTSError = message
            self.statusMessage = message
        }
    }
}
