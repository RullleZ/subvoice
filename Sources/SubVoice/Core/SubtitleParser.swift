import Foundation

public enum SubtitleRole: Equatable, Sendable {
    case femaleDialogue(speaker: String, text: String)
    case maleDialogue(speaker: String, text: String)
    case actionHint(text: String)
    
    public var speakerName: String {
        switch self {
        case .femaleDialogue(let speaker, _): return speaker
        case .maleDialogue(let speaker, _): return speaker
        case .actionHint: return "Диктор"
        }
    }
    
    public var displayText: String {
        switch self {
        case .femaleDialogue(let speaker, let text):
            return "\(speaker): \(text)"
        case .maleDialogue(let speaker, let text):
            return "\(speaker): \(text)"
        case .actionHint(let text):
            return text
        }
    }
    
    /// Spoken dialogue strictly WITHOUT character names for natural in-game dubbing
    public var spokenText: String {
        switch self {
        case .femaleDialogue(_, let text):
            return SpeechCleaner.stripSpeakerNamePrefix(text)
        case .maleDialogue(_, let text):
            return SpeechCleaner.stripSpeakerNamePrefix(text)
        case .actionHint(let text):
            return SpeechCleaner.stripSpeakerNamePrefix(text)
        }
    }
    
    public var isMainCharacter: Bool {
        let name = speakerName.lowercased()
        return name.contains("лусия") || name.contains("люсия") || name.contains("lucia") ||
               name.contains("джейсон") || name.contains("jason")
    }
}

public struct SubtitleParser: Sendable {
    public var requireSpeakerColon: Bool = true
    private static let knownFemaleSpeakers: Set<String> = [
        "лусия", "люсия", "lucia", "линда", "стефани", "stephanie", "кэти",
        "мэри", "карен", "девушка", "женщина", "прохожая", "мама", "мать",
        "сестра", "медсестра", "официантка", "кассирша", "женский голос", "вики",
        "мия", "зои", "зоя"
    ]
    
    private static let knownMaleSpeakers: Set<String> = [
        "джейсон", "jason", "майкл", "тревор", "франклин", "карл", "cj", "сиджей",
        "томми", "нико", "роман", "данила", "никита", "илья", "маттиа", "лука",
        "фома", "лева", "саша", "паша", "полицейский", "охранник", "бандит", "водитель"
    ]
    
    private static let maleExceptionsEndingWithA: Set<String> = [
        "джейсон", "никита", "илья", "маттиа", "лука", "фома", "лева", "саша", "паша"
    ]
    
    public init() {}
    
    /// Parses raw OCR recognized string into one or more SubtitleRoles
    public func parseMultiLine(rawText: String) -> [SubtitleRole] {
        // Never speak SubVoice's own UI text if it ever appears in frame
        if rawText.contains("Озвучено реплик") || rawText.contains("SubVoice") || rawText.contains("Зона:") {
            return []
        }
        let rawLines = rawText.components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.count >= 2 }
        
        // Case A: Two lines where first line is speaker name (e.g. "Лусия" \n "Поехали!" or "Приятель" \n "Как дела?")
        if rawLines.count == 2 {
            let line1Raw = rawLines[0]
            let line1 = line1Raw.trimmingCharacters(in: CharacterSet.punctuationCharacters.union(.whitespaces))
            let line2 = rawLines[1]
            let l1Words = line1.components(separatedBy: .whitespaces).filter { !$0.isEmpty }
            let looksLikeNameHeader = !line1.isEmpty &&
                line1.count <= 28 &&
                l1Words.count <= 3 &&
                !line1Raw.hasSuffix(".") && !line1Raw.hasSuffix("?") && !line1Raw.hasSuffix("!") && !line1Raw.hasSuffix(",") &&
                !SpeechCleaner.isMissionOrActionHint(line1Raw) &&
                (line2.count > line1.count || line2.contains(" "))
            
            if (isKnownSpeaker(line1) && (!requireSpeakerColon || line1Raw.contains(":"))) || (line1.count <= 26 && line1Raw.contains(":")) || (!requireSpeakerColon && looksLikeNameHeader) {
                let cleanSpeaker = extractSpeakerName(from: line1)
                let cleanDialogue = SpeechCleaner.stripSpeakerNamePrefix(line2)
                if !cleanDialogue.isEmpty {
                    if isFemale(speaker: cleanSpeaker) {
                        return [.femaleDialogue(speaker: cleanSpeaker, text: cleanDialogue)]
                    } else {
                        return [.maleDialogue(speaker: cleanSpeaker, text: cleanDialogue)]
                    }
                }
            }
        }
        
        // Case B: Multiple lines — join wrapped continuation lines into the same dialogue instead of breaking sentence in half
        if rawLines.count > 1 {
            var mergedLines: [String] = []
            for line in rawLines {
                let startsNewSpeaker = hasExplicitSpeakerPrefix(line)
                if mergedLines.isEmpty || startsNewSpeaker {
                    mergedLines.append(line)
                } else {
                    // Continuation of previous wrapped dialogue line
                    let prev = mergedLines.removeLast()
                    mergedLines.append("\(prev) \(line)")
                }
            }
            var roles: [SubtitleRole] = []
            for line in mergedLines {
                if requireSpeakerColon && !hasExplicitSpeakerPrefix(line) {
                    continue
                }
                roles.append(parseSingle(line))
            }
            return roles
        }
        
        // Case C: Check if multiple speakers are concatenated on one line (e.g. "Джейсон: Бежим! Лусия: Подожди!")
        // Allows additional colons inside a speaker's dialogue (e.g. "12:30", "Внимание: ...") while still splitting on new "<Name>: "
        let regexPattern = "([А-ЯЁ][а-яёА-ЯЁa-zA-Z\\s]{1,20}):\\s*(.+?)(?=(?:\\s[А-ЯЁ][а-яёА-ЯЁa-zA-Z\\s]{1,20}:\\s)|$)"
        if let regex = try? NSRegularExpression(pattern: regexPattern, options: [.dotMatchesLineSeparators]) {
            let nsString = rawText as NSString
            let matches = regex.matches(in: rawText, options: [], range: NSRange(location: 0, length: nsString.length))
            if matches.count >= 2 {
                var roles: [SubtitleRole] = []
                for match in matches {
                    let speakerPart = nsString.substring(with: match.range(at: 1))
                    let dialoguePart = nsString.substring(with: match.range(at: 2)).trimmingCharacters(in: .whitespacesAndNewlines)
                    let cleanSpeaker = extractSpeakerName(from: speakerPart)
                    guard !dialoguePart.isEmpty else { continue }
                    
                    if isFemale(speaker: cleanSpeaker) {
                        roles.append(.femaleDialogue(speaker: cleanSpeaker, text: dialoguePart))
                    } else {
                        roles.append(.maleDialogue(speaker: cleanSpeaker, text: dialoguePart))
                    }
                }
                if !roles.isEmpty {
                    return roles
                }
            }
        }
        
        if requireSpeakerColon && !hasExplicitSpeakerPrefix(rawText) {
            return []
        }
        return [parseSingle(rawText)]
    }
    
    public func parse(rawText: String) -> SubtitleRole {
        return parseSingle(rawText)
    }
    
    private func parseSingle(_ rawText: String) -> SubtitleRole {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        
        // 1. Colon separator: "Лусия: Поехали!" or "Местный житель: Привет!"
        // Keep everything after the first speaker colon intact (including any additional colons in the phrase).
        if let colonIndex = trimmed.firstIndex(of: ":") {
            let rawSpeakerPart = String(trimmed[..<colonIndex]).trimmingCharacters(in: .whitespaces)
            let rawDialoguePart = String(trimmed[trimmed.index(after: colonIndex)...]).trimmingCharacters(in: .whitespaces)
            if !rawSpeakerPart.isEmpty && rawSpeakerPart.count <= 32 && !rawDialoguePart.isEmpty {
                let cleanSpeaker = extractSpeakerName(from: rawSpeakerPart)
                
                if isFemale(speaker: cleanSpeaker) {
                    return .femaleDialogue(speaker: cleanSpeaker, text: rawDialoguePart)
                } else {
                    return .maleDialogue(speaker: cleanSpeaker, text: rawDialoguePart)
                }
            }
        }
        
        // 2. Spaced dash separator ONLY: "Лусия — Поехали!", "Местный житель - Уходим"
        // (NEVER split on "." or intra-word "-", otherwise "Считайте. Нас здесь нет" or "По-моему..." gets treated as a speaker name!)
        let separatorPattern = "^([А-ЯЁA-Z][а-яёА-ЯЁA-Za-z0-9_\\s]{1,26})\\s+([—–-])\\s+(.+)$"
        if let regex = try? NSRegularExpression(pattern: separatorPattern, options: []) {
            let nsString = trimmed as NSString
            if let match = regex.firstMatch(in: trimmed, options: [], range: NSRange(location: 0, length: nsString.length)) {
                let speakerPart = nsString.substring(with: match.range(at: 1))
                let dialoguePart = nsString.substring(with: match.range(at: 3))
                let cleanSpeaker = extractSpeakerName(from: speakerPart)
                let cleanDialogue = SpeechCleaner.stripSpeakerNamePrefix(dialoguePart)
                
                if isFemale(speaker: cleanSpeaker) {
                    return .femaleDialogue(speaker: cleanSpeaker, text: cleanDialogue)
                } else {
                    return .maleDialogue(speaker: cleanSpeaker, text: cleanDialogue)
                }
            }
        }
        
        // 3. Known speaker name as first word without punctuation: "Лусия Доверяешь мне?"
        let words = trimmed.components(separatedBy: .whitespaces)
        if let first = words.first?.trimmingCharacters(in: .punctuationCharacters), isKnownSpeaker(first), words.count > 1 {
            let cleanSpeaker = extractSpeakerName(from: first)
            let cleanDialogue = SpeechCleaner.stripSpeakerNamePrefix(words.dropFirst().joined(separator: " "))
            
            if isFemale(speaker: cleanSpeaker) {
                return .femaleDialogue(speaker: cleanSpeaker, text: cleanDialogue)
            } else {
                return .maleDialogue(speaker: cleanSpeaker, text: cleanDialogue)
            }
        }
        
        // 4. True mission/UI hint vs unmarked NPC dialogue
        let cleanedText = SpeechCleaner.stripSpeakerNamePrefix(trimmed)
        if SpeechCleaner.isMissionOrActionHint(trimmed) {
            return .actionHint(text: cleanedText)
        }
        // Unmarked NPC / bystander speech on the street is voiced as character dialogue (never silenced by action-hints toggle!)
        return .maleDialogue(speaker: "Персонаж", text: cleanedText)
    }
    
    private func hasExplicitSpeakerPrefix(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        if let colon = trimmed.firstIndex(of: ":") {
            let prefix = String(trimmed[..<colon]).trimmingCharacters(in: .whitespaces)
            if !prefix.isEmpty && prefix.count <= 32 { return true }
        }
        let words = trimmed.components(separatedBy: .whitespaces)
        if let first = words.first?.trimmingCharacters(in: .punctuationCharacters), isKnownSpeaker(first), words.count > 1 {
            return true
        }
        return false
    }
    
    private func isKnownSpeaker(_ word: String) -> Bool {
        let lower = word.lowercased()
        return Self.knownFemaleSpeakers.contains(lower) || Self.knownMaleSpeakers.contains(lower)
    }
    
    private func extractSpeakerName(from rawPrefix: String) -> String {
        let words = rawPrefix.components(separatedBy: .whitespacesAndNewlines)
            .map { $0.trimmingCharacters(in: .punctuationCharacters) }
            .filter { !$0.isEmpty }
        
        guard !words.isEmpty else { return "Неизвестный" }
        
        for word in words.reversed() {
            let lower = word.lowercased()
            if Self.knownFemaleSpeakers.contains(lower) || Self.knownMaleSpeakers.contains(lower) {
                return word
            }
            if let first = word.first, first.isUppercase && word.range(of: "\\p{Cyrillic}", options: .regularExpression) != nil {
                return word
            }
        }
        
        return words.last ?? rawPrefix
    }
    
    private func isFemale(speaker: String) -> Bool {
        let lower = speaker.lowercased()
        
        if Self.knownFemaleSpeakers.contains(lower) {
            return true
        }
        if Self.maleExceptionsEndingWithA.contains(lower) || Self.knownMaleSpeakers.contains(lower) {
            return false
        }
        if lower.hasSuffix("а") || lower.hasSuffix("я") {
            return true
        }
        return false
    }
}
