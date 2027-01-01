import Foundation
#if canImport(AppKit)
import AppKit
#endif

public struct OCRQualityResult: Sendable {
    public let score: Int
    public let misspelledCount: Int
    public let validWordCount: Int
    public let looksTruncated: Bool
    
    public var isClean: Bool {
        return misspelledCount == 0 && !looksTruncated && validWordCount >= 1
    }
}

public struct SpeechCleaner: Sendable {
    /// Known UI action words and gamepad prompt phrases in Russian games / GTA 6
    private static let uiKeywords: [String] = [
        "ОТЦЕНТРОВАТЬ", "3D-ВИД", "3D ВИД", "3DВИД", "ДОБАВИТЬ МЕТКУ", "ПОСТАВИТЬ МЕТКУ",
        "УДАЛИТЬ МЕТКУ", "ПРОЛОЖИТЬ МАРШРУТ", "МАРШРУТ", "ВЫХОД", "НАЗАД", "ВЫБРАТЬ", "ВЫБОР",
        "МАСШТАБ", "ПРИБЛИЗИТЬ", "ОТДАЛИТЬ", "ПЕРЕКЛЮЧИТЬ", "СМЕНИТЬ", "ПОДТВЕРДИТЬ",
        "ПРИНЯТЬ", "ОТМЕНА", "ПРОПУСТИТЬ", "ПРОПУСК", "ПАУЗА", "СПРАВКА", "ПОДСКАЗКА",
        "ПРИЦЕЛИТЬСЯ", "СТРЕЛЬБА", "ПЕРЕЗАРЯДКА", "РУЧНИК", "ГУДОК", "РАДИО",
        "КАРТА", "ЖУРНАЛ", "ПРОГРЕСС", "ОТЦЕНТРИРОВАТЬ"
    ]
    
    private static let knownSpeakerNames: Set<String> = [
        "лусия", "люсия", "lucia", "джейсон", "jason", "майкл", "тревор",
        "франклин", "карл", "cj", "сиджей", "си-джей", "томми", "нико",
        "роман", "данила", "пифия", "мальчик", "тайлер", "дон", "корлеоне",
        "диктор", "полицейский", "коп", "охранник", "бандит", "неизвестный",
        "водитель", "прохожий", "девушка", "женщина", "парень", "мужчина",
        "стефани", "линда", "кэти", "мэри", "карен", "вики", "мама", "отец",
        "мия", "зои", "зоя"
    ]
    
    /// Returns true if a detected OCR text segment is purely a gamepad button hint or UI legend prompt
    public static func isPureUIPrompt(_ rawText: String) -> Bool {
        let upper = rawText.uppercased().trimmingCharacters(in: .whitespacesAndNewlines)
        if upper.isEmpty { return true }
        
        // Single characters (pure button glyphs like X, O, C3)
        if upper.count <= 2 && isButtonToken(upper) { return true }
        
        let words = upper.components(separatedBy: CharacterSet.whitespaces.union(CharacterSet.punctuationCharacters))
            .filter { !$0.isEmpty }
            
        let hasButton = words.contains(where: { isButtonToken($0) })
        let hasUIWord = words.contains(where: { uiKeywords.contains($0) })
        
        // Discard ONLY if it contains controller button glyphs combined with a UI keyword,
        // e.g. "L3 ОТЦЕНТРОВАТЬ", "3D-ВИД R3", "X ПРОЛОЖИТЬ МАРШРУТ"
        if hasButton && hasUIWord {
            return true
        }
        
        // Pure standalone button indicators: e.g. "[L3]", "R1", "DPAD"
        if words.count <= 2 && hasButton && !words.contains(where: { $0.count > 4 }) {
            return true
        }
        
        return false
    }
    
    /// Returns true if a text line is a system/mission objective prompt or sound effect rather than character dialogue
    public static func isMissionOrActionHint(_ rawText: String) -> Bool {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return false }
        if trimmed.hasPrefix("[") || trimmed.hasPrefix("(") || trimmed.hasPrefix("*") {
            return true
        }
        let lower = trimmed.lowercased()
        let actionKeywords = [
            "следуйте", "найдите", "отправляйтесь", "уничтожьте", "доберитесь",
            "сядьте", "удерживайте", "нажмите", "цель:", "задание:", "миссия:", "подсказка:"
        ]
        return actionKeywords.contains(where: { lower.hasPrefix($0) })
    }
    
    /// Filters out street signs, billboards, car license plates, HUD labels, and isolated single-word world text
    public static func isLikelySignOrPlate(_ rawText: String, requireCyrillic: Bool = true) -> Bool {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.count < 3 { return true }
        
        var cyrillicCount = 0
        var latinCount = 0
        var digitCount = 0
        var upperLetterCount = 0
        var totalLetters = 0
        
        for scalar in trimmed.unicodeScalars {
            if CharacterSet.decimalDigits.contains(scalar) {
                digitCount += 1
            } else if CharacterSet.letters.contains(scalar) {
                totalLetters += 1
                if CharacterSet.uppercaseLetters.contains(scalar) {
                    upperLetterCount += 1
                }
                if (0x0400...0x04FF).contains(scalar.value) {
                    cyrillicCount += 1
                } else if (0x0041...0x007A).contains(scalar.value) {
                    latinCount += 1
                }
            }
        }
        
        // 1. Plates, telemetry, speedometers
        if totalLetters < 2 { return true }
        if digitCount > totalLetters { return true }
        if digitCount >= 3 && totalLetters <= 5 { return true }
        
        // 2. Cyrillic-only filter cuts out English billboards, road signs, car plates in GTA/US-set games
        if requireCyrillic && cyrillicCount < 2 {
            return true
        }
        if requireCyrillic && latinCount > cyrillicCount && !trimmed.contains(":") {
            return true
        }
        
        // 3. ALL-CAPS signage/HUD without a speaker colon (e.g. "ПОЛИЦИЯ", "СТОП", "АВТОСЕРВИС")
        let hasColonDialogue = trimmed.contains(":")
        if !hasColonDialogue && totalLetters >= 3 {
            let upperRatio = Double(upperLetterCount) / Double(totalLetters)
            if upperRatio >= 0.78 {
                return true
            }
        }
        
        // 4. Isolated single-word sign without sentence punctuation
        let words = trimmed.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }
        let hasDialoguePunct = trimmed.contains(":") || trimmed.contains("—") || trimmed.contains(",") ||
                               trimmed.contains("?") || trimmed.contains("!") || trimmed.contains(".")
        if words.count == 1 && !hasDialoguePunct && trimmed.count <= 16 {
            return true
        }
        
        return false
    }
    
    private static func isButtonToken(_ word: String) -> Bool {
        let w = word.uppercased()
        let buttons = ["L1", "L2", "L3", "R1", "R2", "R3", "LS", "RS", "LT", "RT", "LB", "RB",
                       "DPAD", "D-PAD", "С3", "C3", "Л3", "Р3", "Л1", "Р1", "Л2", "Р2",
                       "X", "O", "0", "Х", "О", "С", "C", "A", "B", "Y"]
        return buttons.contains(w)
    }

    /// Strips any leading speaker identifier (e.g. "Лусия: ", "Лусия — ", "Лусия. ", "ДЖЕЙСОН: ", "[Лусия] ")
    /// so the TTS engine NEVER speaks character names out loud during dialogue acting!
    public static func stripSpeakerNamePrefix(_ rawText: String) -> String {
        var text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return text }
        
        // 1. Remove bracketed name at start, e.g. "[Лусия]: ", "(Джейсон) — ", "[Шум] Лусия: "
        text = text.replacingOccurrences(
            of: "^\\s*[\\[\\(][^\\]\\)]+[\\]\\)]\\s*[:—–-]?\\s*",
            with: "",
            options: .regularExpression
        )
        
        // 2a. Remove standard name prefix with COLON: "Лусия: ", "Мия: ", "ОХРАННИК: "
        let colonPattern = "^\\s*[А-ЯЁа-яёA-Za-z0-9_]{1,20}\\s*:\\s*"
        if let regex = try? NSRegularExpression(pattern: colonPattern, options: []) {
            let nsString = text as NSString
            if let match = regex.firstMatch(in: text, options: [], range: NSRange(location: 0, length: nsString.length)) {
                let remainder = nsString.substring(from: match.range.length).trimmingCharacters(in: .whitespaces)
                if !remainder.isEmpty {
                    text = remainder
                }
            }
        }
        
        // 2b. Remove name prefix with SPACED dash ("Лусия — ...", "Майкл - ..."), NEVER period "." or intra-word hyphen ("По-моему")
        let spacedDashPattern = "^\\s*[А-ЯЁA-Z][А-ЯЁа-яёA-Za-z0-9_]{1,19}\\s+[—–-]\\s+"
        if let regex = try? NSRegularExpression(pattern: spacedDashPattern, options: []) {
            let nsString = text as NSString
            if let match = regex.firstMatch(in: text, options: [], range: NSRange(location: 0, length: nsString.length)) {
                let remainder = nsString.substring(from: match.range.length).trimmingCharacters(in: .whitespaces)
                if !remainder.isEmpty {
                    text = remainder
                }
            }
        }
        
        // 3. Remove standalone KNOWN speaker name without colon (or with period): e.g. "Лусия Пригнись!", "Лусия. Уходим!"
        let words = text.components(separatedBy: .whitespaces)
        if let first = words.first?.lowercased() {
            let cleanFirst = first.trimmingCharacters(in: .punctuationCharacters)
            if knownSpeakerNames.contains(cleanFirst) && words.count > 1 {
                let candidateText = words.dropFirst().joined(separator: " ")
                if !candidateText.isEmpty {
                    text = candidateText
                }
            }
        }
        
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Cleans and normalizes text specifically for human-like speech synthesis:
    /// - Strips speaker names so game voices only act the dialogue
    /// - Strips UI controller prompt verbs and button legends (ОТЦЕНТРОВАТЬ L3, ПРОЛОЖИТЬ МАРШРУТ X, ВЫХОД)
    /// - Strips quotes («, », ", ') so TTS doesn't say "кавычка открывается"
    /// - Strips asterisks (*, •) so TTS doesn't say "звёздочка"
    /// - Strips stage directions / audio tags in brackets: [по радио], (шёпотом)
    /// - Strips gamepad button prompts: L1, R1, L3, R3, O, X
    /// - Replaces ellipses (...) and em-dashes (—) with natural pauses (, )
    /// - Preserves natural punctuation (. , ! ?) for natural human breath pauses and intonation
    public static func cleanForSpeech(_ rawText: String, stripSpeaker: Bool = true) -> String {
        var text = rawText
        
        // 0. Repair OCR digit/case/stutter artifacts before speech cleaning
        text = repairOCRArtifacts(text)
        
        // 0b. Strip character names if requested
        if stripSpeaker {
            text = stripSpeakerNamePrefix(text)
        }
        
        // 1. Remove bracketed stage directions like [по радио], (вздыхает), [шум]
        text = text.replacingOccurrences(of: "\\[.*?\\]", with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: "\\(.*?\\)", with: "", options: .regularExpression)
        
        // 2. Strip controller UI prompt sequences: "ОТЦЕНТРОВАТЬ L3", "3D-ВИД R3", "ДОБАВИТЬ МЕТКУ", "ПРОЛОЖИТЬ МАРШРУТ", "ВЫХОД"
        let uiPatterns = [
            "(?i)\\bОТЦЕНТРОВАТЬ\\s*([LСCЛ]3)?\\b",
            "(?i)\\b3D[- ]?ВИД\\s*([RР]3)?\\b",
            "(?i)\\bДОБАВИТЬ\\s+МЕТКУ(\\s*[OX0ОХС])?\\b",
            "(?i)\\bПОСТАВИТЬ\\s+МЕТКУ(\\s*[OX0ОХС])?\\b",
            "(?i)\\bУДАЛИТЬ\\s+МЕТКУ(\\s*[OX0ОХС])?\\b",
            "(?i)\\bПРОЛОЖИТЬ\\s+МАРШРУТ(\\s*[OX0ОХС])?\\b",
            "(?i)\\bВЫХОД(\\s*[OX0ОХС])?\\b",
            "(?i)\\bНАЗАД(\\s*[OX0ОХС])?\\b",
            "(?i)\\bВЫБРАТЬ(\\s*[OX0ОХС])?\\b"
        ]
        for p in uiPatterns {
            text = text.replacingOccurrences(of: p, with: "", options: .regularExpression)
        }
        
        // 3. Strip quotes entirely (speech synthesizer reads them as words: "кавычки", "открывается кавычка")
        let quotes = ["«", "»", "\"", "“", "”", "‘", "’", "'", "`", "„", "‚", "″", "′"]
        for q in quotes {
            text = text.replacingOccurrences(of: q, with: "")
        }
        
        // 4. Strip non-verbal noise symbols (asterisks, bullets, tildes, slashes, currency symbols)
        let noiseSymbols = ["*", "•", "·", "~", "^", "_", "|", "/", "\\", "#", "$", "§", "@", "<", ">", "%", "+", "="]
        for s in noiseSymbols {
            text = text.replacingOccurrences(of: s, with: " ")
        }
        
        // 5. Remove controller button glyphs and gamepad button labels
        // e.g. "L1", "L2", "L3", "R1", "R2", "R3", "D-PAD", "DPAD", "С3", "C3"
        text = text.replacingOccurrences(
            of: "\\b(L1|L2|L3|R1|R2|R3|D-PAD|DPAD|R-STICK|L-STICK|[СCЛР][123])\\b",
            with: "",
            options: [.regularExpression, .caseInsensitive]
        )
        
        // 6. Replace ellipsis "..." and standalone/em dashes with a comma (preserve intra-word hyphens like "какой-то")
        text = text.replacingOccurrences(of: "\\.{2,}", with: ", ", options: .regularExpression)
        text = text.replacingOccurrences(of: "(?:\\s+[-—–]+\\s+|[-—–]{2,}|\\s*[—–]+\\s*)", with: ", ", options: .regularExpression)
        
        // 7. Clean standalone button artifacts at start or end of text (e.g. trailing " O", " X", " C3", " 0")
        text = text.replacingOccurrences(of: "\\s+[OXCОХС0]\\s*$", with: "", options: [.regularExpression, .caseInsensitive])
        text = text.replacingOccurrences(of: "^\\s*[OXCОХС0]\\s+", with: "", options: [.regularExpression, .caseInsensitive])
        
        // 8. Collapse multiple spaces and consecutive commas
        text = text.replacingOccurrences(of: ",\\s*,+", with: ", ", options: .regularExpression)
        text = text.replacingOccurrences(of: "\\s{2,}", with: " ", options: .regularExpression)
        
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        
        // Remove trailing comma if string ends with one
        if cleaned.hasSuffix(",") {
            return String(cleaned.dropLast()).trimmingCharacters(in: .whitespaces)
        }
        
        return cleaned
    }
    
    // MARK: - OCR Artifact Repair & Quality Evaluation
    
    private static let danglingTrailingParticles: Set<String> = [
        "не", "ни", "и", "а", "но", "в", "во", "на", "с", "со", "к", "ко",
        "у", "о", "об", "от", "за", "по", "из", "до", "бы", "же", "ли"
    ]
    
    /// Repairs visual Cyrillic OCR confusions:
    /// - Digits glued inside Cyrillic words ("3Десь" -> "Здесь", "0тлично" -> "Отлично", "те6е" -> "тебе")
    /// - Accidental mid-word uppercase ("боЛытно" -> "болытно", "ТуТ" -> "тут")
    /// - Ghost suffix stutters at line end ("занимались. мались" -> "занимались")
    /// - Single-word dot stutters from ellipsis ("Это. это же вы" -> "Это, это же вы", "И. и чем" -> "И, и чем")
    public static func repairOCRArtifacts(_ rawText: String) -> String {
        let lines = rawText.components(separatedBy: "\n")
        let cleanedLines = lines.map { repairSingleLineOCR($0) }
        return cleanedLines.joined(separator: "\n")
    }
    
    private static func repairSingleLineOCR(_ line: String) -> String {
        var s = line
        
        // 1. Replace digits 3 / 0 / 6 directly adjacent to Cyrillic letters (never touches "3D", "R3", "100")
        s = s.replacingOccurrences(of: "(?<![А-ЯЁа-яёA-Za-z0-9])3(?=[А-ЯЁ])", with: "З", options: .regularExpression)
        s = s.replacingOccurrences(of: "(?<![А-ЯЁа-яёA-Za-z0-9])3(?=[а-яё])", with: "з", options: .regularExpression)
        s = s.replacingOccurrences(of: "(?<=[А-ЯЁа-яё])3(?=[А-ЯЁа-яё]|\\b)", with: "з", options: .regularExpression)
        s = s.replacingOccurrences(of: "(?<![А-ЯЁа-яёA-Za-z0-9])0(?=[А-ЯЁ])", with: "О", options: .regularExpression)
        s = s.replacingOccurrences(of: "(?<![А-ЯЁа-яёA-Za-z0-9])0(?=[а-яё])", with: "о", options: .regularExpression)
        s = s.replacingOccurrences(of: "(?<=[А-ЯЁа-яё])0(?=[А-ЯЁа-яё]|\\b)", with: "о", options: .regularExpression)
        s = s.replacingOccurrences(of: "(?<![А-ЯЁа-яёA-Za-z0-9])6(?=[а-яё])", with: "б", options: .regularExpression)
        s = s.replacingOccurrences(of: "(?<=[а-яё])6(?=[а-яё]|\\b)", with: "б", options: .regularExpression)
        
        // 2. Normalize accidental mixed-case Cyrillic words ("боЛытно" -> "болытно", "ТуТ" -> "тут", "ЗДесь" -> "Здесь")
        var tokens = s.components(separatedBy: " ")
        for idx in tokens.indices {
            let tok = tokens[idx]
            let scalars = Array(tok.unicodeScalars)
            let cyrUpper = scalars.filter { (0x0410...0x042F).contains($0.value) || $0.value == 0x0401 }.count
            let cyrLower = scalars.filter { (0x0430...0x044F).contains($0.value) || $0.value == 0x0451 }.count
            if cyrLower >= 1 && cyrUpper >= 1 {
                // Keep initial capital if token started uppercase; lowercase all subsequent letters
                var rebuilt = ""
                var seenFirstLetter = false
                for ch in tok {
                    if ch.isLetter {
                        if !seenFirstLetter {
                            seenFirstLetter = true
                            rebuilt.append(ch)
                        } else {
                            rebuilt.append(contentsOf: String(ch).lowercased())
                        }
                    } else {
                        rebuilt.append(ch)
                    }
                }
                tokens[idx] = rebuilt
            }
        }
        
        // 3. Remove trailing ghost suffix stutter (e.g. "занимались. мались" -> "занимались")
        if tokens.count >= 2 {
            let lastRaw = tokens[tokens.count - 1]
            let prevRaw = tokens[tokens.count - 2]
            let lastLetters = lastRaw.lowercased().trimmingCharacters(in: .punctuationCharacters)
            let prevLetters = prevRaw.lowercased().trimmingCharacters(in: .punctuationCharacters)
            if lastLetters.count >= 3 && prevLetters.count >= lastLetters.count + 2 && prevLetters.hasSuffix(lastLetters) {
                tokens.removeLast()
            }
        }
        s = tokens.joined(separator: " ")
        
        // 4. Convert hesitant single-word period or space stutter ("Это. это же вы" / "И. и чем" / "И и чем") into comma pause
        if let stutterRegex = try? NSRegularExpression(pattern: "\\b([А-ЯЁа-яё]{1,4})\\.\\s+(\\1)\\b", options: [.caseInsensitive]) {
            let ns = s as NSString
            s = stutterRegex.stringByReplacingMatches(in: s, options: [], range: NSRange(location: 0, length: ns.length), withTemplate: "$1, $2")
        }
        if let bareStutterRegex = try? NSRegularExpression(pattern: "\\b([А-ЯЁа-яё]{1,3})\\s+(\\1)\\b", options: [.caseInsensitive]) {
            let ns = s as NSString
            s = bareStutterRegex.stringByReplacingMatches(in: s, options: [], range: NSRange(location: 0, length: ns.length), withTemplate: "$1, $2")
        }
        
        return s
    }
    
    /// Evaluates OCR quality of a dialogue line using macOS native Russian spellchecker + structural heuristics.
    /// Must be called on MainActor so NSSpellChecker access is 100% thread-safe.
    @MainActor
    public static func evaluateOCRQuality(_ rawText: String) -> OCRQualityResult {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else {
            return OCRQualityResult(score: -100, misspelledCount: 1, validWordCount: 0, looksTruncated: true)
        }
        
        let words = trimmed.components(separatedBy: CharacterSet.whitespacesAndNewlines)
            .map { $0.trimmingCharacters(in: .punctuationCharacters) }
            .filter { !$0.isEmpty }
        
        // Detect mid-typewriter cutoffs (e.g. "Считайте, нас уже здесь не" without final letters/punctuation)
        let hasTerminalPunct = trimmed.hasSuffix(".") || trimmed.hasSuffix("!") || trimmed.hasSuffix("?") || trimmed.hasSuffix("…")
        let lastWordLower = words.last?.lowercased() ?? ""
        let looksTruncated = !hasTerminalPunct && danglingTrailingParticles.contains(lastWordLower)
        
        var misspelledCount = 0
#if canImport(AppKit)
        let checker = NSSpellChecker.shared
        let ns = trimmed as NSString
        var offset = 0
        while offset < ns.length {
            let r = checker.checkSpelling(
                of: trimmed,
                startingAt: offset,
                language: "ru",
                wrap: false,
                inSpellDocumentWithTag: 0,
                wordCount: nil
            )
            if r.location == NSNotFound || r.length == 0 {
                break
            }
            let badWord = ns.substring(with: r)
            // Ignore capitalized proper names of length >= 3 at non-garbled boundaries ONLY if known speaker
            if !knownSpeakerNames.contains(badWord.lowercased()) {
                misspelledCount += 1
            }
            offset = r.location + r.length
        }
#endif
        
        let substantialWords = words.filter { $0.count >= 2 }.count
        let validWordCount = max(0, substantialWords - misspelledCount)
        
        var score = validWordCount * 18 - misspelledCount * 35
        if misspelledCount == 0 && validWordCount >= 1 {
            score += 30
        }
        if hasTerminalPunct {
            score += 8
        }
        if looksTruncated {
            score -= 28
        }
        return OCRQualityResult(
            score: score,
            misspelledCount: misspelledCount,
            validWordCount: validWordCount,
            looksTruncated: looksTruncated
        )
    }
    
    // MARK: - Profanity Filter & AI Rephrase
    
    private static let safeWords: Set<String> = [
        "тебя", "тебе", "тобой", "себя", "себе", "собой", "небо", "небе", "небом",
        "хлеб", "хлеба", "хлебом", "ребенок", "ребёнок", "ребенка", "ребёнка",
        "победа", "победу", "победы", "стебель", "серебро", "парикмахер",
        "мандарин", "мандат", "команда", "команду", "скипидар", "херувим",
        "подстраховка", "страховка", "псих", "штрих"
    ]
    
    // Standard mode: ONLY true profanity (4 core mat roots + harsh slurs; does NOT touch "жопа", "хер", "говно", etc.)
    private static let coreProfanityRules: [(pattern: String, replacement: String)] = [
        ("(?i)\\bп[и*]здец[\\w*]*", "капец"),
        ("(?i)\\bспизд[а-яё*]*", "стащить"),
        ("(?i)\\b(?:от|на|у|при|по|пере|в|за|раз|рас|с)пизд[ие]л[аои]?\\b", "побил"),
        ("(?i)\\bпоп[и*]зд(?:еть|им|ите|ишь|ит|ят|ел[аои]?)\\b", "поболтать"),
        ("(?i)\\bп[и*]зд(?:еть|ишь|ит|им|ите|ят|ел[аои]?|и)\\b", "болтать"),
        ("(?i)\\b(?:вы|за|на|от|под|по|пона|при|пере|в|вз|во|об|из|ис|недо|про|рас|раз|с|у|до|архи|о)?п[и*]зд[а-яё*]*", "жесть"),
        ("(?i)\\bна[хx][уy*][йя][\\w*]*", "нафиг"),
        ("(?i)\\bпо[хx][уy*][йя][\\w*]*", "пофиг"),
        ("(?i)\\bни[хx][уy*]я[\\w*]*", "нифига"),
        ("(?i)\\bне[хx][уy*]й[\\w*]*", "нефиг"),
        ("(?i)\\bдо[хx][уy*]я[\\w*]*|\\bдо[хx][уy*]ищ[\\w*]*", "дофига"),
        ("(?i)\\b[хx][уy*]йни\\b", "фигни"),
        ("(?i)\\b[хx][уy*]йне\\b", "фигне"),
        ("(?i)\\b[хx][уy*]йню\\b", "фигню"),
        ("(?i)\\b[хx][уy*]йн[её][йю]\\b", "фигнёй"),
        ("(?i)\\b[хx][уy*]я\\b", "фига"),
        ("(?i)\\b[хx][уy*]ю\\b", "фигу"),
        ("(?i)\\b[хx][уy*][её]м\\b", "фигом"),
        ("(?i)\\b[хx][уy*]е\\b", "фиге"),
        ("(?i)\\b[ао][хx][уy*][еи][\\w*]*", "офигеть"),
        ("(?i)\\b(?:в|за|на|от|по|при|пере|об|до|ис|из|про|рас|с|у)?[хx][уy*][йяеёи][\\w*]*", "фигня"),
        ("(?i)\\bбл[я*]+д[\\w*]*|\\bбл[я*]т[ь*]*\\b|\\bбл[я*]\\b", "блин"),
        ("(?i)\\bс[уy*]к[аиу*][\\w*]*|\\bс[уy*]чк[\\w*]*|\\bсуч[иь][йяе][\\w*]*|\\bсукин[\\w*]*", "зараза"),
        ("(?i)\\bот[ъь]?[её*]б[иь*]*с[ья][\\w*]*", "отвали"),
        ("(?i)\\bс[ъь]?[её*]б[иь*]*с[ья][\\w*]*|\\bс[ъь]?[её*]быв[\\w*]*", "свали"),
        ("(?i)\\bза[еe*]б[\\w*]*", "достало"),
        ("(?i)\\bдо[еe*]б[\\w*]*", "пристал"),
        ("(?i)\\bвы[её*]бон[\\w*]*", "понты"),
        ("(?i)\\b[её*]бал[оаеу][\\w*]*|\\b[её*]блет[\\w*]*", "лицо"),
        ("(?i)\\b[её*]блан[\\w*]*", "болван"),
        ("(?i)\\b(?:за|про|на|от[ъь]|с[ъь]|в[ъь]|вз[ъь]|об[ъь]|до|довы|вы|под[ъь]|раз[ъь]|пере|по|при|у)?[её*]б(?:ать|ал[аои]?|ут|ись|ите|и|ёшь|ёт|ём|ёте|уч[а-яё]*|ну[лвть]*|ыв[а-яё]*|к[аиу]|\\*)\\w*", "офигеть"),
        ("(?i)\\bм[уy*]д[аие][кчлн*][\\w*]*|\\bу[ёе*]б[\\w*]*|\\bг[ао]ндон[\\w*]*|\\bчленосос[\\w*]*|\\bх[уy*]есос[\\w*]*|\\bдолбо[ёе*]б[\\w*]*|\\bпид[оа*]р[\\w*]*|\\bпидр[\\w*]*|\\bпедик[\\w*]*|\\bгомик[\\w*]*", "придурок"),
        ("(?i)\\bвыбл[я*]д[\\w*]*|\\bублюд[\\w*]*", "негодяй"),
        ("(?i)\\bна[хx][еe*]р[\\w*]*", "нафиг"),
        ("(?i)\\bпо[хx][еe*]р[\\w*]*", "пофиг"),
        ("(?i)\\b[хx][еe*]рни\\b", "ерунды"),
        ("(?i)\\b[хx][еe*]рне\\b", "ерунде"),
        ("(?i)\\b[хx][еe*]рню\\b", "ерунду"),
        ("(?i)\\b[хx][еe*]рн[её][йю]\\b", "ерундой"),
        ("(?i)\\b[хx][еe*]рн[яеюи*][\\w*]*", "ерунда"),
        ("(?i)\\b[хx][еe*]ров[\\w*]*", "фиговый"),
        ("(?i)\\b[хx][еe*]ра\\b", "фига"),
        ("(?i)\\b[хx][еe*]ру\\b", "фигу"),
        ("(?i)\\b[хx][еe*]ром\\b", "фигом"),
        ("(?i)\\b[хx][еe*]ре\\b", "фиге"),
        ("(?i)\\b[хx][еe*]р[\\w*]*", "фиг"),
        ("(?i)\\bf[*u]ck[\\w*]*", "блин"),
        ("(?i)\\bsh[*i]t[\\w*]*", "чёрт"),
        ("(?i)\\bb[*i]tch[\\w*]*", "зараза")
    ]
    
    // Strict mode: adds coarse / vulgar non-mat words ("говно", "дерьмо", "тварь", "шлюха", etc.)
    private static let strictExtraRules: [(pattern: String, replacement: String)] = [
        ("(?i)\\bмраз[ьи][\\w*]*|\\bтвар[ьи][\\w*]*|\\bпадл[ауеы][\\w*]*|\\bсволоч[ьи][\\w*]*", "негодяй"),
        ("(?i)\\bшлюх[\\w*]*|\\bшалав[\\w*]*|\\bпроститутк[\\w*]*", "девица"),
        ("(?i)\\b(?:говн|дерьм)а\\b", "ерунды"),
        ("(?i)\\b(?:говн|дерьм)[уе]\\b", "ерунде"),
        ("(?i)\\b(?:говн|дерьм)ом\\b", "ерундой"),
        ("(?i)\\bговн[\\w*]*|\\bдерьм[\\w*]*|\\bсран[ьяе][\\w*]*", "ерунда"),
        ("(?i)\\bзасран[\\w*]*|\\bобоср[\\w*]*|\\bзасса[лт][\\w*]*", "испугался"),
        ("(?i)\\bдроч[иау][\\w*]*|\\bзадрот[\\w*]*", "зануда"),
        ("(?i)\\bтрах[ау][тьнл][\\w*]*", "связаться"),
        ("(?i)\\basshole[\\w*]*|\\bdick[\\w*]*|\\bbastard[\\w*]*", "придурок")
    ]
    
    public static func softenProfanity(_ text: String, level: ProfanityFilterLevel = .standard) -> String {
        let rules = level == .strict ? (coreProfanityRules + strictExtraRules) : coreProfanityRules
        var result = text
        for rule in rules {
            guard let regex = try? NSRegularExpression(pattern: rule.pattern, options: []) else { continue }
            let ns = result as NSString
            let matches = regex.matches(in: result, options: [], range: NSRange(location: 0, length: ns.length))
            for match in matches.reversed() {
                let matchedWord = ns.substring(with: match.range).lowercased()
                if safeWords.contains(matchedWord) { continue }
                result = (result as NSString).replacingCharacters(in: match.range, with: rule.replacement)
            }
        }
        return result
    }
    
    /// Russian homographs (same spelling, different stress depending on context) and e/ё-ambiguous words
    /// that standard iOS AVSpeechSynthesizer voices frequently mispronounce without disambiguation.
    private static let russianHomographs: Set<String> = [
        // Classic stress homographs (base + common inflected forms)
        "замок", "замка", "замку", "замком", "замке", "замки", "замков", "замкам", "замками", "замках",
        "мука", "муки", "муке", "муку", "мукой",
        "стоит", "стоят",
        "плачу", "платит", "платим", "платите", "платят",
        "дорога", "дорогу", "дороге", "дорогой",
        "пропасть",
        "трусы", "трусов", "трусам", "трусами", "трусах",
        "орган", "органа", "органу", "органом", "органе", "органы", "органов",
        "хлопок", "хлопка", "хлопку", "хлопком", "хлопке",
        "белки", "белков", "белка", "белок", "белку", "белкой",
        "стрелки", "стрелок", "стрелке", "стрелку",
        "духи", "духов", "духам", "духами", "духах",
        "атлас", "атласа", "атласу", "атласом", "атласе",
        "ирис", "ириса", "ирису", "ирисом", "ирисе",
        "парить", "парит", "парю", "парим", "парят",
        "дома",
        "село",
        "потом",
        "уже",
        "кружки", "кружков", "кружкам",
        "гвоздики", "гвоздик",
        "вина", "вины",
        "пила",
        "мою",
        "сели",
        "полы", "полов",
        "пищи",
        "полки", "полков", "полку",
        "сорок",
        "жаркое",
        "виски",
        "ворона", "вороны",
        "капель",
        "бегу",
        "цели",
        "вырезать", "перерезать", "насыпать", "засыпать", "отсыпать", "рассыпать",
        "узнаю", "признаю", "открываю",
        "пишу", "машу", "пашу",
        "большая", "большую", "большой", "большие",
        "ноги", "руки", "реки", "стены", "головы", "воды", "косы", "норы", "совы",
        "окна", "стекла", "ведра", "колеса", "письма", "масла",
        "дела", "слова", "тела", "места", "поля", "моря", "леса", "города", "глаза",
        // Common e/ё homographs (when written with "е")
        "все", "мел", "небо", "небе", "передохнем", "узнаем", "признаем",
        "берем", "идем", "живем", "ждем", "зовем", "несем", "ведем", "даем"
    ]

    /// Extracts Russian homograph words present in the text (preserving order, unique lowercased tokens).
    public static func detectRussianHomographs(in text: String) -> [String] {
        var found: [String] = []
        var seen: Set<String> = []
        let tokens = text.lowercased().split { !$0.isLetter }
        for rawToken in tokens {
            let word = String(rawToken)
            if russianHomographs.contains(word) && !seen.contains(word) {
                seen.insert(word)
                found.append(word)
            }
        }
        return found
    }

    /// Fast O(n) check indicating whether the subtitle contains Russian homographs
    /// whose stress may be mispronounced by standard iOS/macOS TTS voices.
    public static func containsRussianHomograph(_ text: String) -> Bool {
        let tokens = text.lowercased().split { !$0.isLetter }
        for rawToken in tokens {
            if russianHomographs.contains(String(rawToken)) {
                return true
            }
        }
        return false
    }

    private static let aiRephraseSession: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.waitsForConnectivity = false
        cfg.httpMaximumConnectionsPerHost = 4
        cfg.timeoutIntervalForRequest = 3.0
        cfg.timeoutIntervalForResource = 6.0
        cfg.urlCache = nil
        return URLSession(configuration: cfg)
    }()

    /// Tests connectivity to any OpenAI-compatible `/chat/completions` endpoint (LM Studio, Ollama, Groq, OpenRouter, etc.).
    public static func testOpenAICompatibleConnection(
        baseURL: String,
        apiKey: String,
        model: String
    ) async -> (ok: Bool, message: String) {
        let trimmedBase = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedBase.isEmpty else {
            return (false, "❌ Укажи Base URL (например http://127.0.0.1:1234/v1)")
        }
        let normalizedBase = trimmedBase.hasSuffix("/") ? String(trimmedBase.dropLast()) : trimmedBase
        let endpointStr = normalizedBase.hasSuffix("/chat/completions") ? normalizedBase : "\(normalizedBase)/chat/completions"
        guard let url = URL(string: endpointStr) else {
            return (false, "❌ Некорректный URL: \(endpointStr)")
        }

        let safeModel = model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "local-model" : model.trimmingCharacters(in: .whitespacesAndNewlines)
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 5.0
        req.assumesHTTP3Capable = false
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedKey.isEmpty {
            req.setValue("Bearer \(trimmedKey)", forHTTPHeaderField: "Authorization")
        }
        let body: [String: Any] = [
            "model": safeModel,
            "messages": [
                ["role": "user", "content": "Ответь одним словом: ОК"]
            ],
            "temperature": 0.0,
            "max_tokens": 16
        ]
        guard let httpBody = try? JSONSerialization.data(withJSONObject: body) else {
            return (false, "❌ Не удалось сформировать JSON-запрос")
        }
        req.httpBody = httpBody

        let started = Date()
        do {
            let (data, response) = try await aiRephraseSession.data(for: req)
            let ms = Int(Date().timeIntervalSince(started) * 1000)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status == 200,
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let choices = json["choices"] as? [[String: Any]],
               let message = choices.first?["message"] as? [String: Any],
               let rawText = message["content"] as? String {
                let clean = rawText
                    .replacingOccurrences(of: "(?s)<think>.*?</think>", with: "", options: .regularExpression)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let preview = clean.isEmpty ? "OK" : String(clean.prefix(32))
                return (true, "✅ Подключено за \(ms) мс (\(safeModel)): «\(preview)»")
            }
            if status == 401 || status == 403 {
                return (false, "❌ HTTP \(status): неверный API Key или доступ запрещён")
            }
            if status == 404 {
                return (false, "❌ HTTP 404: проверь Base URL или имя модели «\(safeModel)»")
            }
            return (false, "❌ HTTP \(status) (\(ms) мс)")
        } catch {
            let ms = Int(Date().timeIntervalSince(started) * 1000)
            return (false, "❌ Нет связи (\(ms) мс): \(error.localizedDescription)")
        }
    }
    
    private final class RephraseCache: @unchecked Sendable {
        static let shared = RephraseCache()
        private let lock = NSLock()
        private var store: [String: String] = [:]
        private var order: [String] = []
        
        func get(_ key: String) -> String? {
            lock.lock()
            defer { lock.unlock() }
            return store[key]
        }
        
        func set(_ value: String, forKey key: String) {
            lock.lock()
            defer { lock.unlock() }
            if store[key] == nil {
                order.append(key)
            }
            store[key] = value
            if order.count > 200 {
                let oldest = order.removeFirst()
                store.removeValue(forKey: oldest)
            }
        }
    }
    
    public static func aiRephrase(
        _ text: String,
        apiKey: String,
        model: String = "gemini-3.5-flash-lite",
        strength: AIRephraseStrength,
        softenProfanity: Bool,
        profanityLevel: ProfanityFilterLevel = .standard,
        provider: AIRephraseProvider = .gemini,
        customBaseURL: String = "http://127.0.0.1:1234/v1",
        customApiKey: String = "",
        customModel: String = "",
        timeoutSeconds: Double = 1.0
    ) async -> String {
        let fallback = softenProfanity ? self.softenProfanity(text, level: profanityLevel) : text
        guard !text.isEmpty else { return fallback }
        if provider == .gemini && apiKey.isEmpty {
            return fallback
        }

        let safeModel: String
        if provider == .openaiCompatible {
            let trimmed = customModel.trimmingCharacters(in: .whitespacesAndNewlines)
            safeModel = trimmed.isEmpty ? "local-model" : trimmed
        } else {
            safeModel = model.isEmpty ? "gemini-3.5-flash-lite" : model
        }
        let detectedHomographs = detectRussianHomographs(in: text)
        let homographKey = detectedHomographs.joined(separator: ",")
        let cacheKey = "\(provider.rawValue)|\(customBaseURL)|\(safeModel)|\(strength.rawValue)|\(softenProfanity)|\(profanityLevel.rawValue)|\(homographKey)|\(text)"
        if let cached = RephraseCache.shared.get(cacheKey) {
            return cached
        }
        
        let strengthInstruction: String
        switch strength {
        case .light:
            strengthInstruction = "Исправь только явные опечатки OCR русских букв (л/п, н/м, в/е, з/3) по контексту. Не меняй смысл и не добавляй лишних слов."
        case .medium:
            strengthInstruction = "Перефразируй реплику живым разговорным русским для дубляжа, сохранив точный смысл."
        case .strong:
            strengthInstruction = "Перескажи реплику другими словами как актёр дубляжа на ярком разговорном русском, сохранив смысл."
        }
        let profanityInstruction: String
        if softenProfanity {
            switch profanityLevel {
            case .standard:
                profanityInstruction = " Без мата."
            case .strict:
                profanityInstruction = " Без мата и грубой брани."
            }
        } else {
            profanityInstruction = ""
        }
        let homographInstruction: String
        if !detectedHomographs.isEmpty {
            let list = detectedHomographs.joined(separator: ", ")
            homographInstruction = " В тексте есть слова с разным ударением (\(list)): восстанови букву «ё» где нужно (все/всё, передохнем/передохнём и т.п.), а неоднозначные омографы замени по смыслу на однозначные по ударению синонимы (например: зАмок→крепость, замОк→дверной замок/засов, мУка→страдание, стОит→заслуживает/обойдётся, стоИт→находится, плАчу→рыдаю, плачУ→отдаю деньги, прОпасть→обрыв, пропАсть→исчезнуть, ужЕ→сейчас, Уже→теснее, потОм→после, пОтом→испариной, дОма→в квартире, домА→здания, крУжки→чашки, кружкИ→секции, трУсы→трусишки, трусЫ→бельё, хлОпок→ткань, хлопОк→щелчок, бЕлки→зверьки, белкИ→протеины, стрЕлки→указатели, стрелкИ→бойцы), чтобы синтезатор речи iOS не ошибся с ударением. Знак ударения не ставь."
        } else {
            homographInstruction = " Если встретишь слова с разным ударением (омографы) или пропавшую букву «ё», восстанови «ё» или замени омограф на однозначный синоним без знака ударения."
        }
        let prompt = "\(strengthInstruction)\(profanityInstruction)\(homographInstruction) Верни ТОЛЬКО текст реплики:\n\(text)"
        
        if provider == .openaiCompatible {
            let trimmedBase = customBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedBase.isEmpty else { return fallback }
            let normalizedBase = trimmedBase.hasSuffix("/") ? String(trimmedBase.dropLast()) : trimmedBase
            let endpointStr = normalizedBase.hasSuffix("/chat/completions") ? normalizedBase : "\(normalizedBase)/chat/completions"
            guard let url = URL(string: endpointStr) else { return fallback }
            
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.timeoutInterval = max(0.4, min(3.0, timeoutSeconds))
            req.assumesHTTP3Capable = false
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            let trimmedKey = customApiKey.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedKey.isEmpty {
                req.setValue("Bearer \(trimmedKey)", forHTTPHeaderField: "Authorization")
            }
            let body: [String: Any] = [
                "model": safeModel,
                "messages": [
                    ["role": "system", "content": "Ты редактор русских субтитров для озвучки игр. Возвращай ТОЛЬКО итоговую реплику без пояснений, кавычек и разметки."],
                    ["role": "user", "content": prompt]
                ],
                "temperature": strength == .light ? 0.1 : (strength == .medium ? 0.5 : 0.75),
                "max_tokens": 160
            ]
            guard let httpBody = try? JSONSerialization.data(withJSONObject: body) else { return fallback }
            req.httpBody = httpBody
            
            do {
                let (data, response) = try await aiRephraseSession.data(for: req)
                guard let httpResp = response as? HTTPURLResponse, httpResp.statusCode == 200,
                      let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let choices = json["choices"] as? [[String: Any]],
                      let message = choices.first?["message"] as? [String: Any],
                      let rewritten = message["content"] as? String else {
                    let status = (response as? HTTPURLResponse)?.statusCode ?? -1
                    print("⚠️ [AIRephrase OpenAI-Compat] HTTP \(status) fallback used")
                    return fallback
                }
                // Strip optional <think>...</think> blocks from reasoning local models (e.g. Qwen3)
                var clean = rewritten.replacingOccurrences(of: "(?s)<think>.*?</think>", with: "", options: .regularExpression)
                clean = clean.trimmingCharacters(in: .whitespacesAndNewlines)
                if clean.isEmpty { return fallback }
                let final = softenProfanity ? self.softenProfanity(clean, level: profanityLevel) : clean
                RephraseCache.shared.set(final, forKey: cacheKey)
                print("✨ [AIRephrase Local/OpenAI] (\(strength.rawValue)): '\(text)' -> '\(final)'")
                return final
            } catch {
                print("⚠️ [AIRephrase OpenAI-Compat] Error: \(error.localizedDescription)")
                return fallback
            }
        }
        
        guard let url = URL(string: "https://generativelanguage.googleapis.com/v1beta/models/\(safeModel):generateContent?key=\(apiKey)") else {
            return fallback
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = max(0.4, min(3.0, timeoutSeconds))
        req.assumesHTTP3Capable = false // Avoid macOS QUIC/HTTP3 stale-connection 3.5s hangs
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        
        var genConfig: [String: Any] = [
            "temperature": strength == .light ? 0.1 : (strength == .medium ? 0.5 : 0.75),
            "maxOutputTokens": 160
        ]
        if safeModel.contains("2.5") {
            genConfig["thinkingConfig"] = ["thinkingBudget": 0]
        } else if safeModel.contains("gemini-3") {
            genConfig["thinkingConfig"] = ["thinkingLevel": "minimal"]
        }
        let body: [String: Any] = [
            "contents": [["parts": [["text": prompt]]]],
            "generationConfig": genConfig
        ]
        guard let httpBody = try? JSONSerialization.data(withJSONObject: body) else {
            return fallback
        }
        req.httpBody = httpBody
        
        do {
            let (data, response) = try await aiRephraseSession.data(for: req)
            guard let httpResp = response as? HTTPURLResponse, httpResp.statusCode == 200,
                  let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let candidates = json["candidates"] as? [[String: Any]],
                  let content = candidates.first?["content"] as? [String: Any],
                  let parts = content["parts"] as? [[String: Any]],
                  let rewritten = parts.first?["text"] as? String else {
                let status = (response as? HTTPURLResponse)?.statusCode ?? -1
                print("⚠️ [AIRephrase] HTTP \(status) fallback used")
                return fallback
            }
            let clean = rewritten.trimmingCharacters(in: .whitespacesAndNewlines)
            if clean.isEmpty { return fallback }
            let final = softenProfanity ? self.softenProfanity(clean, level: profanityLevel) : clean
            RephraseCache.shared.set(final, forKey: cacheKey)
            print("✨ [AIRephrase] (\(strength.rawValue)): '\(text)' -> '\(final)'")
            return final
        } catch {
            print("⚠️ [AIRephrase] Error: \(error.localizedDescription)")
            return fallback
        }
    }
}
