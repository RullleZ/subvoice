import Foundation
import CoreVideo
import VideoToolbox
import ScreenCaptureKit
import AppKit
import Combine

public struct SubtitleLogEntry: Identifiable, Equatable {
    public let id = UUID()
    public let timestamp: Date
    public let role: SubtitleRole
    public let fullText: String
    public var spokenText: String? = nil
    
    public var formattedTime: String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter.string(from: timestamp)
    }
}

@MainActor
public final class AppState: ObservableObject, CaptureManagerDelegate, TTSEngineDelegate {
    @Published public var isRunning: Bool = false
    @Published public var statusMessage: String = "Готов к работе"
    @Published public var currentSubtitle: String = "Ожидание субтитров..."
    @Published public var subtitleLog: [SubtitleLogEntry] = []
    @Published public var speechQueueCount: Int = 0
    @Published public var isVoiceoverMuted: Bool = false
    private var volumeBeforeMute: Double = 1.0
    private var keyMonitor: Any?
    
    @Published public var availableTargets: [CaptureTarget] = []
    @Published public var selectedTarget: CaptureTarget?
    
    public let settings: AppSettings
    public let captureManager = CaptureManager()
    public let ocrEngine = OCREngine()
    public var parser = SubtitleParser()
    public let deduplicator = Deduplicator()
    public let stabilizer = SubtitleStabilizer()
    public let ttsEngine = TTSEngine()
    public let remotePlayMuter = RemotePlayAudioMuter()
    public let clamshellManager = ClamshellManager.shared
    @Published public var remotePlayMuteStatus: RemotePlayAudioMuter.Status = .disabled
    @Published public var clamshellState: ClamshellManager.State = .disabled
    @Published public var isFloatingHUDVisible: Bool = false
    @Published public var isMainWindowPinned: Bool = false
    @Published public var isMainWindowVisible: Bool = true
    @Published public var showMenuBarIcon: Bool = true
    public weak var mainWindow: NSWindow?
    
    private let ocrQueue = DispatchQueue(label: "com.subvoice.ocrQueue", qos: .userInteractive)
    private let ocrLock = NSLock()
    private var sleepActivity: NSObjectProtocol?
    private var captureWatchdogTimer: Timer?
    private var stabilizerFlushTimer: Timer?
    private var isRestartingCapture = false
    private var cancellables = Set<AnyCancellable>()
    
    public init(settings: AppSettings = AppSettings()) {
        self.settings = settings
        self.showMenuBarIcon = settings.showMenuBarIcon
        captureManager.delegate = self
        ttsEngine.delegate = self
        
        bindSettings()
        setupSpacebarMuteShortcut()
        Task {
            try? await Task.sleep(nanoseconds: 250_000_000)
            if self.settings.launchInMiniMode {
                FloatingOverlayController.shared.show(appState: self)
                self.hideMainWindowToTray()
            } else {
                NSApp.activate(ignoringOtherApps: true)
            }
            await refreshTargets()
        }
    }
    
    private func setupSpacebarMuteShortcut() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            // 49 = Spacebar; ignore if typing inside a text field or holding modifiers
            guard event.keyCode == 49,
                  event.modifierFlags.intersection([.command, .option, .control]).isEmpty else {
                return event
            }
            if NSApp.keyWindow?.firstResponder is NSTextView {
                return event
            }
            Task { @MainActor in
                self?.toggleVoiceoverMute()
            }
            return nil
        }
    }
    
    public func toggleVoiceoverMute() {
        if isVoiceoverMuted || settings.masterVolume <= 0.001 {
            settings.masterVolume = volumeBeforeMute > 0.05 ? volumeBeforeMute : 1.0
            isVoiceoverMuted = false
        } else {
            volumeBeforeMute = settings.masterVolume
            settings.masterVolume = 0.0
            isVoiceoverMuted = true
        }
    }
    
    public func setClosedLidMode(_ enabled: Bool) {
        settings.closedLidMode = enabled
        clamshellManager.setEnabled(enabled, allowInteractiveAuth: enabled)
    }
    
    public func toggleClosedLidMode() {
        if clamshellState == .needsAdminPermission {
            // Re-try with interactive macOS admin prompt
            settings.closedLidMode = true
            clamshellManager.setEnabled(true, allowInteractiveAuth: true)
            return
        }
        let next = !settings.closedLidMode
        setClosedLidMode(next)
    }
    
    // MARK: - Window Resizing, Tray & Floating HUD Overlay
    
    private func findMainAppWindow() -> NSWindow? {
        if let cached = mainWindow {
            return cached
        }
        return NSApp.windows.first { win in
            !(win is NSPanel) &&
            win.canBecomeMain &&
            win.styleMask.contains(.titled) &&
            !String(describing: type(of: win)).contains("StatusBar")
        }
    }
    
    public func toggleFloatingHUD() {
        FloatingOverlayController.shared.toggle(appState: self)
    }
    
    public func openFloatingHUDAndHideMain() {
        FloatingOverlayController.shared.show(appState: self)
        hideMainWindowToTray()
    }
    
    public func toggleMainWindowPin() {
        isMainWindowPinned.toggle()
        if let win = findMainAppWindow() {
            win.level = isMainWindowPinned ? .floating : .normal
            win.collectionBehavior.remove(.canJoinAllSpaces)
            if isMainWindowPinned {
                win.collectionBehavior.insert(.fullScreenAuxiliary)
            } else {
                win.collectionBehavior.remove(.fullScreenAuxiliary)
            }
        }
    }
    
    public func hideMainWindowToTray() {
        if let win = findMainAppWindow() {
            win.orderOut(nil)
        }
        isMainWindowVisible = false
    }
    
    public func showMainWindow() {
        NSApp.activate(ignoringOtherApps: true)
        if let win = findMainAppWindow() {
            win.makeKeyAndOrderFront(nil)
            if win.isMiniaturized {
                win.deminiaturize(nil)
            }
        }
        isMainWindowVisible = true
    }
    
    private func bindSettings() {
        // Multi-Speaker Mode
        settings.$multiSpeakerMode
            .sink { [weak self] mode in
                self?.ttsEngine.multiSpeakerMode = mode
            }
            .store(in: &cancellables)
            
        settings.$stereoPanWidth
            .sink { [weak self] width in
                self?.ttsEngine.stereoPanWidth = Float(width)
            }
            .store(in: &cancellables)
            
        settings.$sileroFemaleSpeaker
            .sink { [weak self] spk in
                self?.ttsEngine.sileroFemaleSpeaker = spk
            }
            .store(in: &cancellables)
            
        settings.$sileroMaleSpeaker
            .sink { [weak self] spk in
                self?.ttsEngine.sileroMaleSpeaker = spk
            }
            .store(in: &cancellables)
            
        settings.$sileroNarratorSpeaker
            .sink { [weak self] spk in
                self?.ttsEngine.sileroNarratorSpeaker = spk
            }
            .store(in: &cancellables)
            
        settings.$qwen3Temperature
            .sink { [weak self] val in
                self?.ttsEngine.qwen3Temperature = val
            }
            .store(in: &cancellables)
            
        settings.$qwen3TopP
            .sink { [weak self] val in
                self?.ttsEngine.qwen3TopP = val
            }
            .store(in: &cancellables)
            
        settings.$qwen3Instruct
            .sink { [weak self] val in
                self?.ttsEngine.qwen3Instruct = val
            }
            .store(in: &cancellables)
            
        settings.$edgeRatePercent
            .sink { [weak self] val in
                self?.ttsEngine.edgeRatePercent = val
            }
            .store(in: &cancellables)
            
        settings.$edgePitchHz
            .sink { [weak self] val in
                self?.ttsEngine.edgePitchHz = val
            }
            .store(in: &cancellables)
            
        settings.$sileroTrailPadMs
            .sink { [weak self] val in
                self?.ttsEngine.sileroTrailPadMs = val
            }
            .store(in: &cancellables)
            
        settings.$floatingHUDAllSpaces
            .removeDuplicates()
            .sink { allSpaces in
                FloatingOverlayController.shared.updateSpaceBehavior(allSpaces: allSpaces)
            }
            .store(in: &cancellables)
            
        settings.$showMenuBarIcon
            .removeDuplicates()
            .sink { [weak self] show in
                guard let self = self, self.showMenuBarIcon != show else { return }
                self.showMenuBarIcon = show
            }
            .store(in: &cancellables)
            
        settings.$geminiApiKey
            .sink { [weak self] key in
                self?.ttsEngine.geminiApiKey = key
            }
            .store(in: &cancellables)
            
        settings.$geminiModel
            .sink { [weak self] model in
                self?.ttsEngine.geminiModel = model
            }
            .store(in: &cancellables)
            
        // Sync Subtitle ROI Bounds and Enable toggle
        settings.$roiEnabled
            .sink { [weak self] enabled in
                self?.ocrEngine.roiEnabled = enabled
            }
            .store(in: &cancellables)
            
        Publishers.CombineLatest4(settings.$roiXMin, settings.$roiXMax, settings.$roiYMin, settings.$roiYMax)
            .sink { [weak self] xMin, xMax, yMin, yMax in
                guard let self = self else { return }
                self.ocrEngine.roiXMin = CGFloat(xMin)
                self.ocrEngine.roiXMax = CGFloat(xMax)
                self.ocrEngine.roiYMin = CGFloat(yMin)
                self.ocrEngine.roiYMax = CGFloat(yMax)
            }
            .store(in: &cancellables)
            
        // Sync voice toggles
        settings.$voiceActionHintsEnabled
            .sink { [weak self] enabled in
                self?.ttsEngine.narratorConfig.isEnabled = enabled
            }
            .store(in: &cancellables)
            
        settings.$speakSpeakerNames
            .sink { [weak self] enabled in
                self?.ttsEngine.speakSpeakerNames = enabled
            }
            .store(in: &cancellables)
            
        settings.$requireCyrillicSubtitles
            .sink { [weak self] enabled in
                self?.ocrEngine.requireCyrillicSubtitles = enabled
            }
            .store(in: &cancellables)
            
        settings.$requireSpeakerColon
            .sink { [weak self] enabled in
                self?.parser.requireSpeakerColon = enabled
            }
            .store(in: &cancellables)
            
        settings.$softenProfanity
            .sink { [weak self] enabled in
                self?.ttsEngine.softenProfanity = enabled
            }
            .store(in: &cancellables)
            
        settings.$profanityFilterLevel
            .sink { [weak self] level in
                self?.ttsEngine.profanityFilterLevel = level
            }
            .store(in: &cancellables)
            
        settings.$aiRephraseEnabled
            .sink { [weak self] enabled in
                self?.ttsEngine.aiRephraseEnabled = enabled
            }
            .store(in: &cancellables)
            
        settings.$aiRephraseStrength
            .sink { [weak self] strength in
                self?.ttsEngine.aiRephraseStrength = strength
            }
            .store(in: &cancellables)
            
        settings.$aiRephraseModel
            .sink { [weak self] model in
                self?.ttsEngine.aiRephraseModel = model
            }
            .store(in: &cancellables)
            
        settings.$aiRephraseProvider
            .sink { [weak self] provider in
                self?.ttsEngine.aiRephraseProvider = provider
            }
            .store(in: &cancellables)
            
        settings.$aiRephraseBaseURL
            .sink { [weak self] url in
                self?.ttsEngine.aiRephraseBaseURL = url
            }
            .store(in: &cancellables)
            
        settings.$aiRephraseCustomApiKey
            .sink { [weak self] key in
                self?.ttsEngine.aiRephraseCustomApiKey = key
            }
            .store(in: &cancellables)
            
        settings.$aiRephraseCustomModel
            .sink { [weak self] model in
                self?.ttsEngine.aiRephraseCustomModel = model
            }
            .store(in: &cancellables)
            
        settings.$aiRephraseTimeoutSeconds
            .sink { [weak self] timeout in
                self?.ttsEngine.aiRephraseTimeoutSeconds = timeout
            }
            .store(in: &cancellables)
            
        settings.$allowCloudFallbackToLocal
            .sink { [weak self] enabled in
                self?.ttsEngine.allowCloudFallbackToLocal = enabled
            }
            .store(in: &cancellables)
            
        settings.$cloudFallbackLocalModel
            .sink { [weak self] model in
                self?.ttsEngine.cloudFallbackLocalModel = model
            }
            .store(in: &cancellables)
            
        settings.$masterVolume
            .sink { [weak self] vol in
                self?.ttsEngine.masterVolume = Float(vol)
            }
            .store(in: &cancellables)
            
        remotePlayMuter.onStatusChange = { [weak self] status in
            Task { @MainActor [weak self] in
                self?.remotePlayMuteStatus = status
            }
        }
        
        Publishers.CombineLatest(settings.$muteRemotePlay, settings.$remotePlayVolume)
            .sink { [weak self] muted, vol in
                self?.remotePlayMuter.setMuted(muted, volume: Float(vol))
            }
            .store(in: &cancellables)
            
        clamshellManager.onStateChange = { [weak self] state in
            Task { @MainActor [weak self] in
                guard let self = self else { return }
                self.clamshellState = state
                if state == .disabledLowBattery {
                    self.settings.closedLidMode = false
                    self.statusMessage = "🪫 Низкий заряд (<10%) — режим закрытой крышки отключён"
                }
            }
        }
        
        clamshellManager.onLidTransition = { [weak self] isClosed, _ in
            Task { @MainActor [weak self] in
                guard let self = self else { return }
                // Wait briefly for macOS to finish moving PS Remote Play onto/off the virtual display
                try? await Task.sleep(nanoseconds: 1_100_000_000)
                await self.refreshTargets()
                if self.isRunning {
                    await self.restartCaptureIfNeeded()
                }
                if isClosed && self.isRunning {
                    self.statusMessage = "🟢 Активен (крышка закрыта)"
                }
            }
        }
        
        // Initial non-interactive sync (activates silently if .pkg sudoers rule is installed)
        if settings.closedLidMode {
            clamshellManager.setEnabled(true, allowInteractiveAuth: false)
        }
            
        // Independent voice speeds
        settings.$femaleSpeed
            .sink { [weak self] spd in
                self?.ttsEngine.femaleSpeed = Float(spd)
            }
            .store(in: &cancellables)
            
        settings.$maleSpeed
            .sink { [weak self] spd in
                self?.ttsEngine.maleSpeed = Float(spd)
            }
            .store(in: &cancellables)
            
        settings.$narratorSpeed
            .sink { [weak self] spd in
                self?.ttsEngine.narratorSpeed = Float(spd)
            }
            .store(in: &cancellables)
            
        // System Voice selections & pitch
        Publishers.CombineLatest(settings.$femaleVoiceID, settings.$femalePitch)
            .sink { [weak self] vId, pitch in
                self?.ttsEngine.femaleVoiceID = vId
                self?.ttsEngine.femaleConfig.pitch = Float(pitch)
            }
            .store(in: &cancellables)
            
        Publishers.CombineLatest(settings.$maleVoiceID, settings.$malePitch)
            .sink { [weak self] vId, pitch in
                self?.ttsEngine.maleVoiceID = vId
                self?.ttsEngine.maleConfig.pitch = Float(pitch)
            }
            .store(in: &cancellables)
            
        Publishers.CombineLatest(settings.$narratorVoiceID, settings.$narratorPitch)
            .sink { [weak self] vId, pitch in
                self?.ttsEngine.narratorVoiceID = vId
                self?.ttsEngine.narratorConfig.pitch = Float(pitch)
            }
            .store(in: &cancellables)
    }
    
    public func refreshTargets() async {
        do {
            let targets = try await captureManager.fetchAvailableTargets()
            self.availableTargets = targets
            
            let remoteTarget = targets.first(where: {
                if case .window(let item) = $0 {
                    return item.appName.localizedCaseInsensitiveContains("Remote") ||
                           item.appName.localizedCaseInsensitiveContains("Play") ||
                           item.title.localizedCaseInsensitiveContains("Дистанционная")
                }
                return false
            })
            
            if let remote = remoteTarget {
                // If nothing was selected, or a previous Remote Play window was selected, point to latest
                if selectedTarget == nil || selectedTarget?.id.starts(with: "window_") == true {
                    self.selectedTarget = remote
                }
            } else if selectedTarget == nil {
                self.selectedTarget = targets.first
            }
            
            // If user selected a display that went offline (e.g. built-in display on lid close), switch to active display
            if case .display(let oldID, _) = selectedTarget,
               !targets.contains(where: { if case .display(let id, _) = $0 { return id == oldID } else { return false } }),
               let liveDisplay = targets.first(where: { if case .display = $0 { return true } else { return false } }) {
                self.selectedTarget = liveDisplay
            }
        } catch {
            self.statusMessage = "Ошибка списка: \(error.localizedDescription)"
        }
    }
    
    public func refreshWindows() async {
        await refreshTargets()
    }
    
    public func toggleListening() {
        if isRunning {
            stopListening()
        } else {
            startListening()
        }
    }
    
    public func startListening() {
        guard let target = selectedTarget else {
            statusMessage = "Сначала выберите цель захвата"
            return
        }
        
        Task {
            do {
                statusMessage = "Запуск захвата..."
                
                // Pre-warm Gemini Live WebSockets in parallel with ScreenCaptureKit startup
                if GeminiBridge.isLiveModel(settings.geminiModel), !settings.geminiApiKey.isEmpty {
                    let voices = [settings.femaleVoiceID, settings.maleVoiceID, settings.narratorVoiceID]
                        .filter { $0.hasPrefix("gemini:") }
                        .map { String($0.dropFirst(7)) }
                    await GeminiLivePool.shared.warmUpVoices(voices, apiKey: settings.geminiApiKey, model: settings.geminiModel)
                }
                
                stabilizer.clear()
                clamshellManager.setCaptureActive(true)
                try await captureManager.startCapture(target: target, fps: settings.captureFPS)
                isRunning = true
                statusMessage = "🟢 Активен"
                if sleepActivity == nil {
                    sleepActivity = ProcessInfo.processInfo.beginActivity(
                        options: [.userInitiated, .idleSystemSleepDisabled, .idleDisplaySleepDisabled, .latencyCritical],
                        reason: "SubVoice continuous subtitle capture and voiceover"
                    )
                }
                startCaptureWatchdog()
                startStabilizerFlushTimer()
            } catch {
                isRunning = false
                statusMessage = "❌ Ошибка: \(error.localizedDescription)"
            }
        }
    }
    
    public func stopListening() {
        Task {
            do {
                try await captureManager.stopCapture()
                clamshellManager.setCaptureActive(false)
                isRunning = false
                statusMessage = "Пауза"
                ttsEngine.stop()
                stabilizerFlushTimer?.invalidate()
                stabilizerFlushTimer = nil
                stabilizer.clear()
                captureWatchdogTimer?.invalidate()
                captureWatchdogTimer = nil
                if let activity = sleepActivity {
                    ProcessInfo.processInfo.endActivity(activity)
                    sleepActivity = nil
                }
            } catch {
                statusMessage = "Ошибка остановки: \(error.localizedDescription)"
            }
        }
    }
    
    public func applyStandardPreset() {
        settings.applyStandardPreset()
    }
    
    public func applyPiperPreset() {
        settings.applyPiperPreset()
    }
    
    public func applySileroPreset() {
        settings.applySileroPreset()
    }
    
    public func applyGeminiPreset() {
        settings.applyGeminiPreset()
    }
    
    public func applyEdgePreset() {
        settings.applyEdgePreset()
    }
    
    public func applyQwen3Preset() {
        settings.applyQwen3Preset()
    }

    public func applyQwen3_17BPreset() {
        settings.applyQwen3_17BPreset()
    }

    public func applyChatterboxPreset() {
        settings.applyChatterboxPreset()
    }

    public func applyFishPreset() {
        settings.applyFishPreset()
    }

    public func applyVoxCPMPreset() {
        settings.applyVoxCPMPreset()
    }
    
    public func testVoice(role: TTSEngine.RoleType, customText: String? = nil) {
        ttsEngine.testRole(role, customText: customText)
    }
    
    public func clearLog() {
        subtitleLog.removeAll()
        deduplicator.clear()
        stabilizer.clear()
        ocrEngine.resetStats()
        currentSubtitle = "Ожидание субтитров..."
    }
    
    /// Starts interactive overlay to let user draw a box over the game window or screen
    public func startInteractiveRegionSelection() {
        Task {
            let frame = await captureManager.getLatestWindowFrame(for: selectedTarget)
            await MainActor.run {
                RegionSelectionOverlay.shared.startSelection(windowFrame: frame) { xMin, xMax, yMin, yMax in
                    self.settings.roiXMin = xMin
                    self.settings.roiXMax = xMax
                    self.settings.roiYMin = yMin
                    self.settings.roiYMax = yMax
                    self.settings.roiEnabled = true
                }
            }
        }
    }
    
    public func openSystemVoiceSettings() {
        ttsEngine.openSystemVoiceSettings()
    }
    
    public func launchRemotePlay() {
        let ws = NSWorkspace.shared
        let url = ws.urlForApplication(withBundleIdentifier: "com.playstation.RemotePlay")
            ?? [
                "/Applications/RemotePlay.app",
                "/Applications/PS Remote Play.app"
            ].map { URL(fileURLWithPath: $0) }.first { FileManager.default.fileExists(atPath: $0.path) }
        
        guard let appURL = url else {
            statusMessage = "⚠️ PS Remote Play не найден"
            return
        }
        
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        ws.openApplication(at: appURL, configuration: config) { [weak self] _, error in
            Task { @MainActor [weak self] in
                guard let self = self else { return }
                if let error = error {
                    self.statusMessage = "❌ Не удалось открыть Remote Play: \(error.localizedDescription)"
                    return
                }
                self.statusMessage = "🎮 Запускаю Remote Play..."
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                await self.refreshTargets()
                if !self.isRunning {
                    self.statusMessage = "Готов"
                }
            }
        }
    }
    
    // MARK: - CaptureManagerDelegate
    nonisolated public func captureManager(_ manager: CaptureManager, didCapture pixelBuffer: CVPixelBuffer) {
        // Fast drop if previous frame OCR is still computing — guarantees ZERO frame backlog
        guard ocrLock.try() else { return }
        
        // Immediately copy out a CGImage so ScreenCaptureKit's IOSurface is released in <1ms and NEVER stalls PS Remote Play
        var cgImageOut: CGImage?
        VTCreateCGImageFromCVPixelBuffer(pixelBuffer, options: nil, imageOut: &cgImageOut)
        guard let cgImage = cgImageOut else {
            ocrLock.unlock()
            return
        }
        
        ocrQueue.async { [weak self] in
            guard let self = self else { return }
            defer { self.ocrLock.unlock() }
            
            guard let detailed = self.ocrEngine.recognizeSubtitlesDetailed(from: cgImage) else { return }
            
            Task { @MainActor [weak self] in
                guard let self = self, self.isRunning else { return }
                let allRoles = self.parser.parseMultiLine(rawText: detailed.text)
                guard !allRoles.isEmpty else { return }
                let newItems = self.stabilizer.ingest(
                    roles: allRoles,
                    deduplicator: self.deduplicator,
                    ocrConfidence: detailed.avgConfidence
                )
                self.emitStabilizedRoles(newItems)
            }
        }
    }
    
    private func emitStabilizedRoles(_ newItems: [StabilizedSubtitle]) {
        guard isRunning, !newItems.isEmpty else { return }
        ttsEngine.speakMultiple(subtitles: newItems)
        currentSubtitle = newItems.map { $0.role.displayText }.joined(separator: " | ")
        for item in newItems {
            let entry = SubtitleLogEntry(
                timestamp: Date(),
                role: item.role,
                fullText: item.role.displayText
            )
            subtitleLog.insert(entry, at: 0)
        }
        if subtitleLog.count > 100 {
            subtitleLog.removeLast(subtitleLog.count - 100)
        }
    }
    
    private func startStabilizerFlushTimer() {
        stabilizerFlushTimer?.invalidate()
        stabilizerFlushTimer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self = self, self.isRunning else { return }
                let ready = self.stabilizer.flushReady(deduplicator: self.deduplicator)
                self.emitStabilizedRoles(ready)
            }
        }
    }
    
    private func startCaptureWatchdog() {
        captureWatchdogTimer?.invalidate()
        captureWatchdogTimer = Timer.scheduledTimer(withTimeInterval: 3.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self = self, self.isRunning, !self.isRestartingCapture else { return }
                let staleSeconds = Date().timeIntervalSince(self.captureManager.lastFrameTime ?? Date.distantPast)
                if !self.captureManager.isCapturing || staleSeconds > 4.5 {
                    await self.restartCaptureIfNeeded()
                }
            }
        }
    }
    
    private func isSessionScreenLocked() -> Bool {
        guard let dict = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        if let locked = dict["CGSSessionScreenIsLocked"] as? Bool { return locked }
        if let lockedNum = dict["CGSSessionScreenIsLocked"] as? Int { return lockedNum != 0 }
        return false
    }

    private func restartCaptureIfNeeded() async {
        guard isRunning, !isRestartingCapture, let target = selectedTarget else { return }
        if isSessionScreenLocked() {
            statusMessage = "🔒 Экран macOS заблокирован — захват на паузе"
            return
        }
        isRestartingCapture = true
        defer { isRestartingCapture = false }
        
        statusMessage = "🔄 Переподключение захвата..."
        try? await Task.sleep(nanoseconds: 1_200_000_000)
        guard isRunning else { return }
        await refreshTargets()
        let activeTarget = selectedTarget ?? target
        
        do {
            try await captureManager.startCapture(target: activeTarget, fps: settings.captureFPS)
            statusMessage = clamshellManager.readLidClosed() ? "🟢 Активен (крышка закрыта)" : "🟢 Активен"
        } catch {
            print("⚠️ [AppState] Capture restart failed: \(error.localizedDescription)")
        }
    }
    
    nonisolated public func captureManager(_ manager: CaptureManager, didEncounterError error: Error) {
        Task { @MainActor in
            print("⚠️ [AppState] Stream interrupted: \(error.localizedDescription)")
            if self.isRunning {
                await self.restartCaptureIfNeeded()
            } else {
                self.statusMessage = "❌ Ошибка потока: \(error.localizedDescription)"
            }
        }
    }
    
    // MARK: - TTSEngineDelegate
    nonisolated public func ttsEngineDidStartSpeaking(text: String, role: SubtitleRole) {
        Task { @MainActor in
            if let idx = self.subtitleLog.firstIndex(where: { $0.role == role }) {
                self.subtitleLog[idx].spokenText = text
            }
        }
    }
    nonisolated public func ttsEngineDidFinishSpeaking(text: String) {}
    
    nonisolated public func ttsEngineQueueDidChange(count: Int) {
        Task { @MainActor in
            self.speechQueueCount = count
        }
    }
    
    nonisolated public func ttsEngineDidEncounterError(_ message: String) {
        Task { @MainActor in
            self.statusMessage = message
        }
    }
}
