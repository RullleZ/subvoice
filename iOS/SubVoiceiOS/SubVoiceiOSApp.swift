import SwiftUI

@main
struct SubVoiceiOSApp: App {
    var body: some Scene {
        WindowGroup {
            IOSContentView()
                .onOpenURL { url in
                    if url.scheme == "subvoice", url.host == "start-broadcast" {
                        UserDefaults.standard.set(true, forKey: "ios_pendingControlCenterStart")
                        NotificationCenter.default.post(name: .subVoiceStartBroadcastRequested, object: nil)
                    }
                }
        }
    }
}
