import SwiftUI
import ReplayKit
import PhotosUI

struct BroadcastPickerView: UIViewRepresentable {
    let preferredExtension: String

    func makeUIView(context: Context) -> RPSystemBroadcastPickerView {
        let picker = RPSystemBroadcastPickerView(frame: CGRect(x: 0, y: 0, width: 64, height: 64))
        picker.preferredExtension = preferredExtension
        picker.showsMicrophoneButton = false
        return picker
    }

    func updateUIView(_ uiView: RPSystemBroadcastPickerView, context: Context) {
        uiView.preferredExtension = preferredExtension
    }
}

struct IOSContentView: View {
    @StateObject private var coordinator = IOSVoiceCoordinator()
    @State private var selectedPhotoItem: PhotosPickerItem? = nil
    private let extensionBundleID = "com.subvoice.ios.broadcast"

    var body: some View {
        NavigationStack {
            Form {
                Section("Захват экрана (ReplayKit)") {
                    HStack(spacing: 16) {
                        BroadcastPickerView(preferredExtension: extensionBundleID)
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
                }

                Section("Зона субтитров и фильтр HUD") {
                    Toggle("Только русские субтитры", isOn: $coordinator.cyrillicOnly)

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
                }

                Section("Озвучка (Быстрое переключение голосов)") {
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

                    if coordinator.enginePreset == .kokoro {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(
                                KokoroLocalEngine.isRuntimeAvailable
                                    ? (coordinator.isKokoroModelReady ? "✅ Рантайм и модель Kokoro-RU готовы" : "⚠️ Рантайм готов, но файлы модели не скачаны")
                                    : "ℹ️ В этой сборке нет sherpa-onnx XCFramework (используется откат на iOS)."
                            )
                            .font(.caption)
                            .foregroundStyle(coordinator.isKokoroModelReady && KokoroLocalEngine.isRuntimeAvailable ? .green : .orange)

                            TextField("URL model.onnx", text: $coordinator.kokoroModelURL)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .font(.caption)
                            TextField("URL tokens.txt", text: $coordinator.kokoroTokensURL)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .font(.caption)
                            TextField("URL voices.bin", text: $coordinator.kokoroVoicesURL)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .font(.caption)

                            if coordinator.isDownloadingKokoro {
                                ProgressView(value: coordinator.kokoroDownloadProgress)
                            }
                            if !coordinator.kokoroStatusMessage.isEmpty {
                                Text(coordinator.kokoroStatusMessage)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }

                        Button {
                            coordinator.downloadKokoroModel()
                        } label: {
                            Label(
                                coordinator.isDownloadingKokoro ? "Загрузка модели..." : "Скачать файлы Kokoro-RU",
                                systemImage: "arrow.down.circle.fill"
                            )
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .disabled(coordinator.isDownloadingKokoro)

                        if coordinator.isKokoroModelReady {
                            Button(role: .destructive) {
                                coordinator.deleteKokoroModel()
                            } label: {
                                Label("Удалить модель Kokoro-RU", systemImage: "trash")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.bordered)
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

                    if coordinator.useGemini || coordinator.enginePreset == .gemini || coordinator.aiRephraseEnabled {
                        SecureField("Gemini API Key (для TTS и перефразирования)", text: $coordinator.geminiApiKey)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()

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

                    // Separate bordered buttons avoid SwiftUI Form's merged HStack tap bug
                    let isDialoguePlaying = coordinator.isSpeaking && coordinator.activeTestKind == .dialogue
                    Button {
                        coordinator.speakTestPhrase()
                    } label: {
                        Label(
                            isDialoguePlaying ? "Озвучивается диалог... (нажми для стопа)" : "Тест голоса (Муж + Жен)",
                            systemImage: isDialoguePlaying ? "waveform" : "play.fill"
                        )
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(isDialoguePlaying ? .orange : .accentColor)

                    if coordinator.isSpeaking {
                        Button(role: .destructive) {
                            coordinator.stopSpeaking()
                        } label: {
                            Label("Стоп (идёт озвучка)", systemImage: "stop.fill")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.red)
                    } else if coordinator.stopJustPressed {
                        Button {
                            coordinator.stopSpeaking()
                        } label: {
                            Label("Остановлено", systemImage: "checkmark.circle.fill")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .tint(.green)
                    } else {
                        Button(role: .destructive) {
                            coordinator.stopSpeaking()
                        } label: {
                            Label("Стоп", systemImage: "stop.fill")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                    }
                }

                Section("Очередь и режимы озвучки") {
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
                }

                Section("Фильтр мата и перефразирование") {
                    Toggle("Смягчать мат", isOn: $coordinator.softenProfanity)
                    if coordinator.softenProfanity {
                        Picker("Сила фильтрации", selection: $coordinator.profanityFilterLevel) {
                            ForEach(ProfanityFilterLevel.allCases) { level in
                                Text(level.displayName).tag(level)
                            }
                        }
                    }

                    Toggle("AI-перефразирование (Gemini)", isOn: $coordinator.aiRephraseEnabled)
                    if coordinator.aiRephraseEnabled {
                        Picker("Сила перефразирования", selection: $coordinator.aiRephraseStrength) {
                            ForEach(AIRephraseStrength.allCases) { strength in
                                Text(strength.displayName).tag(strength)
                            }
                        }
                        if coordinator.geminiApiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            Text("Для перефразирования укажи Gemini API Key выше.")
                                .font(.caption)
                                .foregroundStyle(.orange)
                        }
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
        case .kokoro:
            return "Локальные голоса Kokoro-RU (Света, Маша, Дима) на iPhone через sherpa-onnx. Требуется загрузка модели."
        case .gemini:
            return "Облачные голоса Gemini Live. Требуется API-ключ ниже (при ошибке сработает откат на iOS)."
        }
    }

    private func filteredVoices(_ options: [VoiceOption]) -> [VoiceOption] {
        let filtered: [VoiceOption]
        switch coordinator.enginePreset {
        case .edge:
            filtered = options.filter { $0.engine == "Edge" }
        case .kokoro:
            filtered = options.filter { $0.engine == "Kokoro" }
        case .gemini:
            filtered = options.filter { $0.engine == "Gemini" }
        case .system:
            filtered = options.filter { $0.engine != "Gemini" && $0.engine != "Edge" && $0.engine != "Kokoro" }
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
