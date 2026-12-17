import Foundation

public struct StabilizedSubtitle: Sendable {
    public let role: SubtitleRole
    public let isClean: Bool
    
    public init(role: SubtitleRole, isClean: Bool) {
        self.role = role
        self.isClean = isClean
    }
}

/// Ultra-low-latency subtitle stabilizer:
/// - Emits razor-sharp, dictionary-verified complete sentences on Frame 1 (0ms stabilizer delay!)
/// - Confirms clean non-punctuated lines on Frame 2 (~65ms at 15 FPS)
/// - Holds noisy/mid-fade/typewriter frames briefly (~180–280ms cap) to select the cleanest Russian candidate
@MainActor
public final class SubtitleStabilizer {
    private struct PendingSlot {
        var bestRole: SubtitleRole
        var bestSpeaker: String
        var bestQuality: OCRQualityResult
        let firstSeen: Date
        var lastSeen: Date
        var lastGrowthTime: Date
        var confirmCount: Int
    }
    
    private var pendingSlots: [PendingSlot] = []
    private var recentCleanSpeakers: [String: Date] = [:]
    
    private static let canonicalSpeakers: [String] = [
        "Мия", "Зои", "Лусия", "Джейсон", "Майкл", "Тревор", "Франклин"
    ]
    
    public init() {}
    
    public func clear() {
        pendingSlots.removeAll()
        recentCleanSpeakers.removeAll()
    }
    
    /// Ingests newly recognized roles from a single video frame and returns any stabilized subtitles ready to speak.
    public func ingest(
        roles: [SubtitleRole],
        deduplicator: Deduplicator,
        ocrConfidence: Float = 0.60,
        now: Date = Date()
    ) -> [StabilizedSubtitle] {
        // Expire old speaker memory (> 120s)
        recentCleanSpeakers = recentCleanSpeakers.filter { now.timeIntervalSince($0.value) <= 120.0 }
        
        var instantEmitted: [StabilizedSubtitle] = []
        
        for rawRole in roles {
            let role = normalizeRoleSpeaker(rawRole, now: now)
            let spoken = role.spokenText
            guard spoken.count >= 2 else { continue }
            
            // Immediately ignore anything already spoken in the sliding 25s window
            if deduplicator.isDuplicate(spoken) {
                continue
            }
            
            let quality = SpeechCleaner.evaluateOCRQuality(spoken)
            let matchingIndices = pendingSlots.indices.filter {
                Deduplicator.areSameSubtitle(pendingSlots[$0].bestRole.spokenText, spoken)
            }
            
            if let primaryIdx = matchingIndices.first {
                // Merge all matching noisy slots bridged by this candidate so no orphan noisy slot leaks later
                var slot = pendingSlots[primaryIdx]
                if matchingIndices.count > 1 {
                    for extraIdx in matchingIndices.dropFirst() {
                        let extra = pendingSlots[extraIdx]
                        slot.confirmCount += extra.confirmCount
                        if isBetterSpeaker(extra.bestSpeaker, than: slot.bestSpeaker) {
                            slot.bestSpeaker = extra.bestSpeaker
                        }
                        if extra.bestQuality.score > slot.bestQuality.score {
                            slot.bestRole = replacingSpeaker(in: extra.bestRole, with: slot.bestSpeaker)
                            slot.bestQuality = extra.bestQuality
                        }
                    }
                    for extraIdx in matchingIndices.dropFirst().reversed() {
                        pendingSlots.remove(at: extraIdx)
                    }
                }
                
                slot.confirmCount += 1
                slot.lastSeen = now
                
                // Detect typewriter / progressive text reveal
                if spoken.count > slot.bestRole.spokenText.count + 2 {
                    let oldSkel = Deduplicator.ocrSkeletonStatic(slot.bestRole.spokenText)
                    let newSkel = Deduplicator.ocrSkeletonStatic(spoken)
                    let prefixLen = max(4, min(oldSkel.count, oldSkel.count - 2))
                    if oldSkel.count >= 4 && newSkel.hasPrefix(oldSkel.prefix(prefixLen)) {
                        slot.lastGrowthTime = now
                    }
                }
                
                // Keep cleaner speaker name across frames (e.g. "Мия" over "Мня"/"Ния")
                if isBetterSpeaker(role.speakerName, than: slot.bestSpeaker) {
                    slot.bestSpeaker = role.speakerName
                }
                
                // Upgrade best candidate if this frame has higher Russian dictionary quality or completed a truncated tail
                let fixesTruncation = slot.bestQuality.looksTruncated && !quality.looksTruncated && quality.score >= slot.bestQuality.score - 10
                let betterScore = quality.score > slot.bestQuality.score
                let fullerClean = quality.isClean && slot.bestQuality.isClean && spoken.count > slot.bestRole.spokenText.count
                
                if fixesTruncation || betterScore || fullerClean {
                    slot.bestRole = replacingSpeaker(in: role, with: slot.bestSpeaker)
                    slot.bestQuality = quality
                } else {
                    slot.bestRole = replacingSpeaker(in: slot.bestRole, with: slot.bestSpeaker)
                }
                
                pendingSlots[primaryIdx] = slot
            } else {
                // Zero-Wait Instant Clean Path (0ms stabilizer delay!):
                // If Vision confidence is high, Russian dictionary has 0 misspellings, sentence is complete with terminal punctuation,
                // and has >= 2 valid words -> emit immediately on Frame 1!
                let trimmed = spoken.trimmingCharacters(in: .whitespacesAndNewlines)
                let hasTerminalPunct = trimmed.hasSuffix(".") || trimmed.hasSuffix("!") || trimmed.hasSuffix("?") || trimmed.hasSuffix("…")
                if ocrConfidence >= 0.72 && quality.isClean && quality.validWordCount >= 2 && hasTerminalPunct {
                    deduplicator.markAsSpoken(spoken)
                    instantEmitted.append(StabilizedSubtitle(role: role, isClean: true))
                    continue
                }
                
                pendingSlots.append(PendingSlot(
                    bestRole: role,
                    bestSpeaker: role.speakerName,
                    bestQuality: quality,
                    firstSeen: now,
                    lastSeen: now,
                    lastGrowthTime: now,
                    confirmCount: 1
                ))
            }
        }
        
        let flushed = flushReady(deduplicator: deduplicator, now: now)
        if instantEmitted.isEmpty {
            return flushed
        }
        return instantEmitted + flushed
    }
    
    /// Emits any pending stabilized candidates that have been confirmed or timed out, and drops 1-frame corrupted ghosts.
    public func flushReady(deduplicator: Deduplicator, now: Date = Date()) -> [StabilizedSubtitle] {
        guard !pendingSlots.isEmpty else { return [] }
        
        var emitted: [StabilizedSubtitle] = []
        var remaining: [PendingSlot] = []
        
        for slot in pendingSlots {
            let age = now.timeIntervalSince(slot.firstSeen)
            let sinceSeen = now.timeIntervalSince(slot.lastSeen)
            let sinceGrowth = now.timeIntervalSince(slot.lastGrowthTime)
            
            // 1. Fast path: 2+ frames, 100% clean Russian dictionary check (~65ms at 15 FPS!)
            let readyClean = slot.bestQuality.isClean && slot.confirmCount >= 2 && sinceGrowth >= 0.05
            
            // 2. Multi-frame stabilized path: 3+ frames and not mid-sentence truncated (~180ms)
            let readyConfirmed = slot.confirmCount >= 3 && !slot.bestQuality.looksTruncated && sinceGrowth >= 0.08 && age >= 0.18
            
            // 3. Max hold cap so stylized/proper-noun lines never lag (~280ms max)
            let hitMaxHold = age >= 0.28 && sinceGrowth >= 0.08
            
            // 4. Subtitle disappeared from screen (no matching frame for 220ms)
            let disappeared = sinceSeen >= 0.22
            
            if readyClean || readyConfirmed || hitMaxHold || disappeared {
                let isOneFrameGarbage = slot.confirmCount == 1 && !slot.bestQuality.isClean &&
                    (slot.bestQuality.misspelledCount >= 2 || slot.bestQuality.validWordCount == 0)
                
                if !isOneFrameGarbage && !deduplicator.isDuplicate(slot.bestRole.spokenText) {
                    deduplicator.markAsSpoken(slot.bestRole.spokenText)
                    emitted.append(StabilizedSubtitle(role: slot.bestRole, isClean: slot.bestQuality.isClean))
                }
            } else {
                remaining.append(slot)
            }
        }
        
        pendingSlots = remaining
        return emitted
    }
    
    // MARK: - Speaker Name Stabilization
    
    private func normalizeRoleSpeaker(_ role: SubtitleRole, now: Date) -> SubtitleRole {
        switch role {
        case .actionHint:
            return role
        case .femaleDialogue(let spk, _), .maleDialogue(let spk, _):
            let fixed = cleanSpeakerTypos(spk, now: now)
            if Self.canonicalSpeakers.contains(where: { $0.caseInsensitiveCompare(fixed) == .orderedSame }) {
                recentCleanSpeakers[fixed] = now
            }
            return replacingSpeaker(in: role, with: fixed)
        }
    }
    
    private func cleanSpeakerTypos(_ rawSpeaker: String, now: Date) -> String {
        let trimmed = rawSpeaker.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        if lower == "мня" {
            return "Мия"
        }
        if lower == "ния" && recentCleanSpeakers.keys.contains(where: { $0.lowercased() == "мия" }) {
            return "Мия"
        }
        let skel = Deduplicator.ocrSkeletonStatic(lower)
        // Snap 1-glyph OCR speaker typos onto recently active canonical character names
        for active in recentCleanSpeakers.keys {
            if Deduplicator.ocrSkeletonStatic(active.lowercased()) == skel && abs(active.count - trimmed.count) <= 1 {
                return active
            }
        }
        return trimmed
    }
    
    private func isBetterSpeaker(_ candidate: String, than current: String) -> Bool {
        if candidate == current { return false }
        let candCanonical = Self.canonicalSpeakers.contains { $0.caseInsensitiveCompare(candidate) == .orderedSame }
        let currCanonical = Self.canonicalSpeakers.contains { $0.caseInsensitiveCompare(current) == .orderedSame }
        if candCanonical && !currCanonical { return true }
        return false
    }
    
    private func replacingSpeaker(in role: SubtitleRole, with speaker: String) -> SubtitleRole {
        switch role {
        case .femaleDialogue(_, let text):
            return .femaleDialogue(speaker: speaker, text: text)
        case .maleDialogue(_, let text):
            return .maleDialogue(speaker: speaker, text: text)
        case .actionHint:
            return role
        }
    }
}
