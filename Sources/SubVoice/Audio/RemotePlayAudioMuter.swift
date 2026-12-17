import Foundation
import CoreAudio
import AppKit

/// Mutes PS Remote Play (`com.playstation.RemotePlay`) at the macOS CoreAudio HAL level
/// using `AudioHardwareCreateProcessTap` with `.mutedWhenTapped`.
///
/// Why this is needed:
/// PS Remote Play (v9.5.0) registers a CoreAudio property listener on `kAudioHardwarePropertyDevices`
/// and `kAudioHardwarePropertyDefaultOutputDevice`. Whenever any audio device connects, disconnects,
/// or changes sample rate (e.g. Continuity Mic, Bluetooth, DualSense audio), Remote Play destroys and
/// recreates its `RPRenderAudioQueue` with default volume `1.0`, ignoring its own UI mute state.
/// Tapping the process with `.mutedWhenTapped` keeps Remote Play silenced at the HAL mixer level
/// even across `AudioQueue` recreations.
public final class RemotePlayAudioMuter: @unchecked Sendable {
    public static let targetBundleID = "com.playstation.RemotePlay"

    public enum Status: Equatable, Sendable {
        case disabled
        case unsupportedOS
        case waitingForApp
        case waitingForAudio
        case muted
        case failed(OSStatus)
    }

    public var onStatusChange: (@Sendable (Status) -> Void)?

    private let queue = DispatchQueue(label: "com.subvoice.remotePlayMuter")
    private var isEnabled = false
    private var isMuted = true
    private var volume: Float = 1.0
    private let gainPtr: UnsafeMutablePointer<Float> = {
        let p = UnsafeMutablePointer<Float>.allocate(capacity: 1)
        p.initialize(to: 0.0)
        return p
    }()
    private var activeUsesOutput = false
    private var activePID: pid_t = 0
    private var activeProcessObjectID: AudioObjectID = AudioObjectID(kAudioObjectUnknown)
    private var tapID: AudioObjectID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateDeviceID: AudioObjectID = AudioObjectID(kAudioObjectUnknown)
    private var ioProcID: AudioDeviceIOProcID?

    private var workspaceObservers: [NSObjectProtocol] = []
    private var processListListenerInstalled = false
    private var retryWorkItem: DispatchWorkItem?

    public private(set) var status: Status = .disabled {
        didSet {
            if oldValue != status {
                let current = status
                onStatusChange?(current)
            }
        }
    }

    public init() {}

    deinit {
        stop()
        gainPtr.deinitialize(count: 1)
        gainPtr.deallocate()
    }

    public func setMuted(_ muted: Bool, volume: Float) {
        queue.async { [weak self] in
            guard let self else { return }
            self.isMuted = muted
            self.volume = max(0.0, min(1.0, volume))
            let effectiveGain: Float = muted ? 0.0 : self.volume
            self.gainPtr.pointee = effectiveGain
            
            let shouldBeActive = muted || effectiveGain < 0.99
            let needsOutput = !muted && effectiveGain > 0.005 && effectiveGain < 0.99
            
            if shouldBeActive {
                let modeChanged = (self.isEnabled && needsOutput != self.activeUsesOutput)
                self.isEnabled = true
                if modeChanged {
                    self.teardownTap()
                }
                self.startObserving()
                self.syncTapState()
            } else {
                self.isEnabled = false
                self.teardownAll()
                self.status = .disabled
            }
        }
    }

    public func setEnabled(_ enabled: Bool) {
        setMuted(enabled, volume: enabled ? 0.0 : 1.0)
    }

    public func stop() {
        queue.sync {
            self.isEnabled = false
            self.teardownAll()
            self.status = .disabled
        }
    }

    // MARK: - Observers

    private func startObserving() {
        let nc = NSWorkspace.shared.notificationCenter
        if workspaceObservers.isEmpty {
            let launchObs = nc.addObserver(
                forName: NSWorkspace.didLaunchApplicationNotification,
                object: nil,
                queue: nil
            ) { [weak self] note in
                guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                      app.bundleIdentifier == Self.targetBundleID else { return }
                self?.queue.async {
                    self?.syncTapState()
                }
            }
            let termObs = nc.addObserver(
                forName: NSWorkspace.didTerminateApplicationNotification,
                object: nil,
                queue: nil
            ) { [weak self] note in
                guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                      app.bundleIdentifier == Self.targetBundleID else { return }
                self?.queue.async {
                    self?.teardownTap()
                    self?.status = .waitingForApp
                }
            }
            workspaceObservers = [launchObs, termObs]
        }

        if #available(macOS 14.2, *), !processListListenerInstalled {
            var addr = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyProcessObjectList,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            let status = AudioObjectAddPropertyListenerBlock(
                AudioObjectID(kAudioObjectSystemObject),
                &addr,
                queue
            ) { [weak self] _, _ in
                self?.syncTapState()
            }
            if status == noErr {
                processListListenerInstalled = true
            }
        }
    }

    private func stopObserving() {
        let nc = NSWorkspace.shared.notificationCenter
        for obs in workspaceObservers {
            nc.removeObserver(obs)
        }
        workspaceObservers.removeAll()

        if #available(macOS 14.2, *), processListListenerInstalled {
            // Listener block removal is not required if we check `isEnabled`,
            // and AudioObjectRemovePropertyListenerBlock requires the exact block reference.
            processListListenerInstalled = false
        }
    }

    // MARK: - Tap Lifecycle

    private func syncTapState() {
        guard isEnabled else { return }

        guard #available(macOS 14.2, *) else {
            status = .unsupportedOS
            return
        }

        retryWorkItem?.cancel()
        retryWorkItem = nil

        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: Self.targetBundleID).first else {
            teardownTap()
            status = .waitingForApp
            return
        }

        let pid = app.processIdentifier
        guard let processObjID = translatePIDToProcessObject(pid),
              processObjID != AudioObjectID(kAudioObjectUnknown) else {
            teardownTap()
            status = .waitingForAudio
            scheduleRetry()
            return
        }

        let effectiveGain = isMuted ? 0.0 : volume
        let needsOutput = !isMuted && effectiveGain > 0.005 && effectiveGain < 0.99
        
        // Already tapping this exact process object in the same mode
        if pid == activePID,
           processObjID == activeProcessObjectID,
           needsOutput == activeUsesOutput,
           tapID != AudioObjectID(kAudioObjectUnknown),
           aggregateDeviceID != AudioObjectID(kAudioObjectUnknown) {
            status = .muted
            return
        }

        teardownTap()

        let result = createMutedTap(for: processObjID, pid: pid, passthroughWithGain: needsOutput)
        if result == noErr {
            activeUsesOutput = needsOutput
            status = .muted
            print("🔇 [RemotePlayAudioMuter] Active for PS Remote Play (PID \(pid), gain=\(effectiveGain))")
        } else {
            teardownTap()
            status = .failed(result)
            print("⚠️ [RemotePlayAudioMuter] Failed to create process tap (OSStatus \(result))")
        }
    }

    private func scheduleRetry() {
        let item = DispatchWorkItem { [weak self] in
            self?.syncTapState()
        }
        retryWorkItem = item
        queue.asyncAfter(deadline: .now() + 1.5, execute: item)
    }

    @available(macOS 14.2, *)
    private func translatePIDToProcessObject(_ pid: pid_t) -> AudioObjectID? {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var pidValue = pid
        var processObject = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let err = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &addr,
            UInt32(MemoryLayout<pid_t>.size),
            &pidValue,
            &size,
            &processObject
        )
        guard err == noErr else { return nil }
        return processObject
    }

    @available(macOS 14.2, *)
    private func defaultOutputDeviceUID() -> String? {
        var devAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var devID = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &devAddr, 0, nil, &size, &devID) == noErr,
              devID != AudioObjectID(kAudioObjectUnknown) else {
            return nil
        }
        var uidAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceUID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var uidCF: CFString = "" as CFString
        var uidSize = UInt32(MemoryLayout<CFString>.size)
        let err = withUnsafeMutablePointer(to: &uidCF) { ptr in
            AudioObjectGetPropertyData(devID, &uidAddr, 0, nil, &uidSize, ptr)
        }
        return err == noErr ? (uidCF as String) : nil
    }

    @available(macOS 14.2, *)
    private func createMutedTap(for processObjectID: AudioObjectID, pid: pid_t, passthroughWithGain: Bool) -> OSStatus {
        let tapDesc = CATapDescription(stereoMixdownOfProcesses: [processObjectID])
        tapDesc.muteBehavior = .mutedWhenTapped
        tapDesc.isPrivate = true
        tapDesc.name = "SubVoice RemotePlay Mute"

        var newTapID = AudioObjectID(kAudioObjectUnknown)
        var err = AudioHardwareCreateProcessTap(tapDesc, &newTapID)
        guard err == noErr, newTapID != AudioObjectID(kAudioObjectUnknown) else {
            return err == noErr ? OSStatus(-1) : err
        }
        self.tapID = newTapID

        // Read tap UID
        var uidAddr = AudioObjectPropertyAddress(
            mSelector: kAudioTapPropertyUID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var uidCF: CFString = "" as CFString
        var uidSize = UInt32(MemoryLayout<CFString>.size)
        err = withUnsafeMutablePointer(to: &uidCF) { ptr in
            AudioObjectGetPropertyData(newTapID, &uidAddr, 0, nil, &uidSize, ptr)
        }
        guard err == noErr else { return err }
        let tapUID = uidCF as String

        // Create private aggregate device (tap-only for mute, or tap + default output for volume scaling)
        let aggUID = "com.antigravity.subvoice.remoteplay.mute.\(UUID().uuidString)"
        var aggDesc: [String: Any] = [
            kAudioAggregateDeviceNameKey: "SubVoice RemotePlay Audio",
            kAudioAggregateDeviceUIDKey: aggUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceTapListKey: [
                [kAudioSubTapUIDKey: tapUID]
            ],
            kAudioAggregateDeviceTapAutoStartKey: true
        ]
        
        let useOutput = passthroughWithGain ? defaultOutputDeviceUID() : nil
        if let outUID = useOutput {
            aggDesc[kAudioAggregateDeviceSubDeviceListKey] = [
                [kAudioSubDeviceUIDKey: outUID]
            ]
            aggDesc[kAudioAggregateDeviceMainSubDeviceKey] = outUID
        }

        var newAggID = AudioObjectID(kAudioObjectUnknown)
        err = AudioHardwareCreateAggregateDevice(aggDesc as CFDictionary, &newAggID)
        guard err == noErr, newAggID != AudioObjectID(kAudioObjectUnknown) else {
            return err == noErr ? OSStatus(-1) : err
        }
        self.aggregateDeviceID = newAggID

        // Attach IOProc (silent for full mute, or gain-scaled passthrough for volume control)
        var newIOProc: AudioDeviceIOProcID?
        let ioProc: AudioDeviceIOProc = { _, _, inInputData, _, outOutputData, _, inClientData in
            guard let clientPtr = inClientData else { return noErr }
            let gain = clientPtr.assumingMemoryBound(to: Float.self).pointee
            let inList = inInputData.pointee
            let outList = outOutputData.pointee
            let count = Int(min(inList.mNumberBuffers, outList.mNumberBuffers))
            if gain <= 0.0001 || count == 0 {
                return noErr
            }
            withUnsafePointer(to: inInputData.pointee.mBuffers) { inBufBase in
                withUnsafeMutablePointer(to: &outOutputData.pointee.mBuffers) { outBufBase in
                    let inBufs = UnsafeBufferPointer(start: inBufBase, count: Int(inList.mNumberBuffers))
                    let outBufs = UnsafeMutableBufferPointer(start: outBufBase, count: Int(outList.mNumberBuffers))
                    for i in 0..<count {
                        guard let src = inBufs[i].mData?.assumingMemoryBound(to: Float.self),
                              let dst = outBufs[i].mData?.assumingMemoryBound(to: Float.self) else { continue }
                        let sampleCount = Int(min(inBufs[i].mDataByteSize, outBufs[i].mDataByteSize)) / MemoryLayout<Float>.size
                        for s in 0..<sampleCount {
                            dst[s] = src[s] * gain
                        }
                    }
                }
            }
            return noErr
        }
        err = AudioDeviceCreateIOProcID(newAggID, ioProc, UnsafeMutableRawPointer(self.gainPtr), &newIOProc)
        guard err == noErr, let proc = newIOProc else {
            return err == noErr ? OSStatus(-1) : err
        }
        self.ioProcID = proc

        err = AudioDeviceStart(newAggID, proc)
        guard err == noErr else { return err }

        self.activePID = pid
        self.activeProcessObjectID = processObjectID
        return noErr
    }

    private func teardownAll() {
        retryWorkItem?.cancel()
        retryWorkItem = nil
        stopObserving()
        teardownTap()
    }

    private func teardownTap() {
        if aggregateDeviceID != AudioObjectID(kAudioObjectUnknown) {
            if let proc = ioProcID {
                AudioDeviceStop(aggregateDeviceID, proc)
                AudioDeviceDestroyIOProcID(aggregateDeviceID, proc)
                ioProcID = nil
            }
            AudioHardwareDestroyAggregateDevice(aggregateDeviceID)
            aggregateDeviceID = AudioObjectID(kAudioObjectUnknown)
        }
        if #available(macOS 14.2, *), tapID != AudioObjectID(kAudioObjectUnknown) {
            AudioHardwareDestroyProcessTap(tapID)
            tapID = AudioObjectID(kAudioObjectUnknown)
        }
        activePID = 0
        activeProcessObjectID = AudioObjectID(kAudioObjectUnknown)
    }
}
