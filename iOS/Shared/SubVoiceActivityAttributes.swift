import Foundation
import ActivityKit

public struct SubVoiceActivityAttributes: ActivityAttributes {
    public struct ContentState: Codable, Hashable {
        public var status: String
        public var lastText: String
        public var engineName: String
        public var isSpeaking: Bool
        public var isPaused: Bool
        public var isBroadcastActive: Bool
        public var queueCount: Int

        public init(
            status: String = "Ожидание субтитров",
            lastText: String = "",
            engineName: String = "iOS",
            isSpeaking: Bool = false,
            isPaused: Bool = false,
            isBroadcastActive: Bool = false,
            queueCount: Int = 0
        ) {
            self.status = status
            self.lastText = lastText
            self.engineName = engineName
            self.isSpeaking = isSpeaking
            self.isPaused = isPaused
            self.isBroadcastActive = isBroadcastActive
            self.queueCount = queueCount
        }
    }

    public init() {}
}
