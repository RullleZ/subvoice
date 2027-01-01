import Foundation
import AVFoundation

public enum MultiSpeakerMode: String, CaseIterable, Identifiable {
    case stereoPan = "stereoPan"
    case mainCharactersOnly = "mainCharactersOnly"
    case sequential = "sequential"
    
    public var id: String { rawValue }
    
    public var title: String {
        switch self {
        case .stereoPan:
            return "🎧 Стерео-панорама (Одновременно: Левый / Правый канал)"
        case .mainCharactersOnly:
            return "🌟 Приоритет главных героев (Только Джейсон и Лусия)"
        case .sequential:
            return "⏱️ Последовательно (Озвучивать по очереди)"
        }
    }
    
    public var subtitle: String {
        switch self {
        case .stereoPan:
            return "Реплики звучат параллельно, но женский голос разводится влево, а мужской вправо для чёткой разборчивости."
        case .mainCharactersOnly:
            return "Если говорят одновременно, фоновые реплики NPC отсекаются, звучат только сюжетные герои."
        case .sequential:
            return "Фразы договариваются строго по цепочке, одна за другой."
        }
    }
}

public struct ROIPreset: Codable, Identifiable, Equatable, Sendable {
    public let id: UUID
    public var name: String
    public var xMin: Double
    public var xMax: Double
    public var yMin: Double
    public var yMax: Double
    
    public init(id: UUID = UUID(), name: String, xMin: Double, xMax: Double, yMin: Double, yMax: Double) {
        self.id = id
        self.name = name
        self.xMin = xMin
        self.xMax = xMax
        self.yMin = yMin
        self.yMax = yMax
    }
}

public enum ProfanityFilterLevel: String, CaseIterable, Codable, Identifiable, Sendable {
    case standard = "standard"
    case strict = "strict"
    
    public var id: String { rawValue }
    
    public var displayName: String {
        switch self {
        case .standard: return "Стандартный (только мат)"
        case .strict: return "Жёсткий (мат + грубые слова)"
        }
    }
}

public enum AIRephraseStrength: String, CaseIterable, Codable, Identifiable, Sendable {
    case light = "light"
    case medium = "medium"
    case strong = "strong"
    
    public var id: String { rawValue }
    
    public var displayName: String {
        switch self {
        case .light: return "Лёгкая"
        case .medium: return "Средняя"
        case .strong: return "Сильная"
        }
    }
}

public enum AIRephraseProvider: String, CaseIterable, Codable, Identifiable, Sendable {
    case gemini = "gemini"
    case openaiCompatible = "openai_compatible"
    
    public var id: String { rawValue }
    
    public var displayName: String {
        switch self {
        case .gemini: return "Gemini API"
        case .openaiCompatible: return "Локальная / Своя LLM (LM Studio, Ollama, OpenAI)"
        }
    }
}

public enum LocalFallbackModel: String, CaseIterable, Codable, Identifiable, Sendable {
    case silero = "silero"
    case piper = "piper"
    case system = "system"
    
    public var id: String { rawValue }
    
    public var displayName: String {
        switch self {
        case .silero: return "Silero Neural (рекомендуется)"
        case .piper: return "Piper (офлайн)"
        case .system: return "macOS (системный)"
        }
    }
}

public final class AppSettings: ObservableObject {
    private let defaults = UserDefaults.standard
    
    // Engine selection
    @Published public var useSileroNeuralTTS: Bool {
        didSet { defaults.set(useSileroNeuralTTS, forKey: "useSileroNeuralTTS") }
    }
    
    // Concurrent multi-speaker settings
    @Published public var multiSpeakerMode: MultiSpeakerMode {
        didSet { defaults.set(multiSpeakerMode.rawValue, forKey: "multiSpeakerMode") }
    }
    
    @Published public var stereoPanWidth: Double {
        didSet { defaults.set(stereoPanWidth, forKey: "stereoPanWidth") }
    }
    
    // Engine tuning parameters (live UI controls)
    @Published public var qwen3Temperature: Double {
        didSet { defaults.set(qwen3Temperature, forKey: "qwen3Temperature") }
    }
    @Published public var qwen3TopP: Double {
        didSet { defaults.set(qwen3TopP, forKey: "qwen3TopP") }
    }
    @Published public var qwen3Instruct: String {
        didSet { defaults.set(qwen3Instruct, forKey: "qwen3Instruct") }
    }
    @Published public var edgeRatePercent: Int {
        didSet { defaults.set(edgeRatePercent, forKey: "edgeRatePercent") }
    }
    @Published public var edgePitchHz: Int {
        didSet { defaults.set(edgePitchHz, forKey: "edgePitchHz") }
    }
    @Published public var sileroTrailPadMs: Int {
        didSet { defaults.set(sileroTrailPadMs, forKey: "sileroTrailPadMs") }
    }
    
    // Silero Speakers
    @Published public var sileroFemaleSpeaker: String {
        didSet { defaults.set(sileroFemaleSpeaker, forKey: "sileroFemaleSpeaker") }
    }
    @Published public var sileroMaleSpeaker: String {
        didSet { defaults.set(sileroMaleSpeaker, forKey: "sileroMaleSpeaker") }
    }
    @Published public var sileroNarratorSpeaker: String {
        didSet { defaults.set(sileroNarratorSpeaker, forKey: "sileroNarratorSpeaker") }
    }
    
    // Gemini Live Cloud TTS
    @Published public var geminiApiKey: String {
        didSet { defaults.set(geminiApiKey, forKey: "geminiApiKey") }
    }
    @Published public var geminiModel: String {
        didSet { defaults.set(geminiModel, forKey: "geminiModel") }
    }
    
    // Independent Voice Speeds (0.7x .. 1.6x)
    @Published public var femaleSpeed: Double {
        didSet { defaults.set(femaleSpeed, forKey: "femaleSpeed") }
    }
    @Published public var maleSpeed: Double {
        didSet { defaults.set(maleSpeed, forKey: "maleSpeed") }
    }
    @Published public var narratorSpeed: Double {
        didSet { defaults.set(narratorSpeed, forKey: "narratorSpeed") }
    }
    
    // Subtitle toggles
    @Published public var voiceActionHintsEnabled: Bool {
        didSet { defaults.set(voiceActionHintsEnabled, forKey: "voiceActionHintsEnabled") }
    }
    
    @Published public var speakSpeakerNames: Bool {
        didSet { defaults.set(speakSpeakerNames, forKey: "speakSpeakerNames") }
    }
    
    @Published public var requireCyrillicSubtitles: Bool {
        didSet { defaults.set(requireCyrillicSubtitles, forKey: "requireCyrillicSubtitles") }
    }
    
    @Published public var requireSpeakerColon: Bool {
        didSet { defaults.set(requireSpeakerColon, forKey: "requireSpeakerColon") }
    }
    
    @Published public var softenProfanity: Bool {
        didSet { defaults.set(softenProfanity, forKey: "softenProfanity") }
    }
    
    @Published public var profanityFilterLevel: ProfanityFilterLevel {
        didSet { defaults.set(profanityFilterLevel.rawValue, forKey: "profanityFilterLevel") }
    }
    
    @Published public var aiRephraseEnabled: Bool {
        didSet { defaults.set(aiRephraseEnabled, forKey: "aiRephraseEnabled") }
    }
    
    @Published public var aiRephraseStrength: AIRephraseStrength {
        didSet { defaults.set(aiRephraseStrength.rawValue, forKey: "aiRephraseStrength") }
    }
    
    @Published public var aiRephraseModel: String {
        didSet { defaults.set(aiRephraseModel, forKey: "aiRephraseModel") }
    }
    
    @Published public var aiRephraseProvider: AIRephraseProvider {
        didSet { defaults.set(aiRephraseProvider.rawValue, forKey: "aiRephraseProvider") }
    }
    
    @Published public var aiRephraseBaseURL: String {
        didSet { defaults.set(aiRephraseBaseURL, forKey: "aiRephraseBaseURL") }
    }
    
    @Published public var aiRephraseCustomApiKey: String {
        didSet { defaults.set(aiRephraseCustomApiKey, forKey: "aiRephraseCustomApiKey") }
    }
    
    @Published public var aiRephraseCustomModel: String {
        didSet { defaults.set(aiRephraseCustomModel, forKey: "aiRephraseCustomModel") }
    }
    
    @Published public var aiRephraseTimeoutSeconds: Double {
        didSet { defaults.set(aiRephraseTimeoutSeconds, forKey: "aiRephraseTimeoutSeconds") }
    }
    
    @Published public var customPronunciationDict: String {
        didSet {
            defaults.set(customPronunciationDict, forKey: "customPronunciationDict")
            RussianPronunciationFixer.setCustomDictionary(customPronunciationDict)
        }
    }
    
    @Published public var allowCloudFallbackToLocal: Bool {
        didSet { defaults.set(allowCloudFallbackToLocal, forKey: "allowCloudFallbackToLocal") }
    }
    
    @Published public var cloudFallbackLocalModel: LocalFallbackModel {
        didSet { defaults.set(cloudFallbackLocalModel.rawValue, forKey: "cloudFallbackLocalModel") }
    }
    
    @Published public var masterVolume: Double {
        didSet { defaults.set(masterVolume, forKey: "masterVolume") }
    }
    
    @Published public var muteRemotePlay: Bool {
        didSet { defaults.set(muteRemotePlay, forKey: "muteRemotePlay") }
    }
    
    @Published public var remotePlayVolume: Double {
        didSet { defaults.set(remotePlayVolume, forKey: "remotePlayVolume") }
    }
    
    @Published public var closedLidMode: Bool {
        didSet { defaults.set(closedLidMode, forKey: "closedLidMode") }
    }
    
    @Published public var showMenuBarIcon: Bool {
        didSet { defaults.set(showMenuBarIcon, forKey: "showMenuBarIcon") }
    }
    
    @Published public var launchInMiniMode: Bool {
        didSet { defaults.set(launchInMiniMode, forKey: "launchInMiniMode") }
    }
    
    @Published public var floatingHUDAllSpaces: Bool {
        didSet { defaults.set(floatingHUDAllSpaces, forKey: "floatingHUDAllSpaces") }
    }
    
    @Published public var captureFPS: Int {
        didSet { defaults.set(captureFPS, forKey: "captureFPS") }
    }
    
    // Subtitle Region of Interest (ROI) toggle & bounds
    @Published public var roiEnabled: Bool {
        didSet { defaults.set(roiEnabled, forKey: "roiEnabled") }
    }
    
    // ROI Settings (normalized 0.0 .. 1.0 in Vision space where (0,0) is bottom-left)
    @Published public var roiXMin: Double {
        didSet { defaults.set(roiXMin, forKey: "roiXMin") }
    }
    @Published public var roiXMax: Double {
        didSet { defaults.set(roiXMax, forKey: "roiXMax") }
    }
    @Published public var roiYMin: Double {
        didSet { defaults.set(roiYMin, forKey: "roiYMin") }
    }
    @Published public var roiYMax: Double {
        didSet { defaults.set(roiYMax, forKey: "roiYMax") }
    }
    
    @Published public var savedROIPresets: [ROIPreset] = [] {
        didSet {
            if let data = try? JSONEncoder().encode(savedROIPresets) {
                defaults.set(data, forKey: "savedROIPresets")
            }
        }
    }
    
    // System Voice Selection (Fallback)
    @Published public var femaleVoiceID: String {
        didSet { defaults.set(femaleVoiceID, forKey: "femaleVoiceID") }
    }
    @Published public var femalePitch: Double {
        didSet { defaults.set(femalePitch, forKey: "femalePitch") }
    }
    
    @Published public var maleVoiceID: String {
        didSet { defaults.set(maleVoiceID, forKey: "maleVoiceID") }
    }
    @Published public var malePitch: Double {
        didSet { defaults.set(malePitch, forKey: "malePitch") }
    }
    
    @Published public var narratorVoiceID: String {
        didSet { defaults.set(narratorVoiceID, forKey: "narratorVoiceID") }
    }
    @Published public var narratorPitch: Double {
        didSet { defaults.set(narratorPitch, forKey: "narratorPitch") }
    }
    
    public init() {
        self.useSileroNeuralTTS = defaults.object(forKey: "useSileroNeuralTTS") as? Bool ?? false
        
        let savedMode = defaults.string(forKey: "multiSpeakerMode") ?? MultiSpeakerMode.stereoPan.rawValue
        self.multiSpeakerMode = MultiSpeakerMode(rawValue: savedMode) ?? .stereoPan
        self.stereoPanWidth = defaults.object(forKey: "stereoPanWidth") as? Double ?? 0.65
        
        self.sileroFemaleSpeaker = defaults.string(forKey: "sileroFemaleSpeaker") ?? "kseniya"
        self.sileroMaleSpeaker = defaults.string(forKey: "sileroMaleSpeaker") ?? "aidar"
        self.sileroNarratorSpeaker = defaults.string(forKey: "sileroNarratorSpeaker") ?? "eugene"
        
        let rawQwenTemp = defaults.object(forKey: "qwen3Temperature") as? Double ?? 0.72
        self.qwen3Temperature = rawQwenTemp < 0.55 ? 0.72 : min(1.00, rawQwenTemp)
        let rawQwenTopP = defaults.object(forKey: "qwen3TopP") as? Double ?? 0.88
        self.qwen3TopP = rawQwenTopP < 0.70 ? 0.88 : min(1.00, rawQwenTopP)
        let savedQwenStyle = defaults.string(forKey: "qwen3Instruct") ?? "calm"
        if ["calm", "deep", "lively"].contains(savedQwenStyle) {
            self.qwen3Instruct = savedQwenStyle
        } else {
            self.qwen3Instruct = "calm"
        }
        self.edgeRatePercent = defaults.object(forKey: "edgeRatePercent") as? Int ?? 0
        self.edgePitchHz = defaults.object(forKey: "edgePitchHz") as? Int ?? 0
        self.sileroTrailPadMs = defaults.object(forKey: "sileroTrailPadMs") as? Int ?? 35
        
        self.geminiApiKey = defaults.string(forKey: "geminiApiKey") ?? ""
        let savedModel = defaults.string(forKey: "geminiModel") ?? "gemini-3.8-live"
        if savedModel == "gemini-2.0-flash" || savedModel == "gemini-2.5-flash" || savedModel.isEmpty {
            self.geminiModel = "gemini-3.8-live"
        } else {
            self.geminiModel = savedModel
        }
        
        self.femaleSpeed = defaults.object(forKey: "femaleSpeed") as? Double ?? 1.0
        self.maleSpeed = defaults.object(forKey: "maleSpeed") as? Double ?? 1.0
        self.narratorSpeed = defaults.object(forKey: "narratorSpeed") as? Double ?? 1.05
        
        self.voiceActionHintsEnabled = defaults.object(forKey: "voiceActionHintsEnabled") as? Bool ?? false
        self.speakSpeakerNames = defaults.object(forKey: "speakSpeakerNames") as? Bool ?? false
        self.requireCyrillicSubtitles = defaults.object(forKey: "requireCyrillicSubtitles") as? Bool ?? true
        self.requireSpeakerColon = defaults.object(forKey: "requireSpeakerColon") as? Bool ?? true
        self.softenProfanity = defaults.object(forKey: "softenProfanity") as? Bool ?? true
        if let rawLevel = defaults.string(forKey: "profanityFilterLevel"),
           let parsedLevel = ProfanityFilterLevel(rawValue: rawLevel) {
            self.profanityFilterLevel = parsedLevel
        } else {
            self.profanityFilterLevel = .standard
        }
        self.aiRephraseEnabled = defaults.object(forKey: "aiRephraseEnabled") as? Bool ?? true
        if let rawStrength = defaults.string(forKey: "aiRephraseStrength"),
           let parsedStrength = AIRephraseStrength(rawValue: rawStrength) {
            self.aiRephraseStrength = parsedStrength
        } else {
            self.aiRephraseStrength = .light
        }
        self.aiRephraseModel = defaults.string(forKey: "aiRephraseModel") ?? "gemini-3.5-flash-lite"
        if let rawProv = defaults.string(forKey: "aiRephraseProvider"),
           let parsedProv = AIRephraseProvider(rawValue: rawProv) {
            self.aiRephraseProvider = parsedProv
        } else {
            self.aiRephraseProvider = .gemini
        }
        self.aiRephraseBaseURL = defaults.string(forKey: "aiRephraseBaseURL") ?? "http://127.0.0.1:1234/v1"
        self.aiRephraseCustomApiKey = defaults.string(forKey: "aiRephraseCustomApiKey") ?? ""
        self.aiRephraseCustomModel = defaults.string(forKey: "aiRephraseCustomModel") ?? "google/gemma-4-e4b"
        let savedTimeout = defaults.double(forKey: "aiRephraseTimeoutSeconds")
        self.aiRephraseTimeoutSeconds = savedTimeout > 0 ? savedTimeout : 1.0
        let savedDict = defaults.string(forKey: "customPronunciationDict") ?? ""
        self.customPronunciationDict = savedDict
        RussianPronunciationFixer.setCustomDictionary(savedDict)
        self.allowCloudFallbackToLocal = defaults.object(forKey: "allowCloudFallbackToLocal") as? Bool ?? false
        if let rawFallback = defaults.string(forKey: "cloudFallbackLocalModel"),
           let parsedFallback = LocalFallbackModel(rawValue: rawFallback) {
            self.cloudFallbackLocalModel = parsedFallback
        } else {
            self.cloudFallbackLocalModel = .silero
        }
        self.masterVolume = defaults.object(forKey: "masterVolume") as? Double ?? 1.0
        self.muteRemotePlay = defaults.object(forKey: "muteRemotePlay") as? Bool ?? true
        self.remotePlayVolume = defaults.object(forKey: "remotePlayVolume") as? Double ?? 1.0
        self.closedLidMode = defaults.object(forKey: "closedLidMode") as? Bool ?? true
        self.showMenuBarIcon = defaults.object(forKey: "showMenuBarIcon") as? Bool ?? true
        self.launchInMiniMode = defaults.object(forKey: "launchInMiniMode") as? Bool ?? false
        self.floatingHUDAllSpaces = defaults.object(forKey: "floatingHUDAllSpaces") as? Bool ?? false
        self.captureFPS = defaults.object(forKey: "captureFPS") as? Int ?? 10
        self.roiEnabled = defaults.object(forKey: "roiEnabled") as? Bool ?? true
        
        self.roiXMin = defaults.object(forKey: "roiXMin") as? Double ?? 0.15
        self.roiXMax = defaults.object(forKey: "roiXMax") as? Double ?? 0.85
        self.roiYMin = defaults.object(forKey: "roiYMin") as? Double ?? 0.02
        self.roiYMax = defaults.object(forKey: "roiYMax") as? Double ?? 0.22
        
        if let data = defaults.data(forKey: "savedROIPresets"),
           let decoded = try? JSONDecoder().decode([ROIPreset].self, from: data) {
            self.savedROIPresets = decoded
        }
        
        let savedFemale = defaults.string(forKey: "femaleVoiceID") ?? ""
        if !savedFemale.isEmpty {
            self.femaleVoiceID = savedFemale
        } else {
            self.femaleVoiceID = "com.apple.voice.enhanced.ru-RU.Milena"
        }
        self.femalePitch = defaults.object(forKey: "femalePitch") as? Double ?? 1.05
        
        let savedMale = defaults.string(forKey: "maleVoiceID") ?? ""
        if !savedMale.isEmpty {
            self.maleVoiceID = savedMale
        } else {
            self.maleVoiceID = "com.apple.voice.enhanced.ru-RU.Yuri"
        }
        self.malePitch = defaults.object(forKey: "malePitch") as? Double ?? 0.65
        
        let savedNarrator = defaults.string(forKey: "narratorVoiceID") ?? ""
        if !savedNarrator.isEmpty {
            self.narratorVoiceID = savedNarrator
        } else {
            self.narratorVoiceID = "com.apple.voice.enhanced.ru-RU.Yuri"
        }
        self.narratorPitch = defaults.object(forKey: "narratorPitch") as? Double ?? 0.75
    }
    
    public func applyStandardPreset() {
        let allVoices = AVSpeechSynthesisVoice.speechVoices().filter { $0.language.starts(with: "ru") }
        let female = allVoices.first(where: { $0.gender == .female && ($0.quality == .enhanced || $0.quality == .premium) })
            ?? allVoices.first(where: { $0.gender == .female })
        let male = allVoices.first(where: { $0.gender == .male && ($0.quality == .enhanced || $0.quality == .premium) })
            ?? allVoices.first(where: { $0.gender == .male })
            
        femaleVoiceID = female?.identifier ?? "com.apple.voice.enhanced.ru-RU.Milena"
        maleVoiceID = male?.identifier ?? "com.apple.voice.enhanced.ru-RU.Yuri"
        narratorVoiceID = male?.identifier ?? "com.apple.voice.enhanced.ru-RU.Yuri"
    }
    
    public func applyPiperPreset() {
        femaleVoiceID = "silero:piper:irina"
        maleVoiceID = "silero:piper:denis"
        narratorVoiceID = "silero:piper:dmitri"
    }
    
    public func applySileroPreset() {
        femaleVoiceID = "silero:v5:xenia"
        maleVoiceID = "silero:v5:aidar"
        narratorVoiceID = "silero:v5:aidar"
    }
    
    public func applyGeminiPreset() {
        geminiModel = "gemini-3.8-live"
        femaleVoiceID = "gemini:Kore"
        maleVoiceID = "gemini:Puck"
        narratorVoiceID = "gemini:Charon"
    }
    
    public func applyEdgePreset() {
        femaleVoiceID = "edge:svetlana"
        maleVoiceID = "edge:dmitry"
        narratorVoiceID = "edge:dmitry"
    }
    
    public func applyQwen3Preset() {
        femaleVoiceID = "qwen3:serena"
        maleVoiceID = "qwen3:ryan"
        narratorVoiceID = "qwen3:ryan"
    }

    public func applyQwen3_17BPreset() {
        femaleVoiceID = "qwen3_17b:female"
        maleVoiceID = "qwen3_17b:male"
        narratorVoiceID = "qwen3_17b:male"
    }

    public func applyChatterboxPreset() {
        femaleVoiceID = "chatterbox:female"
        maleVoiceID = "chatterbox:male"
        narratorVoiceID = "chatterbox:male"
    }

    public func applyFishPreset() {
        femaleVoiceID = "fish:female"
        maleVoiceID = "fish:male"
        narratorVoiceID = "fish:male"
    }

    public func applyVoxCPMPreset() {
        femaleVoiceID = "voxcpm:female"
        maleVoiceID = "voxcpm:male"
        narratorVoiceID = "voxcpm:male"
    }
    
    public func saveCurrentROIPreset(name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if let idx = savedROIPresets.firstIndex(where: { $0.name.localizedCaseInsensitiveCompare(trimmed) == .orderedSame }) {
            savedROIPresets[idx].xMin = roiXMin
            savedROIPresets[idx].xMax = roiXMax
            savedROIPresets[idx].yMin = roiYMin
            savedROIPresets[idx].yMax = roiYMax
        } else {
            let preset = ROIPreset(name: trimmed, xMin: roiXMin, xMax: roiXMax, yMin: roiYMin, yMax: roiYMax)
            savedROIPresets.append(preset)
        }
    }
    
    public func applyROIPreset(_ preset: ROIPreset) {
        roiXMin = preset.xMin
        roiXMax = preset.xMax
        roiYMin = preset.yMin
        roiYMax = preset.yMax
        roiEnabled = true
    }
    
    public func deleteROIPreset(id: UUID) {
        savedROIPresets.removeAll { $0.id == id }
    }
    
    public func updateROIPreset(id: UUID, name: String, updateRegionToCurrent: Bool) {
        guard let idx = savedROIPresets.firstIndex(where: { $0.id == id }) else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            savedROIPresets[idx].name = trimmed
        }
        if updateRegionToCurrent {
            savedROIPresets[idx].xMin = roiXMin
            savedROIPresets[idx].xMax = roiXMax
            savedROIPresets[idx].yMin = roiYMin
            savedROIPresets[idx].yMax = roiYMax
        }
    }
    
    public func resetToDefaults() {
        applyPiperPreset()
        multiSpeakerMode = .stereoPan
        stereoPanWidth = 0.65
        sileroFemaleSpeaker = "kseniya"
        sileroMaleSpeaker = "aidar"
        sileroNarratorSpeaker = "eugene"
        
        femaleSpeed = 1.0
        maleSpeed = 1.0
        narratorSpeed = 1.05
        
        voiceActionHintsEnabled = false
        speakSpeakerNames = false
        requireCyrillicSubtitles = true
        allowCloudFallbackToLocal = false
        cloudFallbackLocalModel = .silero
        masterVolume = 0.90
        captureFPS = 10
        roiEnabled = true
        
        roiXMin = 0.15
        roiXMax = 0.85
        roiYMin = 0.02
        roiYMax = 0.22
        
        femalePitch = 1.05
        malePitch = 0.65
        narratorPitch = 0.75
    }
}
