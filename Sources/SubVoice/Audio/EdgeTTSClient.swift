import Foundation

/// Pure-Swift client for Microsoft Edge Read Aloud neural TTS (WebSocket).
/// Works natively on iOS and macOS with no Python server or API key required.
public final class EdgeTTSClient: NSObject, @unchecked Sendable {
    public static let shared = EdgeTTSClient()

    private static let baseURL = "speech.platform.bing.com/consumer/speech/synthesize/readaloud"
    private static let trustedClientToken = "6A5AA1D4EAFF4E9FB37E23D68491D6F4"
    private static let chromiumFullVersion = "143.0.3650.75"
    private static let chromiumMajorVersion = "143"
    private static let secMsGecVersion = "2-143.0.3650.75"

    private let urlSession: URLSession
    private let cacheDirectory: URL

    private override init() {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 5.0
        cfg.timeoutIntervalForResource = 8.0
        cfg.waitsForConnectivity = false
        self.urlSession = URLSession(configuration: cfg)

        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("SubVoiceEdgeCache", isDirectory: true)
        try? FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        self.cacheDirectory = tmp
        super.init()
    }

    public static func mapVoiceID(_ id: String) -> String {
        let key = id.lowercased()
            .replacingOccurrences(of: "edge:", with: "")
        if key.contains("dmitr") {
            return "Microsoft Server Speech Text to Speech Voice (ru-RU, DmitryNeural)"
        }
        return "Microsoft Server Speech Text to Speech Voice (ru-RU, SvetlanaNeural)"
    }

    public func clearCache() {
        try? FileManager.default.removeItem(at: cacheDirectory)
        try? FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
    }

    public func synthesizeToMP3File(
        text: String,
        voiceID: String,
        ratePercent: Int = 0,
        pitchHz: Int = 0
    ) async throws -> URL {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw EdgeTTSError.emptyText
        }

        let voice = Self.mapVoiceID(voiceID)
        let rateStr = String(format: "%+d%%", ratePercent)
        let pitchStr = String(format: "%+dHz", pitchHz)
        let cacheKey = "\(voice)|\(rateStr)|\(pitchStr)|\(trimmed)"
        let fileURL = cacheDirectory.appendingPathComponent("\(EdgeTTSDRM.simpleFNV1aHex(cacheKey)).mp3")

        if let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path),
           let size = attrs[.size] as? NSNumber,
           size.intValue > 256 {
            return fileURL
        }

        var lastError: Error?
        var adjustedClock = false
        for attempt in 0..<2 {
            do {
                let mp3 = try await fetchMP3Audio(
                    text: trimmed,
                    voice: voice,
                    rateStr: rateStr,
                    pitchStr: pitchStr
                )
                try mp3.write(to: fileURL, options: .atomic)
                return fileURL
            } catch let EdgeTTSError.httpError(code, dateHeader) where code == 403 && !adjustedClock {
                if let dateHeader, EdgeTTSDRM.adjustClockSkew(fromRFC2616Date: dateHeader) {
                    adjustedClock = true
                    continue
                }
                throw EdgeTTSError.httpError(statusCode: code, serverDate: dateHeader)
            } catch {
                lastError = error
                if attempt == 0 {
                    try? await Task.sleep(nanoseconds: 120_000_000)
                }
            }
        }
        throw lastError ?? EdgeTTSError.connectionFailed("Не удалось подключиться к Edge TTS")
    }

    private func fetchMP3Audio(
        text: String,
        voice: String,
        rateStr: String,
        pitchStr: String
    ) async throws -> Data {
        let connectionId = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        let gecToken = EdgeTTSDRM.generateSecMsGecV2()
        let urlString = "wss://\(Self.baseURL)/edge/v1?TrustedClientToken=\(Self.trustedClientToken)&Sec-MS-GEC=\(gecToken)&Sec-MS-GEC-Version=\(Self.secMsGecVersion)&ConnectionId=\(connectionId)"
        guard let url = URL(string: urlString) else {
            throw EdgeTTSError.invalidURL
        }

        var request = URLRequest(url: url)
        request.timeoutInterval = 5.0
        request.assumesHTTP3Capable = false
        request.setValue("chrome-extension://jdiccldimpdaibmpdkjnbmckianbfold", forHTTPHeaderField: "Origin")
        request.setValue("no-cache", forHTTPHeaderField: "Pragma")
        request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        request.setValue(
            "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/\(Self.chromiumMajorVersion).0.0.0 Safari/537.36 Edg/\(Self.chromiumMajorVersion).0.0.0",
            forHTTPHeaderField: "User-Agent"
        )
        request.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")
        request.setValue("muid=\(EdgeTTSDRM.generateMUID());", forHTTPHeaderField: "Cookie")

        let openDelegate = EdgeWSOpenDelegate()
        let wsSession = URLSession(configuration: urlSession.configuration, delegate: openDelegate, delegateQueue: nil)
        let task = wsSession.webSocketTask(with: request)
        task.resume()
        defer {
            task.cancel(with: .normalClosure, reason: nil)
            wsSession.invalidateAndCancel()
        }

        let timestamp = Self.makeEdgeTimestamp()
        let speechConfig =
            "X-Timestamp:\(timestamp)\r\n" +
            "Content-Type:application/json; charset=utf-8\r\n" +
            "Path:speech.config\r\n\r\n" +
            "{\"context\":{\"synthesis\":{\"audio\":{\"metadataoptions\":{\"sentenceBoundaryEnabled\":\"true\",\"wordBoundaryEnabled\":\"false\"},\"outputFormat\":\"audio-24khz-48kbitrate-mono-mp3\"}}}}\r\n"

        do {
            try await openDelegate.waitForOpen(timeoutSeconds: 4.5)
            try await task.send(.string(speechConfig))

            let escapedText = Self.escapeXML(text)
            let ssml =
                "<speak version='1.0' xmlns='http://www.w3.org/2001/10/synthesis' xml:lang='en-US'>" +
                "<voice name='\(voice)'>" +
                "<prosody pitch='\(pitchStr)' rate='\(rateStr)' volume='+0%'>\(escapedText)</prosody>" +
                "</voice></speak>"
            let ssmlMessage =
                "X-RequestId:\(connectionId)\r\n" +
                "Content-Type:application/ssml+xml\r\n" +
                "X-Timestamp:\(timestamp)Z\r\n" +
                "Path:ssml\r\n\r\n" +
                ssml
            try await task.send(.string(ssmlMessage))

            var audioData = Data()
            while true {
                let message = try await task.receive()
                switch message {
                case .string(let textMsg):
                    if textMsg.contains("Path:turn.end") {
                        guard !audioData.isEmpty else {
                            throw EdgeTTSError.emptyAudio
                        }
                        return audioData
                    }
                case .data(let binary):
                    // First 2 bytes (big-endian uint16) are header length.
                    guard binary.count >= 2 else { continue }
                    let headerLen = (Int(binary[0]) << 8) | Int(binary[1])
                    let headerEnd = 2 + headerLen
                    guard binary.count > headerEnd else { continue }
                    let headerData = binary.subdata(in: 2..<headerEnd)
                    if let headerStr = String(data: headerData, encoding: .utf8),
                       headerStr.contains("Path:audio") {
                        audioData.append(binary.subdata(in: headerEnd..<binary.count))
                    }
                @unknown default:
                    break
                }
            }
        } catch let error as EdgeTTSError {
            throw error
        } catch {
            if let http = task.response as? HTTPURLResponse, http.statusCode != 101 {
                let serverDate = http.value(forHTTPHeaderField: "Date")
                throw EdgeTTSError.httpError(statusCode: http.statusCode, serverDate: serverDate)
            }
            throw EdgeTTSError.connectionFailed(error.localizedDescription)
        }
    }

    private static func makeEdgeTimestamp() -> String {
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.timeZone = TimeZone(secondsFromGMT: 0)
        fmt.dateFormat = "EEE MMM dd yyyy HH:mm:ss 'GMT+0000 (Coordinated Universal Time)'"
        return fmt.string(from: Date())
    }

    private static func escapeXML(_ string: String) -> String {
        string
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
    }
}

private final class EdgeWSOpenDelegate: NSObject, URLSessionWebSocketDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var openCont: CheckedContinuation<Void, Error>?
    private var isOpened = false
    private var failureError: Error?

    func waitForOpen(timeoutSeconds: TimeInterval) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            lock.lock()
            if isOpened {
                lock.unlock()
                cont.resume()
                return
            }
            if let err = failureError {
                lock.unlock()
                cont.resume(throwing: err)
                return
            }
            openCont = cont
            lock.unlock()

            DispatchQueue.global().asyncAfter(deadline: .now() + timeoutSeconds) { [weak self] in
                self?.finish(with: EdgeTTSError.connectionFailed("Таймаут подключения к Edge TTS"))
            }
        }
    }

    private func finish(with error: Error?) {
        lock.lock()
        if error == nil {
            isOpened = true
        } else if failureError == nil {
            failureError = error
        }
        let cont = openCont
        openCont = nil
        lock.unlock()
        if let err = error {
            cont?.resume(throwing: err)
        } else {
            cont?.resume()
        }
    }

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol protocol: String?) {
        finish(with: nil)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let http = task.response as? HTTPURLResponse, http.statusCode != 101 {
            let serverDate = http.value(forHTTPHeaderField: "Date")
            finish(with: EdgeTTSError.httpError(statusCode: http.statusCode, serverDate: serverDate))
            return
        }
        finish(with: error ?? EdgeTTSError.connectionFailed("Соединение Edge TTS закрыто"))
    }
}

public enum EdgeTTSError: LocalizedError, Sendable {
    case emptyText
    case invalidURL
    case emptyAudio
    case httpError(statusCode: Int, serverDate: String?)
    case connectionFailed(String)

    public var errorDescription: String? {
        switch self {
        case .emptyText:
            return "Пустой текст для Edge TTS"
        case .invalidURL:
            return "Некорректный URL Edge TTS"
        case .emptyAudio:
            return "Edge TTS вернул пустое аудио"
        case .httpError(let code, _):
            return "Edge TTS HTTP \(code) (возможно, нужна синхронизация времени или обновление токена)"
        case .connectionFailed(let msg):
            return "Ошибка Edge TTS: \(msg)"
        }
    }
}

// MARK: - Edge TTS v2 Sec-MS-GEC Token Generator (matches edge_tts 7.3+ drm.py)
public enum EdgeTTSDRM {
    private static let trustedClientToken = "6A5AA1D4EAFF4E9FB37E23D68491D6F4"
    private static let winEpoch: Double = 11_644_473_600
    private static let lock = NSLock()
    private static var _clockSkewSeconds: Double = 0.0

    private static let sha256Initial: [UInt32] = [
        0x6A09E667, 0xBB67AE85, 0x3C6EF372, 0xA54FF53A,
        0x510E527F, 0x9B05688C, 0x1F83D9AB, 0x5BE0CD19
    ]
    private static let sha256State: [UInt32] = [
        0xFD9FBEA2, 0x91243CE7, 0xBE499094, 0xCD2E1E0A,
        0x6C006F49, 0x04BD35AB, 0xFEB0A7E4, 0x03EFFBD2
    ]
    private static let sha256Schedule: [UInt32] = [
        0xEB24BF9E, 0x1558691F, 0xA0C09EE2, 0x0CFA32BA,
        0xA622EE8C, 0xD1DD9491, 0xC0DD25A0, 0xF9E70AB6,
        0xF0C31573, 0x7058CE4E, 0x7188E606, 0x00E5AB33,
        0xD258B060, 0x72766564
    ]
    private static let sha256RoundConstants: [UInt32] = [
        0x428A2F98, 0x71374491, 0xB5C0FBCF, 0xE9B5DBA5, 0x3956C25B, 0x59F111F1, 0x923F82A4, 0xAB1C5ED5,
        0xD807AA98, 0x12835B01, 0x243185BE, 0x550C7DC3, 0x72BE5D74, 0x80DEB1FE, 0x9BDC06A7, 0xC19BF174,
        0xE49B69C1, 0xEFBE4786, 0x0FC19DC6, 0x240CA1CC, 0x2DE92C6F, 0x4A7484AA, 0x5CB0A9DC, 0x76F988DA,
        0x983E5152, 0xA831C66D, 0xB00327C8, 0xBF597FC7, 0xC6E00BF3, 0xD5A79147, 0x06CA6351, 0x14292967,
        0x27B70A85, 0x2E1B2138, 0x4D2C6DFC, 0x53380D13, 0x650A7354, 0x766A0ABB, 0x81C2C92E, 0x92722C85,
        0xA2BFE8A1, 0xA81A664B, 0xC24B8B70, 0xC76C51A3, 0xD192E819, 0xD6990624, 0xF40E3585, 0x106AA070,
        0x19A4C116, 0x1E376C08, 0x2748774C, 0x34B0BCB5, 0x391C0CB3, 0x4ED8AA4A, 0x5B9CCA4F, 0x682E6FF3,
        0x748F82EE, 0x78A5636F, 0x84C87814, 0x8CC70208, 0x90BEFFFA, 0xA4506CEB, 0xBEF9A3F7, 0xC67178F2
    ]
    private static let sha256Adjustment: UInt32 = 0xC9DC06A7
    private static let sha256BlockConstants: [UInt32] = {
        var c = sha256RoundConstants
        c[14] = sha256Adjustment
        return c
    }()
    private static let sha256Sigma0Adjustment: UInt32 = 0x059C0B80
    private static let sha256Sigma1Adjustment: UInt32 = 0x000B92C0

    private static let cs64Coefficients: [(UInt32, UInt32)] = [
        (0xE82E91B1, 0xB32700D0), (0x44DE24C6, 0x88DFF51D), (0x3BEB65BC, 0x29514038),
        (0xC89C5933, 0xB328CBDF), (0x8D1EC211, 0xD405B4D5), (0x314EF5D5, 0x26E55F3C),
        (0xE92491B1, 0x607801C6), (0xF0A5B9D5, 0x82B2C1FB), (0x06064CF3, 0xFA51A3DA),
        (0xDA79FA60, 0x207CC464), (0xBED20560, 0x3C3C74F3), (0x89F9C9F8, 0xD2D14B61),
        (0x35FA38C6, 0xBB04A2C1), (0xCB49E3C6, 0xC5626167)
    ]
    private static let cs64Factor: UInt32 = 0x82893933
    private static let cs64Adjustment0: UInt32 = 0xF2F90B1A
    private static let cs64Adjustment1: UInt32 = 0x0B1A0000

    public static func currentUnixTimestamp() -> Double {
        let skew = lock.withLock { _clockSkewSeconds }
        return Date().timeIntervalSince1970 + skew
    }

    public static func adjustClockSkew(fromRFC2616Date dateHeader: String) -> Bool {
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.timeZone = TimeZone(secondsFromGMT: 0)
        fmt.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        guard let serverDate = fmt.date(from: dateHeader) else { return false }
        let clientNow = currentUnixTimestamp()
        let delta = serverDate.timeIntervalSince1970 - clientNow
        lock.withLock { _clockSkewSeconds += delta }
        return true
    }

    public static func generateMUID() -> String {
        var bytes = [UInt8](repeating: 0, count: 16)
        for i in 0..<16 {
            bytes[i] = UInt8.random(in: 0...255)
        }
        return bytes.map { String(format: "%02X", $0) }.joined()
    }

    public static func generateSecMsGecV2(unixTimestamp: Double? = nil) -> String {
        var ticks = unixTimestamp ?? currentUnixTimestamp()
        ticks += winEpoch
        ticks -= ticks.truncatingRemainder(dividingBy: 300.0)
        ticks *= 1e7
        let strToHash = String(format: "%.0f%@", ticks, trustedClientToken)
        let data = Array(strToHash.utf8)
        let digest = sha256Digest(data)
        let (w0, w1) = cs64Digest(data, digest: digest)
        let cs64Bytes: [UInt8] = [
            UInt8(w0 & 0xFF), UInt8((w0 >> 8) & 0xFF), UInt8((w0 >> 16) & 0xFF), UInt8((w0 >> 24) & 0xFF),
            UInt8(w1 & 0xFF), UInt8((w1 >> 8) & 0xFF), UInt8((w1 >> 16) & 0xFF), UInt8((w1 >> 24) & 0xFF)
        ]
        let cs64Hex = cs64Bytes.map { String(format: "%02X", $0) }.joined()
        let shaHex = digest.map { String(format: "%02X", $0) }.joined()
        return "\(cs64Hex)-\(shaHex)"
    }

    @inline(__always)
    private static func rol16(_ v: UInt32) -> UInt32 {
        (v << 16) | (v >> 16)
    }

    @inline(__always)
    private static func rotr(_ v: UInt32, _ n: UInt32) -> UInt32 {
        (v >> n) | (v << (32 - n))
    }

    @inline(__always)
    private static func sigma0(_ v: UInt32) -> UInt32 {
        rotr(v, 7) ^ rotr(v, 18) ^ (v >> 3)
    }

    @inline(__always)
    private static func sigma1(_ v: UInt32) -> UInt32 {
        rotr(v, 17) ^ rotr(v, 19) ^ (v >> 10)
    }

    private static func expandSchedule(_ words: inout [UInt32], from firstWord: Int = 16) {
        if words.count < 64 {
            words.reserveCapacity(64)
        }
        for index in firstWord..<64 {
            let s1 = sigma1(words[index - 2])
            let s0 = sigma0(words[index - 15])
            let val = s1 &+ words[index - 7] &+ s0 &+ words[index - 16]
            if index < words.count {
                words[index] = val
            } else {
                words.append(val)
            }
        }
    }

    private static func sha256Rounds(_ state: [UInt32], _ words: [UInt32], firstRound: Int = 0) -> [UInt32] {
        var a = state[0], b = state[1], c = state[2], d = state[3]
        var e = state[4], f = state[5], g = state[6], h = state[7]
        let constants = (firstRound == 14) ? sha256BlockConstants : sha256RoundConstants
        for i in firstRound..<64 {
            let S1 = rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25)
            let ch = (e & f) ^ ((~e) & g)
            let t1 = h &+ S1 &+ ch &+ constants[i] &+ words[i]
            let S0 = rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22)
            let maj = (a & b) ^ (a & c) ^ (b & c)
            let t2 = S0 &+ maj
            h = g
            g = f
            f = e
            e = d &+ t1
            d = c
            c = b
            b = a
            a = t1 &+ t2
        }
        return [a, b, c, d, e, f, g, h]
    }

    private static func sha256Init(_ prefix: [UInt8]) -> [UInt32] {
        var words = [UInt32](repeating: 0, count: 14)
        let w14 = (UInt32(prefix[0]) << 16) | (UInt32(prefix[1]) << 8) | UInt32(prefix[2])
        let w15 = (UInt32(prefix[3]) << 24) | (UInt32(prefix[4]) << 16) | (UInt32(prefix[5]) << 8) | UInt32(prefix[6])
        words.append(w14)
        words.append(w15)
        for index in 16..<30 {
            var value = sha256Schedule[index - 16]
            if index - 2 >= 14 {
                let s1 = sigma1(words[index - 2])
                value = value &+ (index == 16 ? (s1 ^ sha256Sigma1Adjustment) : s1)
            }
            if index - 7 >= 14 {
                value = value &+ words[index - 7]
            }
            if index - 15 >= 14 {
                let s0 = sigma0(words[index - 15])
                value = value &+ (index == 29 ? (s0 ^ sha256Sigma0Adjustment) : s0)
            }
            words.append(value)
        }
        let w30 = sigma1(words[28]) &+ words[23] &+ sigma0(words[15]) &+ words[14] &+ sha256Adjustment &- sha256RoundConstants[14]
        words.append(w30)
        expandSchedule(&words, from: 31)
        let working = sha256Rounds(sha256State, words, firstRound: 14)
        return zip(sha256Initial, working).map { $0 &+ $1 }
    }

    private static func sha256Digest(_ data: [UInt8]) -> [UInt8] {
        guard data.count >= 7 else { return [UInt8](repeating: 0, count: 32) }
        let length = 57 + data.count
        var padded = Array(data[7...])
        padded.append(0x80)
        let padZeros = ((55 - length) % 64 + 64) % 64
        padded.append(contentsOf: repeatElement(0, count: padZeros))
        let bitLen = UInt64(length * 8)
        for shift in stride(from: 56, through: 0, by: -8) {
            padded.append(UInt8((bitLen >> shift) & 0xFF))
        }

        var state = sha256Init(Array(data[0..<7]))
        var offset = 0
        while offset < padded.count {
            var words = [UInt32](repeating: 0, count: 16)
            for i in 0..<16 {
                let b = offset + i * 4
                words[i] = (UInt32(padded[b]) << 24)
                    | (UInt32(padded[b + 1]) << 16)
                    | (UInt32(padded[b + 2]) << 8)
                    | UInt32(padded[b + 3])
            }
            expandSchedule(&words)
            let working = sha256Rounds(state, words)
            state = zip(state, working).map { $0 &+ $1 }
            offset += 64
        }

        var out = [UInt8]()
        out.reserveCapacity(32)
        for word in state {
            out.append(UInt8((word >> 24) & 0xFF))
            out.append(UInt8((word >> 16) & 0xFF))
            out.append(UInt8((word >> 8) & 0xFF))
            out.append(UInt8(word & 0xFF))
        }
        return out
    }

    private static func wordsLE4Even(_ data: [UInt8]) -> [UInt32] {
        var padded = data
        let rem = (4 - (padded.count % 4)) % 4
        padded.append(contentsOf: repeatElement(0, count: rem))
        var words: [UInt32] = []
        words.reserveCapacity(padded.count / 4 + 1)
        var i = 0
        while i < padded.count {
            let w = UInt32(padded[i])
                | (UInt32(padded[i + 1]) << 8)
                | (UInt32(padded[i + 2]) << 16)
                | (UInt32(padded[i + 3]) << 24)
            words.append(w)
            i += 4
        }
        if words.count % 2 != 0 {
            words.append(0)
        }
        return words
    }

    private static func cs64Digest(_ data: [UInt8], digest: [UInt8]) -> (UInt32, UInt32) {
        let keyA = (UInt32(digest[0]) | (UInt32(digest[1]) << 8) | (UInt32(digest[2]) << 16) | (UInt32(digest[3]) << 24)) | 1
        let keyB = (UInt32(digest[4]) | (UInt32(digest[5]) << 8) | (UInt32(digest[6]) << 16) | (UInt32(digest[7]) << 24)) | 1
        let factor0 = keyA &* cs64Factor
        let factor1 = keyB &* cs64Factor

        var terms: [UInt32] = []
        var offsets: [UInt32] = []
        for (index, pair) in cs64Coefficients.enumerated() {
            terms.append(pair.0 &* (index % 2 == 0 ? factor0 : factor1))
            offsets.append(pair.1)
        }

        let prefixed = [UInt8(0)] + data
        for (index, word) in wordsLE4Even(prefixed).enumerated() {
            var term = word &* (index % 2 == 0 ? keyA : keyB)
            var offset = rol16(word) &* (index % 2 == 0 ? 0xEF0569FB : 0xC31713DB)
            if index == 0 {
                term = term &+ (cs64Adjustment0 &* factor0)
                offset = offset &+ cs64Adjustment1
            }
            terms.append(term)
            offsets.append(offset)
        }

        var swapAcc: UInt32 = 0
        var swapLast: UInt32 = 0
        var state: UInt32 = 0
        var acc: UInt32 = 0
        var index = 0
        while index < terms.count {
            let x = terms[index]
            let y = terms[index + 1]

            let t0 = rol16(offsets[index] &+ x)
            let q0 = t0 &* 0x76F50F34
            swapAcc = swapAcc &+ (rol16(q0) &* 0xC3EFEA97 &+ q0)

            let t1 = rol16(offsets[index + 1] &+ y)
            let q1 = t1 &* 0x1881CE3C
            swapLast = rol16(q1) &* 0x35BD1EC9 &+ q1
            swapAcc = swapAcc &+ swapLast

            state = state &* keyA &+ x
            state = rol16(state) &* 0xCF98B111
            state = rol16(state) &* 0x87085B9F
            state = rol16(state) &* 0x12CEB96D
            state = rol16(state) &* 0x257E1D83
            acc = acc &+ state

            var t = state &* keyB &+ y
            t = rol16(t) &* 0xA27416F5
            t = rol16(t) &* 0xD38396FF
            state = rol16(rol16(t) &* 0x7C932B89) &* 0xBFA49F69
            acc = acc &+ state

            index += 2
        }
        return (swapLast ^ state, swapAcc ^ acc)
    }

    static func simpleFNV1aHex(_ string: String) -> String {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in string.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        return String(format: "%016llx", hash)
    }
}
