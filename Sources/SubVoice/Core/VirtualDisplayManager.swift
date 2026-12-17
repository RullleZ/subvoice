import Foundation
import CoreGraphics
import ObjectiveC

/// Manages a lightweight virtual 1080p display using macOS CoreGraphics' `CGVirtualDisplay`
/// runtime classes so that WindowServer, PS Remote Play, and ScreenCaptureKit keep rendering
/// at full speed even when the MacBook lid is completely closed with no external monitor.
public final class VirtualDisplayManager: @unchecked Sendable {
    private let lock = NSLock()
    private let displayQueue = DispatchQueue(label: "com.subvoice.virtualDisplay")

    /// Strongly retains the live `CGVirtualDisplay` instance; setting to `nil` destroys it.
    private var virtualDisplay: AnyObject?
    public private(set) var displayID: CGDirectDisplayID?

    public var isActive: Bool {
        lock.lock()
        defer { lock.unlock() }
        return virtualDisplay != nil && displayID != nil
    }

    public init() {}

    deinit {
        deactivate()
    }

    /// Returns true if an external physical (non-builtin, non-SubVoice-virtual) display is online.
    public func hasExternalPhysicalDisplay() -> Bool {
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(0, nil, &count) == .success, count > 0 else {
            return false
        }
        var displays = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetOnlineDisplayList(count, &displays, &count) == .success else {
            return false
        }
        let ownID = displayID
        for id in displays.prefix(Int(count)) {
            if id == ownID { continue }
            if CGDisplayIsBuiltin(id) == 0 {
                return true
            }
        }
        return false
    }

    /// Returns the CGDirectDisplayID of the built-in MacBook display if online.
    public func builtinDisplayID() -> CGDirectDisplayID? {
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(0, nil, &count) == .success, count > 0 else {
            return nil
        }
        var displays = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetOnlineDisplayList(count, &displays, &count) == .success else {
            return nil
        }
        for id in displays.prefix(Int(count)) {
            if CGDisplayIsBuiltin(id) != 0 {
                return id
            }
        }
        return nil
    }

    /// Returns true if the built-in MacBook display is currently online.
    public func isBuiltinDisplayOnline() -> Bool {
        return builtinDisplayID() != nil
    }

    /// Places the virtual display as an independent (non-mirrored) display touching only the
    /// bottom-right corner of the built-in display so the cursor cannot accidentally wander onto it
    /// while the lid is open, yet macOS treats it as an independent active monitor when the lid closes
    /// (preventing "Display is turned off" and immediate Lock Screen).
    public func configureExtendedCornerLayout() {
        lock.lock()
        let vID = displayID
        lock.unlock()
        guard let virtualID = vID, let builtinID = builtinDisplayID() else { return }

        let builtinBounds = CGDisplayBounds(builtinID)
        let cornerX = Int32(builtinBounds.maxX)
        let cornerY = Int32(builtinBounds.maxY)

        var config: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&config) == .success, let cfg = config else { return }
        CGConfigureDisplayMirrorOfDisplay(cfg, virtualID, kCGNullDirectDisplay)
        CGConfigureDisplayOrigin(cfg, builtinID, 0, 0)
        CGConfigureDisplayOrigin(cfg, virtualID, cornerX, cornerY)
        let err = CGCompleteDisplayConfiguration(cfg, .forSession)
        if err == .success {
            print("🖥️ [VirtualDisplayManager] Extended corner layout: virtual \(virtualID) at (\(cornerX), \(cornerY)), built-in \(builtinID) at (0, 0)")
        } else {
            CGCancelDisplayConfiguration(cfg)
            print("⚠️ [VirtualDisplayManager] Extended corner layout failed (CGError \(err.rawValue))")
        }
    }

    /// Creates a 1920x1080 @ 60Hz virtual display if not already active.
    @discardableResult
    public func activate(width: UInt32 = 1920, height: UInt32 = 1080, refreshRate: Double = 60.0) -> CGDirectDisplayID? {
        lock.lock()
        defer { lock.unlock() }

        if let existingID = displayID, virtualDisplay != nil {
            return existingID
        }

        guard let descClass: AnyClass = NSClassFromString("CGVirtualDisplayDescriptor"),
              let modeClass: AnyClass = NSClassFromString("CGVirtualDisplayMode"),
              let settingsClass: AnyClass = NSClassFromString("CGVirtualDisplaySettings"),
              let displayClass: AnyClass = NSClassFromString("CGVirtualDisplay") else {
            print("⚠️ [VirtualDisplayManager] CGVirtualDisplay classes unavailable on this macOS")
            return nil
        }

        // 1. Allocate & initialize CGVirtualDisplayDescriptor
        guard let descriptor = allocAndInit(descClass) else {
            print("❌ [VirtualDisplayManager] Failed to init CGVirtualDisplayDescriptor")
            return nil
        }

        callSetterObject(descriptor, selector: "setName:", value: "SubVoice Virtual Display" as NSString)
        callSetterUInt32(descriptor, selector: "setVendorID:", value: 0x1234)
        callSetterUInt32(descriptor, selector: "setProductID:", value: 0x5678)
        callSetterUInt32(descriptor, selector: "setSerialNum:", value: 1)
        callSetterUInt32(descriptor, selector: "setMaxPixelsWide:", value: width)
        callSetterUInt32(descriptor, selector: "setMaxPixelsHigh:", value: height)
        callSetterCGSize(descriptor, selector: "setSizeInMillimeters:", value: CGSize(width: 527.0, height: 296.0))
        // Standard sRGB / Rec.709 primaries
        callSetterCGPoint(descriptor, selector: "setRedPrimary:", value: CGPoint(x: 0.64, y: 0.33))
        callSetterCGPoint(descriptor, selector: "setGreenPrimary:", value: CGPoint(x: 0.30, y: 0.60))
        callSetterCGPoint(descriptor, selector: "setBluePrimary:", value: CGPoint(x: 0.15, y: 0.06))
        callSetterCGPoint(descriptor, selector: "setWhitePoint:", value: CGPoint(x: 0.3127, y: 0.3290))
        callSetterObject(descriptor, selector: "setQueue:", value: displayQueue)

        // 2. Create CGVirtualDisplayMode(width, height, refreshRate)
        guard let mode = allocAndInitMode(modeClass, width: width, height: height, refreshRate: refreshRate) else {
            print("❌ [VirtualDisplayManager] Failed to init CGVirtualDisplayMode")
            return nil
        }

        // 3. Create CGVirtualDisplaySettings
        guard let settings = allocAndInit(settingsClass) else {
            print("❌ [VirtualDisplayManager] Failed to init CGVirtualDisplaySettings")
            return nil
        }
        callSetterUInt32(settings, selector: "setHiDPI:", value: 0)
        callSetterObject(settings, selector: "setModes:", value: [mode] as NSArray)

        // 4. Create CGVirtualDisplay(descriptor:)
        guard let display = allocAndInitWithObject(displayClass, selector: "initWithDescriptor:", argument: descriptor) else {
            print("❌ [VirtualDisplayManager] Failed to create CGVirtualDisplay")
            return nil
        }

        // 5. Apply settings
        let applied = callBoolMethodWithObject(display, selector: "applySettings:", argument: settings)
        let newID = callGetterUInt32(display, selector: "displayID")

        if !applied || newID == 0 {
            print("❌ [VirtualDisplayManager] applySettings failed (applied=\(applied), displayID=\(newID))")
            return nil
        }

        self.virtualDisplay = display
        self.displayID = newID
        print("🖥️ [VirtualDisplayManager] Activated virtual display \(width)x\(height)@\(Int(refreshRate))Hz (ID: \(newID))")
        return newID
    }

    /// Destroys the virtual display so macOS moves windows back to the built-in display.
    public func deactivate() {
        lock.lock()
        let oldID = displayID
        virtualDisplay = nil
        displayID = nil
        lock.unlock()

        if let oldID {
            print("🖥️ [VirtualDisplayManager] Deactivated virtual display (ID: \(oldID))")
        }
    }

    // MARK: - Objective-C Runtime Helpers (ARC-safe & arm64/x86_64 ABI-safe)

    private typealias AllocFn = @convention(c) (AnyClass, Selector) -> Unmanaged<AnyObject>
    private typealias InitFn = @convention(c) (UnsafeMutableRawPointer, Selector) -> Unmanaged<AnyObject>?
    private typealias InitObjFn = @convention(c) (UnsafeMutableRawPointer, Selector, AnyObject) -> Unmanaged<AnyObject>?
    private typealias InitModeFn = @convention(c) (UnsafeMutableRawPointer, Selector, UInt32, UInt32, Double) -> Unmanaged<AnyObject>?
    private typealias SetObjFn = @convention(c) (AnyObject, Selector, AnyObject) -> Void
    private typealias SetUInt32Fn = @convention(c) (AnyObject, Selector, UInt32) -> Void
    private typealias SetSizeFn = @convention(c) (AnyObject, Selector, CGSize) -> Void
    private typealias SetPointFn = @convention(c) (AnyObject, Selector, CGPoint) -> Void
    private typealias BoolObjFn = @convention(c) (AnyObject, Selector, AnyObject) -> Bool
    private typealias GetUInt32Fn = @convention(c) (AnyObject, Selector) -> UInt32

    private func allocObject(_ cls: AnyClass) -> UnsafeMutableRawPointer? {
        let sel = Selector(("alloc"))
        guard let meta: AnyClass = object_getClass(cls),
              let method = class_getClassMethod(cls, sel) ?? class_getInstanceMethod(meta, sel) else {
            return nil
        }
        let fn = unsafeBitCast(method_getImplementation(method), to: AllocFn.self)
        return fn(cls, sel).toOpaque()
    }

    private func allocAndInit(_ cls: AnyClass) -> AnyObject? {
        guard let raw = allocObject(cls) else { return nil }
        let sel = Selector(("init"))
        guard let method = class_getInstanceMethod(cls, sel) else { return nil }
        let fn = unsafeBitCast(method_getImplementation(method), to: InitFn.self)
        return fn(raw, sel)?.takeRetainedValue()
    }

    private func allocAndInitWithObject(_ cls: AnyClass, selector: String, argument: AnyObject) -> AnyObject? {
        guard let raw = allocObject(cls) else { return nil }
        let sel = Selector((selector))
        guard let method = class_getInstanceMethod(cls, sel) else { return nil }
        let fn = unsafeBitCast(method_getImplementation(method), to: InitObjFn.self)
        return fn(raw, sel, argument)?.takeRetainedValue()
    }

    private func allocAndInitMode(_ cls: AnyClass, width: UInt32, height: UInt32, refreshRate: Double) -> AnyObject? {
        guard let raw = allocObject(cls) else { return nil }
        let sel = Selector(("initWithWidth:height:refreshRate:"))
        guard let method = class_getInstanceMethod(cls, sel) else { return nil }
        let fn = unsafeBitCast(method_getImplementation(method), to: InitModeFn.self)
        return fn(raw, sel, width, height, refreshRate)?.takeRetainedValue()
    }

    private func callSetterObject(_ obj: AnyObject, selector: String, value: AnyObject) {
        let sel = Selector((selector))
        guard let method = class_getInstanceMethod(type(of: obj), sel) else { return }
        let fn = unsafeBitCast(method_getImplementation(method), to: SetObjFn.self)
        fn(obj, sel, value)
    }

    private func callSetterUInt32(_ obj: AnyObject, selector: String, value: UInt32) {
        let sel = Selector((selector))
        guard let method = class_getInstanceMethod(type(of: obj), sel) else { return }
        let fn = unsafeBitCast(method_getImplementation(method), to: SetUInt32Fn.self)
        fn(obj, sel, value)
    }

    private func callSetterCGSize(_ obj: AnyObject, selector: String, value: CGSize) {
        let sel = Selector((selector))
        guard let method = class_getInstanceMethod(type(of: obj), sel) else { return }
        let fn = unsafeBitCast(method_getImplementation(method), to: SetSizeFn.self)
        fn(obj, sel, value)
    }

    private func callSetterCGPoint(_ obj: AnyObject, selector: String, value: CGPoint) {
        let sel = Selector((selector))
        guard let method = class_getInstanceMethod(type(of: obj), sel) else { return }
        let fn = unsafeBitCast(method_getImplementation(method), to: SetPointFn.self)
        fn(obj, sel, value)
    }

    private func callBoolMethodWithObject(_ obj: AnyObject, selector: String, argument: AnyObject) -> Bool {
        let sel = Selector((selector))
        guard let method = class_getInstanceMethod(type(of: obj), sel) else { return false }
        let fn = unsafeBitCast(method_getImplementation(method), to: BoolObjFn.self)
        return fn(obj, sel, argument)
    }

    private func callGetterUInt32(_ obj: AnyObject, selector: String) -> UInt32 {
        let sel = Selector((selector))
        guard let method = class_getInstanceMethod(type(of: obj), sel) else { return 0 }
        let fn = unsafeBitCast(method_getImplementation(method), to: GetUInt32Fn.self)
        return fn(obj, sel)
    }
}
