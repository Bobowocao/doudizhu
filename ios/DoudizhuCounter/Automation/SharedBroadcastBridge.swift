//
// SharedBroadcastBridge.swift
// DoudizhuCounterCore (v2.1.6 - Darwin 探针 + 本地 POSIX TCP 127.0.0.1:18999 传图主通道 + App Group 备用)
//
import Foundation
#if canImport(Darwin)
import Darwin
#endif

struct BroadcastSessionConfig: Codable, Equatable, Sendable {
    var variant: GameVariant
    var platform: PlatformPreset
    var isActive: Bool
    var targetFPS: Double

    init(
        variant: GameVariant = .doudizhu,
        platform: PlatformPreset = .weileLegacyApp,
        isActive: Bool = false,
        targetFPS: Double = 2.0
    ) {
        self.variant = variant
        self.platform = platform
        self.isActive = isActive
        self.targetFPS = targetFPS
    }
}

enum BroadcastPacketStage: String, Codable, Sendable {
    case startupProbe = "启动包"
    case preVisionHeartbeat = "心跳包"
    case videoFrame = "图像帧"
    case visionResult = "识图包"
    case stopped = "停止包"
}

struct BroadcastHeartbeat: Codable, Equatable, Sendable {
    let sessionId: String
    let frameHeartbeat: Int
    let timestampEpoch: Double
    let rawWidth: Int
    let rawHeight: Int
    let uprightWidth: Int
    let uprightHeight: Int
    let orientationRaw: UInt32
    let pixelFormatFourCC: String
    let skipReason: String?
    let isBroadcastActive: Bool
    let stage: BroadcastPacketStage
    let visionSummary: String?

    init(
        sessionId: String,
        frameHeartbeat: Int,
        timestampEpoch: Double = Date().timeIntervalSince1970,
        rawWidth: Int,
        rawHeight: Int,
        uprightWidth: Int,
        uprightHeight: Int,
        orientationRaw: UInt32,
        pixelFormatFourCC: String,
        skipReason: String? = nil,
        isBroadcastActive: Bool = true,
        stage: BroadcastPacketStage = .preVisionHeartbeat,
        visionSummary: String? = nil
    ) {
        self.sessionId = sessionId
        self.frameHeartbeat = frameHeartbeat
        self.timestampEpoch = timestampEpoch
        self.rawWidth = rawWidth
        self.rawHeight = rawHeight
        self.uprightWidth = uprightWidth
        self.uprightHeight = uprightHeight
        self.orientationRaw = orientationRaw
        self.pixelFormatFourCC = pixelFormatFourCC
        self.skipReason = skipReason
        self.isBroadcastActive = isBroadcastActive
        self.stage = stage
        self.visionSummary = visionSummary
    }
}

struct BroadcastSeatPlayPayload: Codable, Equatable, Sendable {
    let seatRaw: String
    let status: String
    let cardRawValues: [String]
    let box: IntRect
    let fingerprint: String?
}

struct BroadcastRecognitionPayload: Codable, Equatable, Sendable {
    let seq: Int
    let sessionId: String
    let timestampEpoch: Double
    let variantRaw: String
    let platformRaw: String
    let handRankRawValues: [String?]
    let tableStatus: String
    let tableCardsRaw: [String]
    let tableFingerprint: String?
    let tablePlays: [BroadcastSeatPlayPayload]
    let leftRemainingCount: Int?
    let rightRemainingCount: Int?
    let publicKittyRaw: [String]
    let imageWidth: Int
    let imageHeight: Int
    let visionElapsedMs: Double
    let landlordHatResult: LandlordHatDetectionResult?
    let isBiddingOrDoublingStage: Bool
    let isSelfActionTurnVisible: Bool
    let isFreeLeadTurn: Bool
    let isCannotBeatVisible: Bool
    let biddingUIMode: BiddingUIMode

    init(
        seq: Int,
        sessionId: String = "",
        timestampEpoch: Double,
        variantRaw: String,
        platformRaw: String,
        handRankRawValues: [String?],
        tableStatus: String,
        tableCardsRaw: [String],
        tableFingerprint: String?,
        tablePlays: [BroadcastSeatPlayPayload],
        leftRemainingCount: Int?,
        rightRemainingCount: Int?,
        publicKittyRaw: [String],
        imageWidth: Int,
        imageHeight: Int,
        visionElapsedMs: Double,
        landlordHatResult: LandlordHatDetectionResult? = nil,
        isBiddingOrDoublingStage: Bool = false,
        isSelfActionTurnVisible: Bool = false,
        isFreeLeadTurn: Bool = false,
        isCannotBeatVisible: Bool = false,
        biddingUIMode: BiddingUIMode = .waitingPreview
    ) {
        self.seq = seq
        self.sessionId = sessionId
        self.timestampEpoch = timestampEpoch
        self.variantRaw = variantRaw
        self.platformRaw = platformRaw
        self.handRankRawValues = handRankRawValues
        self.tableStatus = tableStatus
        self.tableCardsRaw = tableCardsRaw
        self.tableFingerprint = tableFingerprint
        self.tablePlays = tablePlays
        self.leftRemainingCount = leftRemainingCount
        self.rightRemainingCount = rightRemainingCount
        self.publicKittyRaw = publicKittyRaw
        self.imageWidth = imageWidth
        self.imageHeight = imageHeight
        self.visionElapsedMs = visionElapsedMs
        self.landlordHatResult = landlordHatResult
        self.isBiddingOrDoublingStage = isBiddingOrDoublingStage
        self.isSelfActionTurnVisible = isSelfActionTurnVisible
        self.isFreeLeadTurn = isFreeLeadTurn
        self.isCannotBeatVisible = isCannotBeatVisible
        self.biddingUIMode = biddingUIMode
    }

    #if !EXTENSION_LIGHTWEIGHT_VISION
    static func from(
        report: ScreenshotRecognitionReport,
        seq: Int,
        sessionId: String = "",
        variant: GameVariant,
        platform: PlatformPreset
    ) -> BroadcastRecognitionPayload {
        BroadcastRecognitionPayload(
            seq: seq,
            sessionId: sessionId,
            timestampEpoch: report.recognizedAt.timeIntervalSince1970,
            variantRaw: variant.rawValue,
            platformRaw: platform.rawValue,
            handRankRawValues: report.handRanks.map { $0?.rawValue },
            tableStatus: report.tableStatus,
            tableCardsRaw: report.tableCards.map(\.rawValue),
            tableFingerprint: report.tableFingerprint,
            tablePlays: report.tablePlays.map { play in
                BroadcastSeatPlayPayload(
                    seatRaw: play.seat.rawValue,
                    status: play.status,
                    cardRawValues: play.cards.map(\.rawValue),
                    box: play.box,
                    fingerprint: play.fingerprint
                )
            },
            leftRemainingCount: report.leftRemainingCount,
            rightRemainingCount: report.rightRemainingCount,
            publicKittyRaw: report.publicKittyDetected.map(\.rawValue),
            imageWidth: report.imageWidth,
            imageHeight: report.imageHeight,
            visionElapsedMs: report.processingTimeMs,
            landlordHatResult: report.landlordHatResult,
            isBiddingOrDoublingStage: report.isBiddingOrDoublingStage,
            isSelfActionTurnVisible: report.isSelfActionTurnVisible,
            isFreeLeadTurn: report.isFreeLeadTurn,
            isCannotBeatVisible: report.isCannotBeatVisible,
            biddingUIMode: report.biddingUIMode
        )
    }

    func toScreenshotRecognitionReport() -> ScreenshotRecognitionReport {
        let recognizedAt = Date(timeIntervalSince1970: timestampEpoch)
        let handRanks: [CardRank?] = handRankRawValues.map { raw in
            guard let raw else { return nil }
            return CardRank(rawValue: raw)
        }
        let readings: [RecognizedCardReading] = handRanks.enumerated().map { idx, rank in
            RecognizedCardReading(
                id: UUID(),
                rank: rank,
                count: 1,
                box: IntRect(x: 100 + idx * 80, y: 740, width: 60, height: 90),
                confidence: rank != nil ? 0.95 : 0.25,
                margin: rank != nil ? 0.25 : 0.0,
                gameRegion: .hand,
                sourceLabel: "ReplayKit录屏#\(seq)",
                recognizedAt: recognizedAt,
                status: rank != nil ? .confirmed : .failed,
                anomalyNote: nil
            )
        }
        let tableCards: [CardRank] = tableCardsRaw.compactMap { CardRank(rawValue: $0) }
        let seatPlays: [TableSeatPlay] = tablePlays.compactMap { item in
            guard let seat = PlayerSeat(rawValue: item.seatRaw) else { return nil }
            let cards = item.cardRawValues.compactMap { CardRank(rawValue: $0) }
            return TableSeatPlay(
                seat: seat,
                status: item.status,
                cards: cards,
                box: item.box,
                fingerprint: item.fingerprint,
                minConfidence: 0.95,
                minMargin: 0.25,
                isCoreMLRescued: false
            )
        }
        let kitty = publicKittyRaw.compactMap { CardRank(rawValue: $0) }
        return ScreenshotRecognitionReport(
            engineVersion: "broadcast-ext-posix-tcp-v2.1.6",
            readings: readings,
            handRanks: handRanks,
            tableStatus: tableStatus,
            tableCards: tableCards,
            tableBox: seatPlays.first?.box,
            tableGuide: nil,
            tableFingerprint: tableFingerprint,
            tablePlays: seatPlays,
            leftRemainingCount: leftRemainingCount,
            rightRemainingCount: rightRemainingCount,
            publicKittyDetected: kitty,
            normalized: true,
            imageWidth: imageWidth,
            imageHeight: imageHeight,
            sourceLabel: "ReplayKit录屏#\(seq)",
            recognizedAt: recognizedAt,
            processingTimeMs: visionElapsedMs,
            anomalyState: nil,
            landlordHatResult: landlordHatResult,
            isBiddingOrDoublingStage: isBiddingOrDoublingStage,
            isSelfActionTurnVisible: isSelfActionTurnVisible,
            isFreeLeadTurn: isFreeLeadTurn,
            isCannotBeatVisible: isCannotBeatVisible,
            biddingUIMode: biddingUIMode,
            visionSourceTag: "[Vision:ExtPOSIXTCP]"
        )
    }
    #endif
}

struct BroadcastWireEnvelope: Codable, Equatable, Sendable {
    let heartbeat: BroadcastHeartbeat
    let payload: BroadcastRecognitionPayload?
}

struct BroadcastIncomingFrame: Equatable, Sendable {
    let envelope: BroadcastWireEnvelope
    let jpegData: Data?
}

enum BroadcastTCPCodec {
    static let maxFrameBodyBytes = 4 * 1024 * 1024
    static let maxAckBodyBytes = 256 * 1024

    static func encodeUInt32BigEndian(_ value: UInt32) -> Data {
        Data([
            UInt8((value >> 24) & 0xff),
            UInt8((value >> 16) & 0xff),
            UInt8((value >> 8) & 0xff),
            UInt8(value & 0xff),
        ])
    }

    static func decodeUInt32BigEndian(_ data: Data, offset: Int = 0) -> UInt32? {
        guard offset >= 0, offset + 4 <= data.count else { return nil }
        return (UInt32(data[data.startIndex + offset]) << 24)
            | (UInt32(data[data.startIndex + offset + 1]) << 16)
            | (UInt32(data[data.startIndex + offset + 2]) << 8)
            | UInt32(data[data.startIndex + offset + 3])
    }

    /// 帧格式：[4字节总长] + [4字节JSON元信息长度] + [JSON元信息] + [可选JPEG图像字节]
    static func encodeFrame(envelope: BroadcastWireEnvelope, jpegData: Data?) throws -> Data {
        let metaData = try JSONEncoder().encode(envelope)
        let imgLen = jpegData?.count ?? 0
        let bodyLen = 4 + metaData.count + imgLen
        guard bodyLen <= maxFrameBodyBytes else {
            throw NSError(
                domain: "BroadcastTCPCodec",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: "TCP 帧体超限(\(bodyLen) 字节)"]
            )
        }
        var out = Data()
        out.reserveCapacity(4 + bodyLen)
        out.append(encodeUInt32BigEndian(UInt32(bodyLen)))
        out.append(encodeUInt32BigEndian(UInt32(metaData.count)))
        out.append(metaData)
        if let jpegData, !jpegData.isEmpty {
            out.append(jpegData)
        }
        return out
    }

    static func decodeFrameBody(_ body: Data) throws -> BroadcastIncomingFrame {
        guard body.count >= 4, body.count <= maxFrameBodyBytes,
              let metaLenU32 = decodeUInt32BigEndian(body, offset: 0) else {
            throw NSError(
                domain: "BroadcastTCPCodec",
                code: -2,
                userInfo: [NSLocalizedDescriptionKey: "TCP 帧体长度无效(\(body.count))"]
            )
        }
        let metaLen = Int(metaLenU32)
        guard metaLen > 0, 4 + metaLen <= body.count else {
            throw NSError(
                domain: "BroadcastTCPCodec",
                code: -3,
                userInfo: [NSLocalizedDescriptionKey: "TCP JSON 元信息长度越界(\(metaLen)/\(body.count))"]
            )
        }
        let metaStart = body.startIndex + 4
        let metaEnd = metaStart + metaLen
        let envelope = try JSONDecoder().decode(BroadcastWireEnvelope.self, from: body[metaStart..<metaEnd])
        let jpegData: Data? = (metaEnd < body.endIndex) ? Data(body[metaEnd..<body.endIndex]) : nil
        return BroadcastIncomingFrame(envelope: envelope, jpegData: jpegData)
    }

    static func encodeAck(_ config: BroadcastSessionConfig) throws -> Data {
        let json = try JSONEncoder().encode(config)
        guard json.count <= maxAckBodyBytes else {
            throw NSError(
                domain: "BroadcastTCPCodec",
                code: -4,
                userInfo: [NSLocalizedDescriptionKey: "TCP ACK 配置过长(\(json.count))"]
            )
        }
        var out = Data()
        out.reserveCapacity(4 + json.count)
        out.append(encodeUInt32BigEndian(UInt32(json.count)))
        out.append(json)
        return out
    }

    static func decodeAckBody(_ body: Data) throws -> BroadcastSessionConfig {
        guard !body.isEmpty, body.count <= maxAckBodyBytes else {
            throw NSError(
                domain: "BroadcastTCPCodec",
                code: -5,
                userInfo: [NSLocalizedDescriptionKey: "TCP ACK 长度无效(\(body.count))"]
            )
        }
        return try JSONDecoder().decode(BroadcastSessionConfig.self, from: body)
    }
}

final class SharedBroadcastBridge: @unchecked Sendable {
    static let appGroupIdentifier = "group.com.doudizhucounter.shared"
    static let darwinNotificationName = "com.doudizhucounter.shared.broadcastFrameReady"
    static let darwinExtStartedName = "com.doudizhucounter.ext.started"
    static let darwinExtFrameName = "com.doudizhucounter.ext.frame"
    static let defaultLoopbackPort: UInt16 = 18999

    private enum Keys {
        static let configData = "broadcast.bridge.config.v1"
        static let latestPayloadData = "broadcast.bridge.latest_payload.v1"
        static let latestHeartbeatData = "broadcast.bridge.latest_heartbeat.v1"
        static let latestSeq = "broadcast.bridge.latest_seq.v1"
        static let extensionHeartbeatEpoch = "broadcast.bridge.ext_heartbeat.v1"
    }

    private let defaults: UserDefaults?
    private let lock = NSLock()
    private var darwinObserverTokens: [(name: String, token: UnsafeMutableRawPointer)] = []
    let isAppGroupAvailable: Bool
    let appGroupDiagnosticDetail: String

    static func checkAppGroupAvailability() -> (available: Bool, detail: String) {
        if let containerURL = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupIdentifier) {
            return (true, "App Group 容器可用（\(containerURL.lastPathComponent)）")
        }
        return (
            false,
            "App Group 不可用（免费签名已剥离组权限），主通道：POSIX TCP 127.0.0.1:\(defaultLoopbackPort)"
        )
    }

    init(userDefaults: UserDefaults? = nil) {
        if let userDefaults {
            self.defaults = userDefaults
            self.isAppGroupAvailable = true
            self.appGroupDiagnosticDetail = "注入测试用 UserDefaults 套件"
        } else {
            let check = Self.checkAppGroupAvailability()
            self.isAppGroupAvailable = check.available
            self.appGroupDiagnosticDetail = check.detail
            if check.available, let groupDefaults = UserDefaults(suiteName: Self.appGroupIdentifier) {
                self.defaults = groupDefaults
            } else {
                self.defaults = nil
            }
        }
    }

    static func postDarwinProbe(_ name: String) {
        #if os(iOS)
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        CFNotificationCenterPostNotification(
            center,
            CFNotificationName(name as CFString),
            nil,
            nil,
            true
        )
        #endif
    }

    func writeConfig(_ config: BroadcastSessionConfig) {
        guard let defaults else { return }
        guard let data = try? JSONEncoder().encode(config) else { return }
        lock.lock()
        defaults.set(data, forKey: Keys.configData)
        lock.unlock()
    }

    func readConfig() -> BroadcastSessionConfig? {
        guard let defaults else { return nil }
        lock.lock()
        let data = defaults.data(forKey: Keys.configData)
        lock.unlock()
        guard let data else { return nil }
        return try? JSONDecoder().decode(BroadcastSessionConfig.self, from: data)
    }

    func writeHeartbeat(_ heartbeat: BroadcastHeartbeat) {
        guard let defaults else { return }
        guard let data = try? JSONEncoder().encode(heartbeat) else { return }
        lock.lock()
        defaults.set(data, forKey: Keys.latestHeartbeatData)
        defaults.set(heartbeat.timestampEpoch, forKey: Keys.extensionHeartbeatEpoch)
        lock.unlock()
    }

    func readHeartbeat() -> BroadcastHeartbeat? {
        guard let defaults else { return nil }
        lock.lock()
        let data = defaults.data(forKey: Keys.latestHeartbeatData)
        lock.unlock()
        guard let data else { return nil }
        return try? JSONDecoder().decode(BroadcastHeartbeat.self, from: data)
    }

    func nextSequenceAndPublishPayload(_ payloadBuilder: (Int) -> BroadcastRecognitionPayload) {
        guard let defaults else { return }
        lock.lock()
        let nextSeq = defaults.integer(forKey: Keys.latestSeq) + 1
        let payload = payloadBuilder(nextSeq)
        let data = try? JSONEncoder().encode(payload)
        defaults.set(nextSeq, forKey: Keys.latestSeq)
        if let data {
            defaults.set(data, forKey: Keys.latestPayloadData)
        }
        defaults.set(Date().timeIntervalSince1970, forKey: Keys.extensionHeartbeatEpoch)
        lock.unlock()
        postDarwinWakeup()
    }

    func publishPayload(_ payload: BroadcastRecognitionPayload) {
        guard let defaults else { return }
        let data = try? JSONEncoder().encode(payload)
        lock.lock()
        defaults.set(payload.seq, forKey: Keys.latestSeq)
        if let data {
            defaults.set(data, forKey: Keys.latestPayloadData)
        }
        defaults.set(Date().timeIntervalSince1970, forKey: Keys.extensionHeartbeatEpoch)
        lock.unlock()
        postDarwinWakeup()
    }

    func consumeLatestPayloadIfNewer(lastConsumedSeq: Int) -> BroadcastRecognitionPayload? {
        guard let defaults else { return nil }
        lock.lock()
        let latestSeq = defaults.integer(forKey: Keys.latestSeq)
        guard latestSeq > lastConsumedSeq,
              let data = defaults.data(forKey: Keys.latestPayloadData) else {
            lock.unlock()
            return nil
        }
        lock.unlock()
        return try? JSONDecoder().decode(BroadcastRecognitionPayload.self, from: data)
    }

    var lastExtensionHeartbeat: Date? {
        guard let defaults else { return nil }
        lock.lock()
        let epoch = defaults.double(forKey: Keys.extensionHeartbeatEpoch)
        lock.unlock()
        return epoch > 0 ? Date(timeIntervalSince1970: epoch) : nil
    }

    func resetSequence() {
        guard let defaults else { return }
        lock.lock()
        defaults.removeObject(forKey: Keys.latestSeq)
        defaults.removeObject(forKey: Keys.latestPayloadData)
        defaults.removeObject(forKey: Keys.latestHeartbeatData)
        defaults.removeObject(forKey: Keys.extensionHeartbeatEpoch)
        lock.unlock()
    }

    func postDarwinWakeup() {
        Self.postDarwinProbe(Self.darwinNotificationName)
    }

    #if os(iOS)
    func registerDarwinObserver(callback: @escaping @Sendable () -> Void) {
        addDarwinObserver(name: Self.darwinNotificationName, callback: callback)
    }

    func registerDarwinProbes(
        onExtStarted: @escaping @Sendable () -> Void,
        onExtFirstFrame: @escaping @Sendable () -> Void,
        onAppGroupFrameReady: @escaping @Sendable () -> Void
    ) {
        addDarwinObserver(name: Self.darwinExtStartedName, callback: onExtStarted)
        addDarwinObserver(name: Self.darwinExtFrameName, callback: onExtFirstFrame)
        addDarwinObserver(name: Self.darwinNotificationName, callback: onAppGroupFrameReady)
    }

    private func addDarwinObserver(name: String, callback: @escaping @Sendable () -> Void) {
        lock.lock()
        if darwinObserverTokens.contains(where: { $0.name == name }) {
            lock.unlock()
            return
        }
        let box = DarwinCallbackBox(callback: callback)
        let retained = Unmanaged.passRetained(box).toOpaque()
        darwinObserverTokens.append((name: name, token: retained))
        lock.unlock()

        let center = CFNotificationCenterGetDarwinNotifyCenter()
        CFNotificationCenterAddObserver(
            center,
            retained,
            { _, observer, _, _, _ in
                guard let observer else { return }
                let unboxed = Unmanaged<DarwinCallbackBox>.fromOpaque(observer).takeUnretainedValue()
                unboxed.callback()
            },
            name as CFString,
            nil,
            .deliverImmediately
        )
    }

    func unregisterDarwinObserver() {
        unregisterAllDarwinObservers()
    }

    func unregisterAllDarwinObservers() {
        lock.lock()
        let entries = darwinObserverTokens
        darwinObserverTokens.removeAll()
        lock.unlock()

        guard !entries.isEmpty else { return }
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        for entry in entries {
            CFNotificationCenterRemoveObserver(
                center,
                entry.token,
                CFNotificationName(entry.name as CFString),
                nil
            )
            Unmanaged<DarwinCallbackBox>.fromOpaque(entry.token).release()
        }
    }
    #endif
}

private final class DarwinCallbackBox {
    let callback: @Sendable () -> Void
    init(callback: @escaping @Sendable () -> Void) {
        self.callback = callback
    }
}

#if canImport(Darwin)
private enum POSIXTCPStreamIO {
    enum ReadResult {
        case data(Data)
        case eof
        case timeout
        case error(Int32)
    }

    static func configureTimeouts(fd: Int32, timeoutSeconds: TimeInterval) {
        let clamped = max(0.05, timeoutSeconds)
        let sec = Int(clamped)
        let usec = Int32(max(1_000, (clamped - Double(sec)) * 1_000_000))
        var tv = timeval(tv_sec: sec, tv_usec: usec)
        _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        var yes: Int32 = 1
        _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))
        _ = Darwin.setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &yes, socklen_t(MemoryLayout<Int32>.size))
    }

    static func readExact(fd: Int32, length: Int) -> ReadResult {
        guard length > 0 else { return .data(Data()) }
        var buf = [UInt8](repeating: 0, count: length)
        var offset = 0
        while offset < length {
            let n = buf.withUnsafeMutableBytes { rawPtr in
                guard let base = rawPtr.baseAddress else { return -1 }
                return Darwin.recv(fd, base.advanced(by: offset), length - offset, 0)
            }
            if n > 0 {
                offset += n
            } else if n == 0 {
                return offset == 0 ? .eof : .error(ECONNRESET)
            } else {
                let err = errno
                if err == EINTR {
                    continue
                }
                if (err == EAGAIN || err == EWOULDBLOCK) && offset == 0 {
                    return .timeout
                }
                return .error(err)
            }
        }
        return .data(Data(buf))
    }

    static func writeAll(fd: Int32, data: Data) -> Int32 {
        var offset = 0
        let total = data.count
        return data.withUnsafeBytes { rawPtr in
            guard let base = rawPtr.baseAddress else { return EFAULT }
            while offset < total {
                let n = Darwin.send(fd, base.advanced(by: offset), total - offset, 0)
                if n > 0 {
                    offset += n
                } else if n < 0 {
                    let err = errno
                    if err == EINTR { continue }
                    return err
                } else {
                    return EPIPE
                }
            }
            return 0
        }
    }
}
#endif

#if canImport(Darwin) && !EXTENSION_LIGHTWEIGHT_VISION
final class LocalBroadcastLoopbackServer: @unchecked Sendable {
    private let requestedPort: UInt16
    private let configProvider: @Sendable () -> BroadcastSessionConfig
    private let onEnvelopeReceived: @Sendable (BroadcastWireEnvelope) -> Void
    private let onFrameReceived: (@Sendable (BroadcastIncomingFrame) -> Void)?
    private let onStateChanged: (@Sendable (String, Bool) -> Void)?
    private let acceptQueue = DispatchQueue(label: "com.doudizhucounter.posixtcp.accept", qos: .userInitiated)
    private let clientQueue = DispatchQueue(label: "com.doudizhucounter.posixtcp.client", qos: .userInitiated, attributes: .concurrent)
    private let lock = NSLock()

    private var serverFD: Int32 = -1
    private var activeClientFDs: Set<Int32> = []
    private var shouldBeRunning: Bool = false
    private(set) var isListening: Bool = false
    private(set) var boundPort: UInt16 = 0
    private(set) var statusDescription: String = "POSIX TCP 未启动"
    private(set) var lastErrorDescription: String? = nil
    private(set) var receivedPacketCount: Int = 0

    init(
        port: UInt16 = SharedBroadcastBridge.defaultLoopbackPort,
        configProvider: @escaping @Sendable () -> BroadcastSessionConfig,
        onEnvelopeReceived: @escaping @Sendable (BroadcastWireEnvelope) -> Void,
        onStateChanged: (@Sendable (String, Bool) -> Void)? = nil,
        onFrameReceived: (@Sendable (BroadcastIncomingFrame) -> Void)? = nil
    ) {
        self.requestedPort = port
        self.configProvider = configProvider
        self.onEnvelopeReceived = onEnvelopeReceived
        self.onStateChanged = onStateChanged
        self.onFrameReceived = onFrameReceived
    }

    deinit {
        stop()
    }

    func start() {
        lock.lock()
        shouldBeRunning = true
        if serverFD >= 0 && isListening {
            lock.unlock()
            return
        }
        startSocketLocked()
        lock.unlock()
    }

    func ensureRunning() {
        lock.lock()
        guard shouldBeRunning else {
            lock.unlock()
            return
        }
        if serverFD < 0 || !isListening {
            startSocketLocked()
        }
        lock.unlock()
    }

    func stop() {
        lock.lock()
        shouldBeRunning = false
        let oldFD = serverFD
        serverFD = -1
        let clientSnapshot = activeClientFDs
        activeClientFDs.removeAll()
        isListening = false
        boundPort = 0
        statusDescription = "POSIX TCP 已停止"
        lock.unlock()
        if oldFD >= 0 {
            _ = Darwin.shutdown(oldFD, SHUT_RDWR)
            Darwin.close(oldFD)
        }
        for cfd in clientSnapshot {
            _ = Darwin.shutdown(cfd, SHUT_RDWR)
            Darwin.close(cfd)
        }
    }

    private func startSocketLocked() {
        if serverFD >= 0 {
            Darwin.close(serverFD)
            serverFD = -1
        }
        isListening = false

        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else {
            let err = errno
            let msg = "POSIX TCP socket() 失败 errno=\(err) (\(String(cString: strerror(err))))"
            lastErrorDescription = msg
            statusDescription = msg
            onStateChanged?(msg, false)
            return
        }

        var yes: Int32 = 1
        _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_REUSEPORT, &yes, socklen_t(MemoryLayout<Int32>.size))
        _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))

        var tv = timeval(tv_sec: 0, tv_usec: 250_000)
        _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        var bindAddr = sockaddr_in()
        bindAddr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        bindAddr.sin_family = sa_family_t(AF_INET)
        bindAddr.sin_port = requestedPort.bigEndian
        bindAddr.sin_addr = in_addr(s_addr: UInt32(0x7f00_0001).bigEndian)

        let bindResult = withUnsafePointer(to: &bindAddr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
                Darwin.bind(fd, saPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }

        guard bindResult == 0 else {
            let err = errno
            Darwin.close(fd)
            let msg = "POSIX TCP bind(127.0.0.1:\(requestedPort)) 失败 errno=\(err) (\(String(cString: strerror(err))))"
            lastErrorDescription = msg
            statusDescription = msg
            onStateChanged?(msg, false)
            return
        }

        guard Darwin.listen(fd, 8) == 0 else {
            let err = errno
            Darwin.close(fd)
            let msg = "POSIX TCP listen(127.0.0.1:\(requestedPort)) 失败 errno=\(err) (\(String(cString: strerror(err))))"
            lastErrorDescription = msg
            statusDescription = msg
            onStateChanged?(msg, false)
            return
        }

        var actualAddr = sockaddr_in()
        var addrLen = socklen_t(MemoryLayout<sockaddr_in>.size)
        let nameRes = withUnsafeMutablePointer(to: &actualAddr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
                Darwin.getsockname(fd, saPtr, &addrLen)
            }
        }
        let actualPort = (nameRes == 0) ? UInt16(bigEndian: actualAddr.sin_port) : requestedPort

        serverFD = fd
        boundPort = actualPort
        isListening = true
        lastErrorDescription = nil
        statusDescription = "POSIX TCP 监听中 127.0.0.1:\(actualPort)"
        let snapshotDesc = statusDescription
        onStateChanged?(snapshotDesc, true)

        acceptQueue.async { [weak self] in
            self?.runAcceptLoop(expectedFD: fd)
        }
    }

    private func runAcceptLoop(expectedFD fd: Int32) {
        while true {
            lock.lock()
            let active = shouldBeRunning && (serverFD == fd)
            lock.unlock()
            if !active { break }

            var clientAddr = sockaddr_in()
            var clientLen = socklen_t(MemoryLayout<sockaddr_in>.size)
            let clientFD = withUnsafeMutablePointer(to: &clientAddr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
                    Darwin.accept(fd, saPtr, &clientLen)
                }
            }

            if clientFD < 0 {
                let err = errno
                if err == EAGAIN || err == EWOULDBLOCK || err == EINTR {
                    continue
                }
                lock.lock()
                let wasRunning = shouldBeRunning && (serverFD == fd)
                if wasRunning {
                    isListening = false
                    let msg = "POSIX TCP accept 错误 errno=\(err) (\(String(cString: strerror(err))))"
                    lastErrorDescription = msg
                    statusDescription = msg
                    onStateChanged?(msg, false)
                }
                lock.unlock()
                break
            }

            POSIXTCPStreamIO.configureTimeouts(fd: clientFD, timeoutSeconds: 0.3)
            lock.lock()
            let keepClient = shouldBeRunning && (serverFD == fd)
            if keepClient {
                activeClientFDs.insert(clientFD)
            }
            lock.unlock()
            guard keepClient else {
                Darwin.close(clientFD)
                continue
            }

            clientQueue.async { [weak self] in
                self?.handleClientConnection(clientFD: clientFD, expectedServerFD: fd)
            }
        }
    }

    private func handleClientConnection(clientFD: Int32, expectedServerFD: Int32) {
        defer {
            lock.lock()
            activeClientFDs.remove(clientFD)
            lock.unlock()
            _ = Darwin.shutdown(clientFD, SHUT_RDWR)
            Darwin.close(clientFD)
        }

        while true {
            lock.lock()
            let active = shouldBeRunning && (serverFD == expectedServerFD)
            lock.unlock()
            if !active { break }

            let headerRead = POSIXTCPStreamIO.readExact(fd: clientFD, length: 4)
            let bodyLen: Int
            switch headerRead {
            case .timeout:
                continue
            case .eof, .error:
                return
            case .data(let hdr):
                guard let lenU32 = BroadcastTCPCodec.decodeUInt32BigEndian(hdr) else { return }
                let len = Int(lenU32)
                guard len >= 4, len <= BroadcastTCPCodec.maxFrameBodyBytes else { return }
                bodyLen = len
            }

            let bodyRead = POSIXTCPStreamIO.readExact(fd: clientFD, length: bodyLen)
            let bodyData: Data
            switch bodyRead {
            case .data(let data):
                bodyData = data
            case .eof, .timeout, .error:
                return
            }

            if let incoming = try? BroadcastTCPCodec.decodeFrameBody(bodyData) {
                lock.lock()
                receivedPacketCount += 1
                lock.unlock()
                onFrameReceived?(incoming)
                onEnvelopeReceived(incoming.envelope)

                let cfg = configProvider()
                if let ackPacket = try? BroadcastTCPCodec.encodeAck(cfg) {
                    let writeErr = POSIXTCPStreamIO.writeAll(fd: clientFD, data: ackPacket)
                    if writeErr != 0 {
                        return
                    }
                }
            }
        }
    }
}
#endif

#if canImport(Darwin)
final class LocalBroadcastLoopbackClient: @unchecked Sendable {
    private let host: String
    private let port: UInt16
    private let sendQueue = DispatchQueue(label: "com.doudizhucounter.posixtcp.send", qos: .userInitiated)
    private let probeQueue = DispatchQueue(label: "com.doudizhucounter.posixtcp.probe", qos: .userInitiated)
    private let lock = NSLock()

    private var socketFD: Int32 = -1
    private var targetAddr: sockaddr_in
    var onConfigUpdated: (@Sendable (BroadcastSessionConfig) -> Void)?

    init(host: String = "127.0.0.1", port: UInt16 = SharedBroadcastBridge.defaultLoopbackPort) {
        self.host = host
        self.port = port
        self.targetAddr = Self.makeIPv4LoopbackAddress(port: port)
    }

    deinit {
        close()
    }

    private static func makeIPv4LoopbackAddress(port: UInt16) -> sockaddr_in {
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr = in_addr(s_addr: UInt32(0x7f00_0001).bigEndian)
        return addr
    }

    func close() {
        lock.lock()
        let fd = socketFD
        socketFD = -1
        lock.unlock()
        if fd >= 0 {
            _ = Darwin.shutdown(fd, SHUT_RDWR)
            Darwin.close(fd)
        }
    }

    private static func connectTCPWithTimeout(
        addr: sockaddr_in,
        host: String,
        port: UInt16,
        timeoutInterval: TimeInterval
    ) -> Result<Int32, NSError> {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else {
            let err = errno
            return .failure(NSError(
                domain: NSPOSIXErrorDomain,
                code: Int(err),
                userInfo: [NSLocalizedDescriptionKey: "POSIX TCP socket() 失败 errno=\(err) (\(String(cString: strerror(err))))"]
            ))
        }

        POSIXTCPStreamIO.configureTimeouts(fd: fd, timeoutSeconds: timeoutInterval)
        let origFlags = Darwin.fcntl(fd, F_GETFL, 0)
        if origFlags >= 0 {
            _ = Darwin.fcntl(fd, F_SETFL, origFlags | O_NONBLOCK)
        }

        var dest = addr
        let connRes = withUnsafePointer(to: &dest) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
                Darwin.connect(fd, saPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }

        if connRes != 0 {
            let connErr = errno
            if connErr != EINPROGRESS {
                Darwin.close(fd)
                return .failure(NSError(
                    domain: NSPOSIXErrorDomain,
                    code: Int(connErr),
                    userInfo: [NSLocalizedDescriptionKey: "POSIX TCP connect(\(host):\(port)) 失败 errno=\(connErr) (\(String(cString: strerror(connErr))))"]
                ))
            }

            var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
            let timeoutMs = Int32(max(50, (timeoutInterval * 1000.0).rounded()))
            var pollRes: Int32 = -1
            repeat {
                pollRes = Darwin.poll(&pfd, 1, timeoutMs)
            } while pollRes < 0 && errno == EINTR

            if pollRes == 0 {
                Darwin.close(fd)
                return .failure(NSError(
                    domain: NSPOSIXErrorDomain,
                    code: Int(ETIMEDOUT),
                    userInfo: [NSLocalizedDescriptionKey: "POSIX TCP connect(\(host):\(port)) 超时(\(String(format: "%.2f", timeoutInterval))s)"]
                ))
            } else if pollRes < 0 {
                let perr = errno
                Darwin.close(fd)
                return .failure(NSError(
                    domain: NSPOSIXErrorDomain,
                    code: Int(perr),
                    userInfo: [NSLocalizedDescriptionKey: "POSIX TCP poll(\(host):\(port)) 失败 errno=\(perr) (\(String(cString: strerror(perr))))"]
                ))
            }

            var soErr: Int32 = 0
            var soLen = socklen_t(MemoryLayout<Int32>.size)
            _ = Darwin.getsockopt(fd, SOL_SOCKET, SO_ERROR, &soErr, &soLen)
            if soErr != 0 {
                Darwin.close(fd)
                return .failure(NSError(
                    domain: NSPOSIXErrorDomain,
                    code: Int(soErr),
                    userInfo: [NSLocalizedDescriptionKey: "POSIX TCP connect(\(host):\(port)) 拒收 errno=\(soErr) (\(String(cString: strerror(soErr))))"]
                ))
            }
        }

        if origFlags >= 0 {
            _ = Darwin.fcntl(fd, F_SETFL, origFlags & ~O_NONBLOCK)
        }
        POSIXTCPStreamIO.configureTimeouts(fd: fd, timeoutSeconds: timeoutInterval)
        return .success(fd)
    }

    private static func sendFrameAndReadAck(
        fd: Int32,
        frameData: Data,
        host: String,
        port: UInt16
    ) -> Result<BroadcastSessionConfig, NSError> {
        let sendErr = POSIXTCPStreamIO.writeAll(fd: fd, data: frameData)
        if sendErr != 0 {
            return .failure(NSError(
                domain: NSPOSIXErrorDomain,
                code: Int(sendErr),
                userInfo: [NSLocalizedDescriptionKey: "POSIX TCP send(\(host):\(port)) 失败 errno=\(sendErr) (\(String(cString: strerror(sendErr))))"]
            ))
        }

        switch POSIXTCPStreamIO.readExact(fd: fd, length: 4) {
        case .timeout:
            return .failure(NSError(
                domain: NSPOSIXErrorDomain,
                code: Int(ETIMEDOUT),
                userInfo: [NSLocalizedDescriptionKey: "POSIX TCP 等待 ACK 头超时"]
            ))
        case .eof:
            return .failure(NSError(
                domain: NSPOSIXErrorDomain,
                code: Int(ECONNRESET),
                userInfo: [NSLocalizedDescriptionKey: "POSIX TCP 服务端断开连接(EOF)"]
            ))
        case .error(let err):
            return .failure(NSError(
                domain: NSPOSIXErrorDomain,
                code: Int(err),
                userInfo: [NSLocalizedDescriptionKey: "POSIX TCP recv() 失败 errno=\(err) (\(String(cString: strerror(err))))"]
            ))
        case .data(let hdr):
            guard let ackLenU32 = BroadcastTCPCodec.decodeUInt32BigEndian(hdr),
                  ackLenU32 > 0,
                  Int(ackLenU32) <= BroadcastTCPCodec.maxAckBodyBytes else {
                return .failure(NSError(
                    domain: "LocalBroadcastLoopbackClient.POSIXTCP",
                    code: -2,
                    userInfo: [NSLocalizedDescriptionKey: "收到无效 TCP ACK 长度头"]
                ))
            }
            switch POSIXTCPStreamIO.readExact(fd: fd, length: Int(ackLenU32)) {
            case .data(let body):
                guard let cfg = try? BroadcastTCPCodec.decodeAckBody(body) else {
                    return .failure(NSError(
                        domain: "LocalBroadcastLoopbackClient.POSIXTCP",
                        code: -3,
                        userInfo: [NSLocalizedDescriptionKey: "TCP ACK 配置解码失败(len=\(body.count))"]
                    ))
                }
                return .success(cfg)
            case .timeout:
                return .failure(NSError(
                    domain: NSPOSIXErrorDomain,
                    code: Int(ETIMEDOUT),
                    userInfo: [NSLocalizedDescriptionKey: "POSIX TCP 等待 ACK 正文超时"]
                ))
            case .eof:
                return .failure(NSError(
                    domain: NSPOSIXErrorDomain,
                    code: Int(ECONNRESET),
                    userInfo: [NSLocalizedDescriptionKey: "POSIX TCP 读取 ACK 时断开(EOF)"]
                ))
            case .error(let err):
                return .failure(NSError(
                    domain: NSPOSIXErrorDomain,
                    code: Int(err),
                    userInfo: [NSLocalizedDescriptionKey: "POSIX TCP recv() 失败 errno=\(err) (\(String(cString: strerror(err))))"]
                ))
            }
        }
    }

    func send(
        envelope: BroadcastWireEnvelope,
        jpegData: Data? = nil,
        timeoutInterval: TimeInterval = 0.3,
        completion: (@Sendable (Result<Void, Error>) -> Void)? = nil
    ) {
        let frameData: Data
        do {
            frameData = try BroadcastTCPCodec.encodeFrame(envelope: envelope, jpegData: jpegData)
        } catch {
            completion?(.failure(error))
            return
        }

        let hostCopy = host
        let portCopy = port
        let addrCopy = targetAddr
        sendQueue.async { [weak self] in
            guard let self else { return }

            self.lock.lock()
            var existingFD = self.socketFD
            self.lock.unlock()

            if existingFD >= 0 {
                POSIXTCPStreamIO.configureTimeouts(fd: existingFD, timeoutSeconds: timeoutInterval)
                switch Self.sendFrameAndReadAck(fd: existingFD, frameData: frameData, host: hostCopy, port: portCopy) {
                case .success(let cfg):
                    self.onConfigUpdated?(cfg)
                    completion?(.success(()))
                    return
                case .failure:
                    // 旧连接断开时主动丢弃并尝试重连一次
                    self.lock.lock()
                    if self.socketFD == existingFD {
                        self.socketFD = -1
                    }
                    self.lock.unlock()
                    _ = Darwin.shutdown(existingFD, SHUT_RDWR)
                    Darwin.close(existingFD)
                    existingFD = -1
                }
            }

            switch Self.connectTCPWithTimeout(addr: addrCopy, host: hostCopy, port: portCopy, timeoutInterval: timeoutInterval) {
            case .failure(let err):
                completion?(.failure(err))
            case .success(let newFD):
                self.lock.lock()
                let old = self.socketFD
                self.socketFD = newFD
                self.lock.unlock()
                if old >= 0 && old != newFD {
                    Darwin.close(old)
                }

                switch Self.sendFrameAndReadAck(fd: newFD, frameData: frameData, host: hostCopy, port: portCopy) {
                case .success(let cfg):
                    self.onConfigUpdated?(cfg)
                    completion?(.success(()))
                case .failure(let err):
                    self.lock.lock()
                    if self.socketFD == newFD {
                        self.socketFD = -1
                    }
                    self.lock.unlock()
                    _ = Darwin.shutdown(newFD, SHUT_RDWR)
                    Darwin.close(newFD)
                    completion?(.failure(err))
                }
            }
        }
    }

    func sendStartupProbeWithRetries(
        envelope: BroadcastWireEnvelope,
        maxAttempts: Int = 3,
        timeoutInterval: TimeInterval = 0.6,
        retryDelaySeconds: TimeInterval = 0.2,
        completion: @escaping @Sendable (Result<BroadcastSessionConfig, Error>) -> Void
    ) {
        let frameData: Data
        do {
            frameData = try BroadcastTCPCodec.encodeFrame(envelope: envelope, jpegData: nil)
        } catch {
            completion(.failure(error))
            return
        }
        let clampedAttempts = max(1, maxAttempts)
        let addrCopy = targetAddr
        let hostCopy = host
        let portCopy = port

        probeQueue.async {
            var attemptErrors: [String] = []
            var lastErr = NSError(
                domain: NSPOSIXErrorDomain,
                code: Int(ETIMEDOUT),
                userInfo: [NSLocalizedDescriptionKey: "未收到 TCP ACK"]
            )

            for attempt in 1...clampedAttempts {
                switch Self.connectTCPWithTimeout(addr: addrCopy, host: hostCopy, port: portCopy, timeoutInterval: timeoutInterval) {
                case .failure(let err):
                    lastErr = err
                    attemptErrors.append("第\(attempt)次[errno=\(err.code)] \(err.localizedDescription)")
                case .success(let probeFD):
                    let ackResult = Self.sendFrameAndReadAck(fd: probeFD, frameData: frameData, host: hostCopy, port: portCopy)
                    _ = Darwin.shutdown(probeFD, SHUT_RDWR)
                    Darwin.close(probeFD)
                    switch ackResult {
                    case .success(let cfg):
                        completion(.success(cfg))
                        return
                    case .failure(let err):
                        lastErr = err
                        attemptErrors.append("第\(attempt)次[errno=\(err.code)] \(err.localizedDescription)")
                    }
                }
                if attempt < clampedAttempts {
                    Thread.sleep(forTimeInterval: retryDelaySeconds)
                }
            }

            let summary = "POSIX TCP(127.0.0.1:\(portCopy)) 连续重试 \(clampedAttempts) 次均失败：\n" + attemptErrors.joined(separator: "\n")
            let wrapped = NSError(
                domain: lastErr.domain,
                code: lastErr.code,
                userInfo: [
                    NSLocalizedDescriptionKey: summary,
                    NSUnderlyingErrorKey: lastErr,
                ]
            )
            completion(.failure(wrapped))
        }
    }
}
#endif
