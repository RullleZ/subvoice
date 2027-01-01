import SwiftUI
import AppKit

public struct SettingsView: View {
    @ObservedObject var appState: AppState
    @ObservedObject var settings: AppSettings
    
    public var body: some View {
        VoicesSettingsView(appState: appState, settings: settings)
    }
}

// MARK: - 1. Voices & Gemini Settings Tab
public struct VoicesSettingsView: View {
    @ObservedObject var appState: AppState
    @ObservedObject var settings: AppSettings
    
    @State private var isTestingGemini: Bool = false
    @State private var geminiTestStatus: String? = nil
    @State private var geminiTestSuccess: Bool = false
    @State private var isApiKeyVisible: Bool = false
    
    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                
                // Quick Presets Bar
                GroupBox(label: HStack(spacing: 6) {
                    Label("Пресеты движков озвучки", systemImage: "sparkles")
                    InfoHintButton(
                        title: "Пресеты движков озвучки",
                        text: """
• Silero v5 / Piper — локально, 20–50 мс, без интернета и лимитов (лучшие для активных игр).
• Qwen3 0.6B / 1.7B, Fish Drama 3, Chatterbox, VoxCPM2 — тяжёлые MLX-модели на Apple Silicon. При первом выборе скачиваются с HuggingFace (0.6–2 ГБ). В памяти всегда держится только 1 MLX-модель.
• Edge TTS — облачный нейронный голос без ключа.
• Gemini Live — облачный дубляж с каскадом моделей.
"""
                    )
                }) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Выберите готовый профиль голосов или настройте каждого персонажа индивидуально:")
                            .font(.caption)
                            .foregroundColor(.secondary)
                        
                        HStack(spacing: 10) {
                            Button {
                                appState.applyPiperPreset()
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "bolt.fill")
                                    Text("⚡ Piper (50мс, Игра)")
                                }
                                .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(settings.femaleVoiceID.starts(with: "silero:piper:") ? .purple : .secondary.opacity(0.3))
                            
                            Button {
                                appState.applyGeminiPreset()
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "sparkles")
                                    Text("Gemini Live")
                                }
                                .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(settings.femaleVoiceID.starts(with: "gemini:") ? .blue : .secondary.opacity(0.3))
                            
                            Button {
                                appState.applySileroPreset()
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "flame.fill")
                                    Text("Silero")
                                }
                                .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(settings.femaleVoiceID.starts(with: "silero:v5:") ? .orange : .secondary.opacity(0.3))
                            
                            Button {
                                appState.applyEdgePreset()
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "cloud.fill")
                                    Text("Edge TTS")
                                }
                                .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(settings.femaleVoiceID.starts(with: "edge:") ? .teal : .secondary.opacity(0.3))
                            
                            Button {
                                appState.applyQwen3Preset()
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "cpu.fill")
                                    Text("Qwen3 MLX")
                                }
                                .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(settings.femaleVoiceID.starts(with: "qwen3:") ? .indigo : .secondary.opacity(0.3))
                            
                            Button {
                                appState.applyStandardPreset()
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "apple.logo")
                                    Text("macOS")
                                }
                                .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(settings.femaleVoiceID.starts(with: "com.apple.") ? .gray : .secondary.opacity(0.3))
                        }

                        HStack(spacing: 8) {
                            Button {
                                appState.applyQwen3_17BPreset()
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: "brain.head.profile")
                                    Text("Qwen3 1.7B")
                                }
                                .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(settings.femaleVoiceID.starts(with: "qwen3_17b:") ? .indigo : .secondary.opacity(0.3))

                            Button {
                                appState.applyChatterboxPreset()
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: "waveform.and.mic")
                                    Text("Chatterbox")
                                }
                                .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(settings.femaleVoiceID.starts(with: "chatterbox:") ? .pink : .secondary.opacity(0.3))

                            Button {
                                appState.applyFishPreset()
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: "theatermasks.fill")
                                    Text("Fish Drama 3")
                                }
                                .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(settings.femaleVoiceID.starts(with: "fish:") ? .cyan : .secondary.opacity(0.3))

                            Button {
                                appState.applyVoxCPMPreset()
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: "waveform.circle.fill")
                                    Text("VoxCPM2")
                                }
                                .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(settings.femaleVoiceID.starts(with: "voxcpm:") ? .mint : .secondary.opacity(0.3))
                        }

                        Text("⚡ Первая озвучка новой MLX-модели скачает веса с HuggingFace (0.6–2 ГБ) и прогреет Metal. В RAM держится только 1 активная MLX-модель.")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                    .padding(8)
                }
                
                // Engine Fine-Tuning Controls (Qwen3, Edge, Silero, Piper)
                GroupBox(label: HStack(spacing: 6) {
                    Label("Тонкая настройка моделей (Qwen3, Edge, Silero, Piper)", systemImage: "slider.horizontal.3")
                    InfoHintButton(
                        title: "Тонкая настройка моделей",
                        text: """
• Temperature (0.55–1.00): выше — живее эмоции, ниже — стабильнее речь (ниже 0.55 может тянуть гласные).
• Стиль голоса: «Спокойный / Глубокий / Живой» меняет эталонный референс для MLX-моделей.
• Темп и Тон Edge — настройка просодии для Светланы и Дмитрия.
• Пауза Silero — небольшой хвост в конце фразы, чтобы не обрезать согласные.
"""
                    )
                }) {
                    VStack(alignment: .leading, spacing: 10) {
                        // Qwen3-TTS 0.6B Base 8-bit MLX
                        Text("🧠 Qwen3-TTS 0.6B 8-bit MLX (Русский дубляж)")
                            .font(.caption.bold())
                            .foregroundColor(.indigo)
                        
                        HStack(spacing: 10) {
                            Text("Эмоциональность (Temp):")
                                .font(.caption)
                                .frame(width: 170, alignment: .leading)
                            Slider(value: $settings.qwen3Temperature, in: 0.55...1.00, step: 0.05)
                            Text(String(format: "%.2f", settings.qwen3Temperature))
                                .font(.caption.monospaced())
                                .frame(width: 40, alignment: .trailing)
                        }
                        
                        HStack(spacing: 10) {
                            Text("Стабильность (Top-P):")
                                .font(.caption)
                                .frame(width: 170, alignment: .leading)
                            Slider(value: $settings.qwen3TopP, in: 0.70...1.00, step: 0.02)
                            Text(String(format: "%.2f", settings.qwen3TopP))
                                .font(.caption.monospaced())
                                .frame(width: 40, alignment: .trailing)
                        }
                        
                        HStack(spacing: 10) {
                            Text("Характер голоса (Эталон):")
                                .font(.caption)
                                .frame(width: 170, alignment: .leading)
                            Picker("", selection: $settings.qwen3Instruct) {
                                Text("Спокойный и ровный (Рекомендуется)").tag("calm")
                                Text("Глубокий / сдержанный").tag("deep")
                                Text("Живой и бодрый").tag("lively")
                            }
                            .labelsHidden()
                        }
                        
                        Divider()
                        
                        // Edge TTS
                        Text("☁️ Microsoft Edge TTS")
                            .font(.caption.bold())
                            .foregroundColor(.teal)
                        
                        HStack(spacing: 10) {
                            Text("Темп речи Edge:")
                                .font(.caption)
                                .frame(width: 170, alignment: .leading)
                            Slider(
                                value: Binding(
                                    get: { Double(settings.edgeRatePercent) },
                                    set: { settings.edgeRatePercent = Int($0) }
                                ),
                                in: -30...40,
                                step: 5
                            )
                            Text(String(format: "%+d%%", settings.edgeRatePercent))
                                .font(.caption.monospaced())
                                .frame(width: 44, alignment: .trailing)
                        }
                        
                        HStack(spacing: 10) {
                            Text("Тон / Высота Edge:")
                                .font(.caption)
                                .frame(width: 170, alignment: .leading)
                            Slider(
                                value: Binding(
                                    get: { Double(settings.edgePitchHz) },
                                    set: { settings.edgePitchHz = Int($0) }
                                ),
                                in: -20...20,
                                step: 2
                            )
                            Text(String(format: "%+dHz", settings.edgePitchHz))
                                .font(.caption.monospaced())
                                .frame(width: 44, alignment: .trailing)
                        }
                        
                        Divider()
                        
                        // Silero / Piper
                        Text("🔥 Silero v5 / 🎙️ Piper")
                            .font(.caption.bold())
                            .foregroundColor(.orange)
                        
                        HStack(spacing: 10) {
                            Text("Пауза в конце фразы:")
                                .font(.caption)
                                .frame(width: 170, alignment: .leading)
                            Slider(
                                value: Binding(
                                    get: { Double(settings.sileroTrailPadMs) },
                                    set: { settings.sileroTrailPadMs = Int($0) }
                                ),
                                in: 0...200,
                                step: 10
                            )
                            Text("\(settings.sileroTrailPadMs) мс")
                                .font(.caption.monospaced())
                                .frame(width: 52, alignment: .trailing)
                        }
                    }
                    .padding(8)
                }
                
                // Section: Gemini Live Cloud Settings
                GroupBox(label: HStack(spacing: 6) {
                    Label("Облачный дубляж Gemini Live", systemImage: "bolt.fill")
                    InfoHintButton(
                        title: "Gemini Live и каскад моделей",
                        text: """
1. Получи бесплатный ключ в Google AI Studio (aistudio.google.com) и вставь сюда.
2. При лимите 429 или сбое SubVoice автоматически переходит к следующей модели Google с cooldown 90 с (20 с при ошибке).
3. Все 3+3+3 голоса (Kore/Aoede/Leda, Puck/Charon/Fenrir, Charon/Orus/Algenib) есть в каждой актуальной модели.
"""
                    )
                }) {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Text("Студийное качество Google AI Studio: живые человеческие интонации, естественное дыхание и микропаузы.")
                                .font(.caption)
                                .foregroundColor(.secondary)
                            Spacer()
                            Button {
                                if let url = URL(string: "https://aistudio.google.com/app/apikey") {
                                    NSWorkspace.shared.open(url)
                                }
                            } label: {
                                Label("Получить бесплатный ключ", systemImage: "arrow.up.right.square")
                                    .font(.caption)
                            }
                            .buttonStyle(.borderless)
                        }
                        
                        // API Key input
                        HStack(spacing: 10) {
                            Text("API-ключ Google:")
                                .font(.caption.bold())
                                .frame(width: 130, alignment: .leading)
                            
                            HStack {
                                if isApiKeyVisible {
                                    TextField("Вставьте ключ из Google AI Studio (AIzaSy...)", text: $settings.geminiApiKey)
                                        .textFieldStyle(.plain)
                                } else {
                                    SecureField("Вставьте ключ из Google AI Studio (AIzaSy...)", text: $settings.geminiApiKey)
                                        .textFieldStyle(.plain)
                                }
                                
                                Button {
                                    isApiKeyVisible.toggle()
                                } label: {
                                    Image(systemName: isApiKeyVisible ? "eye.slash" : "eye")
                                        .foregroundColor(.secondary)
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(Color(NSColor.controlBackgroundColor))
                            .cornerRadius(6)
                            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.2), lineWidth: 1))
                            .frame(maxWidth: 380)
                            
                            Button {
                                testGeminiConnection()
                            } label: {
                                HStack(spacing: 4) {
                                    if isTestingGemini {
                                        ProgressView()
                                            .controlSize(.small)
                                    } else {
                                        Image(systemName: "checkmark.shield")
                                    }
                                    Text("Проверить ключ")
                                }
                            }
                            .buttonStyle(.bordered)
                            .disabled(settings.geminiApiKey.isEmpty || isTestingGemini)
                        }
                        
                        if let status = geminiTestStatus {
                            HStack {
                                Image(systemName: geminiTestSuccess ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                    .foregroundColor(geminiTestSuccess ? .green : .red)
                                Text(status)
                                    .font(.caption)
                                    .foregroundColor(geminiTestSuccess ? .green : .red)
                            }
                            .padding(8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background((geminiTestSuccess ? Color.green : Color.red).opacity(0.12))
                            .cornerRadius(6)
                        }
                        
                        HStack(spacing: 10) {
                            Text("Модель озвучки:")
                                .font(.caption)
                                .foregroundColor(.secondary)
                                .frame(width: 130, alignment: .leading)
                            Picker("", selection: $settings.geminiModel) {
                                Text("gemini-3.8-flash-lite-tts (Быстрый дубляж SSE)").tag("gemini-3.8-flash-lite-tts")
                                Text("gemini-3.8-flash-tts (Флагман актёрской речи)").tag("gemini-3.8-flash-tts")
                                Text("gemini-live-1 (Live 1 • New WebSocket)").tag("gemini-live-1")
                                Text("gemini-3.8-live (LiveDub WebSocket • ~450мс)").tag("gemini-3.8-live")
                                Text("gemini-3.8-live-extended-thinking (Live Thinking)").tag("gemini-3.8-live-extended-thinking")
                                Text("gemini-3.1-flash-tts-preview (Запасная 3.1 • до 30.01.27)").tag("gemini-3.1-flash-tts-preview")
                                Text("gemini-2.5-flash-preview-tts (Legacy 2.5 Flash • до 30.01.27)").tag("gemini-2.5-flash-preview-tts")
                                Text("gemini-2.5-pro-preview-tts (Legacy 2.5 Pro • до 30.01.27)").tag("gemini-2.5-pro-preview-tts")
                            }
                            .frame(maxWidth: 420)
                        }
                        
                        HStack(spacing: 10) {
                            Text("Модель перефразировки:")
                                .font(.caption)
                                .foregroundColor(.secondary)
                                .frame(width: 130, alignment: .leading)
                            Picker("", selection: $settings.aiRephraseModel) {
                                Text("gemini-3.5-flash-lite (Рекомендуется • Быстрая + высокий лимит)").tag("gemini-3.5-flash-lite")
                                Text("gemini-3.1-flash-lite (Ультра-экономичная)").tag("gemini-3.1-flash-lite")
                                Text("gemini-3.8-flash (Макс. естественность речи)").tag("gemini-3.8-flash")
                                Text("gemini-3.6-flash (Flash 3.6)").tag("gemini-3.6-flash")
                                Text("gemini-4-hydrogen (Gemini 4 Hydrogen)").tag("gemini-4-hydrogen")
                                Text("gemini-3-flash-preview (Legacy 3 Flash)").tag("gemini-3-flash-preview")
                            }
                            .frame(maxWidth: 420)
                        }
                        
                        Text("💡 Работает через потоковый SSE-стриминг аудио. На бесплатном ключе Google AI Studio действует лимит (обычно 3 запроса/мин и ~10/день); для долгой игры нужен платный ключ (Pay-as-you-go).")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                    .padding(8)
                }
                
                // Section: Character Voices Assignment
                GroupBox(label: Label("Выбор голосов персонажей", systemImage: "person.2.fill")) {
                    VStack(alignment: .leading, spacing: 14) {
                        
                        // Female (Lucia)
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text("👩 Женский (Лусия):")
                                    .font(.caption.bold())
                                    .frame(width: 160, alignment: .leading)
                                Picker("", selection: $settings.femaleVoiceID) {
                                    ForEach(appState.ttsEngine.getFemaleVoiceOptions()) { v in
                                        Text(v.displayName).tag(v.id)
                                    }
                                }
                                .frame(maxWidth: 300)
                                
                                Spacer()
                                
                                Button {
                                    appState.testVoice(role: .female)
                                } label: {
                                    Label("Тест", systemImage: "play.circle")
                                }
                                .buttonStyle(.bordered)
                            }
                            HStack {
                                Text("Скорость речи:")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                                    .frame(width: 110, alignment: .leading)
                                Slider(value: $settings.femaleSpeed, in: 0.7...1.6, step: 0.05)
                                    .frame(maxWidth: 220)
                                Text(String(format: "%.2fx", settings.femaleSpeed))
                                    .font(.caption.monospaced())
                                    .frame(width: 45, alignment: .trailing)
                            }
                        }
                        
                        Divider()
                        
                        // Male (Jason)
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text("👨 Мужской (Джейсон):")
                                    .font(.caption.bold())
                                    .frame(width: 160, alignment: .leading)
                                Picker("", selection: $settings.maleVoiceID) {
                                    ForEach(appState.ttsEngine.getMaleVoiceOptions()) { v in
                                        Text(v.displayName).tag(v.id)
                                    }
                                }
                                .frame(maxWidth: 300)
                                
                                Spacer()
                                
                                Button {
                                    appState.testVoice(role: .male)
                                } label: {
                                    Label("Тест", systemImage: "play.circle")
                                }
                                .buttonStyle(.bordered)
                            }
                            HStack {
                                Text("Скорость речи:")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                                    .frame(width: 110, alignment: .leading)
                                Slider(value: $settings.maleSpeed, in: 0.7...1.6, step: 0.05)
                                    .frame(maxWidth: 220)
                                Text(String(format: "%.2fx", settings.maleSpeed))
                                    .font(.caption.monospaced())
                                    .frame(width: 45, alignment: .trailing)
                            }
                        }
                        
                        Divider()
                        
                        // Narrator (Action hints)
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text("📢 Диктор подсказок:")
                                    .font(.caption.bold())
                                    .frame(width: 160, alignment: .leading)
                                Picker("", selection: $settings.narratorVoiceID) {
                                    ForEach(appState.ttsEngine.getNarratorVoiceOptions()) { v in
                                        Text(v.displayName).tag(v.id)
                                    }
                                }
                                .frame(maxWidth: 300)
                                
                                Spacer()
                                
                                Button {
                                    appState.testVoice(role: .narrator)
                                } label: {
                                    Label("Тест", systemImage: "play.circle")
                                }
                                .buttonStyle(.bordered)
                            }
                            HStack {
                                Text("Скорость речи:")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                                    .frame(width: 110, alignment: .leading)
                                Slider(value: $settings.narratorSpeed, in: 0.7...1.6, step: 0.05)
                                    .frame(maxWidth: 220)
                                Text(String(format: "%.2fx", settings.narratorSpeed))
                                    .font(.caption.monospaced())
                                    .frame(width: 45, alignment: .trailing)
                            }
                        }
                        
                        Divider()
                        
                        HStack {
                            Spacer()
                            Button {
                                appState.openSystemVoiceSettings()
                            } label: {
                                Label("Скачать дополнительные системные голоса в Mac...", systemImage: "arrow.down.circle")
                                    .font(.caption)
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                    .padding(8)
                }
            }
            .padding()
        }
    }
    
    private func testGeminiConnection() {
        isTestingGemini = true
        geminiTestStatus = "Проверка ключа и тестовая генерация..."
        geminiTestSuccess = false
        
        Task {
            do {
                let testURL = try await GeminiBridge.shared.testConnection(
                    apiKey: settings.geminiApiKey,
                    voice: "Puck",
                    model: settings.geminiModel
                )
                await MainActor.run {
                    self.isTestingGemini = false
                    self.geminiTestSuccess = true
                    self.geminiTestStatus = "Ключ подтвержден! Модель \(settings.geminiModel) успешно озвучивает."
                    SpatialAudioPlayer.shared.play(
                        fileURL: testURL,
                        channel: .male,
                        pan: 0.0,
                        speed: 1.0,
                        volume: Float(settings.masterVolume)
                    )
                }
            } catch {
                await MainActor.run {
                    self.isTestingGemini = false
                    self.geminiTestSuccess = false
                    self.geminiTestStatus = error.localizedDescription
                }
            }
        }
    }
}

// MARK: - 2. Dedicated Audition Playground Tab
public struct AuditionPlaygroundView: View {
    @ObservedObject var appState: AppState
    @ObservedObject var settings: AppSettings
    
    @State private var customAuditionText: String = "Единственный способ выбраться отсюда живыми — держаться вместе. Доверяешь мне?"
    @State private var auditionSourceInfo: String = "GTA 6 • Лусия"
    @State private var selectedAuditionRole: TTSEngine.RoleType = .female
    @State private var selectedCategory: String = "Все"
    @State private var isPlaying: Bool = false
    
    private let categories = ["Все", "GTA", "Кино", "Игры и книги"]
    
    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                
                // Main Audition Card
                GroupBox(label: Label("Тестовый полигон озвучки", systemImage: "theatermasks.fill")) {
                    VStack(alignment: .leading, spacing: 14) {
                        Text("Введите любой текст или выберите готовую цитату, чтобы вживую услышать выбранный голос:")
                            .font(.caption)
                            .foregroundColor(.secondary)
                        
                        // Row 1: Role Selector & Quick Random Quote Button
                        HStack(spacing: 12) {
                            Picker("Роль:", selection: $selectedAuditionRole) {
                                Text("👩 Лусия").tag(TTSEngine.RoleType.female)
                                Text("👨 Джейсон").tag(TTSEngine.RoleType.male)
                                Text("📢 Диктор").tag(TTSEngine.RoleType.narrator)
                            }
                            .pickerStyle(.segmented)
                            .frame(maxWidth: 320)
                            
                            Spacer()
                            
                            // Category Filter
                            Picker("Категория:", selection: $selectedCategory) {
                                ForEach(categories, id: \.self) { cat in
                                    Text(cat).tag(cat)
                                }
                            }
                            .frame(maxWidth: 160)
                            
                            // Random Quote Button (Clean single dice icon, no double icon!)
                            Button {
                                pickRandomQuote()
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "dice.fill")
                                    Text("Случайная цитата")
                                }
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(.purple)
                            .keyboardShortcut("r", modifiers: [.command])
                            .help("Выбрать случайную фразу (⌘R)")
                        }
                        
                        // Row 2: Quote Source Info Pill
                        if !auditionSourceInfo.isEmpty {
                            HStack(spacing: 6) {
                                Image(systemName: "quote.bubble.fill")
                                    .foregroundColor(.accentColor)
                                    .font(.caption)
                                Text("Цитата: \(auditionSourceInfo)")
                                    .font(.caption.bold())
                                    .foregroundColor(.primary)
                                Spacer()
                                Text("\(customAuditionText.count) симв.")
                                    .font(.caption2.monospaced())
                                    .foregroundColor(.secondary)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color.accentColor.opacity(0.12))
                            .cornerRadius(6)
                        }
                        
                        // Row 3: Custom Text Editor
                        VStack(alignment: .leading, spacing: 4) {
                            TextEditor(text: $customAuditionText)
                                .font(.system(size: 14))
                                .frame(minHeight: 85, maxHeight: 110)
                                .padding(6)
                                .background(Color(NSColor.controlBackgroundColor))
                                .cornerRadius(8)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8)
                                        .stroke(Color.secondary.opacity(0.25), lineWidth: 1)
                                )
                        }
                        
                        // Row 4: Action Buttons (Spacious, prominent, zero overflow)
                        HStack(spacing: 12) {
                            Button {
                                playAudition()
                            } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: isPlaying ? "speaker.wave.3.fill" : "play.fill")
                                    Text("Озвучить выбранным голосом")
                                        .fontWeight(.semibold)
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(.accentColor)
                            .controlSize(.regular)
                            
                            Button {
                                stopAudition()
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "stop.fill")
                                    Text("Стоп")
                                }
                                .padding(.horizontal, 6)
                                .padding(.vertical, 4)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.regular)
                            
                            Button {
                                customAuditionText = ""
                                auditionSourceInfo = ""
                            } label: {
                                Text("Очистить")
                            }
                            .buttonStyle(.borderless)
                            .foregroundColor(.secondary)
                            
                            Spacer()
                            
                            // Active voice readout pill
                            Text("Активный голос: \(activeVoiceName)")
                                .font(.caption2)
                                .foregroundColor(.secondary)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(Color(NSColor.controlBackgroundColor))
                                .cornerRadius(4)
                        }
                    }
                    .padding(10)
                }
                
                // Quick Quote Chips Section
                GroupBox(label: Label("Популярные реплики для быстрого теста", systemImage: "bolt.horizontal.fill")) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Нажмите на любую карточку, чтобы мгновенно загрузить фразу в полигон:")
                            .font(.caption)
                            .foregroundColor(.secondary)
                        
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 8)], spacing: 8) {
                            ForEach(quickSampleQuotes) { quote in
                                Button {
                                    loadQuote(quote)
                                } label: {
                                    VStack(alignment: .leading, spacing: 4) {
                                        HStack {
                                            Text(roleEmoji(for: quote.role))
                                            Text(quote.speaker)
                                                .font(.caption.bold())
                                            Spacer()
                                            Text(quote.source)
                                                .font(.caption2)
                                                .foregroundColor(.secondary)
                                        }
                                        Text("\"\(quote.text)\"")
                                            .font(.caption)
                                            .foregroundColor(.primary)
                                            .lineLimit(2)
                                            .multilineTextAlignment(.leading)
                                    }
                                    .padding(8)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(Color(NSColor.controlBackgroundColor))
                                    .cornerRadius(6)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 6)
                                            .stroke(Color.secondary.opacity(0.15), lineWidth: 1)
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .padding(8)
                }
            }
            .padding()
        }
    }
    
    private var activeVoiceName: String {
        switch selectedAuditionRole {
        case .female:
            return appState.ttsEngine.getFemaleVoiceOptions().first(where: { $0.id == settings.femaleVoiceID })?.name ?? settings.femaleVoiceID
        case .male:
            return appState.ttsEngine.getMaleVoiceOptions().first(where: { $0.id == settings.maleVoiceID })?.name ?? settings.maleVoiceID
        case .narrator:
            return appState.ttsEngine.getNarratorVoiceOptions().first(where: { $0.id == settings.narratorVoiceID })?.name ?? settings.narratorVoiceID
        }
    }
    
    private func roleEmoji(for role: TTSEngine.RoleType) -> String {
        switch role {
        case .female: return "👩"
        case .male: return "👨"
        case .narrator: return "📢"
        }
    }
    
    private var quickSampleQuotes: [AuditionQuote] {
        return Array(AuditionQuotesCatalog.all.prefix(6))
    }
    
    private func loadQuote(_ quote: AuditionQuote) {
        customAuditionText = quote.text
        auditionSourceInfo = quote.displayTitle
        selectedAuditionRole = quote.role
    }
    
    private func pickRandomQuote() {
        let pool: [AuditionQuote]
        switch selectedCategory {
        case "GTA":
            pool = AuditionQuotesCatalog.all.filter { $0.source.contains("GTA") }
        case "Кино":
            pool = AuditionQuotesCatalog.all.filter {
                $0.source.contains("Брат") || $0.source.contains("Матрица") ||
                $0.source.contains("Крёстный") || $0.source.contains("Бойцовский") ||
                $0.source.contains("Интерстеллар") || $0.source.contains("Криминальное")
            }
        case "Игры и книги":
            pool = AuditionQuotesCatalog.all.filter {
                $0.source.contains("Ведьмак") || $0.source.contains("Мастер")
            }
        default:
            pool = AuditionQuotesCatalog.all
        }
        
        if let quote = pool.randomElement() ?? AuditionQuotesCatalog.all.randomElement() {
            loadQuote(quote)
        }
    }
    
    private func playAudition() {
        isPlaying = true
        appState.testVoice(role: selectedAuditionRole, customText: customAuditionText)
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
            self.isPlaying = false
        }
    }
    
    private func stopAudition() {
        isPlaying = false
        appState.ttsEngine.stop()
    }
}

// MARK: - 3. Capture Zone & Audio Settings Tab
public struct CaptureZoneSettingsView: View {
    @ObservedObject var appState: AppState
    @ObservedObject var settings: AppSettings
    @State private var newPresetName: String = ""
    @State private var editingPresetId: UUID? = nil
    @State private var editingPresetName: String = ""
    @State private var isTestingCustomLLM: Bool = false
    @State private var customLLMTestStatus: String = ""
    @State private var macBridgeToken: String = UserDefaults.standard.string(forKey: "macBridgeToken") ?? ""
    @State private var isTestingMacBridge: Bool = false
    @State private var macBridgeStatus: String = ""
    
    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                
                // Section 0: Closed-Lid Mode (Clamshell + Virtual Display)
                GroupBox(label: Label("Работа при полностью закрытой крышке MacBook", systemImage: "laptopcomputer")) {
                    VStack(alignment: .leading, spacing: 10) {
                        Toggle(isOn: Binding(
                            get: { settings.closedLidMode },
                            set: { appState.setClosedLidMode($0) }
                        )) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Не засыпать при закрытой крышке (PS Remote Play + SubVoice)")
                                    .fontWeight(.medium)
                                Text("Отключает сон по датчику крышки (pmset disablesleep), автоматически создаёт виртуальный 1080p-монитор при закрытии крышки и переподключает захват PS Remote Play. При выходе из SubVoice или заряде батареи ≤ 10% обычный сон восстанавливается автоматически.")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                        }
                        
                        HStack(spacing: 10) {
                            switch appState.clamshellState {
                            case .armedLidOpen:
                                Label("Готов к закрытию крышки (сон отключён, при закрытии включится виртуальный 1080p-экран)", systemImage: "checkmark.circle.fill")
                                    .font(.caption)
                                    .foregroundColor(.green)
                            case .activeLidClosed(let vID):
                                Label("Крышка закрыта — активен виртуальный экран\(vID != nil ? " (ID \(vID!))" : "")", systemImage: "display")
                                    .font(.caption)
                                    .foregroundColor(.green)
                            case .needsAdminPermission:
                                Label("Требуется разовое разрешение администратора для управления сном (pmset)", systemImage: "lock.shield")
                                    .font(.caption)
                                    .foregroundColor(.orange)
                                Spacer()
                                Button("Разрешить") {
                                    appState.toggleClosedLidMode()
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                            case .disabledLowBattery:
                                Label("Отключено защитой батареи (заряд ≤ 10% без зарядки)", systemImage: "battery.25")
                                    .font(.caption)
                                    .foregroundColor(.orange)
                            case .disabled:
                                Label("Выключено — MacBook засыпает при закрытии крышки как обычно", systemImage: "moon.zzz")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            case .failed(let msg):
                                Label("Ошибка: \(msg)", systemImage: "exclamationmark.triangle")
                                    .font(.caption)
                                    .foregroundColor(.red)
                            }
                        }
                    }
                    .padding(8)
                }
                
                // Section 1: Interactive Screen Selection (ROI)
                GroupBox(label: HStack(spacing: 6) {
                    Label("Область захвата субтитров на экране", systemImage: "crop")
                    InfoHintButton(
                        title: "Область захвата (ROI)",
                        text: """
Выдели прямоугольником только полосу субтитров в нижней части экрана игры.
Всё, что находится вне рамки (миникарта, патроны, подсказки кнопок), OCR полностью игнорирует — это ускоряет распознавание и убирает ложные срабатывания.
"""
                    )
                }) {
                    VStack(alignment: .leading, spacing: 14) {
                        Text("Настройте зону, где появляются субтитры. Это отсекает лишний текст интерфейса по краям экрана.")
                            .font(.caption)
                            .foregroundColor(.secondary)
                        
                        // Interactive Screen Selection Button
                        Button {
                            appState.startInteractiveRegionSelection()
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "viewfinder")
                                    .font(.title3)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Выделить область прямо поверх игры")
                                        .font(.headline)
                                    Text("Приложение переключится на окно игры и позволит нарисовать рамку мышью")
                                        .font(.caption2)
                                        .opacity(0.85)
                                }
                                Spacer()
                                Image(systemName: "arrow.up.forward.app")
                            }
                            .padding(.vertical, 6)
                            .padding(.horizontal, 10)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.green)
                        
                        // ROI Enable Toggle
                        Toggle(isOn: $settings.roiEnabled) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Ограничивать область субтитров (ROI)")
                                    .font(.caption.bold())
                                Text(settings.roiEnabled ? "Включено: субтитры захватываются строго внутри указанной рамки." : "Выключено: захват по всему экрану/окну без ограничений.")
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                            }
                        }
                        .toggleStyle(.checkbox)
                        
                        if settings.roiEnabled {
                            // Saved User ROI Presets
                            VStack(alignment: .leading, spacing: 8) {
                                Text("Мои шаблоны зон (сохраняются между запусками):")
                                    .font(.caption.bold())
                                
                                HStack(spacing: 8) {
                                    TextField("Название игры или шаблона (напр. GTA 6)...", text: $newPresetName)
                                        .textFieldStyle(.roundedBorder)
                                    Button {
                                        settings.saveCurrentROIPreset(name: newPresetName)
                                        newPresetName = ""
                                    } label: {
                                        Label("Сохранить текущую зону", systemImage: "bookmark.fill")
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .disabled(newPresetName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                                }
                                
                                if !settings.savedROIPresets.isEmpty {
                                    ScrollView(.horizontal, showsIndicators: false) {
                                        HStack(spacing: 8) {
                                            ForEach(settings.savedROIPresets) { preset in
                                                HStack(spacing: 6) {
                                                    Button {
                                                        settings.applyROIPreset(preset)
                                                    } label: {
                                                        Text("📌 \(preset.name)")
                                                            .font(.caption.bold())
                                                    }
                                                    .buttonStyle(.plain)
                                                    
                                                    Button {
                                                        editingPresetId = preset.id
                                                        editingPresetName = preset.name
                                                    } label: {
                                                        Image(systemName: "pencil")
                                                            .font(.caption2)
                                                            .foregroundColor(.secondary)
                                                    }
                                                    .buttonStyle(.plain)
                                                    .help("Переименовать или обновить координаты пресета")
                                                    
                                                    Button {
                                                        settings.deleteROIPreset(id: preset.id)
                                                        if editingPresetId == preset.id {
                                                            editingPresetId = nil
                                                        }
                                                    } label: {
                                                        Image(systemName: "xmark.circle.fill")
                                                            .font(.caption)
                                                            .foregroundColor(.secondary)
                                                    }
                                                    .buttonStyle(.plain)
                                                }
                                                .padding(.horizontal, 10)
                                                .padding(.vertical, 5)
                                                .background(Color.accentColor.opacity(0.14))
                                                .cornerRadius(6)
                                            }
                                        }
                                    }
                                }
                                
                                if let editId = editingPresetId,
                                   let presetToEdit = settings.savedROIPresets.first(where: { $0.id == editId }) {
                                    HStack(spacing: 8) {
                                        TextField("Название пресета...", text: $editingPresetName)
                                            .textFieldStyle(.roundedBorder)
                                        Button("Изменить зону мышкой") {
                                            settings.updateROIPreset(id: editId, name: editingPresetName, updateRegionToCurrent: false)
                                            RegionSelectionOverlay.shared.startSelection(
                                                windowFrame: nil,
                                                initialROI: (presetToEdit.xMin, presetToEdit.xMax, presetToEdit.yMin, presetToEdit.yMax)
                                            ) { xMin, xMax, yMin, yMax in
                                                settings.roiXMin = xMin
                                                settings.roiXMax = xMax
                                                settings.roiYMin = yMin
                                                settings.roiYMax = yMax
                                                settings.updateROIPreset(id: editId, name: editingPresetName, updateRegionToCurrent: true)
                                            }
                                            editingPresetId = nil
                                        }
                                        .buttonStyle(.borderedProminent)
                                        Button("Сохранить имя") {
                                            settings.updateROIPreset(id: editId, name: editingPresetName, updateRegionToCurrent: false)
                                            editingPresetId = nil
                                        }
                                        .buttonStyle(.bordered)
                                        Button("Отмена") {
                                            editingPresetId = nil
                                        }
                                        .buttonStyle(.plain)
                                    }
                                    .padding(6)
                                    .background(Color.secondary.opacity(0.08))
                                    .cornerRadius(6)
                                }
                            }
                        }
                    }
                    .padding(8)
                }
                
                // Section 3: Concurrent Multi-Speaker Handling
                GroupBox(label: HStack(spacing: 6) {
                    Label("Несколько говорящих одновременно", systemImage: "headphones")
                    InfoHintButton(
                        title: "Режим нескольких говорящих",
                        text: """
• «Последовательно» — каждая реплика ждёт окончания предыдущей.
• «Стерео» — женский и мужской голоса могут звучать одновременно, разведённые по левому и правому каналу.
"""
                    )
                }) {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Когда в субтитрах одновременно говорят два персонажа (например, Лусия и Джейсон):")
                            .font(.caption)
                            .foregroundColor(.secondary)
                        
                        Picker("", selection: $settings.multiSpeakerMode) {
                            ForEach(MultiSpeakerMode.allCases) { mode in
                                Text(mode.title).tag(mode)
                            }
                        }
                        .pickerStyle(.radioGroup)
                        .padding(.vertical, 4)
                        
                        Text(settings.multiSpeakerMode.subtitle)
                            .font(.caption)
                            .foregroundColor(.accentColor)
                            .padding(8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.accentColor.opacity(0.10))
                            .cornerRadius(6)
                        
                        if settings.multiSpeakerMode == .stereoPan {
                            HStack {
                                Text("Ширина стерео-панорамы:")
                                    .font(.caption)
                                Slider(value: $settings.stereoPanWidth, in: 0.3...1.0, step: 0.05)
                                    .frame(maxWidth: 220)
                                Text("\(Int(settings.stereoPanWidth * 100))%")
                                    .font(.caption.monospaced())
                                    .frame(width: 45, alignment: .trailing)
                            }
                        }
                    }
                    .padding(8)
                }
                
                // Section 4: General Toggles
                GroupBox(label: HStack(spacing: 6) {
                    Label("Поведение субтитров", systemImage: "gearshape.fill")
                    InfoHintButton(
                        title: "ИИ-перефразирование и ударения",
                        text: """
• ИИ-перефразирование исправляет опечатки OCR, восстанавливает «ё» и заменяет омографы на однозначные синонимы.
• Провайдер «Локальная / Своя LLM» работает с LM Studio (http://127.0.0.1:1234/v1), Ollama (http://127.0.0.1:11434/v1), OpenRouter, Groq и OpenAI.
• Таймаут ИИ (по умолчанию 1.0 с): если модель не успела — сразу озвучивается оригинал.
• Словарь произношений (0 мс, офлайн): по 1 строке «слово = замена» или «слово = /ipa/».
"""
                    )
                }) {
                    VStack(alignment: .leading, spacing: 12) {
                        Toggle(isOn: $settings.voiceActionHintsEnabled) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Озвучивать подсказки действий и цели миссий")
                                    .fontWeight(.medium)
                                Text("Например: «Следуйте за Джейсоном». Если выключено — звучат только диалоги героев.")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                        }
                        
                        Divider()
                        
                        Toggle(isOn: $settings.speakSpeakerNames) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Произносить имя говорящего перед фразой")
                                    .fontWeight(.medium)
                                Text("Например: «Лусия: Это не мы!». Если выключено — звучит только чистая реплика.")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                        }
                        
                        Divider()
                        
                        Toggle(isOn: $settings.requireCyrillicSubtitles) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Только русские субтитры (фильтр вывесок и номеров)")
                                    .fontWeight(.medium)
                                Text("Игнорирует латиницу, дорожные знаки, вывески, номера машин и КАПС-надписи в игре.")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                        }
                        
                        Divider()
                        
                        Toggle(isOn: $settings.requireSpeakerColon) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Только реплики с двоеточием (Имя: Текст)")
                                    .fontWeight(.medium)
                                Text("Игнорирует названия районов на карте, рек и любой текст без имени/статуса говорящего перед двоеточием.")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                        }
                        
                        Divider()
                        
                        Toggle(isOn: $settings.softenProfanity) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Замена мата на мягкие выражения (~0 мс)")
                                    .fontWeight(.medium)
                                Text("Мгновенно заменяет нецензурную лексику на мягкие разговорные аналоги без задержки.")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                        }
                        
                        if settings.softenProfanity {
                            Picker("Режим фильтра:", selection: $settings.profanityFilterLevel) {
                                ForEach(ProfanityFilterLevel.allCases) { level in
                                    Text(level.displayName).tag(level)
                                }
                            }
                            .pickerStyle(.segmented)
                            .padding(.leading, 20)
                        }
                        
                        Toggle(isOn: $settings.aiRephraseEnabled) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("ИИ-перефразирование и замена омографов")
                                    .fontWeight(.medium)
                                Text("Перед озвучкой исправляет OCR, восстанавливает «ё» и заменяет слова с разным ударением через Gemini или локальную LLM (LM Studio / Ollama).")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                        }
                        
                        if settings.aiRephraseEnabled {
                            Picker("Провайдер ИИ:", selection: $settings.aiRephraseProvider) {
                                ForEach(AIRephraseProvider.allCases) { prov in
                                    Text(prov.displayName).tag(prov)
                                }
                            }
                            .padding(.leading, 20)
                            
                            Picker("Сила перефразирования:", selection: $settings.aiRephraseStrength) {
                                ForEach(AIRephraseStrength.allCases) { strength in
                                    Text(strength.displayName).tag(strength)
                                }
                            }
                            .pickerStyle(.segmented)
                            .padding(.leading, 20)
                            
                            HStack(spacing: 8) {
                                Text("Таймаут ИИ:")
                                    .font(.caption)
                                    .frame(width: 90, alignment: .leading)
                                Slider(value: $settings.aiRephraseTimeoutSeconds, in: 0.4...3.0, step: 0.1)
                                Text(String(format: "%.1f с", settings.aiRephraseTimeoutSeconds))
                                    .font(.caption.monospacedDigit())
                                    .frame(width: 40, alignment: .trailing)
                            }
                            .padding(.leading, 20)
                            
                            if settings.aiRephraseProvider == .openaiCompatible {
                                VStack(alignment: .leading, spacing: 6) {
                                    HStack {
                                        Text("Base URL:")
                                            .font(.caption)
                                            .frame(width: 90, alignment: .leading)
                                        TextField("http://127.0.0.1:1234/v1", text: $settings.aiRephraseBaseURL)
                                            .textFieldStyle(.roundedBorder)
                                    }
                                    HStack {
                                        Text("Модель:")
                                            .font(.caption)
                                            .frame(width: 90, alignment: .leading)
                                        TextField("google/gemma-4-e4b", text: $settings.aiRephraseCustomModel)
                                            .textFieldStyle(.roundedBorder)
                                    }
                                    HStack {
                                        Text("API Key:")
                                            .font(.caption)
                                            .frame(width: 90, alignment: .leading)
                                        SecureField("Опционально (пусто для LM Studio / Ollama)", text: $settings.aiRephraseCustomApiKey)
                                            .textFieldStyle(.roundedBorder)
                                    }
                                    HStack(spacing: 8) {
                                        Button {
                                            isTestingCustomLLM = true
                                            customLLMTestStatus = "Проверяю подключение..."
                                            let url = settings.aiRephraseBaseURL
                                            let key = settings.aiRephraseCustomApiKey
                                            let mdl = settings.aiRephraseCustomModel
                                            Task {
                                                let result = await SpeechCleaner.testOpenAICompatibleConnection(
                                                    baseURL: url,
                                                    apiKey: key,
                                                    model: mdl
                                                )
                                                await MainActor.run {
                                                    isTestingCustomLLM = false
                                                    customLLMTestStatus = result.message
                                                }
                                            }
                                        } label: {
                                            HStack(spacing: 6) {
                                                if isTestingCustomLLM {
                                                    ProgressView().controlSize(.small)
                                                }
                                                Text(isTestingCustomLLM ? "Проверка..." : "Проверить подключение")
                                            }
                                        }
                                        .disabled(isTestingCustomLLM)
                                        
                                        if !customLLMTestStatus.isEmpty {
                                            Text(customLLMTestStatus)
                                                .font(.caption)
                                                .foregroundColor(customLLMTestStatus.hasPrefix("✅") ? .green : .orange)
                                                .lineLimit(2)
                                        }
                                    }
                                    
                                    Divider().padding(.vertical, 2)
                                    
                                    VStack(alignment: .leading, spacing: 6) {
                                        HStack(spacing: 6) {
                                            Text("Фоновая связка с iPhone (Mac Bridge :18945)")
                                                .font(.caption.bold())
                                            InfoHintButton(
                                                title: "Фоновая связка с iPhone (Mac Bridge)",
                                                text: """
• Устанавливает лёгкий фоновый процесс (LaunchAgent, ~12 МБ RAM, 0% CPU), который работает даже при закрытом окне SubVoice.app.
• Позволяет с iPhone одним нажатием проверять статус, запускать и останавливать LM Studio или Ollama на Mac.
• Токен опционален (если укажешь — впиши такой же на iPhone).
"""
                                            )
                                        }
                                        HStack {
                                            Text("Токен:")
                                                .font(.caption)
                                                .frame(width: 90, alignment: .leading)
                                            SecureField("Опционально (пусто — доступ внутри Wi-Fi)", text: $macBridgeToken)
                                                .textFieldStyle(.roundedBorder)
                                                .onChange(of: macBridgeToken) { _, val in
                                                    UserDefaults.standard.set(val, forKey: "macBridgeToken")
                                                }
                                        }
                                        HStack(spacing: 8) {
                                            Button("Запустить фон") {
                                                let res = MacBridgeClient.installAndStartDaemon(token: macBridgeToken)
                                                macBridgeStatus = res.message
                                            }
                                            .buttonStyle(.borderedProminent)
                                            .controlSize(.small)
                                            
                                            Button("Остановить фон") {
                                                let res = MacBridgeClient.stopDaemon()
                                                macBridgeStatus = res.message
                                            }
                                            .buttonStyle(.bordered)
                                            .controlSize(.small)
                                            
                                            Button {
                                                isTestingMacBridge = true
                                                macBridgeStatus = "Проверяю связку..."
                                                let t = macBridgeToken
                                                Task {
                                                    let res = await MacBridgeClient.checkHealth(
                                                        bridgeURL: "http://127.0.0.1:\(MacBridgeClient.defaultPort)",
                                                        token: t
                                                    )
                                                    await MainActor.run {
                                                        isTestingMacBridge = false
                                                        macBridgeStatus = res.message
                                                    }
                                                }
                                            } label: {
                                                HStack(spacing: 4) {
                                                    if isTestingMacBridge {
                                                        ProgressView().controlSize(.mini)
                                                    }
                                                    Text(isTestingMacBridge ? "Проверка..." : "Проверить связку")
                                                }
                                            }
                                            .buttonStyle(.bordered)
                                            .controlSize(.small)
                                            .disabled(isTestingMacBridge)
                                        }
                                        if !macBridgeStatus.isEmpty {
                                            Text(macBridgeStatus)
                                                .font(.caption)
                                                .foregroundColor(macBridgeStatus.hasPrefix("✅") ? .green : .orange)
                                                .lineLimit(2)
                                        }
                                    }
                                }
                                .padding(.leading, 20)
                            } else if settings.geminiApiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                Text("⚠️ Для работы ИИ-перефразирования укажите Gemini API Key во вкладке «Голоса и Gemini».")
                                    .font(.caption)
                                    .foregroundColor(.orange)
                                    .padding(.leading, 20)
                            }
                        }
                        
                        Divider().padding(.vertical, 4)
                        
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Словарь произношений и ударений (офлайн, 0 мс)")
                                .font(.caption.bold())
                            Text("Офлайн «ё»-фикатор и IPA для частых слов работают автоматически. Свои замены (по 1 на строку): «слово = как читать» или «слово = /ipa/».")
                                .font(.caption2)
                                .foregroundColor(.secondary)
                            TextEditor(text: $settings.customPronunciationDict)
                                .font(.system(.caption, design: .monospaced))
                                .frame(height: 68)
                                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.25)))
                        }
                        
                        Divider()
                        
                        Toggle(isOn: $settings.allowCloudFallbackToLocal) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Переходить на локальную модель при сбое/лимите Gemini")
                                    .fontWeight(.medium)
                                Text("Если выключено (рекомендуется) — голоса никогда не смешиваются на ходу при ошибке API.")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                        }
                        
                        if settings.allowCloudFallbackToLocal {
                            Picker("Резервная локальная модель:", selection: $settings.cloudFallbackLocalModel) {
                                ForEach(LocalFallbackModel.allCases) { model in
                                    Text(model.displayName).tag(model)
                                }
                            }
                            .pickerStyle(.menu)
                            .padding(.leading, 20)
                        }
                    }
                    .padding(8)
                }
                
                // Section 5: Window, Menu Bar Tray & Floating HUD
                GroupBox(label: HStack(spacing: 6) {
                    Label("Окно, трей и плавающая панель", systemImage: "macwindow.on.rectangle")
                    InfoHintButton(
                        title: "Трей и плавающая панель",
                        text: """
• Иконка в трее позволяет переключать модели и скорость без открытия главного окна.
• Плавающая панель остаётся поверх игры — удобно подкручивать громкость, скорость, temp и переключать движок на ходу.
"""
                    )
                }) {
                    VStack(alignment: .leading, spacing: 12) {
                        Toggle(isOn: $settings.showMenuBarIcon) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Показывать значок SubVoice в верхней панели (трей)")
                                    .fontWeight(.medium)
                                Text("Выключите, чтобы полностью убрать иконку из строки меню macOS. Главное окно всегда можно вернуть кликом по иконке в Dock.")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                        }
                        
                        Divider()
                        
                        Toggle(isOn: $settings.floatingHUDAllSpaces) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Показывать плавающее мини-окно на всех рабочих столах")
                                    .fontWeight(.medium)
                                Text("По умолчанию выключено — мини-панель привязана только к тому рабочему столу (Space), на котором она была открыта.")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                        }
                        
                        Divider()
                        
                        Toggle(isOn: $settings.launchInMiniMode) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Запускать SubVoice сразу в мини-режиме")
                                    .fontWeight(.medium)
                                Text("При запуске приложения сразу открывается плавающая мини-панель, а главное окно остаётся скрытым.")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                        }
                    }
                    .padding(8)
                }
                
                // Reset Button
                HStack {
                    Spacer()
                    Button("Сбросить все настройки к стандартным") {
                        settings.resetToDefaults()
                    }
                    .foregroundColor(.secondary)
                    Spacer()
                }
                .padding(.top, 4)
            }
            .padding()
        }
    }
}

private struct InfoHintButton: View {
    let title: String
    let text: String
    @State private var isPresented = false

    var body: some View {
        Button {
            isPresented.toggle()
        } label: {
            Image(systemName: "info.circle")
                .font(.caption)
                .foregroundColor(.secondary)
        }
        .buttonStyle(.plain)
        .help("Справка: \(title)")
        .popover(isPresented: $isPresented, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 6) {
                Text(title)
                    .font(.headline)
                Text(text.trimmingCharacters(in: .whitespacesAndNewlines))
                    .font(.caption)
                    .foregroundColor(.primary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(12)
            .frame(width: 320, alignment: .leading)
        }
    }
}
