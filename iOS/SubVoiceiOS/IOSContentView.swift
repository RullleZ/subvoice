import SwiftUI
import ReplayKit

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
                        Text("Отступ снизу: \(Int(coordinator.roiBottomOffset * 100))%")
                            .font(.caption)
                        Slider(value: $coordinator.roiBottomOffset, in: 0.0...0.60, step: 0.02)

                        Text("Высота зоны: \(Int(coordinator.roiHeight * 100))%")
                            .font(.caption)
                        Slider(value: $coordinator.roiHeight, in: 0.08...1.0, step: 0.02)

                        Text("Ширина по центру: \(Int(coordinator.roiWidth * 100))%")
                            .font(.caption)
                        Slider(value: $coordinator.roiWidth, in: 0.30...1.0, step: 0.05)
                    }
                }

                Section("Озвучка (Мужской / Женский / Gemini)") {
                    Picker("👨 Мужской голос (оффлайн)", selection: $coordinator.maleVoiceID) {
                        ForEach(coordinator.availableVoices) { voice in
                            Text(voice.displayName).tag(voice.id)
                        }
                    }

                    Picker("👩 Женский голос (оффлайн)", selection: $coordinator.femaleVoiceID) {
                        ForEach(coordinator.availableVoices) { voice in
                            Text(voice.displayName).tag(voice.id)
                        }
                    }

                    Picker("📢 Диктор / без имени", selection: $coordinator.narratorVoiceID) {
                        ForEach(coordinator.availableVoices) { voice in
                            Text(voice.displayName).tag(voice.id)
                        }
                    }

                    Button("Скачать больше голосов в Настройках iOS") {
                        coordinator.ttsEngine.openSystemVoiceSettings()
                    }
                    .font(.caption)

                    HStack {
                        Text("Скорость: \(String(format: "%.2fx", coordinator.speechRate))")
                        Slider(value: $coordinator.speechRate, in: 0.7...1.5, step: 0.05)
                    }

                    Toggle("Использовать Gemini TTS (облако)", isOn: $coordinator.useGemini)
                    if coordinator.useGemini {
                        SecureField("Gemini API Key", text: $coordinator.geminiApiKey)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }

                    HStack {
                        Button("Тест голоса") {
                            coordinator.speakTestPhrase()
                        }
                        Spacer()
                        Button("Стоп", role: .destructive) {
                            coordinator.stopSpeaking()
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
}
