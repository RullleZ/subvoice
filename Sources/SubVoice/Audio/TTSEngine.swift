import Foundation
import AVFoundation
#if canImport(AppKit)
import AppKit
#endif
#if canImport(UIKit)
import UIKit
#endif

public protocol TTSEngineDelegate: AnyObject, Sendable {
    func ttsEngineDidStartSpeaking(text: String, role: SubtitleRole)
    func ttsEngineDidFinishSpeaking(text: String)
    func ttsEngineQueueDidChange(count: Int)
    func ttsEngineDidEncounterError(_ message: String)
}

public struct VoiceOption: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let engine: String
    public let gender: String
    public let isEnhanced: Bool
    
    public var displayName: String {
        let enh = isEnhanced ? " (Улучшенный)" : ""
        let icon: String
        switch engine {
        case "Gemini": icon = "✨ [Gemini Live]"
        case "Qwen3": icon = "🧠 [Qwen3 MLX]"
        case "Edge": icon = "☁️ [Edge TTS]"
        case "Piper": icon = "🎙️ [Piper]"
        case "Silero": icon = "🔥 [Silero]"
        default:
#if os(iOS)
            icon = "🍏 [iOS]"
#else
            icon = "🍏 [macOS]"
#endif
        }
        return "\(icon) \(name)\(enh)"
    }
}

public final class TTSEngine: NSObject, AVSpeechSynthesizerDelegate, @unchecked Sendable {
    public weak var delegate: TTSEngineDelegate?
    
    // Engine & Multi-speaker settings
    public var useSileroNeuralTTS: Bool = true
    public var multiSpeakerMode: MultiSpeakerMode = .stereoPan
    public var stereoPanWidth: Float = 0.65
    
    // Gemini Live Cloud settings
    public var geminiApiKey: String = ""
    public var geminiModel: String = "gemini-3.8-flash-lite-tts"
    public var allowCloudFallbackToLocal: Bool = false
    public var cloudFallbackLocalModel: LocalFallbackModel = .silero
    public var softenProfanity: Bool = true
    public var profanityFilterLevel: ProfanityFilterLevel = .standard
    public var aiRephraseEnabled: Bool = false
    public var aiRephraseStrength: AIRephraseStrength = .light
    public var aiRephraseModel: String = "gemini-3.5-flash-lite"
    public var aiRephraseProvider: AIRephraseProvider = .gemini
    public var aiRephraseBaseURL: String = "http://127.0.0.1:1234/v1"
    public var aiRephraseCustomApiKey: String = ""
    public var aiRephraseCustomModel: String = "google/gemma-4-e4b"
    public var aiRephraseTimeoutSeconds: Double = 1.0
    
    // Silero Speakers
    public var sileroFemaleSpeaker: String = "kseniya"
    public var sileroMaleSpeaker: String = "aidar"
    public var sileroNarratorSpeaker: String = "eugene"
    
    // Engine tuning parameters
    public var qwen3Temperature: Double = 0.72
    public var qwen3TopP: Double = 0.88
    public var qwen3Instruct: String = "calm"
    public var edgeRatePercent: Int = 0
    public var edgePitchHz: Int = 0
    public var sileroTrailPadMs: Int = 35
    
    // Independent Voice Speeds (0.7 .. 1.6)
    public var femaleSpeed: Float = 1.0
    public var maleSpeed: Float = 1.0
    public var narratorSpeed: Float = 1.05
    
    public var femaleConfig: VoiceRoleConfig = .defaultFemale
    public var maleConfig: VoiceRoleConfig = .defaultMale
    public var narratorConfig: VoiceRoleConfig = .defaultNarrator
    
    public var femaleVoiceID: String = ""
    public var maleVoiceID: String = ""
    public var narratorVoiceID: String = ""
    
    public var masterVolume: Float = 1.0 {
        didSet {
            SpatialAudioPlayer.shared.setMasterVolume(masterVolume)
        }
    }
    public var speakSpeakerNames: Bool = false
    
    private let synthesizer = AVSpeechSynthesizer()
    private var allRussianVoices: [AVSpeechSynthesisVoice] = []
    
    // MARK: - Per-Channel Non-Interrupting Pipeline (Prefetch + Complete Playback)
    private var channelTailTasks: [AudioChannel: Task<Void, Never>] = [:]
    private var sequentialTailTask: Task<Void, Never>? = nil
    private var activeQueueCount: Int = 0
    private var stopGeneration: Int = 0
    private var recentEnqueuedTexts: [(text: String, timestamp: Date)] = []
    private let postRephraseDeduplicator = Deduplicator(historyRetentionSeconds: 14.0)
    private let queueLock = NSLock()
    
    public override init() {
        super.init()
#if os(iOS)
        configureAudioSessionForIOS()
        synthesizer.usesApplicationAudioSession = false
#endif
        synthesizer.delegate = self
        reloadVoices()
        
#if os(macOS)
        // Warm up Silero in background
        Task {
            await SileroBridge.shared.ensureServerRunning()
        }
#endif
    }
    
    public func reloadVoices() {
        allRussianVoices = AVSpeechSynthesisVoice.speechVoices().filter { $0.language.starts(with: "ru") }
        
        let maleVoice = allRussianVoices.first(where: { $0.gender == .male })
        if let male = maleVoice {
            if maleVoiceID.isEmpty { maleVoiceID = male.identifier }
            if narratorVoiceID.isEmpty { narratorVoiceID = male.identifier }
        }
        let femaleVoice = allRussianVoices.first(where: { $0.gender == .female }) ?? allRussianVoices.first
        if let female = femaleVoice, femaleVoiceID.isEmpty {
            femaleVoiceID = female.identifier
        }
    }
    
    public func getAvailableRussianVoices() -> [VoiceOption] {
        return allRussianVoices.map { v in
            let genderStr: String
            switch v.gender {
            case .male: genderStr = "Мужской"
            case .female: genderStr = "Женский"
            default: genderStr = "Унисекс"
            }
            return VoiceOption(
                id: v.identifier,
                name: v.name,
                engine: "macOS",
                gender: genderStr,
                isEnhanced: v.quality == .enhanced || v.quality == .premium
            )
        }
    }
    
    public func getFemaleVoiceOptions() -> [VoiceOption] {
        var options: [VoiceOption] = [
            VoiceOption(id: "edge:svetlana", name: "Светлана (Edge Neural Стриминг)", engine: "Edge", gender: "Женский", isEnhanced: true),
            VoiceOption(id: "qwen3:serena", name: "Русский женский (Qwen3 0.6B 8-bit MLX)", engine: "Qwen3", gender: "Женский", isEnhanced: true),
            VoiceOption(id: "qwen3_17b:female", name: "Русский женский (Qwen3 1.7B 8-bit MLX)", engine: "Qwen3 1.7B", gender: "Женский", isEnhanced: true),
            VoiceOption(id: "chatterbox:female", name: "Русский женский (Chatterbox Multilingual MLX)", engine: "Chatterbox", gender: "Женский", isEnhanced: true),
            VoiceOption(id: "fish:female", name: "Русский женский (Fish Drama 3 4-bit MLX)", engine: "Fish", gender: "Женский", isEnhanced: true),
            VoiceOption(id: "voxcpm:female", name: "Русский женский (VoxCPM2 8-bit MLX)", engine: "VoxCPM2", gender: "Женский", isEnhanced: true),
            VoiceOption(id: "gemini:Kore", name: "Коре (Gemini • Все модели • Выразительный)", engine: "Gemini", gender: "Женский", isEnhanced: true),
            VoiceOption(id: "gemini:Aoede", name: "Аэда (Gemini • Все модели • Бархатный)", engine: "Gemini", gender: "Женский", isEnhanced: true),
            VoiceOption(id: "gemini:Leda", name: "Леда (Gemini • Все модели • Мягкий)", engine: "Gemini", gender: "Женский", isEnhanced: true),
            VoiceOption(id: "silero:v5:xenia", name: "Ксения (Silero v5.4 Студийный 48kHz)", engine: "Silero", gender: "Женский", isEnhanced: true),
            VoiceOption(id: "silero:v5:baya", name: "Бая (Silero v5.4 HD 48kHz)", engine: "Silero", gender: "Женский", isEnhanced: true),
            VoiceOption(id: "silero:piper:irina", name: "Ирина (Piper Нейросеть)", engine: "Piper", gender: "Женский", isEnhanced: true),
            VoiceOption(id: "silero:v5:kseniya", name: "Ксения Классик (Silero v5.4)", engine: "Silero", gender: "Женский", isEnhanced: true),
            VoiceOption(id: "silero:kseniya", name: "Ксения (Silero v4)", engine: "Silero", gender: "Женский", isEnhanced: true),
            VoiceOption(id: "silero:baya", name: "Бая (Silero v4)", engine: "Silero", gender: "Женский", isEnhanced: true),
            VoiceOption(id: "silero:xenia", name: "Ксения v2 (Silero v4)", engine: "Silero", gender: "Женский", isEnhanced: true)
        ]
        
        let systemFemale = allRussianVoices.filter { $0.gender == .female }
        let otherSystem = allRussianVoices.filter { $0.gender != .female }
        
        for v in systemFemale {
            options.append(VoiceOption(
                id: v.identifier,
                name: v.name,
                engine: "macOS",
                gender: "Женский",
                isEnhanced: v.quality == .enhanced || v.quality == .premium
            ))
        }
        for v in otherSystem {
            options.append(VoiceOption(
                id: v.identifier,
                name: "\(v.name) (\(v.gender == .male ? "Мужской" : "Унисекс"))",
                engine: "macOS",
                gender: v.gender == .male ? "Мужской" : "Унисекс",
                isEnhanced: v.quality == .enhanced || v.quality == .premium
            ))
        }
        return options
    }
    
    public func getMaleVoiceOptions() -> [VoiceOption] {
        var options: [VoiceOption] = [
            VoiceOption(id: "edge:dmitry", name: "Дмитрий (Edge Neural Стриминг)", engine: "Edge", gender: "Мужской", isEnhanced: true),
            VoiceOption(id: "qwen3:ryan", name: "Русский мужской (Qwen3 0.6B 8-bit MLX)", engine: "Qwen3", gender: "Мужской", isEnhanced: true),
            VoiceOption(id: "qwen3_17b:male", name: "Русский мужской (Qwen3 1.7B 8-bit MLX)", engine: "Qwen3 1.7B", gender: "Мужской", isEnhanced: true),
            VoiceOption(id: "chatterbox:male", name: "Русский мужской (Chatterbox Multilingual MLX)", engine: "Chatterbox", gender: "Мужской", isEnhanced: true),
            VoiceOption(id: "fish:male", name: "Русский мужской (Fish Drama 3 4-bit MLX)", engine: "Fish", gender: "Мужской", isEnhanced: true),
            VoiceOption(id: "voxcpm:male", name: "Русский мужской (VoxCPM2 8-bit MLX)", engine: "VoxCPM2", gender: "Мужской", isEnhanced: true),
            VoiceOption(id: "gemini:Puck", name: "Пак (Gemini • Все модели • Живой дубляж)", engine: "Gemini", gender: "Мужской", isEnhanced: true),
            VoiceOption(id: "gemini:Charon", name: "Харон (Gemini • Все модели • Кинематографичный)", engine: "Gemini", gender: "Мужской", isEnhanced: true),
            VoiceOption(id: "gemini:Fenrir", name: "Фенрир (Gemini • Все модели • Напористый)", engine: "Gemini", gender: "Мужской", isEnhanced: true),
            VoiceOption(id: "silero:v5:aidar", name: "Айдар (Silero v5.4 Студийный 48kHz)", engine: "Silero", gender: "Мужской", isEnhanced: true),
            VoiceOption(id: "silero:piper:dmitri", name: "Дмитрий (Piper Аудиокнига)", engine: "Piper", gender: "Мужской", isEnhanced: true),
            VoiceOption(id: "silero:piper:denis", name: "Денис (Piper Нейросеть)", engine: "Piper", gender: "Мужской", isEnhanced: true),
            VoiceOption(id: "silero:piper:ruslan", name: "Руслан (Piper Нейросеть)", engine: "Piper", gender: "Мужской", isEnhanced: true),
            VoiceOption(id: "silero:aidar", name: "Айдар (Silero v4)", engine: "Silero", gender: "Мужской", isEnhanced: true),
            VoiceOption(id: "silero:eugene", name: "Евгений (Silero v4)", engine: "Silero", gender: "Мужской", isEnhanced: true)
        ]
        
        let systemMale = allRussianVoices.filter { $0.gender == .male }
        let otherSystem = allRussianVoices.filter { $0.gender != .male }
        
        for v in systemMale {
            options.append(VoiceOption(
                id: v.identifier,
                name: v.name,
                engine: "macOS",
                gender: "Мужской",
                isEnhanced: v.quality == .enhanced || v.quality == .premium
            ))
        }
        for v in otherSystem {
            options.append(VoiceOption(
                id: v.identifier,
                name: "\(v.name) (\(v.gender == .female ? "Женский" : "Унисекс"))",
                engine: "macOS",
                gender: v.gender == .female ? "Женский" : "Унисекс",
                isEnhanced: v.quality == .enhanced || v.quality == .premium
            ))
        }
        return options
    }
    
    public func getNarratorVoiceOptions() -> [VoiceOption] {
        var options: [VoiceOption] = [
            VoiceOption(id: "edge:dmitry", name: "Дмитрий (Edge Neural Стриминг)", engine: "Edge", gender: "Мужской", isEnhanced: true),
            VoiceOption(id: "qwen3:ryan", name: "Русский мужской (Qwen3 0.6B 8-bit MLX)", engine: "Qwen3", gender: "Мужской", isEnhanced: true),
            VoiceOption(id: "qwen3_17b:male", name: "Русский диктор (Qwen3 1.7B 8-bit MLX)", engine: "Qwen3 1.7B", gender: "Мужской", isEnhanced: true),
            VoiceOption(id: "chatterbox:male", name: "Русский диктор (Chatterbox Multilingual MLX)", engine: "Chatterbox", gender: "Мужской", isEnhanced: true),
            VoiceOption(id: "fish:male", name: "Русский диктор (Fish Drama 3 4-bit MLX)", engine: "Fish", gender: "Мужской", isEnhanced: true),
            VoiceOption(id: "voxcpm:male", name: "Русский диктор (VoxCPM2 8-bit MLX)", engine: "VoxCPM2", gender: "Мужской", isEnhanced: true),
            VoiceOption(id: "gemini:Charon", name: "Харон (Gemini • Все модели • Кинематографичный диктор)", engine: "Gemini", gender: "Мужской", isEnhanced: true),
            VoiceOption(id: "gemini:Orus", name: "Орус (Gemini • Все модели • Чёткий диктор)", engine: "Gemini", gender: "Мужской", isEnhanced: true),
            VoiceOption(id: "gemini:Algenib", name: "Алгениб (Gemini • Все модели • Характерный диктор)", engine: "Gemini", gender: "Мужской", isEnhanced: true),
            VoiceOption(id: "silero:piper:dmitri", name: "Дмитрий (Piper Аудиокнига)", engine: "Piper", gender: "Мужской", isEnhanced: true),
            VoiceOption(id: "silero:v5:aidar", name: "Айдар (Silero v5.4 HD 48kHz)", engine: "Silero", gender: "Мужской", isEnhanced: true),
            VoiceOption(id: "silero:piper:denis", name: "Денис (Piper Нейросеть)", engine: "Piper", gender: "Мужской", isEnhanced: true),
            VoiceOption(id: "silero:piper:ruslan", name: "Руслан (Piper Нейросеть)", engine: "Piper", gender: "Мужской", isEnhanced: true),
            VoiceOption(id: "silero:eugene", name: "Евгений (Silero v4 Диктор)", engine: "Silero", gender: "Мужской", isEnhanced: true),
            VoiceOption(id: "silero:aidar", name: "Айдар (Silero v4)", engine: "Silero", gender: "Мужской", isEnhanced: true)
        ]
        
        let systemMale = allRussianVoices.filter { $0.gender == .male }
        let systemFemale = allRussianVoices.filter { $0.gender == .female }
        
        for v in systemMale {
            options.append(VoiceOption(
                id: v.identifier,
                name: "\(v.name) (Мужской)",
                engine: "macOS",
                gender: "Мужской",
                isEnhanced: v.quality == .enhanced || v.quality == .premium
            ))
        }
        for v in systemFemale {
            options.append(VoiceOption(
                id: v.identifier,
                name: "\(v.name) (Женский)",
                engine: "macOS",
                gender: "Женский",
                isEnhanced: v.quality == .enhanced || v.quality == .premium
            ))
        }
        return options
    }
    
    public var hasInstalledMaleVoice: Bool {
        return allRussianVoices.contains { $0.gender == .male }
    }
    
    public func openSystemVoiceSettings() {
#if os(macOS)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.universalaccess?TextToSpeech") {
            NSWorkspace.shared.open(url)
        }
#elseif os(iOS)
        if let url = URL(string: UIApplication.openSettingsURLString) {
            DispatchQueue.main.async {
                UIApplication.shared.open(url)
            }
        }
#endif
    }

#if os(iOS)
    private func configureAudioSessionForIOS() {
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try session.setActive(true)
        } catch {
            print("⚠️ [TTSEngine] Failed to configure iOS AVAudioSession: \(error.localizedDescription)")
        }
    }
#endif
    
    // MARK: - Multi-Speaker Routing
    public func speakMultiple(roles: [SubtitleRole]) {
        speakMultiple(subtitles: roles.map { StabilizedSubtitle(role: $0, isClean: false) })
    }
    
    public func speakMultiple(subtitles: [StabilizedSubtitle]) {
        guard !subtitles.isEmpty else { return }
        
        if subtitles.count == 1 {
            speak(role: subtitles[0].role, pan: 0.0, ocrIsClean: subtitles[0].isClean)
            return
        }
        
        switch multiSpeakerMode {
        case .mainCharactersOnly:
            let mainItems = subtitles.filter { $0.role.isMainCharacter }
            let targetItems = mainItems.isEmpty ? [subtitles[0]] : mainItems
            for (idx, item) in targetItems.enumerated() {
                let pan: Float = (idx == 0) ? -stereoPanWidth : stereoPanWidth
                speak(role: item.role, pan: pan, ocrIsClean: item.isClean)
            }
            
        case .stereoPan:
            // Prioritize main characters first, then secondary NPCs
            let sortedItems = subtitles.sorted { $0.role.isMainCharacter && !$1.role.isMainCharacter }
            let hasMain = sortedItems.contains { $0.role.isMainCharacter }
            
            let i1 = sortedItems[0]
            let i2 = sortedItems[1]
            
            var pan1: Float = -stereoPanWidth
            var pan2: Float = stereoPanWidth
            if case .femaleDialogue = i2.role, case .maleDialogue = i1.role {
                pan1 = stereoPanWidth
                pan2 = -stereoPanWidth
            }
            
            let vol1: Float = (hasMain && !i1.role.isMainCharacter) ? 0.55 : 1.0
            let vol2: Float = (hasMain && !i2.role.isMainCharacter) ? 0.55 : 1.0
            
            speakParallel(role: i1.role, pan: pan1, volumeMultiplier: vol1, ocrIsClean: i1.isClean)
            speakParallel(role: i2.role, pan: pan2, volumeMultiplier: vol2, ocrIsClean: i2.isClean)
            
            // Queue any additional speakers sequentially so nothing is dropped
            if sortedItems.count > 2 {
                for extra in sortedItems.dropFirst(2) {
                    let extraVol: Float = (hasMain && !extra.role.isMainCharacter) ? 0.55 : 1.0
                    speak(role: extra.role, pan: 0.0, forceSequential: true, volumeMultiplier: extraVol, ocrIsClean: extra.isClean)
                }
            }
            
        case .sequential:
            for item in subtitles {
                speak(role: item.role, pan: 0.0, forceSequential: true, ocrIsClean: item.isClean)
            }
        }
    }
    
    public func speak(role: SubtitleRole, pan: Float = 0.0, forceSequential: Bool = false, volumeMultiplier: Float = 1.0, ocrIsClean: Bool = false) {
        let (textToSpeak, config, voiceID) = resolveContent(for: role)
        guard config.isEnabled, !textToSpeak.isEmpty else { return }
        
        let channel = resolveChannel(for: role)
        let baseSpeed = resolveSpeed(for: role)
        let fallbackGender = roleFallbackGender(for: role)
        let useSequential = forceSequential || (multiSpeakerMode == .sequential)
        
        queueLock.lock()
        let now = Date()
        recentEnqueuedTexts.removeAll { now.timeIntervalSince($0.timestamp) > 3.0 }
        if recentEnqueuedTexts.contains(where: { $0.text == textToSpeak }) {
            queueLock.unlock()
            return
        }
        recentEnqueuedTexts.append((text: textToSpeak, timestamp: now))
        if recentEnqueuedTexts.count > 12 {
            recentEnqueuedTexts.removeFirst(recentEnqueuedTexts.count - 12)
        }
        
        let runStopGen = stopGeneration
        let prevTask: Task<Void, Never>? = useSequential ? sequentialTailTask : channelTailTasks[channel]
        activeQueueCount += 1
        let currentCount = activeQueueCount
        // Keep speech speed strictly constant as chosen by user (no surprise +10% speed jumps!)
        let effectiveSpeed: Float = baseSpeed
        
        let playbackTask = Task { [weak self] in
            guard let self = self else { return }
            await self.prefetchAndPlayComplete(
                text: textToSpeak,
                role: role,
                voiceID: voiceID,
                channel: channel,
                pan: pan,
                speed: effectiveSpeed,
                volume: config.volume * self.masterVolume * volumeMultiplier,
                pitch: config.pitch,
                fallbackGender: fallbackGender,
                stopGen: runStopGen,
                waitForPrevious: prevTask,
                ocrIsClean: ocrIsClean
            )
            let rem = self.queueLock.withLock {
                self.activeQueueCount = max(0, self.activeQueueCount - 1)
                return self.activeQueueCount
            }
            self.delegate?.ttsEngineDidFinishSpeaking(text: textToSpeak)
            self.delegate?.ttsEngineQueueDidChange(count: rem)
        }
        
        if useSequential {
            sequentialTailTask = playbackTask
        }
        channelTailTasks[channel] = playbackTask
        queueLock.unlock()
        
        delegate?.ttsEngineQueueDidChange(count: currentCount)
    }
    
    private func speakParallel(role: SubtitleRole, pan: Float, volumeMultiplier: Float = 1.0, ocrIsClean: Bool = false) {
        speak(role: role, pan: pan, forceSequential: false, volumeMultiplier: volumeMultiplier, ocrIsClean: ocrIsClean)
    }
    
    /// Auditions a specific role in Settings
    public func testRole(_ roleType: RoleType, customText: String? = nil) {
        let sampleText: String
        let config: VoiceRoleConfig
        let role: SubtitleRole
        let channel: AudioChannel
        let speed: Float
        let voiceID: String
        let fallbackGender: AVSpeechSynthesisVoiceGender
        let fallbackPitch: Float
        
        let hasCustom = (customText?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
        
        switch roleType {
        case .female:
            sampleText = hasCustom ? customText! : "Это проверка женского голоса Лусии."
            config = femaleConfig
            role = .femaleDialogue(speaker: "Лусия", text: sampleText)
            channel = .female
            speed = femaleSpeed
            voiceID = femaleVoiceID
            fallbackGender = .female
            fallbackPitch = femaleConfig.pitch
            
        case .male:
            sampleText = hasCustom ? customText! : "Это проверка мужского голоса Джейсона."
            config = maleConfig
            role = .maleDialogue(speaker: "Джейсон", text: sampleText)
            channel = .male
            speed = maleSpeed
            voiceID = maleVoiceID
            fallbackGender = .male
            fallbackPitch = maleConfig.pitch
            
        case .narrator:
            sampleText = hasCustom ? customText! : "Следуйте за Джейсоном к туристическому центру."
            config = narratorConfig
            role = .actionHint(text: sampleText)
            channel = .narrator
            speed = narratorSpeed
            voiceID = narratorVoiceID
            fallbackGender = .male
            fallbackPitch = narratorConfig.pitch
        }
        
        let cleaned = SpeechCleaner.cleanForSpeech(sampleText, stripSpeaker: false)
        
        queueLock.lock()
        stopGeneration += 1
        let gen = stopGeneration
        channelTailTasks[channel] = nil
        queueLock.unlock()
        
        SpatialAudioPlayer.shared.stopChannel(channel)
        
        Task {
            await self.prefetchAndPlayComplete(
                text: cleaned,
                role: role,
                voiceID: voiceID,
                channel: channel,
                pan: 0.0,
                speed: speed,
                volume: config.volume * self.masterVolume,
                pitch: fallbackPitch,
                fallbackGender: fallbackGender,
                stopGen: gen,
                waitForPrevious: nil,
                checkPostRephraseDedup: false
            )
        }
    }
    
    public func stop() {
        queueLock.lock()
        stopGeneration += 1
        channelTailTasks.removeAll()
        sequentialTailTask = nil
        recentEnqueuedTexts.removeAll()
        activeQueueCount = 0
        queueLock.unlock()
        postRephraseDeduplicator.clear()
        
        SpatialAudioPlayer.shared.stopAll()
        DispatchQueue.main.async { [weak self] in
            self?.synthesizer.stopSpeaking(at: .immediate)
        }
        delegate?.ttsEngineQueueDidChange(count: 0)
    }
    
    // MARK: - Legacy Compatibility Queue Hook
    private func processQueue() {}
    
    // MARK: - AVSpeechSynthesizerDelegate (Fallback)
    private var systemSpeechContinuations: [CheckedContinuation<Void, Never>] = []
    
    public func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        queueLock.lock()
        let waiters = systemSpeechContinuations
        systemSpeechContinuations.removeAll()
        queueLock.unlock()
        for w in waiters { w.resume() }
        delegate?.ttsEngineDidFinishSpeaking(text: utterance.speechString)
    }
    
    public func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        queueLock.lock()
        let waiters = systemSpeechContinuations
        systemSpeechContinuations.removeAll()
        queueLock.unlock()
        for w in waiters { w.resume() }
        delegate?.ttsEngineDidFinishSpeaking(text: utterance.speechString)
    }
    
    // MARK: - Helpers
    private func resolveContent(for role: SubtitleRole) -> (String, VoiceRoleConfig, String) {
        let rawContent: String
        let config: VoiceRoleConfig
        let voiceID: String
        
        switch role {
        case .femaleDialogue(let speaker, let text):
            rawContent = speakSpeakerNames ? "\(speaker): \(text)" : text
            config = femaleConfig
            voiceID = femaleVoiceID
            
        case .maleDialogue(let speaker, let text):
            rawContent = speakSpeakerNames ? "\(speaker): \(text)" : text
            config = maleConfig
            voiceID = maleVoiceID
            
        case .actionHint(let text):
            rawContent = text
            config = narratorConfig
            voiceID = narratorVoiceID
        }
        
        var cleanedForSpeech = SpeechCleaner.cleanForSpeech(rawContent, stripSpeaker: !speakSpeakerNames)
        if softenProfanity {
            cleanedForSpeech = SpeechCleaner.softenProfanity(cleanedForSpeech, level: profanityFilterLevel)
        }
        return (cleanedForSpeech, config, voiceID)
    }
    
    private func defaultPiperSpeaker(for role: SubtitleRole) -> String {
        switch role {
        case .femaleDialogue: return "piper:irina"
        case .maleDialogue: return "piper:denis"
        case .actionHint: return "piper:dmitri"
        }
    }
    
    private final class StreamPlaybackState: @unchecked Sendable {
        private let lock = NSLock()
        private var playbackAllowed = false
        private var started = false
        private var buffer: [Data] = []
        private var streamStartHandler: (@Sendable () -> Void)?
        private var streamChunkHandler: (@Sendable (Data) -> Void)?
        
        func onChunk(_ chunk: Data) {
            lock.lock()
            if started, let writer = streamChunkHandler {
                lock.unlock()
                writer(chunk)
                return
            }
            if playbackAllowed, let starter = streamStartHandler, let writer = streamChunkHandler {
                started = true
                let prev = buffer
                buffer.removeAll()
                lock.unlock()
                starter()
                for c in prev { writer(c) }
                writer(chunk)
            } else {
                buffer.append(chunk)
                lock.unlock()
            }
        }
        
        func enablePlaybackAndFlush(
            startStream: @escaping @Sendable () -> Void,
            writeChunk: @escaping @Sendable (Data) -> Void
        ) {
            lock.lock()
            self.streamStartHandler = startStream
            self.streamChunkHandler = writeChunk
            self.playbackAllowed = true
            let shouldFlushNow = !started && !buffer.isEmpty
            let pending = shouldFlushNow ? buffer : []
            if shouldFlushNow {
                started = true
                buffer.removeAll()
            }
            lock.unlock()
            
            if shouldFlushNow {
                startStream()
                for c in pending { writeChunk(c) }
            }
        }
        
        func hasStarted() -> Bool {
            lock.lock()
            let res = started
            lock.unlock()
            return res
        }
    }
    
    private func isNotStopped(_ stopGen: Int) -> Bool {
        queueLock.lock()
        let ok = (stopGeneration == stopGen)
        queueLock.unlock()
        return ok
    }
    
    /// Prefetches synthesis immediately, waits cleanly for previous phrase to finish completely, then plays full audio until end.
    private func prefetchAndPlayComplete(
        text rawText: String,
        role: SubtitleRole,
        voiceID: String,
        channel: AudioChannel,
        pan: Float,
        speed: Float,
        volume: Float,
        pitch: Float,
        fallbackGender: AVSpeechSynthesisVoiceGender,
        stopGen: Int,
        waitForPrevious: Task<Void, Never>?,
        checkPostRephraseDedup: Bool = true,
        ocrIsClean: Bool = false
    ) async {
        // Ultra-low-latency bypass: in `.light` mode, skip external network AI rephrase
        // when SubtitleStabilizer already verified 100% clean Russian dictionary words —
        // EXCEPT when the line contains a Russian homograph (same spelling, different stress)
        // so standard iOS/macOS TTS voices don't mispronounce it.
        let hasHomograph = SpeechCleaner.containsRussianHomograph(rawText)
        let hasProviderReady: Bool = {
            switch aiRephraseProvider {
            case .gemini:
                return !geminiApiKey.isEmpty
            case .openaiCompatible:
                return !aiRephraseBaseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
        }()
        let needsCloudRephrase = aiRephraseEnabled && hasProviderReady && (!(aiRephraseStrength == .light && ocrIsClean) || hasHomograph)
        let rephrasedText: String
        if needsCloudRephrase {
            rephrasedText = await SpeechCleaner.aiRephrase(
                rawText,
                apiKey: geminiApiKey,
                model: aiRephraseModel,
                strength: aiRephraseStrength,
                softenProfanity: softenProfanity,
                profanityLevel: profanityFilterLevel,
                provider: aiRephraseProvider,
                customBaseURL: aiRephraseBaseURL,
                customApiKey: aiRephraseCustomApiKey,
                customModel: aiRephraseCustomModel,
                timeoutSeconds: aiRephraseTimeoutSeconds
            )
        } else {
            rephrasedText = rawText
        }
        // Always apply 0ms offline ё-restoration and user pronunciation dictionary
        let text = RussianPronunciationFixer.applyTextFixes(rephrasedText)
        guard isNotStopped(stopGen) else { return }
        
        if checkPostRephraseDedup {
            if postRephraseDeduplicator.isDuplicate(text) {
                print("⏭️ [TTSEngine] Skipping duplicate post-rephrase speech: '\(text)'")
                return
            }
            postRephraseDeduplicator.markAsSpoken(text)
        }
        
        // 1. Start synthesis immediately in background (prefetch while previous phrase is still speaking!)
        let streamState = StreamPlaybackState()
        let geminiVoice = voiceID.hasPrefix("gemini:") ? String(voiceID.dropFirst(7)) : nil
        let sileroSpk = voiceID.hasPrefix("silero:") ? String(voiceID.dropFirst(7)) : nil
        let localStreamPrefixes = ["edge:", "qwen3:", "qwen3_17b:", "chatterbox:", "fish:", "voxcpm:"]
        let localStreamSpk = localStreamPrefixes.contains(where: { voiceID.hasPrefix($0) }) ? voiceID : nil
        let directEdgeVoiceID: String? = {
#if os(iOS)
            return voiceID.hasPrefix("edge:") ? voiceID : nil
#else
            return nil
#endif
        }()
        
        let geminiSynthTask: Task<Result<URL?, Error>, Never>? = geminiVoice.map { gVoice in
            Task {
                do {
                    let cachedURL = try await GeminiBridge.shared.synthesizeStream(
                        text: text,
                        voice: gVoice,
                        apiKey: self.geminiApiKey,
                        model: self.geminiModel
                    ) { chunk in
                        streamState.onChunk(chunk)
                    }
                    return .success(cachedURL)
                } catch {
                    return .failure(error)
                }
            }
        }
        
        let tuning = EngineTuningOptions(
            qwen3Temperature: qwen3Temperature,
            qwen3TopP: qwen3TopP,
            qwen3Instruct: qwen3Instruct,
            edgeRatePercent: edgeRatePercent,
            edgePitchHz: edgePitchHz,
            sileroTrailPadMs: sileroTrailPadMs
        )
        
#if os(macOS)
        let localStreamTask: Task<Bool, Never>? = localStreamSpk.map { spk in
            Task {
                await SileroBridge.shared.synthesizeStream(text: text, speaker: spk, tuning: tuning) { chunk in
                    streamState.onChunk(chunk)
                }
            }
        }
        
        let sileroSynthTask: Task<Data?, Never>? = sileroSpk.map { spk in
            Task { await SileroBridge.shared.synthesizeWAVData(text: text, speaker: spk, tuning: tuning) }
        }
#else
        let localStreamTask: Task<Bool, Never>? = nil
        let sileroSynthTask: Task<Data?, Never>? = nil
#endif
        let directEdgeTask: Task<Result<URL, Error>, Never>? = directEdgeVoiceID.map { eVoice in
            let ratePct = edgeRatePercent
            let pitchVal = edgePitchHz
            return Task {
                do {
                    let url = try await EdgeTTSClient.shared.synthesizeToMP3File(
                        text: text,
                        voiceID: eVoice,
                        ratePercent: ratePct,
                        pitchHz: pitchVal
                    )
                    return .success(url)
                } catch {
                    return .failure(error)
                }
            }
        }
        
        // 2. Wait for previous phrase on this queue/channel to FINISH COMPLETELY before starting playback
        await waitForPrevious?.value
        guard isNotStopped(stopGen) else { return }
        
        if SpatialAudioPlayer.shared.isChannelBusy(channel) {
            await SpatialAudioPlayer.shared.waitUntilChannelFree(channel)
            guard isNotStopped(stopGen) else { return }
        }
        
        // 3. Play completely and wait until audio output finishes
        if let gTask = geminiSynthTask {
            let startBlock: @Sendable () -> Void = {
                SpatialAudioPlayer.shared.beginPCMStream(
                    channel: channel,
                    pan: pan,
                    speed: speed,
                    volume: volume
                )
                DispatchQueue.main.async {
                    self.delegate?.ttsEngineDidStartSpeaking(text: text, role: role)
                }
            }
            
            streamState.enablePlaybackAndFlush(
                startStream: startBlock,
                writeChunk: { SpatialAudioPlayer.shared.appendPCMStreamData($0, to: channel) }
            )
            
            let result = await gTask.value
            guard isNotStopped(stopGen) else { return }
            
            switch result {
            case .success(let cachedURL):
                if let url = cachedURL {
                    await playFileAndWait(url: url, text: text, role: role, channel: channel, pan: pan, speed: speed, volume: volume)
                } else if streamState.hasStarted() {
                    await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                        SpatialAudioPlayer.shared.finishPCMStream(channel: channel) {
                            cont.resume()
                        }
                    }
                }
                
            case .failure(let error):
                // CRITICAL: if streaming already started before error, immediately release the audio channel
                // so SpatialAudioPlayer NEVER deadlocks subsequent phrases on waitUntilChannelFree!
                if streamState.hasStarted() {
                    SpatialAudioPlayer.shared.stopChannel(channel)
                }
                print("⚠️ [TTSEngine] Gemini error: \(error.localizedDescription)")
                let errText = error.localizedDescription
                await MainActor.run {
                    self.delegate?.ttsEngineDidEncounterError("⚠️ Gemini: \(errText)")
                }
                if self.allowCloudFallbackToLocal {
#if os(macOS)
                    switch self.cloudFallbackLocalModel {
                    case .silero:
                        if let wavData = await SileroBridge.shared.synthesizeWAVData(text: text, speaker: "v5:aidar"), isNotStopped(stopGen) {
                            await playWAVAndWait(wavData: wavData, text: text, role: role, channel: channel, pan: pan, speed: speed, volume: volume)
                        }
                        return
                    case .piper:
                        let piperSpeaker = defaultPiperSpeaker(for: role)
                        if let wavData = await SileroBridge.shared.synthesizeWAVData(text: text, speaker: piperSpeaker), isNotStopped(stopGen) {
                            await playWAVAndWait(wavData: wavData, text: text, role: role, channel: channel, pan: pan, speed: speed, volume: volume)
                        }
                        return
                    case .system:
                        // Fall through to macOS AVSpeechSynthesizer below
                        break
                    }
#else
                    // On iOS, always fall back to onboard AVSpeechSynthesizer for 100% autonomous offline speech
#endif
                } else {
                    return
                }
            }
            if case .success = result {
                return
            }
        }
        
        if let eTask = directEdgeTask {
            let result = await eTask.value
            guard isNotStopped(stopGen) else { return }
            switch result {
            case .success(let mp3URL):
                await playFileAndWait(url: mp3URL, text: text, role: role, channel: channel, pan: pan, speed: speed, volume: volume)
                return
            case .failure(let error):
                let errText = error.localizedDescription
                await MainActor.run {
                    self.delegate?.ttsEngineDidEncounterError("⚠️ Edge TTS: \(errText)")
                }
                if !self.allowCloudFallbackToLocal {
                    return
                }
            }
        }

        if let lsTask = localStreamTask {
            let startBlock: @Sendable () -> Void = {
                SpatialAudioPlayer.shared.beginPCMStream(
                    channel: channel,
                    pan: pan,
                    speed: speed,
                    volume: volume
                )
                DispatchQueue.main.async {
                    self.delegate?.ttsEngineDidStartSpeaking(text: text, role: role)
                }
            }
            
            streamState.enablePlaybackAndFlush(
                startStream: startBlock,
                writeChunk: { SpatialAudioPlayer.shared.appendPCMStreamData($0, to: channel) }
            )
            
            let ok = await lsTask.value
            guard isNotStopped(stopGen) else { return }
            
            if streamState.hasStarted() {
                await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                    SpatialAudioPlayer.shared.finishPCMStream(channel: channel) {
                        cont.resume()
                    }
                }
            } else if !ok {
                await MainActor.run {
                    self.delegate?.ttsEngineDidEncounterError("⚠️ Потоковый движок (\(localStreamSpk ?? "")) не ответил")
                }
            }
            return
        }
        
        if let sTask = sileroSynthTask {
            if let wavData = await sTask.value {
                if isNotStopped(stopGen) {
                    await playWAVAndWait(wavData: wavData, text: text, role: role, channel: channel, pan: pan, speed: speed, volume: volume)
                }
            } else if isNotStopped(stopGen) {
                await MainActor.run {
                    self.delegate?.ttsEngineDidEncounterError("⚠️ Silero/Piper не ответил (проверьте локальный сервер)")
                }
            }
            return
        }
        
        // System macOS AVSpeechSynthesizer fallback (wait until finished)
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            Task { @MainActor in
                guard self.isNotStopped(stopGen),
                      let voice = self.resolveVoice(id: voiceID, fallbackGender: fallbackGender) else {
                    cont.resume()
                    return
                }
                self.queueLock.withLock {
                    self.systemSpeechContinuations.append(cont)
                }
                
                let utterance = RussianPronunciationFixer.makeAppleUtterance(for: text)
                utterance.voice = voice
                utterance.pitchMultiplier = pitch
                utterance.rate = Self.calibratedAppleSpeechRate(for: speed)
                utterance.volume = volume
                self.synthesizer.speak(utterance)
                self.delegate?.ttsEngineDidStartSpeaking(text: text, role: role)
            }
        }
    }

    /// Maps linear speed multiplier (0.7x ... 1.5x) onto AVSpeechUtterance's non-linear rate scale
    /// so standard iOS/macOS voices match the exact perceived speed of Edge/Gemini without sudden jumps.
    private static func calibratedAppleSpeechRate(for speed: Float) -> Float {
        let base = AVSpeechUtteranceDefaultSpeechRate // 0.50
        let raw: Float
        if speed >= 1.0 {
            raw = base + (speed - 1.0) * 0.24
        } else {
            raw = base + (speed - 1.0) * 0.35
        }
        return max(AVSpeechUtteranceMinimumSpeechRate, min(AVSpeechUtteranceMaximumSpeechRate, raw))
    }
    
    private func playWAVAndWait(
        wavData: Data,
        text: String,
        role: SubtitleRole,
        channel: AudioChannel,
        pan: Float,
        speed: Float,
        volume: Float
    ) async {
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            // Start playback immediately on calling thread (0ms main-thread scheduling hop)
            SpatialAudioPlayer.shared.playWAVData(
                wavData,
                channel: channel,
                pan: pan,
                speed: speed,
                volume: volume
            ) {
                cont.resume()
            }
            DispatchQueue.main.async {
                self.delegate?.ttsEngineDidStartSpeaking(text: text, role: role)
            }
        }
    }
    
    private func playFileAndWait(
        url: URL,
        text: String,
        role: SubtitleRole,
        channel: AudioChannel,
        pan: Float,
        speed: Float,
        volume: Float
    ) async {
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            SpatialAudioPlayer.shared.play(
                fileURL: url,
                channel: channel,
                pan: pan,
                speed: speed,
                volume: volume
            ) {
                cont.resume()
            }
            DispatchQueue.main.async {
                self.delegate?.ttsEngineDidStartSpeaking(text: text, role: role)
            }
        }
    }
    
    private func roleConfigAndVoiceID(for role: SubtitleRole) -> (VoiceRoleConfig, String) {
        switch role {
        case .femaleDialogue: return (femaleConfig, femaleVoiceID)
        case .maleDialogue: return (maleConfig, maleVoiceID)
        case .actionHint: return (narratorConfig, narratorVoiceID)
        }
    }
    
    private func resolveSileroSpeaker(for role: SubtitleRole) -> String {
        switch role {
        case .femaleDialogue: return sileroFemaleSpeaker
        case .maleDialogue: return sileroMaleSpeaker
        case .actionHint: return sileroNarratorSpeaker
        }
    }
    
    private func resolveChannel(for role: SubtitleRole) -> AudioChannel {
        switch role {
        case .femaleDialogue: return .female
        case .maleDialogue: return .male
        case .actionHint: return .narrator
        }
    }
    
    private func resolveSpeed(for role: SubtitleRole) -> Float {
        switch role {
        case .femaleDialogue: return femaleSpeed
        case .maleDialogue: return maleSpeed
        case .actionHint: return narratorSpeed
        }
    }
    
    private func roleFallbackGender(for role: SubtitleRole) -> AVSpeechSynthesisVoiceGender {
        switch role {
        case .femaleDialogue: return .female
        case .maleDialogue: return .male
        case .actionHint: return .male
        }
    }
    
    private func resolveVoice(id: String, fallbackGender: AVSpeechSynthesisVoiceGender) -> AVSpeechSynthesisVoice? {
        if !id.isEmpty, let matched = allRussianVoices.first(where: { $0.identifier == id }) {
            return matched
        }
        if let byGender = allRussianVoices.first(where: { $0.gender == fallbackGender }) {
            return byGender
        }
        return allRussianVoices.first ?? AVSpeechSynthesisVoice(language: "ru-RU") ?? AVSpeechSynthesisVoice.speechVoices().first
    }
    
    public enum RoleType: String, CaseIterable, Identifiable, Sendable {
        case female = "Женский диалог"
        case male = "Мужской диалог"
        case narrator = "Диктор подсказок"
        public var id: String { rawValue }
    }
}
