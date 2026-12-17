import Foundation
import CoreGraphics
import AppKit
import IOKit
import IOKit.pwr_mgt
import IOKit.ps

/// Enables reliable SubVoice + PS Remote Play operation with the MacBook lid completely closed.
///
/// Handles all macOS layers that normally break on lid close:
/// 1. Prevents lid-close sleep via `pmset -a disablesleep 1` + `IOPMAssertion` (works on battery and AC).
/// 2. Spawns a crash-proof PID watchdog so `pmset -a disablesleep 0` is ALWAYS restored even if SubVoice crashes.
/// 3. Monitors `AppleClamshellState` via IOKit (`IOPMrootDomain`).
/// 4. Automatically activates a 1080p `CGVirtualDisplay` when the lid closes without an external monitor
///    so WindowServer, PS Remote Play video decoding, and ScreenCaptureKit continue uninterrupted,
///    and removes it once the built-in display wakes up after opening the lid.
/// 5. Auto-disables safely if unplugged battery drops to <= 10%.
public final class ClamshellManager: @unchecked Sendable {
    public static let shared = ClamshellManager()

    public static let sudoersPath = "/etc/sudoers.d/subvoice-clamshell"

    public enum State: Equatable, Sendable {
        case disabled
        case needsAdminPermission
        case armedLidOpen
        case activeLidClosed(virtualDisplayID: CGDirectDisplayID?)
        case disabledLowBattery
        case failed(String)
    }

    public var onStateChange: (@Sendable (State) -> Void)?
    public var onLidTransition: (@Sendable (_ isClosed: Bool, _ virtualDisplayID: CGDirectDisplayID?) -> Void)?

    private let queue = DispatchQueue(label: "com.subvoice.clamshellManager")
    private let virtualDisplay = VirtualDisplayManager()

    private var isEnabled = false
    private var isCaptureActive = false
    private var sleepDisabledByUs = false
    private var lastKnownLidClosed = false

    private var systemSleepAssertionID: IOPMAssertionID = 0
    private var displaySleepAssertionID: IOPMAssertionID = 0

    private var notifyPort: IONotificationPortRef?
    private var rootDomainService: io_service_t = 0
    private var interestNotification: io_object_t = 0

    private var lidPollTimer: DispatchSourceTimer?
    private var batteryCheckTimer: DispatchSourceTimer?
    private var lidOpenTeardownWorkItem: DispatchWorkItem?
    private var watchdogProcess: Process?

    public private(set) var state: State = .disabled {
        didSet {
            if oldValue != state {
                let current = state
                onStateChange?(current)
            }
        }
    }

    private init() {}

    deinit {
        deactivateSync()
    }

    // MARK: - Public Control

    /// Enables or disables Closed-Lid Mode.
    /// - Parameters:
    ///   - enabled: Whether Closed-Lid Mode should be active.
    ///   - allowInteractiveAuth: If `true` and passwordless `pmset` is not yet configured,
    ///     prompts the user once via macOS admin dialog to install `/etc/sudoers.d/subvoice-clamshell`.
    public func setEnabled(_ enabled: Bool, allowInteractiveAuth: Bool) {
        queue.async { [weak self] in
            guard let self else { return }
            if enabled {
                self.activateInternal(allowInteractiveAuth: allowInteractiveAuth)
            } else {
                self.deactivateInternal()
            }
        }
    }

    /// Notifies ClamshellManager whether subtitle capture is currently running.
    /// When Closed-Lid Mode AND capture are both active, we pre-arm a mirrored virtual display
    /// BEFORE the lid closes so macOS never triggers "Display is turned off" / immediate Lock Screen.
    public func setCaptureActive(_ active: Bool) {
        queue.async { [weak self] in
            guard let self else { return }
            self.isCaptureActive = active
            guard self.isEnabled else { return }
            if active {
                self.ensurePreArmedVirtualDisplay()
            } else if !self.readLidClosed() {
                self.virtualDisplay.deactivate()
            }
        }
    }

    /// Synchronously restores `pmset -a disablesleep 0`, stops watchdog, and removes the virtual display.
    /// Safe to call from `applicationWillTerminate`.
    public func deactivateSync() {
        queue.sync {
            self.deactivateInternal()
        }
    }

    /// Reads current hardware lid state directly from `IOPMrootDomain`.
    public func readLidClosed() -> Bool {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard service != 0 else { return false }
        defer { IOObjectRelease(service) }
        guard let prop = IORegistryEntryCreateCFProperty(service, "AppleClamshellState" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() else {
            return false
        }
        return (prop as? Bool) ?? false
    }

    // MARK: - Activation / Deactivation

    private func activateInternal(allowInteractiveAuth: Bool) {
        if isEnabled && sleepDisabledByUs {
            refreshLidState(forceNotify: false)
            return
        }

        // 1. Try passwordless `pmset -a disablesleep 1`
        if runPasswordlessPmset(disableSleep: true) {
            sleepDisabledByUs = true
        } else if allowInteractiveAuth {
            // One-time admin prompt to install strictly-scoped sudoers rule + enable disablesleep
            if installSudoersAndEnableSleepDisable() {
                sleepDisabledByUs = true
            } else {
                isEnabled = false
                state = .needsAdminPermission
                return
            }
        } else {
            isEnabled = false
            state = .needsAdminPermission
            return
        }

        isEnabled = true
        acquirePowerAssertions()
        startCrashWatchdog()
        startLidMonitoring()
        startBatterySafetyTimer()

        lastKnownLidClosed = readLidClosed()
        if lastKnownLidClosed {
            handleLidClosed()
        } else {
            state = .armedLidOpen
            if isCaptureActive {
                ensurePreArmedVirtualDisplay()
            }
        }
        print("💻 [ClamshellManager] Closed-lid mode ARMED (lidClosed=\(lastKnownLidClosed), captureActive=\(isCaptureActive))")
    }

    private func ensurePreArmedVirtualDisplay() {
        guard isEnabled, !virtualDisplay.hasExternalPhysicalDisplay() else { return }
        let wasActive = virtualDisplay.isActive
        guard let _ = virtualDisplay.activate(width: 1920, height: 1080, refreshRate: 60.0) else { return }
        if !readLidClosed() {
            // Keep virtual display as an independent (non-mirrored) display in the bottom-right corner
            // so closing the lid never turns off the virtual display alongside the built-in screen.
            virtualDisplay.configureExtendedCornerLayout()
            if !wasActive {
                queue.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                    guard let self, self.isEnabled, !self.readLidClosed(), self.virtualDisplay.isActive else { return }
                    self.virtualDisplay.configureExtendedCornerLayout()
                }
            }
        }
    }

    private func deactivateInternal() {
        let wasActive = isEnabled || sleepDisabledByUs || virtualDisplay.isActive
        isEnabled = false

        lidOpenTeardownWorkItem?.cancel()
        lidOpenTeardownWorkItem = nil

        stopLidMonitoring()
        stopBatterySafetyTimer()
        virtualDisplay.deactivate()
        releasePowerAssertions()
        stopCrashWatchdog()

        if sleepDisabledByUs {
            let restored = runPasswordlessPmset(disableSleep: false)
            if !restored {
                print("⚠️ [ClamshellManager] Could not restore disablesleep 0 passwordlessly")
            }
            sleepDisabledByUs = false
        }

        if state != .disabledLowBattery {
            state = .disabled
        }
        if wasActive {
            print("💻 [ClamshellManager] Closed-lid mode DEACTIVATED (normal sleep restored)")
        }
    }

    // MARK: - Lid Monitoring (IOKit + Fallback Poll)

    private func startLidMonitoring() {
        stopLidMonitoring()

        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        if service != 0 {
            rootDomainService = service
            if let port = IONotificationPortCreate(kIOMainPortDefault) {
                notifyPort = port
                IONotificationPortSetDispatchQueue(port, queue)
                let refcon = Unmanaged.passUnretained(self).toOpaque()
                let callback: IOServiceInterestCallback = { refcon, _, _, _ in
                    guard let refcon else { return }
                    let manager = Unmanaged<ClamshellManager>.fromOpaque(refcon).takeUnretainedValue()
                    manager.refreshLidState(forceNotify: false)
                }
                let kr = IOServiceAddInterestNotification(
                    port,
                    service,
                    kIOGeneralInterest,
                    callback,
                    refcon,
                    &interestNotification
                )
                if kr != KERN_SUCCESS {
                    print("⚠️ [ClamshellManager] IOServiceAddInterestNotification failed (\(kr)), relying on timer")
                }
            }
        }

        // Lightweight fallback poll every 1.5s to guarantee lid state transitions are never missed
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 1.5, repeating: 1.5)
        timer.setEventHandler { [weak self] in
            self?.refreshLidState(forceNotify: false)
        }
        timer.resume()
        lidPollTimer = timer
    }

    private func stopLidMonitoring() {
        lidPollTimer?.cancel()
        lidPollTimer = nil

        if interestNotification != 0 {
            IOObjectRelease(interestNotification)
            interestNotification = 0
        }
        if let port = notifyPort {
            IONotificationPortDestroy(port)
            notifyPort = nil
        }
        if rootDomainService != 0 {
            IOObjectRelease(rootDomainService)
            rootDomainService = 0
        }
    }

    private func refreshLidState(forceNotify: Bool) {
        guard isEnabled else { return }
        let closed = readLidClosed()
        if closed == lastKnownLidClosed && !forceNotify { return }
        lastKnownLidClosed = closed

        if closed {
            handleLidClosed()
        } else {
            handleLidOpened()
        }
    }

    private func handleLidClosed() {
        lidOpenTeardownWorkItem?.cancel()
        lidOpenTeardownWorkItem = nil

        var vDisplayID: CGDirectDisplayID? = virtualDisplay.displayID
        if !virtualDisplay.hasExternalPhysicalDisplay() {
            vDisplayID = virtualDisplay.activate(width: 1920, height: 1080, refreshRate: 60.0)
        } else {
            print("🖥️ [ClamshellManager] External physical display detected — skipping virtual display")
        }

        // Declare user activity so WindowServer keeps the virtual display awake across the lid transition
        var activityAssertion: IOPMAssertionID = 0
        IOPMAssertionDeclareUserActivity(
            "SubVoice Closed-Lid Virtual Display Keepalive" as CFString,
            kIOPMUserActiveLocal,
            &activityAssertion
        )

        // Ensure PS Remote Play stays unhidden when transitioning onto the virtual display
        DispatchQueue.main.async {
            if let remoteApp = NSRunningApplication.runningApplications(withBundleIdentifier: "com.playstation.RemotePlay").first,
               remoteApp.isHidden {
                remoteApp.unhide()
            }
        }

        state = .activeLidClosed(virtualDisplayID: vDisplayID)
        print("💻 [ClamshellManager] Lid CLOSED -> active (virtualDisplayID=\(vDisplayID.map(String.init) ?? "none"))")
        onLidTransition?(true, vDisplayID)
    }

    private func handleLidOpened() {
        lidOpenTeardownWorkItem?.cancel()
        state = .armedLidOpen
        print("💻 [ClamshellManager] Lid OPENED -> waiting for built-in display before removing virtual display")

        // Wait until the built-in display is back online (up to ~3s) so windows return smoothly
        scheduleVirtualDisplayTeardown(attempt: 0)
    }

    private func scheduleVirtualDisplayTeardown(attempt: Int) {
        let item = DispatchWorkItem { [weak self] in
            guard let self, self.isEnabled, !self.lastKnownLidClosed else { return }
            if self.virtualDisplay.isBuiltinDisplayOnline() || attempt >= 8 {
                if self.isCaptureActive && !self.virtualDisplay.hasExternalPhysicalDisplay() {
                    // Keep virtual display pre-armed in extended corner layout while capture is still active
                    if self.virtualDisplay.isActive {
                        self.virtualDisplay.configureExtendedCornerLayout()
                    }
                } else if self.virtualDisplay.isActive {
                    self.virtualDisplay.deactivate()
                }
                self.onLidTransition?(false, nil)
            } else {
                self.scheduleVirtualDisplayTeardown(attempt: attempt + 1)
            }
        }
        lidOpenTeardownWorkItem = item
        queue.asyncAfter(deadline: .now() + (attempt == 0 ? 0.8 : 0.35), execute: item)
    }

    // MARK: - Power Assertions & Low-Battery Safety

    private func acquirePowerAssertions() {
        if systemSleepAssertionID == 0 {
            IOPMAssertionCreateWithName(
                kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
                IOPMAssertionLevel(kIOPMAssertionLevelOn),
                "SubVoice Closed-Lid PS Remote Play Session" as CFString,
                &systemSleepAssertionID
            )
        }
        if displaySleepAssertionID == 0 {
            IOPMAssertionCreateWithName(
                kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
                IOPMAssertionLevel(kIOPMAssertionLevelOn),
                "SubVoice Closed-Lid Display Keepalive" as CFString,
                &displaySleepAssertionID
            )
        }
    }

    private func releasePowerAssertions() {
        if systemSleepAssertionID != 0 {
            IOPMAssertionRelease(systemSleepAssertionID)
            systemSleepAssertionID = 0
        }
        if displaySleepAssertionID != 0 {
            IOPMAssertionRelease(displaySleepAssertionID)
            displaySleepAssertionID = 0
        }
    }

    private func startBatterySafetyTimer() {
        stopBatterySafetyTimer()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 30.0, repeating: 30.0)
        timer.setEventHandler { [weak self] in
            self?.checkBatterySafety()
        }
        timer.resume()
        batteryCheckTimer = timer
    }

    private func stopBatterySafetyTimer() {
        batteryCheckTimer?.cancel()
        batteryCheckTimer = nil
    }

    private func checkBatterySafety() {
        guard isEnabled else { return }
        guard let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(snapshot)?.takeRetainedValue() as? [CFTypeRef] else {
            return
        }
        for ps in list {
            guard let desc = IOPSGetPowerSourceDescription(snapshot, ps)?.takeUnretainedValue() as? [String: Any] else {
                continue
            }
            let powerSource = desc[kIOPSPowerSourceStateKey as String] as? String
            let capacity = desc[kIOPSCurrentCapacityKey as String] as? Int ?? 100
            let isCharging = (desc[kIOPSIsChargingKey as String] as? Bool) ?? false

            if powerSource == (kIOPSBatteryPowerValue as String), !isCharging, capacity <= 10 {
                print("🪫 [ClamshellManager] Battery critically low (\(capacity)%) — restoring normal sleep for safety!")
                state = .disabledLowBattery
                deactivateInternal()
                return
            }
        }
    }

    // MARK: - pmset & Crash-Proof Watchdog

    private func runPasswordlessPmset(disableSleep: Bool) -> Bool {
        let value = disableSleep ? "1" : "0"
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/sudo")
        proc.arguments = ["-n", "/usr/bin/pmset", "-a", "disablesleep", value]
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            proc.waitUntilExit()
            return proc.terminationStatus == 0
        } catch {
            return false
        }
    }

    private func installSudoersAndEnableSleepDisable() -> Bool {
        // Strictly scoped sudoers entry allowing ONLY `pmset -a disablesleep 0/1`
        let rule = "%staff ALL=(root) NOPASSWD: /usr/bin/pmset -a disablesleep 1, /usr/bin/pmset -a disablesleep 0"
        let cmd = "TMP_FILE=/tmp/subvoice-clamshell.sudoers.$$ && echo '\(rule)' > \"$TMP_FILE\" && chmod 0440 \"$TMP_FILE\" && /usr/sbin/visudo -cf \"$TMP_FILE\" && mkdir -p /etc/sudoers.d && chown root:wheel \"$TMP_FILE\" && mv \"$TMP_FILE\" /etc/sudoers.d/subvoice-clamshell && /usr/bin/pmset -a disablesleep 1"
        let escaped = cmd
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")

        let appleScript = "do shell script \"\(escaped)\" with administrator privileges with prompt \"SubVoice нужен разовый доступ администратора, чтобы MacBook не засыпал при закрытой крышке во время игры в PS Remote Play.\""

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        proc.arguments = ["-e", appleScript]
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            proc.waitUntilExit()
            return proc.terminationStatus == 0
        } catch {
            return false
        }
    }

    /// Spawns a lightweight detached watchdog that automatically restores `pmset -a disablesleep 0`
    /// if SubVoice crashes or is force-killed (`kill -9`).
    private func startCrashWatchdog() {
        stopCrashWatchdog()
        let pid = getpid()
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/sh")
        proc.arguments = [
            "-c",
            "while kill -0 \(pid) 2>/dev/null; do sleep 2; done; /usr/bin/sudo -n /usr/bin/pmset -a disablesleep 0 >/dev/null 2>&1"
        ]
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            watchdogProcess = proc
        } catch {
            print("⚠️ [ClamshellManager] Could not launch crash watchdog: \(error.localizedDescription)")
        }
    }

    private func stopCrashWatchdog() {
        if let proc = watchdogProcess, proc.isRunning {
            proc.terminate()
        }
        watchdogProcess = nil
    }
}
