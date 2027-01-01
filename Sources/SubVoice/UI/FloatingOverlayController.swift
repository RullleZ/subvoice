import SwiftUI
import AppKit

/// Non-activating always-on-top NSPanel that floats cleanly over BOTH windowed and fullscreen games (e.g. PS Remote Play)
/// without stealing focus or switching macOS Spaces when you click controls.
private final class NonActivatingHUDPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// Attaches to the SwiftUI main window so closing via red 'X' hides cleanly to tray instead of destroying the window,
/// while forwarding all other NSWindowDelegate callbacks to SwiftUI's original window delegate.
@MainActor
public final class MainWindowDelegateProxy: NSObject, NSWindowDelegate {
    private weak var appState: AppState?
    weak var originalDelegate: NSWindowDelegate?
    
    init(appState: AppState) {
        self.appState = appState
    }
    
    public func windowShouldClose(_ sender: NSWindow) -> Bool {
        sender.orderOut(nil)
        DispatchQueue.main.async { [weak self] in
            if self?.appState?.isMainWindowVisible != false {
                self?.appState?.isMainWindowVisible = false
            }
        }
        return false
    }
    
    public override func responds(to aSelector: Selector!) -> Bool {
        if super.responds(to: aSelector) { return true }
        return originalDelegate?.responds(to: aSelector) ?? false
    }
    
    public override func forwardingTarget(for aSelector: Selector!) -> Any? {
        if let orig = originalDelegate, orig.responds(to: aSelector) {
            return orig
        }
        return super.forwardingTarget(for: aSelector)
    }
}

public struct MainWindowConfigurator: NSViewRepresentable {
    let appState: AppState
    
    public func makeCoordinator() -> MainWindowDelegateProxy {
        MainWindowDelegateProxy(appState: appState)
    }
    
    public func makeNSView(context: Context) -> NSView {
        let view = NSView()
        configureWindow(for: view, coordinator: context.coordinator)
        return view
    }
    
    public func updateNSView(_ nsView: NSView, context: Context) {
        configureWindow(for: nsView, coordinator: context.coordinator)
    }
    
    private func configureWindow(for view: NSView, coordinator: MainWindowDelegateProxy) {
        DispatchQueue.main.async {
            guard let win = view.window else { return }
            let targetMin = NSSize(width: 480, height: 380)
            if win.minSize != targetMin {
                win.minSize = targetMin
            }
            if win.delegate !== coordinator {
                if let current = win.delegate, !(current is MainWindowDelegateProxy) {
                    coordinator.originalDelegate = current
                }
                win.delegate = coordinator
            }
            if appState.mainWindow !== win {
                appState.mainWindow = win
            }
            if appState.isMainWindowVisible != win.isVisible {
                appState.isMainWindowVisible = win.isVisible
            }
        }
    }
}

@MainActor
public final class FloatingOverlayController: NSObject, NSWindowDelegate {
    public static let shared = FloatingOverlayController()
    
    private var panel: NonActivatingHUDPanel?
    private weak var appState: AppState?
    
    public var isVisible: Bool {
        panel?.isVisible ?? false
    }
    
    private override init() {
        super.init()
    }
    
    public func show(appState: AppState) {
        self.appState = appState
        let allSpaces = appState.settings.floatingHUDAllSpaces
        
        if let existing = panel {
            if allSpaces {
                existing.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
                existing.orderFrontRegardless()
            } else {
                // Move once onto the active Space where user opens it, then lock strictly to that Space
                existing.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
                existing.orderFrontRegardless()
                DispatchQueue.main.async {
                    existing.collectionBehavior = [.fullScreenAuxiliary]
                }
            }
            appState.isFloatingHUDVisible = true
            return
        }
        
        let rootView = FloatingOverlayView(
            appState: appState,
            onClose: { [weak self] in self?.hide() },
            onResizeNeeded: { [weak self] collapsed in self?.updatePanelSize(collapsed: collapsed) }
        )
        let hosting = NSHostingView(rootView: rootView)
        
        let initialWidth: CGFloat = 340
        let initialHeight: CGFloat = 334
        let screenFrame = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let origin = NSPoint(
            x: screenFrame.maxX - initialWidth - 24,
            y: screenFrame.maxY - initialHeight - 24
        )
        
        let p = NonActivatingHUDPanel(
            contentRect: NSRect(origin: origin, size: NSSize(width: initialWidth, height: initialHeight)),
            styleMask: [.nonactivatingPanel, .borderless, .resizable],
            backing: .buffered,
            defer: false
        )
        p.isFloatingPanel = true
        p.level = .statusBar
        p.collectionBehavior = allSpaces
            ? [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
            : [.moveToActiveSpace, .fullScreenAuxiliary]
        p.hidesOnDeactivate = false
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.isMovableByWindowBackground = true
        p.minSize = NSSize(width: 260, height: 46)
        p.maxSize = NSSize(width: 520, height: 520)
        p.delegate = self
        p.contentView = hosting
        p.orderFrontRegardless()
        if !allSpaces {
            DispatchQueue.main.async {
                p.collectionBehavior = [.fullScreenAuxiliary]
            }
        }
        
        self.panel = p
        appState.isFloatingHUDVisible = true
    }
    
    public func updateSpaceBehavior(allSpaces: Bool) {
        guard let p = panel else { return }
        p.collectionBehavior = allSpaces
            ? [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
            : [.fullScreenAuxiliary]
    }
    
    public func hide() {
        panel?.orderOut(nil)
        appState?.isFloatingHUDVisible = false
    }
    
    public func toggle(appState: AppState) {
        if isVisible {
            hide()
        } else {
            show(appState: appState)
        }
    }
    
    private func updatePanelSize(collapsed: Bool) {
        guard let p = panel else { return }
        let targetHeight: CGFloat = collapsed ? 48 : 334
        var frame = p.frame
        let topY = frame.maxY
        frame.size.height = targetHeight
        frame.origin.y = topY - targetHeight
        p.setFrame(frame, display: true, animate: true)
    }
    
    public func windowWillClose(_ notification: Notification) {
        appState?.isFloatingHUDVisible = false
    }
}

// MARK: - Floating Always-On-Top HUD SwiftUI View

public struct FloatingOverlayView: View {
    @ObservedObject var appState: AppState
    @ObservedObject var settings: AppSettings
    @State private var isCollapsed: Bool = false
    let onClose: () -> Void
    let onResizeNeeded: (Bool) -> Void
    
    public init(appState: AppState, onClose: @escaping () -> Void, onResizeNeeded: @escaping (Bool) -> Void) {
        self.appState = appState
        self.settings = appState.settings
        self.onClose = onClose
        self.onResizeNeeded = onResizeNeeded
    }
    
    public var body: some View {
        VStack(spacing: 8) {
            // Top draggable header bar
            HStack(spacing: 8) {
                Circle()
                    .fill(appState.isRunning ? Color.green : Color.orange)
                    .frame(width: 8, height: 8)
                
                Text("SubVoice")
                    .font(.system(size: 12, weight: .bold))
                
                Text(activeEngineShortName)
                    .font(.system(size: 10, weight: .semibold))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.accentColor.opacity(0.22))
                    .foregroundColor(.accentColor)
                    .cornerRadius(4)
                
                Spacer()
                
                if isCollapsed {
                    Button {
                        appState.toggleListening()
                    } label: {
                        Image(systemName: appState.isRunning ? "pause.fill" : "play.fill")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundColor(appState.isRunning ? .orange : .green)
                    }
                    .buttonStyle(.plain)
                    .help(appState.isRunning ? "Пауза" : "Старт")
                    
                    Button {
                        appState.toggleVoiceoverMute()
                    } label: {
                        Image(systemName: isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                            .font(.system(size: 11))
                            .foregroundColor(isMuted ? .red : .primary)
                    }
                    .buttonStyle(.plain)
                    .help("Вкл / Выкл звук озвучки")
                }
                
                Button {
                    isCollapsed.toggle()
                    onResizeNeeded(isCollapsed)
                } label: {
                    Image(systemName: isCollapsed ? "chevron.down.circle.fill" : "chevron.up.circle.fill")
                        .font(.system(size: 13))
                        .foregroundColor(.secondary)
                }
                .buttonStyle(.plain)
                .help(isCollapsed ? "Развернуть мини-панель" : "Свернуть в полоску")
                
                Button {
                    appState.showMainWindow()
                } label: {
                    Image(systemName: "macwindow")
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)
                }
                .buttonStyle(.plain)
                .help("Открыть основное окно SubVoice")
                
                Button {
                    onClose()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 13))
                        .foregroundColor(.secondary)
                }
                .buttonStyle(.plain)
                .help("Скрыть плавающую панель")
            }
            
            if !isCollapsed {
                // Row 1: Primary Playback & Quick Toggles
                HStack(spacing: 6) {
                    Button {
                        appState.toggleListening()
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: appState.isRunning ? "pause.fill" : "play.fill")
                            Text(appState.isRunning ? "Пауза" : "Старт")
                                .font(.system(size: 11, weight: .bold))
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 5)
                        .foregroundColor(.white)
                        .background(appState.isRunning ? Color.orange : Color.accentColor)
                        .cornerRadius(7)
                    }
                    .buttonStyle(.plain)
                    
                    Button {
                        appState.toggleVoiceoverMute()
                    } label: {
                        Image(systemName: isMuted ? "speaker.slash.fill" : "waveform")
                            .font(.system(size: 11, weight: .semibold))
                            .frame(width: 30, height: 26)
                            .foregroundColor(isMuted ? .red : .primary)
                            .background(isMuted ? Color.red.opacity(0.18) : Color.primary.opacity(0.08))
                            .cornerRadius(7)
                    }
                    .buttonStyle(.plain)
                    .help("Mute / Unmute озвучки")
                    
                    Button {
                        settings.muteRemotePlay.toggle()
                    } label: {
                        Text(settings.muteRemotePlay ? "PS:Тихо" : "PS:Звук")
                            .font(.system(size: 10, weight: .semibold))
                            .padding(.horizontal, 7)
                            .frame(height: 26)
                            .foregroundColor(settings.muteRemotePlay ? .orange : .secondary)
                            .background(settings.muteRemotePlay ? Color.orange.opacity(0.18) : Color.primary.opacity(0.08))
                            .cornerRadius(7)
                    }
                    .buttonStyle(.plain)
                    .help("Глушить звук PS Remote Play")
                    
                    Button {
                        appState.toggleClosedLidMode()
                    } label: {
                        Image(systemName: settings.closedLidMode ? "laptopcomputer" : "laptopcomputer.slash")
                            .font(.system(size: 11))
                            .frame(width: 28, height: 26)
                            .foregroundColor(settings.closedLidMode ? .green : .secondary)
                            .background(settings.closedLidMode ? Color.green.opacity(0.18) : Color.primary.opacity(0.08))
                            .cornerRadius(7)
                    }
                    .buttonStyle(.plain)
                    .help("Режим закрытой крышки")
                }
                
                // Row 2: Voiceover Volume + Game Volume + Synchronized Speech Speed
                VStack(spacing: 5) {
                    HStack(spacing: 6) {
                        Image(systemName: isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                            .font(.system(size: 10))
                            .foregroundColor(isMuted ? .red : .secondary)
                            .frame(width: 14)
                        Text("Озвуч.")
                            .font(.system(size: 10))
                            .foregroundColor(.secondary)
                            .frame(width: 44, alignment: .leading)
                        Slider(value: $settings.masterVolume, in: 0.0...1.5, step: 0.05)
                            .controlSize(.mini)
                        Text("\(Int(settings.masterVolume * 100))%")
                            .font(.system(size: 10, design: .monospaced))
                            .frame(width: 36, alignment: .trailing)
                    }
                    
                    HStack(spacing: 6) {
                        Image(systemName: (settings.muteRemotePlay || settings.remotePlayVolume <= 0.005) ? "speaker.slash.fill" : "gamecontroller.fill")
                            .font(.system(size: 10))
                            .foregroundColor((settings.muteRemotePlay || settings.remotePlayVolume <= 0.005) ? .orange : .secondary)
                            .frame(width: 14)
                        Text("Игра")
                            .font(.system(size: 10))
                            .foregroundColor(.secondary)
                            .frame(width: 44, alignment: .leading)
                        Slider(
                            value: Binding(
                                get: { settings.muteRemotePlay ? 0.0 : settings.remotePlayVolume },
                                set: { val in
                                    settings.remotePlayVolume = val
                                    settings.muteRemotePlay = (val <= 0.005)
                                }
                            ),
                            in: 0.0...1.0,
                            step: 0.05
                        )
                        .controlSize(.mini)
                        Text((settings.muteRemotePlay || settings.remotePlayVolume <= 0.005) ? "0%" : "\(Int(settings.remotePlayVolume * 100))%")
                            .font(.system(size: 10, design: .monospaced))
                            .frame(width: 36, alignment: .trailing)
                    }
                    
                    HStack(spacing: 6) {
                        Image(systemName: "gauge.with.needle")
                            .font(.system(size: 10))
                            .foregroundColor(.secondary)
                            .frame(width: 14)
                        Text("Скор.")
                            .font(.system(size: 10))
                            .foregroundColor(.secondary)
                            .frame(width: 44, alignment: .leading)
                        Slider(
                            value: Binding(
                                get: { settings.femaleSpeed },
                                set: { val in
                                    settings.femaleSpeed = val
                                    settings.maleSpeed = val
                                }
                            ),
                            in: 0.7...1.6,
                            step: 0.05
                        )
                        .controlSize(.mini)
                        Text(String(format: "%.2fx", settings.femaleSpeed))
                            .font(.system(size: 10, design: .monospaced))
                            .frame(width: 36, alignment: .trailing)
                    }
                }
                
                // Row 3: Quick Model Switcher (10 Engines)
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 5) {
                    modelPill("🔥 Silero", active: settings.femaleVoiceID.starts(with: "silero:v5:"), tint: .orange) {
                        appState.applySileroPreset()
                    }
                    modelPill("☁️ Edge", active: settings.femaleVoiceID.starts(with: "edge:"), tint: .teal) {
                        appState.applyEdgePreset()
                    }
                    modelPill("🧠 Qwen 0.6B", active: settings.femaleVoiceID.starts(with: "qwen3:"), tint: .indigo) {
                        appState.applyQwen3Preset()
                    }
                    modelPill("🧠 Qwen 1.7B", active: settings.femaleVoiceID.starts(with: "qwen3_17b:"), tint: .indigo) {
                        appState.applyQwen3_17BPreset()
                    }
                    modelPill("🎭 Fish 3", active: settings.femaleVoiceID.starts(with: "fish:"), tint: .cyan) {
                        appState.applyFishPreset()
                    }
                    modelPill("🎙️ Chatter", active: settings.femaleVoiceID.starts(with: "chatterbox:"), tint: .pink) {
                        appState.applyChatterboxPreset()
                    }
                    modelPill("🔊 VoxCPM2", active: settings.femaleVoiceID.starts(with: "voxcpm:"), tint: .mint) {
                        appState.applyVoxCPMPreset()
                    }
                    modelPill("🎙️ Piper", active: settings.femaleVoiceID.starts(with: "silero:piper:"), tint: .purple) {
                        appState.applyPiperPreset()
                    }
                    modelPill("✨ Gemini", active: settings.femaleVoiceID.starts(with: "gemini:"), tint: .blue) {
                        appState.applyGeminiPreset()
                    }
                    modelPill("🍏 macOS", active: settings.femaleVoiceID.starts(with: "com.apple."), tint: .gray) {
                        appState.applyStandardPreset()
                    }
                }
                
                // Row 4: Contextual Fine-Tuning for Active Engine
                contextualTuningView
                
                // Row 5: Live Subtitle Preview
                Text(appState.currentSubtitle)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(.primary.opacity(0.92))
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(Color.primary.opacity(0.07))
                    .cornerRadius(6)
            }
        }
        .padding(10)
        .background(.ultraThinMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color.primary.opacity(0.18), lineWidth: 1)
        )
    }
    
    @ViewBuilder
    private var contextualTuningView: some View {
        if settings.femaleVoiceID.starts(with: "qwen3:") ||
           settings.femaleVoiceID.starts(with: "qwen3_17b:") ||
           settings.femaleVoiceID.starts(with: "chatterbox:") ||
           settings.femaleVoiceID.starts(with: "fish:") ||
           settings.femaleVoiceID.starts(with: "voxcpm:") {
            VStack(spacing: 4) {
                HStack(spacing: 6) {
                    Text("Temp:")
                        .font(.system(size: 10))
                        .foregroundColor(.secondary)
                        .frame(width: 42, alignment: .leading)
                    Slider(value: $settings.qwen3Temperature, in: 0.55...1.00, step: 0.05)
                        .controlSize(.mini)
                    Text(String(format: "%.2f", settings.qwen3Temperature))
                        .font(.system(size: 10, design: .monospaced))
                        .frame(width: 32, alignment: .trailing)
                }
                HStack(spacing: 6) {
                    Text("Голос:")
                        .font(.system(size: 10))
                        .foregroundColor(.secondary)
                        .frame(width: 42, alignment: .leading)
                    Picker("", selection: $settings.qwen3Instruct) {
                        Text("Спокойный").tag("calm")
                        Text("Глубокий").tag("deep")
                        Text("Живой").tag("lively")
                    }
                    .pickerStyle(.segmented)
                    .controlSize(.mini)
                }
            }
        } else if settings.femaleVoiceID.starts(with: "edge:") {
            VStack(spacing: 4) {
                HStack(spacing: 6) {
                    Text("Темп:")
                        .font(.system(size: 10))
                        .foregroundColor(.secondary)
                        .frame(width: 42, alignment: .leading)
                    Slider(
                        value: Binding(get: { Double(settings.edgeRatePercent) }, set: { settings.edgeRatePercent = Int($0) }),
                        in: -30...40,
                        step: 5
                    )
                    .controlSize(.mini)
                    Text(String(format: "%+d%%", settings.edgeRatePercent))
                        .font(.system(size: 10, design: .monospaced))
                        .frame(width: 36, alignment: .trailing)
                }
                HStack(spacing: 6) {
                    Text("Тон:")
                        .font(.system(size: 10))
                        .foregroundColor(.secondary)
                        .frame(width: 42, alignment: .leading)
                    Slider(
                        value: Binding(get: { Double(settings.edgePitchHz) }, set: { settings.edgePitchHz = Int($0) }),
                        in: -20...20,
                        step: 2
                    )
                    .controlSize(.mini)
                    Text(String(format: "%+dHz", settings.edgePitchHz))
                        .font(.system(size: 10, design: .monospaced))
                        .frame(width: 36, alignment: .trailing)
                }
            }
        } else if settings.femaleVoiceID.starts(with: "silero:") {
            HStack(spacing: 6) {
                Text("Пауза:")
                    .font(.system(size: 10))
                    .foregroundColor(.secondary)
                    .frame(width: 42, alignment: .leading)
                Slider(
                    value: Binding(get: { Double(settings.sileroTrailPadMs) }, set: { settings.sileroTrailPadMs = Int($0) }),
                    in: 0...200,
                    step: 10
                )
                .controlSize(.mini)
                Text("\(settings.sileroTrailPadMs) мс")
                    .font(.system(size: 10, design: .monospaced))
                    .frame(width: 42, alignment: .trailing)
            }
        }
    }
    
    private func modelPill(_ title: String, active: Bool, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 10, weight: active ? .bold : .medium))
                .lineLimit(1)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 4)
                .foregroundColor(active ? .white : .primary)
                .background(active ? tint : Color.primary.opacity(0.08))
                .cornerRadius(6)
        }
        .buttonStyle(.plain)
    }
    
    private var isMuted: Bool {
        appState.isVoiceoverMuted || settings.masterVolume <= 0.001
    }
    
    private var activeEngineShortName: String {
        let f = settings.femaleVoiceID
        if f.starts(with: "gemini:") { return "Gemini" }
        if f.starts(with: "qwen3:") { return "Qwen3" }
        if f.starts(with: "edge:") { return "Edge" }
        if f.starts(with: "silero:piper:") { return "Piper" }
        if f.starts(with: "silero:") { return "Silero" }
        return "macOS"
    }
}

// MARK: - Menu Bar Tray Popover View

public struct MenuBarTrayView: View {
    @ObservedObject var appState: AppState
    @ObservedObject var settings: AppSettings
    
    public init(appState: AppState) {
        self.appState = appState
        self.settings = appState.settings
    }
    
    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Circle()
                    .fill(appState.isRunning ? Color.green : Color.orange)
                    .frame(width: 8, height: 8)
                Text("SubVoice")
                    .font(.headline)
                Spacer()
                Text(appState.isRunning ? "Активен" : "Пауза")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            
            // Start/Pause + Mute
            HStack(spacing: 8) {
                Button {
                    appState.toggleListening()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: appState.isRunning ? "pause.fill" : "play.fill")
                        Text(appState.isRunning ? "Пауза" : "Старт")
                            .font(.caption.bold())
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .foregroundColor(.white)
                    .background(appState.isRunning ? Color.orange : Color.accentColor)
                    .cornerRadius(7)
                }
                .buttonStyle(.plain)
                
                Button {
                    appState.toggleVoiceoverMute()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: (appState.isVoiceoverMuted || settings.masterVolume <= 0.001) ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        Text((appState.isVoiceoverMuted || settings.masterVolume <= 0.001) ? "Mute" : "Звук")
                            .font(.caption.bold())
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .foregroundColor((appState.isVoiceoverMuted || settings.masterVolume <= 0.001) ? .red : .primary)
                    .background(Color.primary.opacity(0.08))
                    .cornerRadius(7)
                }
                .buttonStyle(.plain)
            }
            
            // Volume + Game Volume + Speed sliders
            VStack(spacing: 6) {
                HStack(spacing: 6) {
                    Text("Озвучка:")
                        .font(.caption)
                        .frame(width: 68, alignment: .leading)
                    Slider(value: $settings.masterVolume, in: 0.0...1.5, step: 0.05)
                        .controlSize(.small)
                    Text("\(Int(settings.masterVolume * 100))%")
                        .font(.caption.monospaced())
                        .frame(width: 38, alignment: .trailing)
                }
                HStack(spacing: 6) {
                    Text("Игра (PS):")
                        .font(.caption)
                        .frame(width: 68, alignment: .leading)
                    Slider(
                        value: Binding(
                            get: { settings.muteRemotePlay ? 0.0 : settings.remotePlayVolume },
                            set: { val in
                                settings.remotePlayVolume = val
                                settings.muteRemotePlay = (val <= 0.005)
                            }
                        ),
                        in: 0.0...1.0,
                        step: 0.05
                    )
                    .controlSize(.small)
                    Text((settings.muteRemotePlay || settings.remotePlayVolume <= 0.005) ? "0%" : "\(Int(settings.remotePlayVolume * 100))%")
                        .font(.caption.monospaced())
                        .frame(width: 38, alignment: .trailing)
                }
                HStack(spacing: 6) {
                    Text("Скорость:")
                        .font(.caption)
                        .frame(width: 68, alignment: .leading)
                    Slider(
                        value: Binding(
                            get: { settings.femaleSpeed },
                            set: { v in
                                settings.femaleSpeed = v
                                settings.maleSpeed = v
                            }
                        ),
                        in: 0.7...1.6,
                        step: 0.05
                    )
                    .controlSize(.small)
                    Text(String(format: "%.2fx", settings.femaleSpeed))
                        .font(.caption.monospaced())
                        .frame(width: 38, alignment: .trailing)
                }
            }
            
            Divider()
            
            Text("Модель озвучки:")
                .font(.caption2.bold())
                .foregroundColor(.secondary)
            
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 6) {
                trayModelBtn("🔥 Silero", active: settings.femaleVoiceID.starts(with: "silero:v5:"), tint: .orange) { appState.applySileroPreset() }
                trayModelBtn("☁️ Edge", active: settings.femaleVoiceID.starts(with: "edge:"), tint: .teal) { appState.applyEdgePreset() }
                trayModelBtn("🧠 Qwen 0.6B", active: settings.femaleVoiceID.starts(with: "qwen3:"), tint: .indigo) { appState.applyQwen3Preset() }
                trayModelBtn("🧠 Qwen 1.7B", active: settings.femaleVoiceID.starts(with: "qwen3_17b:"), tint: .indigo) { appState.applyQwen3_17BPreset() }
                trayModelBtn("🎭 Fish 3", active: settings.femaleVoiceID.starts(with: "fish:"), tint: .cyan) { appState.applyFishPreset() }
                trayModelBtn("🎙️ Chatter", active: settings.femaleVoiceID.starts(with: "chatterbox:"), tint: .pink) { appState.applyChatterboxPreset() }
                trayModelBtn("🔊 VoxCPM2", active: settings.femaleVoiceID.starts(with: "voxcpm:"), tint: .mint) { appState.applyVoxCPMPreset() }
                trayModelBtn("🎙️ Piper", active: settings.femaleVoiceID.starts(with: "silero:piper:"), tint: .purple) { appState.applyPiperPreset() }
                trayModelBtn("✨ Gemini", active: settings.femaleVoiceID.starts(with: "gemini:"), tint: .blue) { appState.applyGeminiPreset() }
                trayModelBtn("🍏 macOS", active: settings.femaleVoiceID.starts(with: "com.apple."), tint: .gray) { appState.applyStandardPreset() }
            }
            
            Divider()
            
            // Window / Overlay controls
            VStack(spacing: 5) {
                Button {
                    appState.toggleFloatingHUD()
                } label: {
                    HStack {
                        Image(systemName: appState.isFloatingHUDVisible ? "pip.exit" : "pip.enter")
                        Text(appState.isFloatingHUDVisible ? "Скрыть плавающую панель" : "Показать плавающую панель поверх игры")
                            .font(.caption)
                        Spacer()
                    }
                    .padding(.vertical, 4)
                    .padding(.horizontal, 6)
                    .background(appState.isFloatingHUDVisible ? Color.accentColor.opacity(0.15) : Color.clear)
                    .cornerRadius(6)
                }
                .buttonStyle(.plain)
                
                Button {
                    if appState.isMainWindowVisible {
                        appState.hideMainWindowToTray()
                    } else {
                        appState.showMainWindow()
                    }
                } label: {
                    HStack {
                        Image(systemName: appState.isMainWindowVisible ? "eye.slash" : "macwindow")
                        Text(appState.isMainWindowVisible ? "Спрятать главное окно в трей" : "Показать главное окно")
                            .font(.caption)
                        Spacer()
                    }
                    .padding(.vertical, 4)
                    .padding(.horizontal, 6)
                    .cornerRadius(6)
                }
                .buttonStyle(.plain)
                
                HStack(spacing: 8) {
                    Button {
                        settings.muteRemotePlay.toggle()
                    } label: {
                        Text(settings.muteRemotePlay ? "🔇 PS: Тихо" : "🔊 PS: Звук")
                            .font(.caption2.bold())
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 4)
                            .background(settings.muteRemotePlay ? Color.orange.opacity(0.16) : Color.primary.opacity(0.06))
                            .cornerRadius(6)
                    }
                    .buttonStyle(.plain)
                    
                    Button {
                        appState.toggleClosedLidMode()
                    } label: {
                        Text(settings.closedLidMode ? "💻 Крышка: Вкл" : "💻 Крышка: Сон")
                            .font(.caption2.bold())
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 4)
                            .background(settings.closedLidMode ? Color.green.opacity(0.16) : Color.primary.opacity(0.06))
                            .cornerRadius(6)
                    }
                    .buttonStyle(.plain)
                }
            }
            
            Divider()
            
            Button {
                NSApp.terminate(nil)
            } label: {
                HStack {
                    Image(systemName: "power")
                    Text("Выйти из SubVoice")
                        .font(.caption)
                    Spacer()
                }
                .foregroundColor(.red)
                .padding(.vertical, 2)
                .padding(.horizontal, 6)
            }
            .buttonStyle(.plain)
        }
        .padding(12)
        .frame(width: 300)
    }
    
    private func trayModelBtn(_ title: String, active: Bool, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11, weight: active ? .bold : .medium))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 5)
                .foregroundColor(active ? .white : .primary)
                .background(active ? tint : Color.primary.opacity(0.08))
                .cornerRadius(6)
        }
        .buttonStyle(.plain)
    }
}
