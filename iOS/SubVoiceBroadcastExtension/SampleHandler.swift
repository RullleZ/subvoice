import Foundation
import ReplayKit
import Vision
import Network
import ImageIO

final class SampleHandler: RPBroadcastSampleHandler {
    private var lastOCRTime: TimeInterval = 0
    private let minOCRInterval: TimeInterval = 0.35
    private var isProcessingFrame = false
    private var lastSentText: String = ""
    private var flip180ByRawOrientation: [UInt32: Bool] = [:]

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

    private func performOCR(on pixelBuffer: CVPixelBuffer, orientation: CGImagePropertyOrientation) -> (text: String, avgConfidence: Float)? {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["ru-RU", "en-US"]
        request.usesLanguageCorrection = true
        // Vision ROI uses bottom-left origin: scan bottom subtitle strip to save memory & CPU
        request.regionOfInterest = CGRect(x: 0.05, y: 0.03, width: 0.90, height: 0.35)

        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: orientation, options: [:])
        do {
            try handler.perform([request])
            guard let observations = request.results, !observations.isEmpty else { return nil }
            var texts: [String] = []
            var totalConf: Float = 0
            for obs in observations {
                if let top = obs.topCandidates(1).first, top.confidence >= 0.45 {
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
        let base = CGImagePropertyOrientation(rawValue: rawOrientation) ?? .up
        let knownFlip = flip180ByRawOrientation[rawOrientation]
        let primaryOrientation = (knownFlip == true) ? flipped180(base) : base

        var best = performOCR(on: pixelBuffer, orientation: primaryOrientation)

        // If orientation hasn't been calibrated yet and confidence is low, test 180-degree flip
        if knownFlip == nil, (best == nil || best!.avgConfidence < 0.70) {
            let altOrientation = flipped180(base)
            if let alt = performOCR(on: pixelBuffer, orientation: altOrientation),
               alt.avgConfidence > (best?.avgConfidence ?? 0) + 0.12 {
                flip180ByRawOrientation[rawOrientation] = true
                best = alt
            } else if let b = best, b.avgConfidence >= 0.70 {
                flip180ByRawOrientation[rawOrientation] = false
            }
        }

        guard let result = best, result.avgConfidence >= 0.48 else { return }
        // Require at least 2 letter characters to avoid random UI punctuation noise
        let letterCount = result.text.unicodeScalars.filter { CharacterSet.letters.contains($0) }.count
        guard letterCount >= 2, result.text != lastSentText else { return }

        lastSentText = result.text
        sendTextToMainApp(result.text)
    }

    private func connectToMainApp() {
        let conn = NWConnection(host: "127.0.0.1", port: 19876, using: .tcp)
        conn.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled:
                self?.connection = nil
            default:
                break
            }
        }
        conn.start(queue: networkQueue)
        self.connection = conn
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
