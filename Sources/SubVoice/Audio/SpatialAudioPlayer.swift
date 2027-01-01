import Foundation
import AVFoundation

public enum AudioChannel: Hashable, Sendable {
    case female
    case male
    case narrator
}

public final class SpatialAudioPlayer: @unchecked Sendable {
    public static let shared = SpatialAudioPlayer()
    
    private let engine = AVAudioEngine()
    private let mixer = AVAudioMixerNode()
    
    // 3 Persistent Channels
    private struct ChannelNodes {
        let player: AVAudioPlayerNode
        let timePitch: AVAudioUnitTimePitch
    }
    
    private struct ChannelQueueItem {
        let fileURL: URL?
        let wavData: Data?
        let pan: Float
        let speed: Float
        let volume: Float
        let onFinish: (@Sendable () -> Void)?
    }
    
    private var femaleChannel: ChannelNodes!
    private var maleChannel: ChannelNodes!
    private var narratorChannel: ChannelNodes!
    
    private var queues: [AudioChannel: [ChannelQueueItem]] = [
        .female: [],
        .male: [],
        .narrator: []
    ]
    private var isPlayingChannel: [AudioChannel: Bool] = [
        .female: false,
        .male: false,
        .narrator: false
    ]
    
    private let lock = NSLock()
    private let converterLock = NSLock()
    private var isEngineRunning = false
    private var converterCache: [String: AVAudioConverter] = [:]
    
    // Streaming PCM support (24kHz 16-bit mono -> player output format)
    private let pcm24kMonoFormat = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 24000, channels: 1, interleaved: true)!
    private var streamPendingBuffers: [AudioChannel: Int] = [.female: 0, .male: 0, .narrator: 0]
    private var streamEnded: [AudioChannel: Bool] = [.female: false, .male: false, .narrator: false]
    private var streamFinishHandlers: [AudioChannel: (@Sendable () -> Void)?] = [:]
    private var streamGeneration: [AudioChannel: Int] = [.female: 0, .male: 0, .narrator: 0]
    private var freeContinuations: [AudioChannel: [CheckedContinuation<Void, Never>]] = [.female: [], .male: [], .narrator: []]
    
    private var configChangeObserver: NSObjectProtocol?

    private init() {
        setupGraph()
        observeAudioConfigChanges()
    }
    
    private func observeAudioConfigChanges() {
        configChangeObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine,
            queue: nil
        ) { [weak self] _ in
            guard let self = self else { return }
            print("🔄 [SpatialAudioPlayer] Audio configuration changed (e.g. lid close / route change) — restarting engine...")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                self.lock.lock()
                if !self.engine.isRunning {
                    self.engine.prepare()
                    do {
                        try self.engine.start()
                        self.isEngineRunning = true
                        print("✅ [SpatialAudioPlayer] AVAudioEngine restarted after audio route change")
                    } catch {
                        print("⚠️ [SpatialAudioPlayer] Failed to restart AVAudioEngine: \(error.localizedDescription)")
                    }
                }
                self.lock.unlock()
            }
        }
    }
    
    private func setupGraph() {
        engine.attach(mixer)
        engine.connect(mixer, to: engine.mainMixerNode, format: nil)
        
        femaleChannel = createChannel(defaultPan: -0.65)
        maleChannel = createChannel(defaultPan: 0.65)
        narratorChannel = createChannel(defaultPan: 0.0)
        
        do {
            try engine.start()
            isEngineRunning = true
            print("🔊 [SpatialAudioPlayer] AVAudioEngine graph initialized with 3 persistent channels")
        } catch {
            print("❌ [SpatialAudioPlayer] Failed to start AVAudioEngine: \(error.localizedDescription)")
        }
    }
    
    private func createChannel(defaultPan: Float) -> ChannelNodes {
        let player = AVAudioPlayerNode()
        let timePitch = AVAudioUnitTimePitch()
        player.pan = defaultPan
        
        engine.attach(player)
        engine.attach(timePitch)
        
        engine.connect(player, to: timePitch, format: nil)
        engine.connect(timePitch, to: mixer, format: nil)
        
        return ChannelNodes(player: player, timePitch: timePitch)
    }
    
    private func ensureEngineRunning() -> Bool {
#if os(iOS)
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
        try? session.setActive(true)
#endif
        if !engine.isRunning {
            engine.prepare()
            do {
                try engine.start()
                isEngineRunning = true
            } catch {
                print("⚠️ [SpatialAudioPlayer] Could not start AVAudioEngine: \(error.localizedDescription)")
                isEngineRunning = false
                return false
            }
        }
        return engine.isRunning
    }
    
    public func setMasterVolume(_ volume: Float) {
        mixer.outputVolume = max(0.0, min(2.0, volume))
    }
    
    /// Plays an audio file on a designated channel with specific pan, speed, and volume.
    /// If channel is currently speaking, queues it so phrases finish completely without cutoff!
    public func play(
        fileURL: URL,
        channel: AudioChannel,
        pan: Float,
        speed: Float,
        volume: Float,
        onFinish: (@Sendable () -> Void)? = nil
    ) {
        guard ensureEngineRunning() else {
            onFinish?()
            return
        }
        
        lock.lock()
        let item = ChannelQueueItem(fileURL: fileURL, wavData: nil, pan: pan, speed: speed, volume: volume, onFinish: onFinish)
        
        if isPlayingChannel[channel] == true {
            queues[channel, default: []].append(item)
            lock.unlock()
            return
        }
        
        isPlayingChannel[channel] = true
        lock.unlock()
        
        playImmediate(item: item, channel: channel)
    }
    
    /// Zero-disk-I/O playback of WAV bytes directly from RAM on a designated channel.
    public func playWAVData(
        _ wavData: Data,
        channel: AudioChannel,
        pan: Float,
        speed: Float,
        volume: Float,
        onFinish: (@Sendable () -> Void)? = nil
    ) {
        guard ensureEngineRunning() else {
            onFinish?()
            return
        }
        
        lock.lock()
        let item = ChannelQueueItem(fileURL: nil, wavData: wavData, pan: pan, speed: speed, volume: volume, onFinish: onFinish)
        
        if isPlayingChannel[channel] == true {
            queues[channel, default: []].append(item)
            lock.unlock()
            return
        }
        
        isPlayingChannel[channel] = true
        lock.unlock()
        
        playImmediate(item: item, channel: channel)
    }
    
    private func playImmediate(item: ChannelQueueItem, channel: AudioChannel) {
        let target = nodes(for: channel)
        
        if let wavData = item.wavData {
            guard let buffer = decodeWAVToOutputBuffer(wavData, outputFormat: target.player.outputFormat(forBus: 0)) else {
                print("⚠️ [SpatialAudioPlayer] Could not decode in-memory WAV (\(wavData.count) bytes)")
                item.onFinish?()
                advanceQueue(for: channel)
                return
            }
            lock.lock()
            target.player.pan = max(-1.0, min(1.0, item.pan))
            target.player.volume = max(0.0, min(1.0, item.volume))
            target.timePitch.rate = max(0.5, min(2.0, item.speed))
            lock.unlock()
            
            target.player.scheduleBuffer(buffer) { [weak self] in
                item.onFinish?()
                self?.advanceQueue(for: channel)
            }
            target.player.play()
            return
        }
        
        guard let url = item.fileURL,
              let buffer = decodeFileToOutputBuffer(url, outputFormat: target.player.outputFormat(forBus: 0)) else {
            print("⚠️ [SpatialAudioPlayer] Could not decode audio file: \(item.fileURL?.path ?? "nil")")
            item.onFinish?()
            advanceQueue(for: channel)
            return
        }
        
        lock.lock()
        target.player.pan = max(-1.0, min(1.0, item.pan))
        target.player.volume = max(0.0, min(1.0, item.volume))
        target.timePitch.rate = max(0.5, min(2.0, item.speed))
        lock.unlock()
        
        target.player.scheduleBuffer(buffer) { [weak self] in
            item.onFinish?()
            self?.advanceQueue(for: channel)
        }
        
        target.player.play()
    }
    
    /// Decodes any audio file (.mp3, .wav, .m4a, mono or stereo) into a PCM buffer matching the player bus format.
    /// Fixes iOS AVAudioPlayerNode.scheduleFile failures/deadlocks with mono 24kHz Edge TTS MP3 files!
    private func decodeFileToOutputBuffer(_ url: URL, outputFormat: AVAudioFormat) -> AVAudioPCMBuffer? {
        guard let audioFile = try? AVAudioFile(forReading: url) else { return nil }
        let srcFormat = audioFile.processingFormat
        let frameCount = AVAudioFrameCount(audioFile.length)
        guard frameCount > 0,
              let srcBuffer = AVAudioPCMBuffer(pcmFormat: srcFormat, frameCapacity: frameCount) else {
            return nil
        }
        do {
            try audioFile.read(into: srcBuffer)
        } catch {
            print("⚠️ [SpatialAudioPlayer] Error reading audio file \(url.lastPathComponent): \(error.localizedDescription)")
            return nil
        }
        guard srcBuffer.frameLength > 0 else { return nil }
        
        if srcFormat.sampleRate == outputFormat.sampleRate &&
           srcFormat.channelCount == outputFormat.channelCount &&
           srcFormat.commonFormat == outputFormat.commonFormat &&
           srcFormat.isInterleaved == outputFormat.isInterleaved {
            return srcBuffer
        }
        return convertBuffer(srcBuffer, from: srcFormat, to: outputFormat)
    }
    
    /// Decodes a standard PCM16 WAV Data payload directly in RAM into an AVAudioPCMBuffer matching the player bus format.
    private func decodeWAVToOutputBuffer(_ wavData: Data, outputFormat: AVAudioFormat) -> AVAudioPCMBuffer? {
        guard wavData.count > 44 else { return nil }
        // Parse RIFF/WAVE fmt and data chunks
        var sampleRate: Double = 48000
        var numChannels: UInt32 = 1
        var bitsPerSample: UInt16 = 16
        var pcmOffset = 44
        var pcmLength = wavData.count - 44
        
        wavData.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            let len = raw.count
            var pos = 12
            while pos + 8 <= len {
                let chunkID = String(bytesNoCopy: UnsafeMutableRawPointer(mutating: base.advanced(by: pos)), length: 4, encoding: .ascii, freeWhenDone: false)
                let chunkSize = Int(base.advanced(by: pos + 4).loadUnaligned(as: UInt32.self).littleEndian)
                let dataStart = pos + 8
                if chunkID == "fmt " && dataStart + 16 <= len {
                    numChannels = UInt32(base.advanced(by: dataStart + 2).loadUnaligned(as: UInt16.self).littleEndian)
                    sampleRate = Double(base.advanced(by: dataStart + 4).loadUnaligned(as: UInt32.self).littleEndian)
                    bitsPerSample = base.advanced(by: dataStart + 14).loadUnaligned(as: UInt16.self).littleEndian
                } else if chunkID == "data" && dataStart <= len {
                    pcmOffset = dataStart
                    pcmLength = min(chunkSize, len - dataStart)
                    break
                }
                pos = dataStart + chunkSize + (chunkSize & 1)
            }
        }
        
        guard bitsPerSample == 16, numChannels >= 1, sampleRate >= 8000 else { return nil }
        let bytesPerFrame = Int(numChannels) * 2
        let frameCount = pcmLength / bytesPerFrame
        guard frameCount > 0,
              let srcFormat = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: sampleRate, channels: AVAudioChannelCount(numChannels), interleaved: true),
              let srcBuffer = AVAudioPCMBuffer(pcmFormat: srcFormat, frameCapacity: AVAudioFrameCount(frameCount)) else {
            return nil
        }
        srcBuffer.frameLength = AVAudioFrameCount(frameCount)
        if let dst = srcBuffer.int16ChannelData?[0] {
            wavData.withUnsafeBytes { raw in
                if let base = raw.baseAddress {
                    memcpy(dst, base.advanced(by: pcmOffset), frameCount * bytesPerFrame)
                }
            }
        }
        
        if outputFormat.sampleRate == srcFormat.sampleRate &&
           outputFormat.channelCount == srcFormat.channelCount &&
           outputFormat.commonFormat == srcFormat.commonFormat {
            return srcBuffer
        }
        return convertBuffer(srcBuffer, from: srcFormat, to: outputFormat)
    }
    
    private func convertBuffer(_ srcBuffer: AVAudioPCMBuffer, from srcFormat: AVAudioFormat, to outFormat: AVAudioFormat) -> AVAudioPCMBuffer? {
        let key = "\(Int(srcFormat.sampleRate))_\(srcFormat.channelCount)_\(srcFormat.commonFormat.rawValue)_to_\(Int(outFormat.sampleRate))_\(outFormat.channelCount)_\(outFormat.commonFormat.rawValue)"
        converterLock.lock()
        defer { converterLock.unlock() }
        
        let conv: AVAudioConverter
        if let cached = converterCache[key] {
            cached.reset()
            conv = cached
        } else if let created = AVAudioConverter(from: srcFormat, to: outFormat) {
            converterCache[key] = created
            conv = created
        } else {
            return nil
        }
        
        let ratio = outFormat.sampleRate / srcFormat.sampleRate
        let capacity = AVAudioFrameCount(ceil(Double(srcBuffer.frameLength) * ratio)) + 64
        guard let converted = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: capacity) else { return nil }
        
        var error: NSError?
        var consumed = false
        conv.convert(to: converted, error: &error) { _, outStatus in
            if consumed {
                outStatus.pointee = .endOfStream
                return nil
            }
            consumed = true
            outStatus.pointee = .haveData
            return srcBuffer
        }
        if error != nil || converted.frameLength == 0 { return nil }
        return converted
    }
    
    private func advanceQueue(for channel: AudioChannel) {
        lock.lock()
        guard let nextItem = queues[channel]?.first else {
            isPlayingChannel[channel] = false
            let waiters = freeContinuations[channel] ?? []
            freeContinuations[channel] = []
            lock.unlock()
            for cont in waiters {
                cont.resume()
            }
            return
        }
        queues[channel]?.removeFirst()
        lock.unlock()
        
        playImmediate(item: nextItem, channel: channel)
    }
    
    public func isChannelBusy(_ channel: AudioChannel) -> Bool {
        lock.lock()
        let busy = isPlayingChannel[channel] ?? false
        lock.unlock()
        return busy
    }
    
    public func waitUntilChannelFree(_ channel: AudioChannel) async {
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            lock.lock()
            if isPlayingChannel[channel] != true {
                lock.unlock()
                cont.resume()
                return
            }
            freeContinuations[channel, default: []].append(cont)
            lock.unlock()
        }
    }
    
    public func stopChannel(_ channel: AudioChannel) {
        lock.lock()
        let droppedItems = queues[channel] ?? []
        queues[channel]?.removeAll()
        isPlayingChannel[channel] = false
        streamGeneration[channel, default: 0] += 1
        streamPendingBuffers[channel] = 0
        streamEnded[channel] = false
        let finishHandler = streamFinishHandlers[channel] ?? nil
        streamFinishHandlers[channel] = nil
        let waiters = freeContinuations[channel] ?? []
        freeContinuations[channel] = []
        nodes(for: channel).player.stop()
        lock.unlock()
        
        finishHandler?()
        for item in droppedItems { item.onFinish?() }
        for cont in waiters {
            cont.resume()
        }
    }
    
    public func stopAll() {
        lock.lock()
        let droppedFemale = queues[.female] ?? []
        let droppedMale = queues[.male] ?? []
        let droppedNarrator = queues[.narrator] ?? []
        queues[.female]?.removeAll()
        queues[.male]?.removeAll()
        queues[.narrator]?.removeAll()
        isPlayingChannel[.female] = false
        isPlayingChannel[.male] = false
        isPlayingChannel[.narrator] = false
        
        var allWaiters: [CheckedContinuation<Void, Never>] = []
        var finishHandlers: [@Sendable () -> Void] = []
        for ch in [AudioChannel.female, .male, .narrator] {
            streamGeneration[ch, default: 0] += 1
            streamPendingBuffers[ch] = 0
            streamEnded[ch] = false
            if let h = streamFinishHandlers[ch] ?? nil {
                finishHandlers.append(h)
            }
            streamFinishHandlers[ch] = nil
            allWaiters.append(contentsOf: freeContinuations[ch] ?? [])
            freeContinuations[ch] = []
        }
        
        femaleChannel.player.stop()
        maleChannel.player.stop()
        narratorChannel.player.stop()
        lock.unlock()
        
        for h in finishHandlers { h() }
        for item in droppedFemale + droppedMale + droppedNarrator { item.onFinish?() }
        for cont in allWaiters {
            cont.resume()
        }
    }
    
    // MARK: - Real-time PCM Streaming
    
    public func beginPCMStream(channel: AudioChannel, pan: Float, speed: Float, volume: Float) {
        let running = ensureEngineRunning()
        let target = nodes(for: channel)
        
        lock.lock()
        streamGeneration[channel, default: 0] += 1
        streamPendingBuffers[channel] = 0
        streamEnded[channel] = false
        streamFinishHandlers[channel] = nil
        isPlayingChannel[channel] = running
        
        target.player.pan = max(-1.0, min(1.0, pan))
        target.player.volume = max(0.0, min(1.0, volume))
        target.timePitch.rate = max(0.5, min(2.0, speed))
        lock.unlock()
        
        if running {
            target.player.play()
        }
    }
    
    public func appendPCMStreamData(_ rawData: Data, to channel: AudioChannel) {
        var pcmData = rawData
        // Strip RIFF/WAVE header if present in first chunk
        if pcmData.count > 44,
           let magic = String(data: pcmData.prefix(4), encoding: .ascii),
           magic == "RIFF" {
            if let dataRange = pcmData.range(of: Data("data".utf8)), dataRange.upperBound + 4 <= pcmData.count {
                pcmData = pcmData.subdata(in: (dataRange.upperBound + 4)..<pcmData.count)
            } else {
                pcmData = pcmData.subdata(in: 44..<pcmData.count)
            }
        }
        
        // Ensure even byte count for 16-bit samples
        let sampleCount = pcmData.count / 2
        guard sampleCount > 0 else { return }
        
        guard let srcBuffer = AVAudioPCMBuffer(pcmFormat: pcm24kMonoFormat, frameCapacity: AVAudioFrameCount(sampleCount)) else {
            return
        }
        srcBuffer.frameLength = AVAudioFrameCount(sampleCount)
        if let dstInt16 = srcBuffer.int16ChannelData?[0] {
            pcmData.withUnsafeBytes { rawPtr in
                if let baseAddr = rawPtr.baseAddress {
                    memcpy(dstInt16, baseAddr, sampleCount * 2)
                }
            }
        }
        
        guard engine.isRunning else { return }
        let target = nodes(for: channel)
        let outFormat = target.player.outputFormat(forBus: 0)
        
        let bufferToSchedule: AVAudioPCMBuffer
        if outFormat.sampleRate == 24000 && outFormat.channelCount == 1 && outFormat.commonFormat == .pcmFormatInt16 {
            bufferToSchedule = srcBuffer
        } else {
            guard let converted = convertBuffer(srcBuffer, from: pcm24kMonoFormat, to: outFormat) else { return }
            bufferToSchedule = converted
        }
        
        lock.lock()
        let gen = streamGeneration[channel] ?? 0
        streamPendingBuffers[channel, default: 0] += 1
        lock.unlock()
        
        target.player.scheduleBuffer(bufferToSchedule) { [weak self] in
            guard let self = self else { return }
            DispatchQueue.main.async {
                self.lock.lock()
                guard self.streamGeneration[channel] == gen else {
                    self.lock.unlock()
                    return
                }
                self.streamPendingBuffers[channel] = max(0, (self.streamPendingBuffers[channel] ?? 1) - 1)
                let finished = (self.streamEnded[channel] == true) && (self.streamPendingBuffers[channel] == 0)
                let handler = finished ? (self.streamFinishHandlers[channel] ?? nil) : nil
                if finished {
                    self.streamFinishHandlers[channel] = nil
                }
                self.lock.unlock()
                
                if finished {
                    handler?()
                    self.advanceQueue(for: channel)
                }
            }
        }
    }
    
    public func finishPCMStream(channel: AudioChannel, onFinish: (@Sendable () -> Void)? = nil) {
        lock.lock()
        let pending = streamPendingBuffers[channel] ?? 0
        if pending == 0 {
            streamEnded[channel] = false
            streamFinishHandlers[channel] = nil
            lock.unlock()
            DispatchQueue.main.async {
                onFinish?()
                self.advanceQueue(for: channel)
            }
            return
        }
        streamEnded[channel] = true
        streamFinishHandlers[channel] = onFinish
        lock.unlock()
    }
    
    private func nodes(for channel: AudioChannel) -> ChannelNodes {
        switch channel {
        case .female: return femaleChannel
        case .male: return maleChannel
        case .narrator: return narratorChannel
        }
    }
}
