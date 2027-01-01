import Foundation

/// Handles robust dialogue deduplication across a sliding time window (25 seconds),
/// with an extra-strict burst window (5 seconds) and Cyrillic OCR homoglyph skeleton
/// matching so lingering or jittering subtitles are NEVER spoken multiple times.
public final class Deduplicator: @unchecked Sendable {
    private struct SpokenEntry {
        let normalizedText: String
        let skeletonText: String
        let words: [String]
        let skeletonWords: [String]
        let timestamp: Date
    }
    
    private var history: [SpokenEntry] = []
    private let historyRetentionSeconds: TimeInterval
    private let burstWindowSeconds: TimeInterval = 3.5
    private let lock = NSLock()
    
    public init(historyRetentionSeconds: TimeInterval = 25.0) {
        self.historyRetentionSeconds = historyRetentionSeconds
    }
    
    /// Clears duplicate history (e.g. when restarting or user clears the log)
    public func clear() {
        lock.lock()
        defer { lock.unlock() }
        history.removeAll()
    }
    
    /// Clears the deduplication buffer
    public func reset() {
        clear()
    }
    
    /// Checks whether two consecutive OCR candidates represent the SAME on-screen subtitle
    /// (including typewriter prefix growth or Cyrillic OCR jitter).
    public static func areSameSubtitle(_ textA: String, _ textB: String) -> Bool {
        let normA = normalizeStatic(textA)
        let normB = normalizeStatic(textB)
        if normA.isEmpty || normB.isEmpty { return false }
        if normA == normB { return true }
        
        let skelA = ocrSkeletonStatic(normA)
        let skelB = ocrSkeletonStatic(normB)
        if skelA == skelB { return true }
        
        // Prefix / substring containment (typewriter reveal or dropped first/last word)
        let minLen = min(skelA.count, skelB.count)
        if minLen >= 5 && (skelA.contains(skelB) || skelB.contains(skelA)) {
            return true
        }
        
        // Character Levenshtein on OCR skeleton
        let maxLen = max(skelA.count, skelB.count)
        if maxLen >= 6 {
            let dist = levenshteinStatic(skelA, skelB)
            let sim = 1.0 - (Double(dist) / Double(maxLen))
            if sim >= 0.56 {
                return true
            }
        }
        
        // Fuzzy word containment on OCR skeleton words
        let wordsA = extractSkeletonWordsStatic(textA)
        let wordsB = extractSkeletonWordsStatic(textB)
        if wordsA.count >= 2 && wordsB.count >= 2 {
            let overlap = fuzzyWordContainment(wordsA, wordsB)
            if overlap >= 0.60 {
                return true
            }
        }
        
        return false
    }
    
    /// Returns true if this exact phrase, substring/superset, or OCR variation was already spoken recently.
    public func isDuplicate(_ rawText: String) -> Bool {
        let cleaned = Self.normalizeStatic(rawText)
        if cleaned.count < 2 { return true }
        let skel = Self.ocrSkeletonStatic(cleaned)
        let words = Self.extractWordsStatic(rawText)
        let skelWords = Self.extractSkeletonWordsStatic(rawText)
        
        lock.lock()
        defer { lock.unlock() }
        
        let now = Date()
        history.removeAll { now.timeIntervalSince($0.timestamp) > historyRetentionSeconds }
        
        for entry in history {
            let age = now.timeIntervalSince(entry.timestamp)
            let isBurst = age <= burstWindowSeconds
            
            // 1. Exact normalized or OCR-skeleton match
            if entry.normalizedText == cleaned || entry.skeletonText == skel {
                return true
            }
            
            // 2. Substring / Superset match (partial capture followed by full capture, or vice versa)
            // Require longer overlap so a short new reply ("Да, иду") isn't swallowed by an earlier sentence.
            let minSkelLen = min(skel.count, entry.skeletonText.count)
            let minSubLen = isBurst ? 9 : 14
            if minSkelLen >= minSubLen {
                if entry.skeletonText.contains(skel) || skel.contains(entry.skeletonText) {
                    return true
                }
            }
            
            // 3. Fuzzy word-overlap containment on OCR skeleton words
            if skelWords.count >= 3 && entry.skeletonWords.count >= 3 {
                let ratio = Self.fuzzyWordContainment(skelWords, entry.skeletonWords)
                let threshold = isBurst ? 0.78 : 0.84
                if ratio >= threshold {
                    return true
                }
            } else if words.count >= 2 && entry.words.count >= 2 {
                let setA = Set(words)
                let setB = Set(entry.words)
                let common = setA.intersection(setB).count
                let minWords = min(setA.count, setB.count)
                if Double(common) / Double(minWords) >= (isBurst ? 0.80 : 0.85) {
                    return true
                }
            }
            
            // 4. Fuzzy character Levenshtein match on OCR skeleton
            if skel.count >= 8 && entry.skeletonText.count >= 8 {
                let dist = Self.levenshteinStatic(skel, entry.skeletonText)
                let maxLen = max(skel.count, entry.skeletonText.count)
                let similarity = 1.0 - (Double(dist) / Double(maxLen))
                let threshold = isBurst ? 0.78 : 0.84
                if similarity >= threshold {
                    return true
                }
            }
        }
        
        return false
    }
    
    /// Registers that a phrase was just spoken
    public func markAsSpoken(_ rawText: String) {
        let cleaned = Self.normalizeStatic(rawText)
        guard cleaned.count >= 2 else { return }
        let skel = Self.ocrSkeletonStatic(cleaned)
        let words = Self.extractWordsStatic(rawText)
        let skelWords = Self.extractSkeletonWordsStatic(rawText)
        
        lock.lock()
        defer { lock.unlock() }
        
        let now = Date()
        history.removeAll { now.timeIntervalSince($0.timestamp) > historyRetentionSeconds }
        history.append(SpokenEntry(
            normalizedText: cleaned,
            skeletonText: skel,
            words: words,
            skeletonWords: skelWords,
            timestamp: now
        ))
        
        if history.count > 80 {
            history.removeFirst(history.count - 80)
        }
    }
    
    // MARK: - Normalization & OCR Homoglyph Skeleton
    
    private static func normalizeStatic(_ text: String) -> String {
        let repaired = SpeechCleaner.repairOCRArtifacts(text)
            .lowercased()
            .replacingOccurrences(of: "ё", with: "е")
        return repaired
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .joined()
    }
    
    /// Maps visually confusable Cyrillic OCR glyphs to canonical representatives:
    /// п -> л, м -> н, ё -> е, щ -> ш, ъ -> ь, э -> з
    public static func ocrSkeletonStatic(_ text: String) -> String {
        var out = String()
        out.reserveCapacity(text.count)
        for ch in text.lowercased() {
            switch ch {
            case "ё": out.append("е")
            case "п": out.append("л")
            case "м": out.append("н")
            case "щ": out.append("ш")
            case "ъ": out.append("ь")
            case "э": out.append("з")
            case "3": out.append("з")
            case "0": out.append("о")
            case "6": out.append("б")
            default:
                if ch.isLetter || ch.isNumber {
                    out.append(ch)
                }
            }
        }
        return out
    }
    
    private static func extractWordsStatic(_ text: String) -> [String] {
        let repaired = SpeechCleaner.repairOCRArtifacts(text)
            .lowercased()
            .replacingOccurrences(of: "ё", with: "е")
        return repaired
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { $0.count >= 2 }
    }
    
    private static func extractSkeletonWordsStatic(_ text: String) -> [String] {
        return extractWordsStatic(text).map { ocrSkeletonStatic($0) }.filter { $0.count >= 2 }
    }
    
    /// Computes character-length-weighted fraction of words in the shorter list that match the longer list,
    /// so shared 2-3 letter stopwords ("нам не ...") never falsely suppress a new sentence with a different content word.
    private static func fuzzyWordContainment(_ listA: [String], _ listB: [String]) -> Double {
        let shorter = listA.count <= listB.count ? listA : listB
        let longer = listA.count <= listB.count ? listB : listA
        guard !shorter.isEmpty else { return 0.0 }
        
        var matchedWeight = 0
        var totalWeight = 0
        for w in shorter {
            totalWeight += w.count
            if longer.contains(where: { wordsFuzzyEqual(w, $0) }) {
                matchedWeight += w.count
            }
        }
        guard totalWeight > 0 else { return 0.0 }
        return Double(matchedWeight) / Double(totalWeight)
    }
    
    private static func wordsFuzzyEqual(_ a: String, _ b: String) -> Bool {
        if a == b { return true }
        let minL = min(a.count, b.count)
        let maxL = max(a.count, b.count)
        // Words shorter than 4 letters ("нам"/"нас", "как"/"так", "тут"/"тот") must match exactly
        if minL < 4 {
            return false
        }
        // Suffix/prefix match for partially clipped long words (e.g. "болытно" vs "люболытно")
        if minL >= 5 && maxL - minL <= 3 && (a.contains(b) || b.contains(a)) {
            return true
        }
        if abs(a.count - b.count) > 2 {
            return false
        }
        let dist = levenshteinStatic(a, b)
        let allowed = maxL >= 6 ? 2 : 1
        return dist <= allowed
    }
    
    private static func levenshteinStatic(_ s1: String, _ s2: String) -> Int {
        let a = Array(s1)
        let b = Array(s2)
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        
        var prev = Array(0...b.count)
        var curr = [Int](repeating: 0, count: b.count + 1)
        
        for i in 1...a.count {
            curr[0] = i
            for j in 1...b.count {
                let cost = (a[i - 1] == b[j - 1]) ? 0 : 1
                curr[j] = min(
                    prev[j] + 1,
                    curr[j - 1] + 1,
                    prev[j - 1] + cost
                )
            }
            swap(&prev, &curr)
        }
        return prev[b.count]
    }
}
