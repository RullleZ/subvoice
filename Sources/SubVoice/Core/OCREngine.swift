import Foundation
import CoreGraphics
import Vision
import CoreVideo

public struct OCRRecognitionResult: Sendable {
    public let text: String
    public let avgConfidence: Float
}

public final class OCREngine: @unchecked Sendable {
    public var recognitionLanguages: [String] = ["ru-RU", "en-US"]
    public var usesLanguageCorrection: Bool = true
    public var minConfidence: Float = 0.42
    public var requireCyrillicSubtitles: Bool = true
    
    // Whether to restrict OCR to the subtitle region of interest (ROI)
    public var roiEnabled: Bool = true
    
    // Configurable Subtitle Region of Interest (ROI)
    // Vision space: (0,0) is bottom-left. x: 0.0 .. 1.0, y: 0.0 .. 1.0
    public var roiXMin: CGFloat = 0.15 // 15% from left
    public var roiXMax: CGFloat = 0.85 // 85% from left
    public var roiYMin: CGFloat = 0.02 // 2% from bottom
    public var roiYMax: CGFloat = 0.22 // 22% from bottom (clean bottom subtitle band)
    
    // Telemetry counters
    public private(set) var processedFrames: Int = 0
    public private(set) var recognizedCount: Int = 0
    
    // Fast ROI pixel-diff cache (0.2ms thumbnail check skips redundant Vision OCR on identical static frames)
    private let thumbW = 48
    private let thumbH = 12
    private var lastThumb: [UInt8] = []
    private var lastDetailedResult: OCRRecognitionResult? = nil
    private var lastFullOCRTime: Date = .distantPast
    
    public init() {}
    
    public func resetStats() {
        processedFrames = 0
        recognizedCount = 0
        lastThumb.removeAll()
        lastDetailedResult = nil
        lastFullOCRTime = .distantPast
    }
    
    /// Processes a video frame pixel buffer and returns recognized subtitle text (if any)
    public func recognizeSubtitles(from pixelBuffer: CVPixelBuffer) -> String? {
        processedFrames += 1
        let requestHandler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, options: [:])
        let result = performRecognition(handler: requestHandler)
        if result != nil {
            recognizedCount += 1
        }
        return result?.text
    }
    
    /// Processes a CGImage and returns recognized subtitle text (if any)
    public func recognizeSubtitles(from cgImage: CGImage) -> String? {
        return recognizeSubtitlesDetailed(from: cgImage)?.text
    }
    
    /// Processes a CGImage with fast ROI pixel-diff caching and returns recognized text + Vision confidence.
    public func recognizeSubtitlesDetailed(from cgImage: CGImage) -> OCRRecognitionResult? {
        processedFrames += 1
        let cropped = cropROI(cgImage)
        
        // 0.2ms grayscale thumbnail diff check: if ROI pixels did not change (< 1.1 MAD) within 0.55s, reuse cached result!
        let now = Date()
        if let thumb = extractGrayscaleThumbnail(cropped.image) {
            if thumb.count == lastThumb.count && !thumb.isEmpty && now.timeIntervalSince(lastFullOCRTime) < 0.55 {
                var diffSum = 0
                for i in 0..<thumb.count {
                    diffSum += abs(Int(thumb[i]) - Int(lastThumb[i]))
                }
                let mad = Double(diffSum) / Double(thumb.count)
                if mad < 1.1 {
                    return lastDetailedResult
                }
            }
            lastThumb = thumb
        }
        
        let framed = padOnBlackBackground(cropped.image, didCrop: cropped.didCrop)
        let requestHandler = VNImageRequestHandler(cgImage: framed.image, options: [:])
        let result = performRecognition(handler: requestHandler, bypassROI: framed.didCrop)
        lastDetailedResult = result
        lastFullOCRTime = now
        if result != nil {
            recognizedCount += 1
        }
        return result
    }
    
    private func cropROI(_ cgImage: CGImage) -> (image: CGImage, didCrop: Bool) {
        guard self.roiEnabled else { return (cgImage, false) }
        let w = CGFloat(cgImage.width)
        let h = CGFloat(cgImage.height)
        let x = max(0.0, min(0.95, self.roiXMin))
        let y = max(0.0, min(0.95, self.roiYMin))
        let rw = max(0.05, min(1.0 - x, self.roiXMax - x))
        let rh = max(0.05, min(1.0 - y, self.roiYMax - y))
        
        let cropRect = CGRect(
            x: floor(x * w),
            y: floor((1.0 - (y + rh)) * h),
            width: max(10, floor(rw * w)),
            height: max(10, floor(rh * h))
        )
        guard let cropped = cgImage.cropping(to: cropRect) else {
            return (cgImage, false)
        }
        return (cropped, true)
    }
    
    private func extractGrayscaleThumbnail(_ cgImage: CGImage) -> [UInt8]? {
        var bytes = [UInt8](repeating: 0, count: thumbW * thumbH)
        let ok = bytes.withUnsafeMutableBytes { ptr -> Bool in
            guard let base = ptr.baseAddress,
                  let ctx = CGContext(
                    data: base,
                    width: thumbW,
                    height: thumbH,
                    bitsPerComponent: 8,
                    bytesPerRow: thumbW,
                    space: CGColorSpaceCreateDeviceGray(),
                    bitmapInfo: CGImageAlphaInfo.none.rawValue
                  ) else {
                return false
            }
            ctx.interpolationQuality = .low
            ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: thumbW, height: thumbH))
            return true
        }
        return ok ? bytes : nil
    }
    
    /// Pads the cropped subtitle ROI inside a solid black border (upscaling only if truly low-res < 160px tall)
    private func padOnBlackBackground(_ cropped: CGImage, didCrop: Bool) -> (image: CGImage, didCrop: Bool) {
        guard didCrop else { return (cropped, false) }
        let upscale: Int = (cropped.height < 160 && cropped.width < 1200) ? 2 : 1
        let scaledW = cropped.width * upscale
        let scaledH = cropped.height * upscale
        let pad: Int = 18
        let outW = scaledW + pad * 2
        let outH = scaledH + pad * 2
        guard let ctx = CGContext(
            data: nil,
            width: outW,
            height: outH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return (cropped, true)
        }
        ctx.interpolationQuality = upscale > 1 ? .high : .none
        ctx.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: outW, height: outH))
        ctx.draw(cropped, in: CGRect(x: pad, y: pad, width: scaledW, height: scaledH))
        if let framedImg = ctx.makeImage() {
            return (framedImg, true)
        }
        return (cropped, true)
    }
    
    private func performRecognition(handler: VNImageRequestHandler, bypassROI: Bool = false) -> OCRRecognitionResult? {
        var recognizedResult: OCRRecognitionResult?
        
        let roiRect: CGRect? = {
            guard self.roiEnabled && !bypassROI else { return nil }
            let x = max(0.0, min(0.95, self.roiXMin))
            let y = max(0.0, min(0.95, self.roiYMin))
            let w = max(0.05, min(1.0 - x, self.roiXMax - x))
            let h = max(0.05, min(1.0 - y, self.roiYMax - y))
            return CGRect(x: x, y: y, width: w, height: h)
        }()
        
        let request = VNRecognizeTextRequest { [weak self] req, err in
            guard let self = self, err == nil else { return }
            guard let observations = req.results as? [VNRecognizedTextObservation], !observations.isEmpty else {
                return
            }
            
            // Map Vision observation coordinates back to full-frame space when regionOfInterest is active
            let mapped: [(obs: VNRecognizedTextObservation, fullBox: CGRect)] = observations.map { obs in
                let b = obs.boundingBox
                if let roi = roiRect {
                    let fb = CGRect(
                        x: roi.origin.x + b.origin.x * roi.size.width,
                        y: roi.origin.y + b.origin.y * roi.size.height,
                        width: b.size.width * roi.size.width,
                        height: b.size.height * roi.size.height
                    )
                    return (obs, fb)
                }
                return (obs, b)
            }
            
            // Filter candidates
            let subtitleCandidates = mapped.filter { item in
                let obs = item.obs
                let box = item.fullBox
                
                // Reject tiny distant plates/noise and giant background banners
                let maxH: CGFloat = bypassROI ? 0.70 : 0.14
                guard box.size.height >= 0.010 && box.size.height <= maxH else {
                    return false
                }
                
                guard let candidateStr = obs.topCandidates(1).first?.string.trimmingCharacters(in: .whitespacesAndNewlines),
                      !candidateStr.isEmpty else {
                    return false
                }
                
                // Reject observations with no Cyrillic when Cyrillic subtitles mode is on
                let hasCyrillic = candidateStr.range(of: "\\p{Cyrillic}", options: .regularExpression) != nil
                if self.requireCyrillicSubtitles && !hasCyrillic {
                    return false
                }
                
                let effectiveMinConfidence: Float = hasCyrillic ? self.minConfidence : max(self.minConfidence, 0.45)
                guard obs.confidence >= effectiveMinConfidence else { return false }
                
                // Discard pure gamepad button hints or UI prompts (e.g. "ОТЦЕНТРОВАТЬ L3", "ВЫХОД")
                if SpeechCleaner.isPureUIPrompt(candidateStr) {
                    return false
                }
                
                return true
            }
            
            guard !subtitleCandidates.isEmpty else { return }
            
            let avgConf = subtitleCandidates.reduce(Float(0)) { $0 + $1.obs.confidence } / Float(subtitleCandidates.count)
            
            // Group candidates into rows based on vertical proximity in full-frame coordinates
            var rows: [[(obs: VNRecognizedTextObservation, fullBox: CGRect)]] = []
            for candidate in subtitleCandidates {
                let cY = candidate.fullBox.origin.y + candidate.fullBox.size.height
                if let idx = rows.firstIndex(where: { row in
                    let rowY = row[0].fullBox.origin.y + row[0].fullBox.size.height
                    return abs(cY - rowY) < 0.032
                }) {
                    rows[idx].append(candidate)
                } else {
                    rows.append([candidate])
                }
            }
            
            // Sort rows from top to bottom (higher Y first in Vision space)
            rows.sort { r1, r2 in
                let y1 = r1[0].fullBox.origin.y + r1[0].fullBox.size.height
                let y2 = r2[0].fullBox.origin.y + r2[0].fullBox.size.height
                return y1 > y2
            }
            
            // Within each row, sort words left-to-right (lower X first)
            var textRows: [String] = []
            for var row in rows {
                row.sort { $0.fullBox.origin.x < $1.fullBox.origin.x }
                let rowText = row.compactMap {
                    $0.obs.topCandidates(1).first?.string.trimmingCharacters(in: .whitespacesAndNewlines)
                }.filter { !$0.isEmpty }.joined(separator: " ")
                if !rowText.isEmpty {
                    textRows.append(rowText)
                }
            }
            
            guard !textRows.isEmpty else { return }
            let rawCombined = textRows.joined(separator: "\n")
            let combined = SpeechCleaner.repairOCRArtifacts(rawCombined)
            guard combined.count >= 3,
                  !SpeechCleaner.isLikelySignOrPlate(combined, requireCyrillic: self.requireCyrillicSubtitles) else {
                return
            }
            recognizedResult = OCRRecognitionResult(text: combined, avgConfidence: avgConf)
        }
        
        request.recognitionLevel = .accurate
        request.recognitionLanguages = self.recognitionLanguages
        request.usesLanguageCorrection = self.usesLanguageCorrection
        if let roi = roiRect {
            request.regionOfInterest = roi
        }
        
        do {
            try handler.perform([request])
        } catch {
            print("⚠️ [OCREngine] Recognition failed: \(error.localizedDescription)")
            return nil
        }
        
        return recognizedResult
    }
}
