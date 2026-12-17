import Foundation

/// Configuration for an individual voice role
public struct VoiceRoleConfig: Codable, Equatable, Sendable {
    public var name: String
    public var pitch: Float
    public var rate: Float
    public var volume: Float
    public var isEnabled: Bool
    
    public init(name: String, pitch: Float, rate: Float, volume: Float, isEnabled: Bool = true) {
        self.name = name
        self.pitch = pitch
        self.rate = rate
        self.volume = volume
        self.isEnabled = isEnabled
    }
    
    public static let defaultFemale = VoiceRoleConfig(
        name: "Женский диалог (Лусия, NPC)",
        pitch: 1.08,
        rate: 0.52,
        volume: 1.0,
        isEnabled: true
    )
    
    public static let defaultMale = VoiceRoleConfig(
        name: "Мужской диалог (Джейсон, NPC)",
        pitch: 0.70,
        rate: 0.50,
        volume: 1.0,
        isEnabled: true
    )
    
    public static let defaultNarrator = VoiceRoleConfig(
        name: "Диктор подсказок (Миссии, цели)",
        pitch: 0.82,
        rate: 0.55,
        volume: 0.9,
        isEnabled: true // Toggleable in UI!
    )
}
