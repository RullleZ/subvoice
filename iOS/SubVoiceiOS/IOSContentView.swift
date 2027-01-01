import SwiftUI
import ReplayKit
import PhotosUI

struct BroadcastPickerView: UIViewRepresentable {
    let preferredExtension: String
    var triggerCount: Int = 0

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> RPSystemBroadcastPickerView {
        let picker = RPSystemBroadcastPickerView(frame: CGRect(x: 0, y: 0, width: 64, height: 64))
        picker.preferredExtension = preferredExtension
        picker.showsMicrophoneButton = false
        context.coordinator.lastTriggerCount = triggerCount
        return picker
    }

    func updateUIView(_ uiView: RPSystemBroadcastPickerView, context: Context) {
        uiView.preferredExtension = preferredExtension
        if context.coordinator.lastTriggerCount != triggerCount {
            context.coordinator.lastTriggerCount = triggerCount
            DispatchQueue.main.async {
                if let button = uiView.subviews.first(where: { $0 is UIButton }) as? UIButton {
                    button.sendActions(for: .touchUpInside)
                }
            }
        }
    }

    final class Coordinator {
        var lastTriggerCount: Int = 0
    }
}

struct IOSContentView: View {
    @StateObject private var coordinator = IOSVoiceCoordinator()
    @State private var selectedPhotoItem: PhotosPickerItem? = nil
    private let extensionBundleID = "com.subvoice.ios.broadcast"

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 16) {
                        BroadcastPickerView(
                            preferredExtension: extensionBundleID,
                            triggerCount: coordinator.broadcastPickerTriggerCount
                        )
                            .frame(width: 56, height: 56)
                            .background(Color.accentColor.opacity(0.15))
                            .clipShape(Circle())

                        VStack(alignment: .leading, spacing: 4) {
                            Text("Начать трансляцию экрана")
                                .font(.headline)
                            Text("Нажми на иконку слева, выбери SubVoice и сверни приложение.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    HStack {
                        Circle()
                            .fill(coordinator.isListeningForBroadcast ? Color.green : Color.orange)
                            .frame(width: 10, height: 10)
                        Text(coordinator.statusMessage)
                            .font(.subheadline)
                    }

                    Toggle("Фоновый режим для игр (Keep-Alive)", isOn: $coordinator.keepAliveEnabled)

                    Button {
                        coordinator.toggleVoiceoverPause()
                    } label: {
                        Label(
                            coordinator.isVoiceoverPaused ? "Продолжить озвучку" : "Поставить озвучку на паузу",
                            systemImage: coordinator.isVoiceoverPaused ? "play.fill" : "pause.fill"
                        )
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(coordinator.isVoiceoverPaused ? .green : .orange)
                } header: {
                    HStack {
                        Text("Захват экрана (ReplayKit)")
                        Spacer()
                        InfoHintButton(
                            title: "Захват экрана (ReplayKit)",
                            text: """
1. Нажми круглую иконку трансляции → выбери SubVoice → «Начать вещание».
2. Сверни SubVoice и открой игру.
3. Оставь включённым Keep-Alive, чтобы iOS не усыпляла озвучку в фоне.
4. Для iOS 18+ можно добавить кнопки «Старт / Пауза / Стоп SubVoice» прямо в Пункт управления.
"""
                        )
                    }
                }

                Section {
                    Toggle("Только русские субтитры", isOn: $coordinator.cyrillicOnly)
                    Toggle("Только диалоги (имя / статус с двоеточием)", isOn: $coordinator.requireSpeakerColon)

                    // Visual game screen preview matching real screenshot aspect ratio (no cropping!)
                    let previewImage = coordinator.roiBackgroundImageData.flatMap { UIImage(data: $0) }
                    let previewAspect: CGFloat = {
                        guard let img = previewImage, img.size.height > 0 else { return 16.0 / 9.0 }
                        return max(0.4, min(2.6, img.size.width / img.size.height))
                    }()

                    GeometryReader { geo in
                        let w = geo.size.width
                        let h = geo.size.height
                        let boxW = CGFloat(coordinator.roiWidth) * w
                        let boxH = CGFloat(coordinator.roiHeight) * h
                        let boxX = CGFloat(max(0.0, min(1.0 - coordinator.roiWidth, coordinator.roiLeftOffset))) * w
                        // Vision/CIImage Y=0 is at bottom; SwiftUI Y=0 is at top
                        let boxY = h - CGFloat(coordinator.roiBottomOffset + coordinator.roiHeight) * h

                        ZStack(alignment: .topLeading) {
                            RoundedRectangle(cornerRadius: 8)
                                .fill(Color.black.opacity(0.85))
                                .overlay {
                                    if let uiImage = previewImage {
                                        Image(uiImage: uiImage)
                                            .resizable()
                                            .scaledToFit()
                                            .opacity(coordinator.roiBackgroundOpacity)
                                    } else {
                                        Text("Экран игры (16:9) — перетащи рамку")
                                            .font(.caption2)
                                            .foregroundStyle(.white.opacity(0.45))
                                    }
                                }
                                .clipShape(RoundedRectangle(cornerRadius: 8))

                            RoundedRectangle(cornerRadius: 4)
                                .fill(Color.green.opacity(0.25))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 4)
                                        .stroke(Color.green, lineWidth: 2)
                                )
                                .frame(width: max(24, boxW), height: max(18, boxH))
                                .offset(x: max(0, min(w - boxW, boxX)), y: max(0, min(h - boxH, boxY)))
                                .gesture(
                                    DragGesture()
                                        .onChanged { value in
                                            let newLeft = Double(value.location.x / w) - coordinator.roiWidth / 2.0
                                            let newBottom = 1.0 - Double(value.location.y / h) - coordinator.roiHeight / 2.0
                                            coordinator.roiLeftOffset = max(0.0, min(1.0 - coordinator.roiWidth, newLeft))
                                            coordinator.roiBottomOffset = max(0.0, min(1.0 - coordinator.roiHeight, newBottom))
                                        }
                                )
                        }
                    }
                    .aspectRatio(previewAspect, contentMode: .fit)
                    .padding(.vertical, 4)

                    HStack {
                        PhotosPicker(selection: $selectedPhotoItem, matching: .images) {
                            Label(
                                coordinator.roiBackgroundImageData == nil ? "Выбрать фон (скриншот)" : "Сменить фон",
                                systemImage: "photo"
                            )
                            .font(.subheadline)
                        }
                        Spacer()
                        if coordinator.roiBackgroundImageData != nil {
                            Button("Убрать", role: .destructive) {
                                coordinator.clearROIBackgroundImage()
                            }
                            .font(.subheadline)
                        }
                    }
                    .onChange(of: selectedPhotoItem) { _, newItem in
                        guard let newItem else { return }
                        Task { @MainActor in
                            if let data = try? await newItem.loadTransferable(type: Data.self) {
                                coordinator.setROIBackgroundImageData(data)
                            }
                        }
                    }

                    if coordinator.roiBackgroundImageData != nil {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Прозрачность фона: \(Int(coordinator.roiBackgroundOpacity * 100))%")
                                .font(.caption)
                            Slider(value: $coordinator.roiBackgroundOpacity, in: 0.05...1.0, step: 0.05)
                        }
                    }

                    HStack(spacing: 8) {
                        Button("Стандарт") {
                            coordinator.applyROIPreset(bottom: 0.03, height: 0.20, width: 0.70)
                        }
                        .buttonStyle(.bordered)
                        Button("Узкая") {
                            coordinator.applyROIPreset(bottom: 0.04, height: 0.14, width: 0.60)
                        }
                        .buttonStyle(.bordered)
                        Button("Весь экран") {
                            coordinator.applyROIPreset(bottom: 0.0, height: 1.0, width: 1.0)
                        }
                        .buttonStyle(.bordered)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text("Сдвиг слева: \(Int(coordinator.roiLeftOffset * 100))%")
                            .font(.caption)
                        Slider(value: $coordinator.roiLeftOffset, in: 0.0...0.70, step: 0.02)

                        Text("Отступ снизу: \(Int(coordinator.roiBottomOffset * 100))%")
                            .font(.caption)
                        Slider(value: $coordinator.roiBottomOffset, in: 0.0...0.60, step: 0.02)

                        Text("Высота зоны: \(Int(coordinator.roiHeight * 100))%")
                            .font(.caption)
                        Slider(value: $coordinator.roiHeight, in: 0.08...1.0, step: 0.02)

                        Text("Ширина зоны: \(Int(coordinator.roiWidth * 100))%")
                            .font(.caption)
                        Slider(value: $coordinator.roiWidth, in: 0.20...1.0, step: 0.05)
                    }
                } header: {
                    HStack {
                        Text("Зона субтитров и фильтр HUD")
                        Spacer()
                        InfoHintButton(
                            title: "Зона субтитров (ROI) и фильтр",
                            text: """
• Перетащи зелёную рамку прямо на место, где игра показывает субтитры — текст за пределами рамки игнорируется.
• Можно загрузить скриншот игры как фон, чтобы точно прицелиться.
• «Только русские» отсеивает английские вывески и номера.
• «Только диалоги» отсеивает HUD без двоеточия (если в игре нет имён персонажей перед репликой — выключи).
"""
                        )
                    }
                }

                Section {
                    Picker(
                        "Движок",
                        selection: Binding(
                            get: { coordinator.enginePreset },
                            set: { coordinator.applyEnginePreset($0) }
                        )
                    ) {
                        ForEach(VoiceEnginePreset.allCases) { preset in
                            Text(preset.title).tag(preset)
                        }
                    }
                    .pickerStyle(.segmented)

                    Text(enginePresetDescription)
                        .font(.caption2)
                        .foregroundStyle(.secondary)

                    if coordinator.enginePreset == .edge {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Темп речи Edge: \(String(format: "%+d%%", coordinator.edgeRatePercent))")
                                .font(.caption)
                            Slider(
                                value: Binding(
                                    get: { Double(coordinator.edgeRatePercent) },
                                    set: { coordinator.edgeRatePercent = Int($0) }
                                ),
                                in: -30...40,
                                step: 5
                            )
                            Text("Тон / Высота Edge: \(String(format: "%+dHz", coordinator.edgePitchHz))")
                                .font(.caption)
                            Slider(
                                value: Binding(
                                    get: { Double(coordinator.edgePitchHz) },
                                    set: { coordinator.edgePitchHz = Int($0) }
                                ),
                                in: -20...20,
                                step: 2
                            )
                        }
                    }

                    let femaleOpts = filteredVoices(coordinator.femaleVoiceOptions)
                    let maleOpts = filteredVoices(coordinator.maleVoiceOptions)
                    let narratorOpts = filteredVoices(coordinator.narratorVoiceOptions)

                    Picker("👩 Женский (Лусия)", selection: $coordinator.femaleVoiceID) {
                        ForEach(femaleOpts) { voice in
                            Text(voice.displayName).tag(voice.id)
                        }
                    }
                    roleTestButton(
                        title: "Тест женского",
                        playingTitle: "Играет женский — нажми для стопа",
                        kind: .female
                    ) {
                        coordinator.testVoice(role: .female)
                    }

                    Picker("👨 Мужской (Джейсон)", selection: $coordinator.maleVoiceID) {
                        ForEach(maleOpts) { voice in
                            Text(voice.displayName).tag(voice.id)
                        }
                    }
                    roleTestButton(
                        title: "Тест мужского",
                        playingTitle: "Играет мужской — нажми для стопа",
                        kind: .male
                    ) {
                        coordinator.testVoice(role: .male)
                    }

                    Picker("📢 Диктор / без имени", selection: $coordinator.narratorVoiceID) {
                        ForEach(narratorOpts) { voice in
                            Text(voice.displayName).tag(voice.id)
                        }
                    }
                    roleTestButton(
                        title: "Тест диктора",
                        playingTitle: "Играет диктор — нажми для стопа",
                        kind: .narrator
                    ) {
                        coordinator.testVoice(role: .narrator)
                    }

                    if coordinator.enginePreset == .system {
                        Button("Скачать больше голосов в Настройках iOS") {
                            coordinator.ttsEngine.openSystemVoiceSettings()
                        }
                        .font(.caption)
                    }

                    HStack {
                        Text("Скорость: \(String(format: "%.2fx", coordinator.speechRate))")
                        Slider(value: $coordinator.speechRate, in: 0.7...1.5, step: 0.05)
                    }

                    if !coordinator.lastTTSError.isEmpty {
                        Text(coordinator.lastTTSError)
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }

                    if coordinator.useGemini || coordinator.enginePreset == .gemini || (coordinator.aiRephraseEnabled && coordinator.aiRephraseProvider == .gemini) {
                        SecureField("Gemini API Key (для TTS и перефразирования)", text: $coordinator.geminiApiKey)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()

                        Picker("Модель Gemini TTS", selection: $coordinator.geminiModel) {
                            Text("gemini-3.8-flash-lite-tts (Быстрый)").tag("gemini-3.8-flash-lite-tts")
                            Text("gemini-3.8-flash-tts (Флагман)").tag("gemini-3.8-flash-tts")
                            Text("gemini-live-1 (Live 1 • New)").tag("gemini-live-1")
                            Text("gemini-3.8-live (LiveDub WS)").tag("gemini-3.8-live")
                            Text("gemini-3.8-live-extended-thinking").tag("gemini-3.8-live-extended-thinking")
                            Text("gemini-3.1-flash-tts-preview (до 30.01.27)").tag("gemini-3.1-flash-tts-preview")
                            Text("gemini-2.5-flash-preview-tts (до 30.01.27)").tag("gemini-2.5-flash-preview-tts")
                            Text("gemini-2.5-pro-preview-tts (до 30.01.27)").tag("gemini-2.5-pro-preview-tts")
                        }

                        Button {
                            coordinator.testGeminiConnection()
                        } label: {
                            HStack {
                                if coordinator.isTestingGemini {
                                    ProgressView()
                                        .controlSize(.small)
                                } else {
                                    Image(systemName: "network")
                                }
                                Text(coordinator.isTestingGemini ? "Проверка..." : "Проверить ключ Gemini")
                            }
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .disabled(coordinator.isTestingGemini)

                        if !coordinator.geminiTestStatus.isEmpty {
                            Text(coordinator.geminiTestStatus)
                                .font(.caption)
                                .foregroundStyle(coordinator.geminiTestStatus.hasPrefix("✅") ? .green : .orange)
                        }
                    }
                } header: {
                    HStack {
                        Text("Озвучка (Быстрое переключение голосов)")
                        Spacer()
                        InfoHintButton(
                            title: "Движки и голоса",
                            text: """
• 🍏 iOS — работает офлайн без интернета и лимитов. Для лучших ударений скачай «Улучшенные» голоса в Настройках iOS → Универсальный доступ → Устный контент → Голоса → Русский.
• ☁️ Edge — бесплатные нейронные голоса Светлана и Дмитрий без ключа (нужен интернет).
• ✨ Gemini — нужен ключ Google AI Studio. При лимите 429 включается каскад моделей с cooldown 90 с.
"""
                        )
                    }
                }

                Section {
                    Picker("Режим дикторов", selection: $coordinator.multiSpeakerMode) {
                        ForEach(MultiSpeakerMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    Text(coordinator.multiSpeakerMode.subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    if coordinator.multiSpeakerMode == .stereoPan {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Ширина стерео: \(Int(coordinator.stereoPanWidth * 100))%")
                                .font(.caption)
                            Slider(value: $coordinator.stereoPanWidth, in: 0.2...1.0, step: 0.05)
                        }
                    }
                } header: {
                    HStack {
                        Text("Очередь и режимы озвучки")
                        Spacer()
                        InfoHintButton(
                            title: "Очередь и режимы",
                            text: """
• «Последовательно» — реплики идут строго друг за другом без перебивания.
• «Параллельно» — мужской и женский персонажи могут говорить одновременно с разделением по стерео-панораме (лево/право).
"""
                        )
                    }
                }

                Section {
                    Toggle("Смягчать мат", isOn: $coordinator.softenProfanity)
                    if coordinator.softenProfanity {
                        Picker("Сила фильтрации", selection: $coordinator.profanityFilterLevel) {
                            ForEach(ProfanityFilterLevel.allCases) { level in
                                Text(level.displayName).tag(level)
                            }
                        }
                    }

                    Toggle("AI-перефразирование и омографы", isOn: $coordinator.aiRephraseEnabled)
                    if coordinator.aiRephraseEnabled {
                        Picker("Провайдер ИИ", selection: $coordinator.aiRephraseProvider) {
                            ForEach(AIRephraseProvider.allCases) { prov in
                                Text(prov.displayName).tag(prov)
                            }
                        }
                        Picker("Сила перефразирования", selection: $coordinator.aiRephraseStrength) {
                            ForEach(AIRephraseStrength.allCases) { strength in
                                Text(strength.displayName).tag(strength)
                            }
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Таймаут ИИ: \(String(format: "%.1f с", coordinator.aiRephraseTimeoutSeconds)) (если не успел — сразу оригинал)")
                                .font(.caption)
                            Slider(value: $coordinator.aiRephraseTimeoutSeconds, in: 0.4...3.0, step: 0.1)
                        }
                        if coordinator.aiRephraseProvider == .openaiCompatible {
                            TextField("Base URL (например http://192.168.1.10:1234/v1)", text: $coordinator.aiRephraseBaseURL)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                            TextField("Модель (например google/gemma-4-e4b)", text: $coordinator.aiRephraseCustomModel)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                            SecureField("API Key (пусто для LM Studio / Ollama)", text: $coordinator.aiRephraseCustomApiKey)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                            Button {
                                coordinator.testCustomLLMConnection()
                            } label: {
                                HStack {
                                    if coordinator.isTestingCustomLLM {
                                        ProgressView()
                                    }
                                    Text(coordinator.isTestingCustomLLM ? "Проверка LLM..." : "Проверить подключение к LLM")
                                }
                            }
                            .disabled(coordinator.isTestingCustomLLM)
                            if !coordinator.customLLMTestStatus.isEmpty {
                                Text(coordinator.customLLMTestStatus)
                                    .font(.caption)
                                    .foregroundStyle(coordinator.customLLMTestStatus.hasPrefix("✅") ? .green : .orange)
                            }

                            Divider()

                            Text("Управление сервером на Mac (Mac Bridge)")
                                .font(.caption.bold())
                            TextField("URL моста (авто: \(coordinator.resolvedMacBridgeURL()))", text: $coordinator.macBridgeURL)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                            SecureField("Токен Mac Bridge (опционально)", text: $coordinator.macBridgeToken)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                            HStack(spacing: 8) {
                                Button("Запустить") {
                                    coordinator.controlMacLLM(action: "start")
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(.green)
                                .disabled(coordinator.isBusyMacBridge)

                                Button("Остановить") {
                                    coordinator.controlMacLLM(action: "stop")
                                }
                                .buttonStyle(.bordered)
                                .tint(.red)
                                .disabled(coordinator.isBusyMacBridge)

                                Button("Тест моста") {
                                    coordinator.checkMacBridge()
                                }
                                .buttonStyle(.bordered)
                                .disabled(coordinator.isBusyMacBridge)
                            }
                            if !coordinator.macBridgeStatus.isEmpty {
                                Text(coordinator.macBridgeStatus)
                                    .font(.caption)
                                    .foregroundStyle(coordinator.macBridgeStatus.hasPrefix("✅") ? .green : .orange)
                            }
                        } else if coordinator.geminiApiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            Text("Для перефразирования через Gemini укажи API Key выше.")
                                .font(.caption)
                                .foregroundStyle(.orange)
                        }
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text("Словарь произношений (офлайн, 0 мс)")
                            .font(.subheadline)
                        Text("Офлайн «ё»-фикатор и IPA для частых ударений работают всегда. Свои замены (по 1 на строку): «слово = как читать» или «слово = /ipa/».")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        TextEditor(text: $coordinator.customPronunciationDict)
                            .font(.system(.caption, design: .monospaced))
                            .frame(minHeight: 72)
                    }
                } header: {
                    HStack {
                        Text("Фильтр мата, ИИ и ударения")
                        Spacer()
                        InfoHintButton(
                            title: "ИИ-перефразирование и ударения",
                            text: """
1. Gemini API — использует ключ Google AI Studio из секции «Озвучка».
2. Локальная / Своя LLM (LM Studio, Ollama, Groq, OpenRouter):
   • В LM Studio на Mac запусти Local Server и включи «Serve on Local Network».
   • Base URL для iPhone: http://<IP-твоего-Mac>:1234/v1
   • Для Ollama: http://<IP-компьютера>:11434/v1
   • API Key оставь пустым для локального сервера.
   • Нажми «Проверить подключение к LLM».
3. Таймаут ИИ (по умолчанию 1.0 с): если модель не успела — сразу озвучится оригинал без задержки.
4. Словарь произношений работает офлайн (0 мс):
   • «слово = как читать» или «слово = /ipa/».
"""
                        )
                    }
                }

                Section("Последние субтитры") {
                    if coordinator.recentLines.isEmpty {
                        Text("Пока нет распознанных реплик")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(coordinator.recentLines, id: \.self) { line in
                            Text(line)
                                .font(.body)
                        }
                    }
                }
            }
            .navigationTitle("SubVoice iOS")
        }
    }

    private var enginePresetDescription: String {
        switch coordinator.enginePreset {
        case .system:
            return "Оффлайн-голоса iOS (AVSpeechSynthesizer). Работают без интернета и без Mac."
        case .edge:
            return "Прямой WebSocket к Microsoft Edge TTS (Светлана и Дмитрий) — без Mac и без API-ключа. Нужен интернет."
        case .gemini:
            return "Облачные голоса Gemini Live. Требуется API-ключ ниже (при ошибке сработает откат на iOS)."
        }
    }

    private func filteredVoices(_ options: [VoiceOption]) -> [VoiceOption] {
        let filtered: [VoiceOption]
        switch coordinator.enginePreset {
        case .edge:
            filtered = options.filter { $0.engine == "Edge" }
        case .gemini:
            filtered = options.filter { $0.engine == "Gemini" }
        case .system:
            filtered = options.filter { $0.engine != "Gemini" && $0.engine != "Edge" }
        }
        return filtered.isEmpty ? options : filtered
    }

    @ViewBuilder
    private func roleTestButton(
        title: String,
        playingTitle: String,
        kind: VoiceTestKind,
        action: @escaping () -> Void
    ) -> some View {
        let isPlayingThis = coordinator.isSpeaking && coordinator.activeTestKind == kind
        if isPlayingThis {
            Button(action: action) {
                Label(playingTitle, systemImage: "waveform")
                    .font(.caption.weight(.semibold))
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(.orange)
        } else {
            Button(action: action) {
                Label(title, systemImage: "play.circle")
                    .font(.caption)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
        }
    }
}

private struct InfoHintButton: View {
    let title: String
    let text: String
    @State private var showAlert = false

    var body: some View {
        Button {
            showAlert = true
        } label: {
            Image(systemName: "info.circle")
                .font(.body)
                .foregroundStyle(.secondary)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Справка: \(title)")
        .alert(title, isPresented: $showAlert) {
            Button("Понятно", role: .cancel) {}
        } message: {
            Text(text.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }
}
