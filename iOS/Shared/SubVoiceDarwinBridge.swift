import Foundation

public enum SubVoiceCommandNotification {
    public static let togglePause = "com.subvoice.ios.cmd.togglePause"
    public static let stopSpeech = "com.subvoice.ios.cmd.stopSpeech"
    public static let startBroadcast = "com.subvoice.ios.cmd.startBroadcast"

    public static func post(_ name: String) {
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        let cfName = CFNotificationName(name as CFString)
        CFNotificationCenterPostNotification(center, cfName, nil, nil, true)
    }

    public static func observe(
        _ name: String,
        observer: UnsafeRawPointer,
        callback: CFNotificationCallback
    ) {
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        CFNotificationCenterAddObserver(
            center,
            observer,
            callback,
            name as CFString,
            nil,
            .deliverImmediately
        )
    }

    public static func removeObserver(_ observer: UnsafeRawPointer) {
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        CFNotificationCenterRemoveEveryObserver(center, observer)
    }
}
