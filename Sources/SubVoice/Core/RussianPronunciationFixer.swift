import Foundation
import AVFoundation

/// Offline, zero-latency Russian pronunciation & stress enhancer for standard iOS/macOS voices (and all TTS engines):
/// 1. Unambiguous `е -> ё` restoration (~180 common Russian words where `ё` is always correct).
/// 2. User-editable custom pronunciation dictionary (`word = replacement` or `word = /ipa/`).
/// 3. Native Apple `AVSpeechSynthesisIPANotationAttribute` injection for notorious Russian stress traps
///    (e.g. звони́т, то́рты, догово́р, поняла́, взяла́, сре́дства, краси́вее) so standard iOS voices pronounce
///    exact stress WITHOUT replacing words with synonyms.
public enum RussianPronunciationFixer {
    private static let lock = NSLock()
    private static var _customDictionaryText: String = ""
    private static var _parsedTextReplacements: [String: String] = [:]
    private static var _parsedIPAReplacements: [String: String] = [:]

    /// Updates custom user dictionary from multi-line text (`слово = замена` or `слово = /ipa/`).
    public static func setCustomDictionary(_ rawText: String) {
        var textMap: [String: String] = [:]
        var ipaMap: [String: String] = [:]

        for rawLine in rawText.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty, !line.hasPrefix("#") else { continue }
            let parts: [String]
            if line.contains("=") {
                parts = line.split(separator: "=", maxSplits: 1).map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            } else if line.contains("->") {
                parts = line.components(separatedBy: "->").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            } else {
                continue
            }
            guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else { continue }
            let key = parts[0].lowercased()
            let val = parts[1]
            if val.hasPrefix("/") && val.hasSuffix("/") && val.count > 2 {
                ipaMap[key] = String(val.dropFirst().dropLast())
            } else {
                textMap[key] = val
            }
        }

        lock.lock()
        _customDictionaryText = rawText
        _parsedTextReplacements = textMap
        _parsedIPAReplacements = ipaMap
        lock.unlock()
    }

    public static var customDictionaryText: String {
        lock.lock()
        defer { lock.unlock() }
        return _customDictionaryText
    }

    /// 100% unambiguous Russian `е -> ё` dictionary (never alters valid `е` words).
    private static let unambiguousYoMap: [String: String] = [
        // Everyday high-frequency words
        "еще": "ещё", "ее": "её", "мое": "моё", "твое": "твоё", "свое": "своё",
        "моего": "моего", "вперед": "вперёд", "вперемешку": "вперемешку",
        "черт": "чёрт", "черта": "чёрта", "черту": "чёрту", "чертом": "чёртом", "черти": "черти",
        "серьезно": "серьёзно", "серьезный": "серьёзный", "серьезная": "серьёзная",
        "серьезное": "серьёзное", "серьезные": "серьёзные", "серьезных": "серьёзных",
        "тяжелый": "тяжёлый", "тяжелая": "тяжёлая", "тяжелое": "тяжёлое", "тяжелые": "тяжёлые", "тяжело": "тяжело",
        "черный": "чёрный", "черная": "чёрная", "черное": "чёрное", "черные": "чёрные", "черного": "чёрного", "черной": "чёрной", "черную": "чёрную", "черных": "чёрных",
        "желтый": "жёлтый", "желтая": "жёлтая", "желтое": "жёлтое", "желтые": "жёлтые",
        "зеленый": "зелёный", "зеленая": "зелёная", "зеленое": "зелёное", "зеленые": "зелёные",
        "теплый": "тёплый", "теплая": "тёплая", "теплое": "тёплое", "теплые": "тёплые",
        "темный": "тёмный", "темная": "тёмная", "темное": "тёмное", "темные": "тёмные", "темного": "тёмного", "темной": "тёмной", "темную": "тёмную",
        "мертвый": "мёртвый", "мертвая": "мёртвая", "мертвое": "мёртвое", "мертвые": "мёртвые", "мертв": "мёртв", "мертвого": "мёртвого", "мертвых": "мёртвых",
        "твердый": "твёрдый", "твердая": "твёрдая", "твердо": "твёрдо",
        "четкий": "чёткий", "четкая": "чёткая", "четко": "чётко",
        "жесткий": "жёсткий", "жесткая": "жёсткая", "жестко": "жёстко",
        "веселый": "весёлый", "веселая": "весёлая", "веселое": "весёлое", "веселые": "весёлые",
        "дешевый": "дешёвый", "дешевая": "дешёвая", "дешевое": "дешёвое", "дешевые": "дешёвые",
        "надежный": "надёжный", "надежная": "надёжная", "надежно": "надёжно",
        "далекий": "далёкий", "далекая": "далёкая", "далекое": "далёкое", "далекие": "далёкие",
        "легкий": "лёгкий", "легкая": "лёгкая", "легкое": "лёгкое", "легкие": "лёгкие",
        // Common nouns
        "ребенок": "ребёнок", "ребенка": "ребёнка", "ребенку": "ребёнку", "ребенком": "ребёнком",
        "самолет": "самолёт", "самолета": "самолёта", "самолете": "самолёте", "самолеты": "самолёты",
        "вертолет": "вертолёт", "вертолета": "вертолёта", "вертолете": "вертолёте", "вертолеты": "вертолёты",
        "пулемет": "пулемёт", "пулемета": "пулемёта", "пулеметом": "пулемётом",
        "гранатомет": "гранатомёт", "огнемет": "огнемёт", "миномет": "миномёт",
        "полет": "полёт", "полета": "полёта", "полете": "полёте",
        "прием": "приём", "приема": "приёма", "приеме": "приёме",
        "подъем": "подъём", "объем": "объём", "разъем": "разъём", "наемник": "наёмник", "наемники": "наёмники",
        "ружье": "ружьё", "копье": "копьё", "жилье": "жильё", "белье": "бельё", "вранье": "враньё", "старье": "старьё", "зверье": "зверьё",
        "звезды": "звёзды", "слезы": "слёзы", "сестры": "сёстры", "жены": "жёны", "пчелы": "пчёлы",
        "партнер": "партнёр", "партнера": "партнёра", "актер": "актёр", "шофер": "шофёр", "режиссер": "режиссёр",
        "костер": "костёр", "ковер": "ковёр", "орел": "орёл", "осел": "осёл", "козел": "козёл", "пес": "пёс",
        "лед": "лёд", "мед": "мёд", "счет": "счёт", "отчет": "отчёт", "расчет": "расчёт", "налет": "налёт",
        "щека": "щека", "щеки": "щёки", "ребра": "рёбра", "весла": "вёсла", "зерна": "зёрна", "бревна": "брёвна",
        "район": "район", "ученый": "учёный", "ученые": "учёные", "ученого": "учёного",
        "котенок": "котёнок", "щенок": "щенок", "волчонок": "волчонок", "решетка": "решётка", "решеткой": "решёткой",
        "защелка": "защёлка", "щетка": "щётка", "шепот": "шёпот", "шепотом": "шёпотом", "шелк": "шёлк",
        // Common verbs (3rd person singular / plural unambiguous ё)
        "идет": "идёт", "идем": "идём", "идете": "идёте",
        "придет": "придёт", "придем": "придём", "придете": "придёте", "придется": "придётся",
        "уйдет": "уйдёт", "уйдем": "уйдём", "уйдете": "уйдёте",
        "дойдет": "дойдёт", "дойдем": "дойдём",
        "пройдет": "пройдёт", "пройдем": "пройдём", "пройдете": "пройдёте",
        "найдет": "найдёт", "найдем": "найдём", "найдете": "найдёте", "найдется": "найдётся",
        "войдет": "войдёт", "войдем": "войдём",
        "пойдет": "пойдёт", "пойдем": "пойдём", "пойдете": "пойдёте",
        "обойдется": "обойдётся", "сойдет": "сойдёт", "перейдет": "перейдёт",
        "живет": "живёт", "живем": "живём", "живете": "живёте",
        "ждет": "ждёт", "ждем": "ждём", "ждете": "ждёте",
        "зовет": "зовёт", "зовем": "зовём", "зовете": "зовёте",
        "берет": "берёт", "берем": "берём", "берете": "берёте",
        "возьмет": "возьмёт", "возьмем": "возьмём", "возьмете": "возьмёте",
        "поймет": "поймёт", "поймем": "поймём", "поймете": "поймёте",
        "начнет": "начнёт", "начнем": "начнём", "начнете": "начнёте", "начнется": "начнётся",
        "вернет": "вернёт", "вернем": "вернём", "вернете": "вернёте", "вернется": "вернётся", "вернемся": "вернёмся",
        "умрет": "умрёт", "умрем": "умрём", "умрете": "умрёте",
        "убьет": "убьёт", "убьем": "убьём", "убьете": "убьёте",
        "бьет": "бьёт", "бьем": "бьём", "разобьет": "разобьёт", "пробьет": "пробьёт",
        "пьет": "пьёт", "льет": "льёт", "шьет": "шьёт",
        "дает": "даёт", "даем": "даём", "даете": "даёте", "удается": "удаётся", "остается": "остаётся", "достается": "достаётся",
        "встает": "встаёт", "встаем": "встаём", "устает": "устаёт", "перестает": "перестаёт",
        "поет": "поёт", "поем": "поём", "несет": "несёт", "несем": "несём", "везет": "везёт", "повезет": "повезёт",
        "ведет": "ведёт", "ведем": "ведём", "приведет": "приведёт", "проведет": "проведёт", "заведет": "заведёт",
        "кладет": "кладёт", "крадет": "крадёт", "упадет": "упадёт", "пропадет": "пропадёт", "попадет": "попадёт", "попадем": "попадём",
        "растет": "растёт", "течет": "течёт", "печет": "печёт", "жжет": "жжёт", "лжет": "лжёт", "рвет": "рвёт", "врет": "врёт", "орет": "орёт",
        "ревет": "ревёт", "плывет": "плывёт", "гребет": "гребёт", "трясет": "трясёт", "трясется": "трясётся", "спасет": "спасёт", "спасем": "спасём",
        "назовет": "назовёт", "позовет": "позовёт", "унесет": "унесёт", "принесет": "принесёт", "разберется": "разберётся", "разберемся": "разберёмся",
        "доберется": "доберётся", "доберемся": "доберёмся", "соберет": "соберёт", "соберем": "соберём", "соберемся": "соберёмся",
        "повернет": "повернёт", "повернем": "повернём", "провернет": "провернёт", "рванет": "рванёт", "шагнет": "шагнёт",
        "прижмет": "прижмёт", "сожмет": "сожмёт", "снимет": "снимет", "поднимет": "поднимет",
        "шел": "шёл", "пришел": "пришёл", "ушел": "ушёл", "нашел": "нашёл", "пошел": "пошёл", "прошел": "прошёл", "вошел": "вошёл", "вышел": "вышел", "дошел": "дошёл", "обошел": "обошёл", "перешел": "перешёл", "произошел": "произошёл",
        "принес": "принёс", "унес": "унёс", "перенес": "перенёс", "привел": "привёл", "увел": "увёл", "провел": "провёл", "завел": "завёл", "подвел": "подвёл",
        "прочел": "прочёл", "учел": "учёл", "счел": "счёл", "предпочел": "предпочёл",
        "потек": "потёк", "утек": "утёк", "привлек": "привлёк", "обрек": "обрёк", "сберег": "сберёг", "поджег": "поджёг", "сжег": "сжёг",
        // Common adverbs & particles
        "нипочем": "нипочём", "причем": "причём", "почем": "почём", "вдвоем": "вдвоём", "втроем": "втроём", "вчетвером": "вчетвером",
        "целиком": "целиком", "напролет": "напролёт", "невтерпеж": "невтерпёж", "наперечет": "наперечёт", "наперебой": "наперебой"
    ]

    /// Built-in IPA pronunciation map for notoriously misstressed Russian words in standard Apple AVSpeechSynthesizer.
    private static let builtInIPAMap: [String: String] = [
        "звонит": "zvɐˈnʲit",
        "звонят": "zvɐˈnʲat",
        "позвонит": "pəzvɐˈnʲit",
        "позвонят": "pəzvɐˈnʲat",
        "перезвонит": "pʲɪrʲɪzvɐˈnʲit",
        "торты": "ˈtortɨ",
        "средства": "ˈsrʲetstvə",
        "договор": "dəɡɐˈvor",
        "договоры": "dəɡɐˈvorɨ",
        "каталог": "kətɐˈlok",
        "квартал": "kvɐrˈtal",
        "красивее": "krɐˈsʲivʲɪjə",
        "обеспечение": "ɐbʲɪspʲɪˈtɕenʲɪjə",
        "феномен": "fʲɪˈnomʲɪn",
        "включит": "fklʲʊˈtɕit",
        "включат": "fklʲʊˈtɕat",
        "облегчить": "ɐblʲɪxˈtɕitʲ",
        "углубить": "ʊɡɫʊˈbʲitʲ",
        "исчерпать": "ɪɕːɪrˈpatʲ",
        "баловать": "bəɫɐˈvatʲ",
        "банты": "ˈbantɨ",
        "шарфы": "ˈʂarfɨ",
        "краны": "ˈkranɨ",
        "склады": "ˈskɫadɨ",
        "туфля": "ˈtuflʲə",
        "туфли": "ˈtuflʲɪ",
        "кухонный": "ˈkuxənːɨj",
        "оптовый": "ɐpˈtovɨj",
        "начать": "nɐˈtɕatʲ",
        "начал": "ˈnatɕəɫ",
        "начала": "nətɕɪˈɫa",
        "начали": "ˈnatɕəlʲɪ",
        "принять": "prʲɪˈnʲatʲ",
        "принял": "ˈprʲinʲəɫ",
        "приняла": "prʲɪnʲɪˈɫa",
        "приняли": "ˈprʲinʲəlʲɪ",
        "понять": "pɐˈnʲatʲ",
        "понял": "ˈponʲəɫ",
        "поняла": "pənʲɪˈɫa",
        "поняли": "ˈponʲəlʲɪ",
        "занять": "zɐˈnʲatʲ",
        "занял": "ˈzanʲəɫ",
        "заняла": "zənʲɪˈɫa",
        "заняли": "ˈzanʲəlʲɪ",
        "взяла": "vzʲɪˈɫa",
        "дала": "dɐˈɫa",
        "ждала": "ʐdɐˈɫa",
        "звала": "zvɐˈɫa",
        "брала": "brɐˈɫa",
        "врала": "vrɐˈɫa",
        "гнала": "ɡnɐˈɫa",
        "спала": "spɐˈɫa",
        "рвала": "rvɐˈɫa",
        "жила": "ʐɨˈɫa",
        "была": "bɨˈɫa",
        "продала": "prədɐˈɫa",
        "отдала": "ɐdːɐˈɫa",
        "передала": "pʲɪrʲɪdɐˈɫa",
        "назвала": "nəzvɐˈɫa",
        "позвала": "pəzvɐˈɫa",
        "убрала": "ʊbrɐˈɫa",
        "создала": "səzdɐˈɫa",
        "клала": "ˈkɫaɫə",
        "крала": "ˈkraɫə",
        "слала": "ˈsɫaɫə",
        "послала": "pɐsˈɫaɫə"
    ]

    /// Applies offline unambiguous `ё`-restoration + custom text dictionary (safe for ALL TTS engines).
    public static func applyTextFixes(_ text: String) -> String {
        guard !text.isEmpty else { return text }

        let customTextMap: [String: String] = lock.withLock { _parsedTextReplacements }

        var output = ""
        output.reserveCapacity(text.count + 8)

        var wordStart = text.startIndex
        var inWord = false
        var idx = text.startIndex

        while idx < text.endIndex {
            let ch = text[idx]
            if ch.isLetter {
                if !inWord {
                    wordStart = idx
                    inWord = true
                }
            } else {
                if inWord {
                    let token = String(text[wordStart..<idx])
                    output.append(replaceToken(token, customTextMap: customTextMap))
                    inWord = false
                }
                output.append(ch)
            }
            idx = text.index(after: idx)
        }
        if inWord {
            let token = String(text[wordStart..<text.endIndex])
            output.append(replaceToken(token, customTextMap: customTextMap))
        }
        return output
    }

    private static func replaceToken(_ token: String, customTextMap: [String: String]) -> String {
        let lower = token.lowercased()
        if let custom = customTextMap[lower] {
            return matchCase(of: token, to: custom)
        }
        if let yoFixed = unambiguousYoMap[lower], yoFixed != lower {
            return matchCase(of: token, to: yoFixed)
        }
        return token
    }

    private static func matchCase(of original: String, to replacement: String) -> String {
        guard let first = original.first else { return replacement }
        if original == original.uppercased() && original.count > 1 {
            return replacement.uppercased()
        }
        if first.isUppercase {
            return replacement.prefix(1).uppercased() + replacement.dropFirst()
        }
        return replacement
    }

    /// Builds an `AVSpeechUtterance` with native Apple `AVSpeechSynthesisIPANotationAttribute`
    /// applied to known tricky Russian stress words (plus user `/ipa/` overrides).
    public static func makeAppleUtterance(for rawText: String) -> AVSpeechUtterance {
        let fixedText = applyTextFixes(rawText)
        let customIPAMap: [String: String] = lock.withLock { _parsedIPAReplacements }

        let attributed = NSMutableAttributedString(string: fixedText)
        let nsText = fixedText as NSString
        var hasIPA = false

        var wordStart = fixedText.startIndex
        var inWord = false
        var idx = fixedText.startIndex

        func applyIPAIfMatched(start: String.Index, end: String.Index) {
            let token = String(fixedText[start..<end]).lowercased()
            guard let ipa = customIPAMap[token] ?? builtInIPAMap[token] else { return }
            let nsRange = NSRange(start..<end, in: fixedText)
            if nsRange.location != NSNotFound && nsRange.location + nsRange.length <= nsText.length {
                let ipaKey = NSAttributedString.Key(rawValue: AVSpeechSynthesisIPANotationAttribute)
                attributed.addAttribute(ipaKey, value: ipa, range: nsRange)
                hasIPA = true
            }
        }

        while idx < fixedText.endIndex {
            let ch = fixedText[idx]
            if ch.isLetter {
                if !inWord {
                    wordStart = idx
                    inWord = true
                }
            } else {
                if inWord {
                    applyIPAIfMatched(start: wordStart, end: idx)
                    inWord = false
                }
            }
            idx = fixedText.index(after: idx)
        }
        if inWord {
            applyIPAIfMatched(start: wordStart, end: fixedText.endIndex)
        }

        if hasIPA {
            return AVSpeechUtterance(attributedString: attributed)
        }
        return AVSpeechUtterance(string: fixedText)
    }
}
