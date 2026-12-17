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

    private let ocrQueue = DispatchQueue(label: "subvoice.broadcast.ocr", qos: .userInitiated)
    private let networkQueue = DispatchQueue(label: "subvoice.broadcast.network")
    private var connection: NWConnection?

    override func broadcastStarted(withSetupInfo setupInfo: [String: NSObject]?) {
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

        let orientation = extractOrientation(from: sampleBuffer)
        isProcessingFrame = true
        lastOCRTime = now

        ocrQueue.async { [weak self] in
            defer { self?.isProcessingFrame = false }
            self?.recognizeSubtitles(in: pixelBuffer, orientation: orientation)
        }
    }

    private func extractOrientation(from sampleBuffer: CMSampleBuffer) -> CGImagePropertyOrientation {
        guard let rawValue = CMGetAttachment(
            sampleBuffer,
            key: RPVideoSampleOrientationKey as CFString,
            attachmentModeOut: nil
        ) as? NSNumber else {
            return .up
        }
        return CGImagePropertyOrientation(rawValue: rawValue.uint32Value) ?? .up
    }

    private func recognizeSubtitles(in pixelBuffer: CVPixelBuffer, orientation: CGImagePropertyOrientation) {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .fast
        request.recognitionLanguages = ["ru-RU", "en-US"]
        request.usesLanguageCorrection = true
        // Vision ROI uses bottom-left origin: scan bottom subtitle strip to save memory & CPU
        request.regionOfInterest = CGRect(x: 0.05, y: 0.03, width: 0.90, height: 0.35)

        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: orientation, options: [:])
        do {
            try handler.perform([request])
            guard let observations = request.results, !observations.isEmpty else { return }
            let lines = observations.compactMap { $0.topCandidates(1).first?.string }
            let joined = lines.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !joined.isEmpty, joined != lastSentText else { return }
            lastSentText = joined
            sendTextToMainApp(joined)
        } catch {
            // Keep extension silent & lightweight on transient OCR errors
        }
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
