import AppKit
import SwiftUI

public final class RegionSelectionOverlay {
    public static let shared = RegionSelectionOverlay()
    
    private var overlayWindow: NSWindow?
    
    private init() {}
    
    /// Activates PS Remote Play, brings it to front, and opens an interactive selection overlay
    public func startSelection(windowFrame: CGRect? = nil, initialROI: (xMin: Double, xMax: Double, yMin: Double, yMax: Double)? = nil, completion: @escaping (Double, Double, Double, Double) -> Void) {
        // 1. Activate PS Remote Play if running
        if let remoteApp = NSRunningApplication.runningApplications(withBundleIdentifier: "com.playstation.RemotePlay").first {
            remoteApp.activate()
        }
        
        // Short delay to allow macOS window server to bring Remote Play to front
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self = self else { return }
            self.presentOverlay(windowFrame: windowFrame, initialROI: initialROI, completion: completion)
        }
    }
    
    private func presentOverlay(windowFrame: CGRect? = nil, initialROI: (xMin: Double, xMax: Double, yMin: Double, yMax: Double)? = nil, completion: @escaping (Double, Double, Double, Double) -> Void) {
        closeOverlay()
        
        guard let screen = NSScreen.main else { return }
        
        // Use non-activating NSPanel so macOS does NOT switch spaces away from PS Remote Play!
        let window = NSPanel(
            contentRect: screen.frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        window.level = .screenSaver // Floating above all applications and fullscreen spaces
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.ignoresMouseEvents = false
        window.isFloatingPanel = true
        window.becomesKeyOnlyIfNeeded = true
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        
        let canvas = OverlayCanvasView(screenFrame: screen.frame, targetWindowFrame: windowFrame, initialROI: initialROI) { [weak self] xMin, xMax, yMin, yMax in
            self?.closeOverlay()
            completion(xMin, xMax, yMin, yMax)
        } onCancel: { [weak self] in
            self?.closeOverlay()
        }
        
        window.contentView = canvas
        window.acceptsMouseMovedEvents = true
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
        
        self.overlayWindow = window
    }
    
    private func closeOverlay() {
        overlayWindow?.orderOut(nil)
        overlayWindow = nil
    }
}

final class OverlayCanvasView: NSView {
    private let screenFrame: CGRect
    private let targetWindowFrame: CGRect?
    private let onComplete: (Double, Double, Double, Double) -> Void
    private let onCancel: () -> Void
    
    private var startPoint: CGPoint?
    private var currentPoint: CGPoint?
    private var selectedRect: CGRect?
    private var dragMode: DragMode = .none
    private var lastDragPoint: CGPoint?
    private var trackingAreaRef: NSTrackingArea?
    
    private enum DragMode {
        case none, drawing, move
        case topLeft, topRight, bottomLeft, bottomRight
        case top, bottom, left, right
    }
    
    private lazy var confirmBar: NSVisualEffectView = {
        let bar = NSVisualEffectView()
        bar.material = .hudWindow
        bar.state = .active
        bar.wantsLayer = true
        bar.layer?.cornerRadius = 10
        bar.layer?.borderWidth = 1
        bar.layer?.borderColor = NSColor.white.withAlphaComponent(0.25).cgColor
        bar.isHidden = true
        
        let label = NSTextField(labelWithString: "Эта зона?")
        label.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        label.textColor = .white
        
        let okBtn = NSButton(title: "✅ Подтвердить", target: self, action: #selector(confirmSelection))
        okBtn.bezelStyle = .rounded
        okBtn.contentTintColor = .systemGreen
        
        let retryBtn = NSButton(title: "🔄 Заново", target: self, action: #selector(retrySelection))
        retryBtn.bezelStyle = .rounded
        
        let cancelBtn = NSButton(title: "❌ Отмена", target: self, action: #selector(cancelSelection))
        cancelBtn.bezelStyle = .rounded
        
        let stack = NSStackView(views: [label, okBtn, retryBtn, cancelBtn])
        stack.orientation = .horizontal
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 8, left: 12, bottom: 8, right: 12)
        stack.translatesAutoresizingMaskIntoConstraints = false
        bar.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: bar.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: bar.trailingAnchor),
            stack.topAnchor.constraint(equalTo: bar.topAnchor),
            stack.bottomAnchor.constraint(equalTo: bar.bottomAnchor)
        ])
        return bar
    }()
    
    init(screenFrame: CGRect, targetWindowFrame: CGRect? = nil, initialROI: (xMin: Double, xMax: Double, yMin: Double, yMax: Double)? = nil, onComplete: @escaping (Double, Double, Double, Double) -> Void, onCancel: @escaping () -> Void) {
        self.screenFrame = screenFrame
        self.targetWindowFrame = targetWindowFrame
        self.onComplete = onComplete
        self.onCancel = onCancel
        super.init(frame: screenFrame)
        addSubview(confirmBar)
        
        if let roi = initialROI {
            let baseRect: CGRect
            if let target = targetWindowFrame, target.width > 100 && target.height > 100 {
                let cocoaWindowY = screenFrame.height - (target.origin.y + target.height)
                baseRect = CGRect(x: target.origin.x, y: cocoaWindowY, width: target.width, height: target.height)
            } else {
                baseRect = CGRect(x: 0, y: 0, width: screenFrame.width, height: screenFrame.height)
            }
            let rect = CGRect(
                x: baseRect.minX + CGFloat(roi.xMin) * baseRect.width,
                y: baseRect.minY + CGFloat(roi.yMin) * baseRect.height,
                width: max(20, CGFloat(roi.xMax - roi.xMin) * baseRect.width),
                height: max(10, CGFloat(roi.yMax - roi.yMin) * baseRect.height)
            )
            self.selectedRect = rect
            updateConfirmBarPosition(for: rect)
        }
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    override var acceptsFirstResponder: Bool { true }
    override func becomeFirstResponder() -> Bool { true }
    
    override func hitTest(_ point: NSPoint) -> NSView? {
        if !confirmBar.isHidden, confirmBar.frame.contains(point) {
            return super.hitTest(point)
        }
        return self.bounds.contains(point) ? self : nil
    }
    
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.makeFirstResponder(self)
    }
    
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.activeAlways, .mouseMoved, .cursorUpdate],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }
    
    override func cursorUpdate(with event: NSEvent) {
        NSCursor.crosshair.set()
    }
    
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { // ESC key
            onCancel()
        } else if event.keyCode == 36 || event.keyCode == 76, selectedRect != nil { // Return / Enter
            confirmSelection()
        } else {
            super.keyDown(with: event)
        }
    }
    
    @objc private func confirmSelection() {
        guard let rect = selectedRect else { return }
        finishWithRect(rect)
    }
    
    @objc private func retrySelection() {
        selectedRect = nil
        startPoint = nil
        currentPoint = nil
        dragMode = .none
        confirmBar.isHidden = true
        needsDisplay = true
    }
    
    @objc private func cancelSelection() {
        onCancel()
    }
    
    private func updateConfirmBarPosition(for rect: CGRect) {
        confirmBar.layoutSubtreeIfNeeded()
        let barSize = confirmBar.fittingSize
        var barX = rect.midX - barSize.width / 2.0
        barX = max(20, min(bounds.width - barSize.width - 20, barX))
        var barY = rect.maxY + 12
        if barY + barSize.height > bounds.height - 80 {
            barY = max(20, rect.minY - barSize.height - 12)
        }
        confirmBar.frame = CGRect(origin: CGPoint(x: barX, y: barY), size: barSize)
        confirmBar.isHidden = false
    }
    
    private func handlePoints(for rect: CGRect) -> [(DragMode, CGPoint)] {
        return [
            (.topLeft, CGPoint(x: rect.minX, y: rect.maxY)),
            (.topRight, CGPoint(x: rect.maxX, y: rect.maxY)),
            (.bottomLeft, CGPoint(x: rect.minX, y: rect.minY)),
            (.bottomRight, CGPoint(x: rect.maxX, y: rect.minY)),
            (.top, CGPoint(x: rect.midX, y: rect.maxY)),
            (.bottom, CGPoint(x: rect.midX, y: rect.minY)),
            (.left, CGPoint(x: rect.minX, y: rect.midY)),
            (.right, CGPoint(x: rect.maxX, y: rect.midY))
        ]
    }
    
    override func mouseDown(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        if let rect = selectedRect {
            for (mode, handlePt) in handlePoints(for: rect) {
                if hypot(pt.x - handlePt.x, pt.y - handlePt.y) <= 14 {
                    dragMode = mode
                    lastDragPoint = pt
                    return
                }
            }
            if rect.contains(pt) {
                dragMode = .move
                lastDragPoint = pt
                return
            }
            // Clicked outside -> start drawing a new rect
            selectedRect = nil
            confirmBar.isHidden = true
        }
        dragMode = .drawing
        startPoint = pt
        currentPoint = pt
        needsDisplay = true
    }
    
    override func mouseDragged(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        if dragMode == .drawing {
            currentPoint = pt
            needsDisplay = true
            return
        }
        guard var rect = selectedRect, let last = lastDragPoint else { return }
        let dx = pt.x - last.x
        let dy = pt.y - last.y
        lastDragPoint = pt
        
        switch dragMode {
        case .move:
            rect = rect.offsetBy(dx: dx, dy: dy)
        case .topLeft:
            rect = CGRect(x: min(rect.maxX - 20, rect.minX + dx), y: rect.minY, width: max(20, rect.width - dx), height: max(10, rect.height + dy))
        case .topRight:
            rect = CGRect(x: rect.minX, y: rect.minY, width: max(20, rect.width + dx), height: max(10, rect.height + dy))
        case .bottomLeft:
            rect = CGRect(x: min(rect.maxX - 20, rect.minX + dx), y: min(rect.maxY - 10, rect.minY + dy), width: max(20, rect.width - dx), height: max(10, rect.height - dy))
        case .bottomRight:
            rect = CGRect(x: rect.minX, y: min(rect.maxY - 10, rect.minY + dy), width: max(20, rect.width + dx), height: max(10, rect.height - dy))
        case .top:
            rect = CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: max(10, rect.height + dy))
        case .bottom:
            rect = CGRect(x: rect.minX, y: min(rect.maxY - 10, rect.minY + dy), width: rect.width, height: max(10, rect.height - dy))
        case .left:
            rect = CGRect(x: min(rect.maxX - 20, rect.minX + dx), y: rect.minY, width: max(20, rect.width - dx), height: rect.height)
        case .right:
            rect = CGRect(x: rect.minX, y: rect.minY, width: max(20, rect.width + dx), height: rect.height)
        case .none, .drawing:
            break
        }
        selectedRect = rect
        updateConfirmBarPosition(for: rect)
        needsDisplay = true
    }
    
    override func mouseUp(with event: NSEvent) {
        if dragMode == .drawing {
            guard let start = startPoint, let end = currentPoint else {
                dragMode = .none
                return
            }
            let rect = normalizedRect(p1: start, p2: end)
            dragMode = .none
            guard rect.width > 20 && rect.height > 10 else {
                needsDisplay = true
                return
            }
            selectedRect = rect
            updateConfirmBarPosition(for: rect)
            needsDisplay = true
            return
        }
        dragMode = .none
        lastDragPoint = nil
    }
    
    private func finishWithRect(_ rect: CGRect) {
        
        // Convert to Vision coordinate system:
        // Vision: (0,0) is bottom-left, x: 0..1, y: 0..1
        let xMin: Double
        let xMax: Double
        let yMin: Double
        let yMax: Double
        
        if let target = targetWindowFrame, target.width > 100 && target.height > 100 {
            // ScreenCaptureKit window frames are in Quartz coordinates (y=0 at top of main screen).
            // Convert to Cocoa coordinates (y=0 at bottom of screen):
            let cocoaWindowY = screenFrame.height - (target.origin.y + target.height)
            let cocoaWindowRect = CGRect(x: target.origin.x, y: cocoaWindowY, width: target.width, height: target.height)
            
            xMin = Double((rect.minX - cocoaWindowRect.minX) / cocoaWindowRect.width)
            xMax = Double((rect.maxX - cocoaWindowRect.minX) / cocoaWindowRect.width)
            yMin = Double((rect.minY - cocoaWindowRect.minY) / cocoaWindowRect.height)
            yMax = Double((rect.maxY - cocoaWindowRect.minY) / cocoaWindowRect.height)
        } else {
            xMin = Double(rect.minX / screenFrame.width)
            xMax = Double(rect.maxX / screenFrame.width)
            yMin = Double(rect.minY / screenFrame.height)
            yMax = Double(rect.maxY / screenFrame.height)
        }
        
        onComplete(
            max(0.0, min(1.0, min(xMin, xMax))),
            max(0.0, min(1.0, max(xMin, xMax))),
            max(0.0, min(1.0, min(yMin, yMax))),
            max(0.0, min(1.0, max(yMin, yMax)))
        )
    }
    
    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        
        // Dark translucent overlay
        NSColor.black.withAlphaComponent(0.40).setFill()
        bounds.fill()
        
        // Highlight target game window if specified
        if let target = targetWindowFrame, target.width > 100 && target.height > 100 {
            let cocoaWindowY = screenFrame.height - (target.origin.y + target.height)
            let cocoaWindowRect = CGRect(x: target.origin.x, y: cocoaWindowY, width: target.width, height: target.height)
            let wPath = NSBezierPath(rect: cocoaWindowRect)
            NSColor.systemBlue.withAlphaComponent(0.6).setStroke()
            wPath.lineWidth = 2.0
            wPath.stroke()
        }
        
        // Header Instruction Banner
        let headerText = "🎯 ВЫДЕЛИТЕ ЗОНУ СУБТИТРОВ: Зажмите левую кнопку мыши и растяните прямоугольник над субтитрами. Нажмите ESC для отмены."
        let font = NSFont.systemFont(ofSize: 15, weight: .bold)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: NSColor.white
        ]
        let str = NSAttributedString(string: headerText, attributes: attrs)
        let strSize = str.size()
        let bannerRect = CGRect(
            x: (bounds.width - strSize.width - 40) / 2.0,
            y: bounds.height - 70,
            width: strSize.width + 40,
            height: 44
        )
        
        let bannerPath = NSBezierPath(roundedRect: bannerRect, xRadius: 10, yRadius: 10)
        NSColor.black.withAlphaComponent(0.85).setFill()
        bannerPath.fill()
        NSColor.systemGreen.setStroke()
        bannerPath.lineWidth = 1.5
        bannerPath.stroke()
        
        str.draw(at: CGPoint(x: bannerRect.origin.x + 20, y: bannerRect.origin.y + 12))
        
        // Draw active selection rectangle (either adjustable or currently being drawn)
        let activeRect: CGRect? = selectedRect ?? {
            if let s = startPoint, let c = currentPoint {
                return normalizedRect(p1: s, p2: c)
            }
            return nil
        }()
        
        if let rect = activeRect {
            // Clear cutout so game is clearly visible inside selection
            context.saveGState()
            context.setBlendMode(.clear)
            NSColor.clear.setFill()
            rect.fill()
            context.restoreGState()
            
            // Green border and translucent fill
            NSColor.systemGreen.withAlphaComponent(0.20).setFill()
            rect.fill()
            
            let borderPath = NSBezierPath(rect: rect)
            NSColor.systemGreen.setStroke()
            borderPath.lineWidth = 2.5
            borderPath.stroke()
            
            // Draw 8 draggable handle dots when in adjustment mode
            if selectedRect != nil {
                for (_, pt) in handlePoints(for: rect) {
                    let dotRect = CGRect(x: pt.x - 5, y: pt.y - 5, width: 10, height: 10)
                    let dotPath = NSBezierPath(ovalIn: dotRect)
                    NSColor.white.setFill()
                    dotPath.fill()
                    NSColor.systemGreen.setStroke()
                    dotPath.lineWidth = 2.0
                    dotPath.stroke()
                }
            }
            
            // Dimensions label
            let dimsText = selectedRect != nil
                ? String(format: "Размер: %.0f × %.0f px  (Потяните точки для подгонки)", rect.width, rect.height)
                : String(format: "Размер: %.0f × %.0f px  (Отпустите мышь для подгонки)", rect.width, rect.height)
            let dimsAttrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 12, weight: .semibold),
                .foregroundColor: NSColor.white
            ]
            let dimsStr = NSAttributedString(string: dimsText, attributes: dimsAttrs)
            let dimsSize = dimsStr.size()
            let dimsY = (rect.minY > 30) ? (rect.minY - 24) : (rect.maxY + 8)
            let dimsRect = CGRect(x: rect.minX, y: dimsY, width: dimsSize.width + 16, height: 22)
            
            let dPath = NSBezierPath(roundedRect: dimsRect, xRadius: 4, yRadius: 4)
            NSColor.black.withAlphaComponent(0.85).setFill()
            dPath.fill()
            dimsStr.draw(at: CGPoint(x: dimsRect.origin.x + 8, y: dimsRect.origin.y + 4))
        }
    }
    
    private func normalizedRect(p1: CGPoint, p2: CGPoint) -> CGRect {
        let x = min(p1.x, p2.x)
        let y = min(p1.y, p2.y)
        let w = abs(p1.x - p2.x)
        let h = abs(p1.y - p2.y)
        return CGRect(x: x, y: y, width: w, height: h)
    }
}
