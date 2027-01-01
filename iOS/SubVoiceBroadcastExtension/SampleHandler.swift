import Foundation
import ReplayKit
import Vision
import Network
import ImageIO
import CoreImage

private struct OCRConfigPayload: Decodable {
    let x: Double
    let y: Double
    let w: Double
    let h: Double
    let cyrillicOnly: Bool
}

final class SampleHandler: RPBroadcastSampleHandler {
    private var lastOCRTime: TimeInterval = 0
    private let minOCRInterval: TimeInterval = 0.22
    private var isProcessingFrame = false
    private var lastSentText: String = ""
    private var pendingCandidateText: String = ""
    private var pendingCandidateHits: Int = 0
    private var emptyFrameStreak: Int = 0
    private var flip180ByRawOrientation: [UInt32: Bool] = [:]

    // Default: narrow bottom-center subtitle strip (avoids corner HUD/buttons)
    private var roiRect = CGRect(x: 0.15, y: 0.03, width: 0.70, height: 0.20)
    private var cyrillicOnly: Bool = true
    private let configLock = NSLock()

    private let ocrQueue = DispatchQueue(label: "subvoice.broadcast.ocr", qos: .userInitiated)
    private let networkQueue = DispatchQueue(label: "subvoice.broadcast.network")
    private var connection: NWConnection?

    override func broadcastStarted(withSetupInfo setupInfo: [String: NSObject]?) {
        flip180ByRawOrientation.removeAll()
        connectToMainApp()
    }

    override func broadcastPaused() {}
    override func broadcastResumed() {}

    override func broadcastFinished() {
        connection?.cancel()
        connection = nil
    }

    override func processSampleBuffer(_ sampleBuffer: CMSampleBuffer, with sampleBufferType: RPSampleBufferType) {
        guard sampleBufferType == .video else { return }

        let now = CACurrentMediaTime()
        guard !isProcessingFrame, now - lastOCRTime >= minOCRInterval else { return }
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

        let rawOrientation = extractRawOrientation(from: sampleBuffer)
        isProcessingFrame = true
        lastOCRTime = now

        ocrQueue.async { [weak self] in
            defer { self?.isProcessingFrame = false }
            self?.recognizeSubtitles(in: pixelBuffer, rawOrientation: rawOrientation)
        }
    }

    private func extractRawOrientation(from sampleBuffer: CMSampleBuffer) -> UInt32 {
        guard let rawValue = CMGetAttachment(
            sampleBuffer,
            key: RPVideoSampleOrientationKey as CFString,
            attachmentModeOut: nil
        ) as? NSNumber else {
            return CGImagePropertyOrientation.up.rawValue
        }
        return rawValue.uint32Value
    }

    private func flipped180(_ orientation: CGImagePropertyOrientation) -> CGImagePropertyOrientation {
        switch orientation {
        case .up: return .down
        case .down: return .up
        case .left: return .right
        case .right: return .left
        case .upMirrored: return .downMirrored
        case .downMirrored: return .upMirrored
        case .leftMirrored: return .rightMirrored
        case .rightMirrored: return .leftMirrored
        @unknown default: return .down
        }
    }

    private func performOCR(on pixelBuffer: CVPixelBuffer, orientation: CGImagePropertyOrientation, roi: CGRect) -> (text: String, avgConfidence: Float)? {
        // Physically crop the frame AFTER orienting upright so Vision cannot read a single pixel outside ROI
        let upright = CIImage(cvPixelBuffer: pixelBuffer).oriented(orientation)
        let extent = upright.extent
        guard extent.width > 1, extent.height > 1 else { return nil }

        let safeX = max(0.0, min(0.95, roi.origin.x))
        let safeY = max(0.0, min(0.95, roi.origin.y))
        let safeW = max(0.05, min(1.0 - safeX, roi.size.width))
        let safeH = max(0.05, min(1.0 - safeY, roi.size.height))

        let cropRect = CGRect(
            x: extent.minX + safeX * extent.width,
            y: extent.minY + safeY * extent.height,
            width: safeW * extent.width,
            height: safeH * extent.height
        ).integral.intersection(extent)
        guard !cropRect.isEmpty else { return nil }

        let cropped = upright.cropped(to: cropRect)
            .transformed(by: CGAffineTransform(translationX: -cropRect.minX, y: -cropRect.minY))

        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["ru-RU", "en-US"]
        request.usesLanguageCorrection = true

        let handler = VNImageRequestHandler(ciImage: cropped, orientation: .up, options: [:])
        do {
            try handler.perform([request])
            guard let observations = request.results, !observations.isEmpty else { return nil }
            var texts: [String] = []
            var totalConf: Float = 0
            for obs in observations {
                if let top = obs.topCandidates(1).first, top.confidence >= 0.48 {
                    texts.append(top.string)
                    totalConf += top.confidence
                }
            }
            guard !texts.isEmpty else { return nil }
            let joined = texts.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !joined.isEmpty else { return nil }
            return (joined, totalConf / Float(texts.count))
        } catch {
            return nil
        }
    }

    private func recognizeSubtitles(in pixelBuffer: CVPixelBuffer, rawOrientation: UInt32) {
        let (roi, requireCyrillic) = configLock.withLock { (roiRect, cyrillicOnly) }
        let base = CGImagePropertyOrientation(rawValue: rawOrientation) ?? .up
        let knownFlip = flip180ByRawOrientation[rawOrientation]
        let primaryOrientation = (knownFlip == true) ? flipped180(base) : base

        var best = performOCR(on: pixelBuffer, orientation: primaryOrientation, roi: roi)

        if knownFlip == nil, (best == nil || best!.avgConfidence < 0.70) {
            let altOrientation = flipped180(base)
            if let alt = performOCR(on: pixelBuffer, orientation: altOrientation, roi: roi),
               alt.avgConfidence > (best?.avgConfidence ?? 0) + 0.12 {
                flip180ByRawOrientation[rawOrientation] = true
                best = alt
            } else if let b = best, b.avgConfidence >= 0.70 {
                flip180ByRawOrientation[rawOrientation] = false
            }
        }

        guard let result = best, result.avgConfidence >= 0.48 else {
            pendingCandidateText = ""
            pendingCandidateHits = 0
            emptyFrameStreak += 1
            // Reset lastSentText after 2 empty frames (~0.44s) so repeated phrases later in the scene aren't skipped
            if emptyFrameStreak >= 2 {
                lastSentText = ""
            }
            return
        }
        emptyFrameStreak = 0
        guard isLikelySubtitle(result.text, requireCyrillic: requireCyrillic) else { return }
        guard result.text != lastSentText else { return }

        // Accept either high confidence (>= 0.72) immediately OR 2 matching/near-matching consecutive frames (~0.44s)
        // so 1-letter OCR jitter never drops a fast subtitle!
        if result.text == pendingCandidateText || areNearlyEqual(result.text, pendingCandidateText) {
            pendingCandidateHits += 1
            if result.text.count >= pendingCandidateText.count {
                pendingCandidateText = result.text
            }
        } else {
            pendingCandidateText = result.text
            pendingCandidateHits = 1
        }

        if result.avgConfidence >= 0.72 || pendingCandidateHits >= 2 {
            let toSend = pendingCandidateText.isEmpty ? result.text : pendingCandidateText
            lastSentText = toSend
            pendingCandidateText = ""
            pendingCandidateHits = 0
            sendTextToMainApp(toSend)
        }
    }

    private func areNearlyEqual(_ a: String, _ b: String) -> Bool {
        guard !a.isEmpty, !b.isEmpty else { return false }
        let la = a.lowercased()
        let lb = b.lowercased()
        if la == lb { return true }
        if la.hasPrefix(lb) || lb.hasPrefix(la) {
            return min(la.count, lb.count) >= 4
        }
        let setA = Set(la.split { !$0.isLetter })
        let setB = Set(lb.split { !$0.isLetter })
        guard !setA.isEmpty, !setB.isEmpty else { return false }
        let overlap = Double(setA.intersection(setB).count) / Double(max(setA.count, setB.count))
        return overlap >= 0.75
    }

    private func isLikelySubtitle(_ text: String, requireCyrillic: Bool) -> Bool {
        var letterCount = 0
        var cyrillicCount = 0
        var digitCount = 0
        for scalar in text.unicodeScalars {
            if CharacterSet.letters.contains(scalar) {
                letterCount += 1
                if (0x0400...0x04FF).contains(scalar.value) {
                    cyrillicCount += 1
                }
            } else if CharacterSet.decimalDigits.contains(scalar) {
                digitCount += 1
            }
        }
        if letterCount < 2 { return false }
        if digitCount > letterCount { return false }
        if requireCyrillic && cyrillicCount < 2 { return false }
        return true
    }

    private func connectToMainApp() {
        let conn = NWConnection(host: "127.0.0.1", port: 19876, using: .tcp)
        conn.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready:
                self?.receiveConfigLoop(on: conn, buffer: Data())
            case .failed, .cancelled:
                self?.connection = nil
            default:
                break
            }
        }
        conn.start(queue: networkQueue)
        self.connection = conn
    }

    private func receiveConfigLoop(on conn: NWConnection, buffer: Data) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            var current = buffer
            if let data {
                current.append(data)
            }
            while let newlineIndex = current.firstIndex(of: 0x0A) {
                let lineData = current.subdata(in: 0..<newlineIndex)
                current.removeSubrange(0...newlineIndex)
                if let cfg = try? JSONDecoder().decode(OCRConfigPayload.self, from: lineData) {
                    let clamped = CGRect(
                        x: max(0.0, min(0.85, cfg.x)),
                        y: max(0.0, min(0.85, cfg.y)),
                        width: max(0.10, min(1.0 - cfg.x, cfg.w)),
                        height: max(0.06, min(1.0 - cfg.y, cfg.h))
                    )
                    self.configLock.withLock {
                        self.roiRect = clamped
                        self.cyrillicOnly = cfg.cyrillicOnly
                    }
                }
            }
            if !isComplete && error == nil {
                self.receiveConfigLoop(on: conn, buffer: current)
            }
        }
    }

    private func sendTextToMainApp(_ text: String) {
        if connection == nil {
            connectToMainApp()
        }
        guard let data = (text + "\n").data(using: .utf8) else { return }
        connection?.send(content: data, completion: .contentProcessed { [weak self] error in
            if error != nil {
                self?.connection?.cancel()
                self?.connection = nil
            }
        })
    }
}
