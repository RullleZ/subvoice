import Foundation
import ScreenCaptureKit
import CoreGraphics
import CoreVideo
import AppKit

public struct WindowItem: Identifiable, Hashable, Sendable {
    public let id: CGWindowID
    public let title: String
    public let appName: String
    public let frame: CGRect
    public let isOnScreen: Bool
    
    public static func == (lhs: WindowItem, rhs: WindowItem) -> Bool {
        return lhs.id == rhs.id
    }
    
    public func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }
    
    public var displayName: String {
        let isRemote = appName.localizedCaseInsensitiveContains("Remote") ||
                       appName.localizedCaseInsensitiveContains("Play") ||
                       appName.localizedCaseInsensitiveContains("Дистанционная") ||
                       title.localizedCaseInsensitiveContains("Дистанционная")
        if isRemote {
            return "🎮 PS Remote Play (Окно игры)"
        }
        if title.isEmpty {
            return "\(appName) (Окно \(id))"
        }
        return "\(appName) — \(title)"
    }
}

public enum CaptureTarget: Identifiable, Hashable, Sendable {
    case display(id: CGDirectDisplayID, name: String)
    case window(item: WindowItem)
    
    public static func == (lhs: CaptureTarget, rhs: CaptureTarget) -> Bool {
        return lhs.id == rhs.id
    }
    
    public func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }
    
    public var id: String {
        switch self {
        case .display(let id, _):
            return "display_\(id)"
        case .window(let item):
            return "window_\(item.id)"
        }
    }
    
    public var displayName: String {
        switch self {
        case .display(_, let name):
            return "🖥️ \(name) (Рекомендуется для полного экрана)"
        case .window(let item):
            return item.displayName
        }
    }
}

public protocol CaptureManagerDelegate: AnyObject, Sendable {
    func captureManager(_ manager: CaptureManager, didCapture pixelBuffer: CVPixelBuffer)
    func captureManager(_ manager: CaptureManager, didEncounterError error: Error)
}

public final class CaptureManager: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    public weak var delegate: CaptureManagerDelegate?
    
    private var stream: SCStream?
    private let captureQueue = DispatchQueue(label: "com.subvoice.captureQueue", qos: .userInteractive)
    public private(set) var isCapturing = false
    public private(set) var activeWindowFrame: CGRect?
    public private(set) var lastFrameTime: Date?
    
    public override init() {
        super.init()
    }
    
    /// Returns the live on-screen frame of the target window if window capture is active
    public func getLatestWindowFrame(for target: CaptureTarget?) async -> CGRect? {
        guard let target = target, case .window(let item) = target else { return nil }
        guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false) else { return item.frame }
        if let w = content.windows.first(where: { $0.windowID == item.id }) {
            return w.frame
        }
        return item.frame
    }
    
    /// Returns clean targets: Main Display + ONE single deduplicated PS Remote Play window
    public func fetchAvailableTargets() async throws -> [CaptureTarget] {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        
        var targets: [CaptureTarget] = []
        
        // 1. Main Display (Ideal for fullscreen games)
        for (idx, display) in content.displays.enumerated() {
            let name = idx == 0 ? "Основной экран" : "Экран \(idx + 1)"
            targets.append(.display(id: display.displayID, name: "\(name) (\(display.width)x\(display.height))"))
        }
        
        // 2. Pick the BEST active window for PS Remote Play (sorted by isOnScreen, isActive, newest windowID)
        let remoteWindows = content.windows.filter { w in
            let appName = w.owningApplication?.applicationName ?? ""
            let bundle = w.owningApplication?.bundleIdentifier ?? ""
            let title = w.title ?? ""
            let isRemote = appName.localizedCaseInsensitiveContains("Remote") ||
                           appName.localizedCaseInsensitiveContains("Play") ||
                           appName.localizedCaseInsensitiveContains("Дистанционная") ||
                           title.localizedCaseInsensitiveContains("Дистанционная") ||
                           title.localizedCaseInsensitiveContains("Remote Play") ||
                           bundle.localizedCaseInsensitiveContains("RemotePlay")
            return isRemote && w.windowLayer == 0 && w.frame.width > 200 && w.frame.height > 100
        }
        
        let sortedRemote = remoteWindows.sorted { w1, w2 in
            if w1.isOnScreen != w2.isOnScreen {
                return w1.isOnScreen && !w2.isOnScreen
            }
            if w1.isActive != w2.isActive {
                return w1.isActive && !w2.isActive
            }
            return w1.windowID > w2.windowID
        }
        
        if let bestRemote = sortedRemote.first {
            let item = WindowItem(
                id: bestRemote.windowID,
                title: bestRemote.title ?? "",
                appName: bestRemote.owningApplication?.applicationName ?? "PS Remote Play",
                frame: bestRemote.frame,
                isOnScreen: bestRemote.isOnScreen
            )
            targets.append(.window(item: item))
        }
        
        // 3. Also list ALL other open application windows across all Spaces/desktops
        let remoteID = sortedRemote.first?.windowID
        let otherWindows = content.windows.filter { w in
            guard w.windowID != remoteID,
                  w.windowLayer == 0,
                  w.frame.width > 200 && w.frame.height > 100 else { return false }
            let bundle = w.owningApplication?.bundleIdentifier ?? ""
            if bundle == Bundle.main.bundleIdentifier { return false }
            let appName = w.owningApplication?.applicationName ?? ""
            return !appName.isEmpty
        }.sorted { w1, w2 in
            if w1.isOnScreen != w2.isOnScreen {
                return w1.isOnScreen && !w2.isOnScreen
            }
            let n1 = w1.owningApplication?.applicationName ?? ""
            let n2 = w2.owningApplication?.applicationName ?? ""
            return n1.localizedCaseInsensitiveCompare(n2) == .orderedAscending
        }
        
        for w in otherWindows {
            let item = WindowItem(
                id: w.windowID,
                title: w.title ?? "",
                appName: w.owningApplication?.applicationName ?? "Окно",
                frame: w.frame,
                isOnScreen: w.isOnScreen
            )
            targets.append(.window(item: item))
        }
        
        return targets
    }
    
    /// Starts capture for the chosen target
    public func startCapture(target: CaptureTarget, fps: Int = 15) async throws {
        if isCapturing {
            try await stopCapture()
        }
        
        let effectiveFPS = max(fps, 15)
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        let filter: SCContentFilter
        let config = SCStreamConfiguration()
        config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(effectiveFPS))
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.showsCursor = false
        config.capturesAudio = false
        config.queueDepth = 2
        
        switch target {
        case .display(let displayID, _):
            self.activeWindowFrame = nil
            guard let display = content.displays.first(where: { $0.displayID == displayID }) ?? content.displays.first else {
                throw NSError(domain: "SubVoice", code: 404, userInfo: [NSLocalizedDescriptionKey: "Экран не найден"])
            }
            // Exclude SubVoice's own windows (including Floating HUD Overlay) so dragging it over the game NEVER triggers OCR
            let ownBundleID = Bundle.main.bundleIdentifier
            let ownWindows = content.windows.filter { $0.owningApplication?.bundleIdentifier == ownBundleID }
            filter = SCContentFilter(display: display, excludingWindows: ownWindows)
            let scale = max(1.0, CGFloat(filter.pointPixelScale))
            config.width = Int(CGFloat(display.width) * scale)
            config.height = Int(CGFloat(display.height) * scale)
            print("🖥️ [CaptureManager] Capturing display \(display.displayID) at \(config.width)x\(config.height) (excluding \(ownWindows.count) SubVoice windows)")
            
        case .window(let item):
            let isRemoteItem = item.appName.localizedCaseInsensitiveContains("Remote") ||
                               item.appName.localizedCaseInsensitiveContains("Play") ||
                               item.title.localizedCaseInsensitiveContains("Дистанционная")
            
            var targetWindow: SCWindow? = nil
            
            if isRemoteItem {
                // Dynamically find live on-screen PS Remote Play window
                let candidates = content.windows.filter { w in
                    let name = w.owningApplication?.applicationName ?? ""
                    let title = w.title ?? ""
                    let bundle = w.owningApplication?.bundleIdentifier ?? ""
                    let match = name.localizedCaseInsensitiveContains("Remote") ||
                                name.localizedCaseInsensitiveContains("Play") ||
                                name.localizedCaseInsensitiveContains("Дистанционная") ||
                                title.localizedCaseInsensitiveContains("Дистанционная") ||
                                bundle.localizedCaseInsensitiveContains("RemotePlay")
                    return match && w.windowLayer == 0 && w.frame.width > 200 && w.frame.height > 100
                }.sorted { w1, w2 in
                    if w1.isOnScreen != w2.isOnScreen {
                        return w1.isOnScreen && !w2.isOnScreen
                    }
                    if w1.isActive != w2.isActive {
                        return w1.isActive && !w2.isActive
                    }
                    return w1.windowID > w2.windowID
                }
                targetWindow = candidates.first
            } else {
                targetWindow = content.windows.first(where: { $0.windowID == item.id })
            }
                
            guard let window = targetWindow else {
                if let display = content.displays.first {
                    print("⚠️ Window not found, falling back to display capture")
                    try await startCapture(target: .display(id: display.displayID, name: "Основной экран"), fps: fps)
                    return
                }
                throw NSError(domain: "SubVoice", code: 404, userInfo: [NSLocalizedDescriptionKey: "Окно \(item.id) не найдено"])
            }
            
            self.activeWindowFrame = window.frame
            filter = SCContentFilter(desktopIndependentWindow: window)
            let scale = max(2.0, CGFloat(filter.pointPixelScale))
            config.width = max(400, Int(window.frame.width * scale))
            config.height = max(240, Int(window.frame.height * scale))
            print("🎮 [CaptureManager] Capturing live window [\(window.windowID)] '\(window.title ?? "")' frame=\(window.frame) pixels=\(config.width)x\(config.height) onScreen=\(window.isOnScreen)")
        }
        
        let scStream = SCStream(filter: filter, configuration: config, delegate: self)
        try scStream.addStreamOutput(self, type: .screen, sampleHandlerQueue: captureQueue)
        
        do {
            try await scStream.startCapture()
            self.stream = scStream
            self.lastFrameTime = Date()
            self.isCapturing = true
            print("✅ [CaptureManager] Stream active at \(fps) FPS")
        } catch {
            print("⚠️ [CaptureManager] Window capture failed, switching to Display Fallback...")
            if case .window = target, let display = content.displays.first {
                try await startCapture(target: .display(id: display.displayID, name: "Основной экран"), fps: fps)
            } else {
                throw error
            }
        }
    }
    
    public func stopCapture() async throws {
        guard isCapturing, let stream = stream else {
            return
        }
        
        try await stream.stopCapture()
        self.stream = nil
        self.isCapturing = false
        print("⏹️ [CaptureManager] Stream stopped")
    }
    
    // MARK: - SCStreamOutput
    public func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sampleBuffer.isValid else { return }
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        
        lastFrameTime = Date()
        delegate?.captureManager(self, didCapture: pixelBuffer)
    }
    
    // MARK: - SCStreamDelegate
    public func stream(_ stream: SCStream, didStopWithError error: Error) {
        print("❌ [CaptureManager] Stream stopped with error: \(error.localizedDescription)")
        self.isCapturing = false
        self.stream = nil
        delegate?.captureManager(self, didEncounterError: error)
    }
}
