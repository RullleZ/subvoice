import WidgetKit
import SwiftUI
import AppIntents

/// Control Center button (iOS 18+) to open SubVoice and immediately trigger ReplayKit screen broadcast + voiceover.
@available(iOS 18.0, *)
struct SubVoiceStartControlWidget: ControlWidget {
    static let kind = "com.subvoice.ios.control.start"

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: Self.kind) {
            ControlWidgetButton(action: StartSubVoiceBroadcastIntent()) {
                Label("SubVoice Старт", systemImage: "captions.bubble.fill")
            }
        }
        .displayName("Старт SubVoice")
        .description("Открывает SubVoice и сразу вызывает запуск захвата экрана ReplayKit с озвучкой.")
    }
}

/// Control Center button (iOS 18+) to pause or resume subtitle voiceover without leaving the game.
@available(iOS 18.0, *)
struct SubVoicePauseControlWidget: ControlWidget {
    static let kind = "com.subvoice.ios.control.pause"

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: Self.kind) {
            ControlWidgetButton(action: ToggleSubVoicePauseIntent()) {
                Label("Пауза озвучки", systemImage: "pause.circle.fill")
            }
        }
        .displayName("Пауза SubVoice")
        .description("Ставит озвучку субтитров на паузу или возобновляет её без выхода из игры.")
    }
}

/// Control Center button (iOS 18+) to stop current speech and clear the queue without leaving the game.
@available(iOS 18.0, *)
struct SubVoiceStopControlWidget: ControlWidget {
    static let kind = "com.subvoice.ios.control.stop"

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: Self.kind) {
            ControlWidgetButton(action: StopSubVoiceSpeechIntent()) {
                Label("Стоп озвучки", systemImage: "stop.circle.fill")
            }
        }
        .displayName("Стоп SubVoice")
        .description("Мгновенно останавливает текущую фразу и очищает очередь озвучки.")
    }
}
