import Foundation
import AppIntents

public extension Notification.Name {
    static let subVoiceStartBroadcastRequested = Notification.Name("SubVoiceStartBroadcastRequested")
    static let subVoiceTogglePauseRequested = Notification.Name("SubVoiceTogglePauseRequested")
    static let subVoiceStopSpeechRequested = Notification.Name("SubVoiceStopSpeechRequested")
}

/// Opens SubVoice and immediately triggers the ReplayKit broadcast picker + background voiceover.
public struct StartSubVoiceBroadcastIntent: AppIntent {
    public static var title: LocalizedStringResource = "Запустить SubVoice"
    public static var description = IntentDescription("Открывает SubVoice и запускает захват экрана ReplayKit с озвучкой субтитров.")
    public static var openAppWhenRun: Bool = true

    public init() {}

    public func perform() async throws -> some IntentResult {
        UserDefaults.standard.set(true, forKey: "ios_pendingControlCenterStart")
        NotificationCenter.default.post(name: .subVoiceStartBroadcastRequested, object: nil)
        SubVoiceCommandNotification.post(SubVoiceCommandNotification.startBroadcast)
        return .result()
    }
}

/// Pauses or resumes subtitle voiceover without leaving the current app/game.
public struct ToggleSubVoicePauseIntent: AppIntent {
    public static var title: LocalizedStringResource = "Пауза / Продолжить SubVoice"
    public static var description = IntentDescription("Ставит озвучку субтитров на паузу или возобновляет её без выхода из игры.")
    public static var openAppWhenRun: Bool = false

    public init() {}

    public func perform() async throws -> some IntentResult {
        SubVoiceCommandNotification.post(SubVoiceCommandNotification.togglePause)
        return .result()
    }
}

/// Immediately stops current speech and clears the queue without leaving the current app/game.
public struct StopSubVoiceSpeechIntent: AppIntent {
    public static var title: LocalizedStringResource = "Стоп озвучки SubVoice"
    public static var description = IntentDescription("Останавливает текущую фразу и очищает очередь озвучки.")
    public static var openAppWhenRun: Bool = false

    public init() {}

    public func perform() async throws -> some IntentResult {
        SubVoiceCommandNotification.post(SubVoiceCommandNotification.stopSpeech)
        return .result()
    }
}
