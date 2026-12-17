import SwiftUI

public struct MainView: View {
    @ObservedObject var appState: AppState
    @ObservedObject var settings: AppSettings
    @State private var selectedTab: Int = 0
    
    public init(appState: AppState) {
        self.appState = appState
        self.settings = appState.settings
    }
    
    public var body: some View {
        VStack(spacing: 0) {
            // Header: Target window picker and status
            WindowPickerView(appState: appState)
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .padding(.bottom, 8)
            
            // Hero card: Current subtitle & Action button + Queue badge
            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Text("Текущий субтитр:")
                            .font(.caption)
                            .foregroundColor(.secondary)
                        
                        // Active voice engine badge
                        Text(activeEngineBadge)
                            .font(.system(size: 10, weight: .bold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.accentColor.opacity(0.15))
                            .foregroundColor(.accentColor)
                            .cornerRadius(4)
                        
                        if appState.speechQueueCount > 0 {
                            HStack(spacing: 4) {
                                Image(systemName: "waveform")
                                Text("В очереди: \(appState.speechQueueCount)")
                            }
                            .font(.system(size: 10, weight: .bold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.blue.opacity(0.2))
                            .foregroundColor(.blue)
                            .cornerRadius(4)
                        }
                        
                        Spacer()
                        
                        // Telemetry pill
                        if appState.isRunning {
                            HStack(spacing: 4) {
                                Circle()
                                    .fill(Color.green)
                                    .frame(width: 6, height: 6)
                                Text("Кадров: \(appState.ocrEngine.processedFrames) • Субтитров: \(appState.ocrEngine.recognizedCount)")
                                    .font(.system(size: 10, design: .monospaced))
                                    .foregroundColor(.secondary)
                            }
                        }
                    }
                    
                    Text(appState.currentSubtitle)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(.primary)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(NSColor.controlBackgroundColor))
                .cornerRadius(10)
                
                VStack(spacing: 6) {
                    Button {
                        appState.toggleListening()
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: appState.isRunning ? "pause.fill" : "play.fill")
                                .font(.body)
                            Text(appState.isRunning ? "Пауза" : "Старт")
                                .font(.headline)
                        }
                        .frame(width: 126, height: 36)
                        .foregroundColor(.white)
                        .background(appState.isRunning ? Color.orange : Color.accentColor)
                        .cornerRadius(10)
                    }
                    .buttonStyle(.plain)
                    
                    Button {
                        appState.launchRemotePlay()
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "gamecontroller.fill")
                                .font(.caption)
                            Text("PS Remote Play")
                                .font(.caption.bold())
                        }
                        .frame(width: 126, height: 24)
                        .foregroundColor(.primary)
                        .background(Color(NSColor.controlBackgroundColor))
                        .cornerRadius(7)
                    }
                    .buttonStyle(.plain)
                    .help("Запустить или вывести на передний план PS Remote Play")
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 8)
            
            // Audio Controls Quick-Bar
            HStack(spacing: 14) {
                // Voiceover Volume + Quick Spacebar Mute
                HStack(spacing: 8) {
                    Button {
                        appState.toggleVoiceoverMute()
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: (appState.isVoiceoverMuted || settings.masterVolume <= 0.001) ? "speaker.slash.fill" : "waveform.circle.fill")
                                .foregroundColor((appState.isVoiceoverMuted || settings.masterVolume <= 0.001) ? .red : .accentColor)
                                .font(.caption)
                            Text((appState.isVoiceoverMuted || settings.masterVolume <= 0.001) ? "Mute:" : "Озвучка:")
                                .font(.caption.bold())
                                .foregroundColor((appState.isVoiceoverMuted || settings.masterVolume <= 0.001) ? .red : .primary)
                        }
                    }
                    .buttonStyle(.plain)
                    .help("Быстрый Mute / Unmute по клавише Пробел (Space)")
                    
                    Slider(value: $settings.masterVolume, in: 0.0...1.5, step: 0.05)
                    
                    Text((appState.isVoiceoverMuted || settings.masterVolume <= 0.001) ? "MUTE" : "\(Int(settings.masterVolume * 100))%")
                        .font(.caption.monospaced())
                        .foregroundColor((appState.isVoiceoverMuted || settings.masterVolume <= 0.001) ? .red : .primary)
                        .frame(width: 44, alignment: .trailing)
                }
                
                Divider()
                    .frame(height: 16)
                
                // PS Remote Play Volume + Quick Mute
                HStack(spacing: 6) {
                    Button {
                        settings.muteRemotePlay.toggle()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: (settings.muteRemotePlay || settings.remotePlayVolume <= 0.005) ? "speaker.slash.fill" : "gamecontroller.fill")
                                .foregroundColor((settings.muteRemotePlay || settings.remotePlayVolume <= 0.005) ? .orange : .secondary)
                                .font(.caption)
                            Text((settings.muteRemotePlay || settings.remotePlayVolume <= 0.005) ? "PS: Тихо" : "Игра:")
                                .font(.caption.bold())
                                .foregroundColor((settings.muteRemotePlay || settings.remotePlayVolume <= 0.005) ? .orange : .secondary)
                        }
                    }
                    .buttonStyle(.plain)
                    .help("Глушить звук PS Remote Play на уровне macOS CoreAudio")
                    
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
                    .frame(width: 85)
                    
                    Text((settings.muteRemotePlay || settings.remotePlayVolume <= 0.005) ? "0%" : "\(Int(settings.remotePlayVolume * 100))%")
                        .font(.caption.monospaced())
                        .foregroundColor((settings.muteRemotePlay || settings.remotePlayVolume <= 0.005) ? .orange : .secondary)
                        .frame(width: 36, alignment: .trailing)
                }
                
                Divider()
                    .frame(height: 16)
                
                // Closed-Lid Mode Toggle (keeps MacBook + PS Remote Play + Virtual Display alive when lid is closed)
                Button {
                    appState.toggleClosedLidMode()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: clamshellIcon)
                            .foregroundColor(clamshellColor)
                            .font(.caption)
                        Text(clamshellTitle)
                            .font(.caption.bold())
                            .foregroundColor(clamshellColor)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(clamshellColor.opacity(appState.clamshellState == .disabled ? 0.0 : 0.15))
                    .cornerRadius(6)
                }
                .buttonStyle(.plain)
                .help("Режим закрытой крышки: запрещает сон MacBook и поднимает виртуальный 1080p-экран для PS Remote Play при закрытии крышки")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .background(Color(NSColor.controlBackgroundColor).opacity(0.7))
            .cornerRadius(8)
            .padding(.horizontal, 16)
            .padding(.bottom, 10)
            
            // Tab Selector (4 dedicated tabs)
            Picker("", selection: $selectedTab) {
                Label("Журнал", systemImage: "list.bullet.rectangle").tag(0)
                Label("Голоса и Gemini", systemImage: "waveform.and.mic").tag(1)
                Label("Тест речи", systemImage: "theatermasks.fill").tag(2)
                Label("Зона и звук", systemImage: "crop").tag(3)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 16)
            .padding(.bottom, 8)
            
            // Tab Content
            Group {
                switch selectedTab {
                case 0:
                    SubtitleLogView(appState: appState)
                        .padding(.horizontal, 16)
                case 1:
                    VoicesSettingsView(appState: appState, settings: appState.settings)
                case 2:
                    AuditionPlaygroundView(appState: appState, settings: appState.settings)
                default:
                    CaptureZoneSettingsView(appState: appState, settings: appState.settings)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            
            // Bottom Status Bar
            HStack {
                if settings.roiEnabled {
                    Text("SubVoice v1.9.2 • Зона субтитров: X:\(Int(settings.roiXMin * 100))%–\(Int(settings.roiXMax * 100))%, Y:\(Int(settings.roiYMin * 100))%–\(Int(settings.roiYMax * 100))%")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                } else {
                    Text("SubVoice v1.9.2 • Зона субтитров: Весь кадр (Без ограничений)")
                        .font(.caption2)
                        .foregroundColor(.green)
                        .lineLimit(1)
                }
                
                Spacer()
                
                Text("Реплик: \(appState.subtitleLog.count)")
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
            .background(Color(NSColor.windowBackgroundColor).opacity(0.5))
        }
        .frame(minWidth: 480, minHeight: 380)
    }
    
    private var activeEngineBadge: String {
        let female = settings.femaleVoiceID
        if female.starts(with: "gemini:") {
            return "✨ Gemini Live"
        } else if female.starts(with: "qwen3:") {
            return "🧠 Qwen3 MLX"
        } else if female.starts(with: "edge:") {
            return "☁️ Edge TTS"
        } else if female.starts(with: "silero:piper:") {
            return "🎙️ Piper"
        } else if female.starts(with: "silero:v5:") {
            return "🔥 Silero"
        } else {
            return "🍏 macOS"
        }
    }
    
    private var clamshellIcon: String {
        switch appState.clamshellState {
        case .armedLidOpen, .activeLidClosed:
            return "laptopcomputer"
        case .needsAdminPermission:
            return "lock.laptopcomputer"
        case .disabled, .disabledLowBattery, .failed:
            return "laptopcomputer.slash"
        }
    }
    
    private var clamshellTitle: String {
        switch appState.clamshellState {
        case .armedLidOpen:
            return "Крышка: Готов"
        case .activeLidClosed:
            return "Крышка: Закрыта"
        case .needsAdminPermission:
            return "Крышка: Права"
        case .disabledLowBattery:
            return "Крышка: Батарея"
        case .disabled, .failed:
            return "Крышка: Сон"
        }
    }
    
    private var clamshellColor: Color {
        switch appState.clamshellState {
        case .armedLidOpen, .activeLidClosed:
            return .green
        case .needsAdminPermission, .disabledLowBattery:
            return .orange
        case .disabled, .failed:
            return .secondary
        }
    }
}
