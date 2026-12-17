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

                Section("Озвучка (Автономно / Gemini)") {
                    Picker("Голос Apple (оффлайн)", selection: $coordinator.selectedVoiceID) {
                        ForEach(coordinator.availableVoices) { voice in
                            Text(voice.displayName).tag(voice.id)
                        }
                    }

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
