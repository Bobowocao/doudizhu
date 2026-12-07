//
// SharedBroadcastBridge.swift
// DoudizhuCounterCore (v2.1.5 - Darwin 探针 + 底层 POSIX BSD UDP Socket 127.0.0.1:18999 主通道 + App Group 备用)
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
            engineVersion: "broadcast-ext-posix-udp-v2.1.4",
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
            visionSourceTag: "[Vision:ExtPOSIXUDP]"
        )
    }
}

struct BroadcastWireEnvelope: Codable, Equatable, Sendable {
    let heartbeat: BroadcastHeartbeat
    let payload: BroadcastRecognitionPayload?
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
            "App Group 不可用（免费签名已剥离组权限），主通道：POSIX UDP 127.0.0.1:\(defaultLoopbackPort)"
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

#if canImport(Darwin) && !EXTENSION_LIGHTWEIGHT_VISION
final class LocalBroadcastLoopbackServer: @unchecked Sendable {
    private let requestedPort: UInt16
    private let configProvider: @Sendable () -> BroadcastSessionConfig
    private let onEnvelopeReceived: @Sendable (BroadcastWireEnvelope) -> Void
    private let onStateChanged: (@Sendable (String, Bool) -> Void)?
    private let recvQueue = DispatchQueue(label: "com.doudizhucounter.posixudp.server", qos: .userInitiated)
    private let lock = NSLock()

    private var serverFD: Int32 = -1
    private var shouldBeRunning: Bool = false
    private(set) var isListening: Bool = false
    private(set) var boundPort: UInt16 = 0
    private(set) var statusDescription: String = "POSIX UDP 未启动"
    private(set) var lastErrorDescription: String? = nil
    private(set) var receivedPacketCount: Int = 0

    init(
        port: UInt16 = SharedBroadcastBridge.defaultLoopbackPort,
        configProvider: @escaping @Sendable () -> BroadcastSessionConfig,
        onEnvelopeReceived: @escaping @Sendable (BroadcastWireEnvelope) -> Void,
        onStateChanged: (@Sendable (String, Bool) -> Void)? = nil
    ) {
        self.requestedPort = port
        self.configProvider = configProvider
        self.onEnvelopeReceived = onEnvelopeReceived
        self.onStateChanged = onStateChanged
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
        isListening = false
        boundPort = 0
        statusDescription = "POSIX UDP 已停止"
        lock.unlock()
        if oldFD >= 0 {
            Darwin.close(oldFD)
        }
    }

    private func startSocketLocked() {
        if serverFD >= 0 {
            Darwin.close(serverFD)
            serverFD = -1
        }
        isListening = false

        let fd = Darwin.socket(AF_INET, SOCK_DGRAM, 0)
        guard fd >= 0 else {
            let err = errno
            let msg = "POSIX socket() 失败 errno=\(err) (\(String(cString: strerror(err))))"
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
            let msg = "POSIX bind(127.0.0.1:\(requestedPort)) 失败 errno=\(err) (\(String(cString: strerror(err))))"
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
        statusDescription = "POSIX UDP 监听中 127.0.0.1:\(actualPort)"
        let snapshotDesc = statusDescription
        onStateChanged?(snapshotDesc, true)

        recvQueue.async { [weak self] in
            self?.runReceiveLoop(expectedFD: fd)
        }
    }

    private func runReceiveLoop(expectedFD fd: Int32) {
        var buffer = [UInt8](repeating: 0, count: 32_768)
        while true {
            lock.lock()
            let active = shouldBeRunning && (serverFD == fd)
            lock.unlock()
            if !active { break }

            var senderAddr = sockaddr_in()
            var senderLen = socklen_t(MemoryLayout<sockaddr_in>.size)
            let bytesRead = withUnsafeMutablePointer(to: &senderAddr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
                    buffer.withUnsafeMutableBytes { rawBuf in
                        Darwin.recvfrom(fd, rawBuf.baseAddress, rawBuf.count, 0, saPtr, &senderLen)
                    }
                }
            }

            if bytesRead < 0 {
                let err = errno
                if err == EAGAIN || err == EWOULDBLOCK || err == EINTR {
                    continue
                }
                lock.lock()
                let wasRunning = shouldBeRunning && (serverFD == fd)
                if wasRunning {
                    isListening = false
                    let msg = "POSIX recvfrom 错误 errno=\(err) (\(String(cString: strerror(err))))"
                    lastErrorDescription = msg
                    statusDescription = msg
                    onStateChanged?(msg, false)
                }
                lock.unlock()
                break
            }

            guard bytesRead > 0 else { continue }
            let packetData = Data(buffer[0..<bytesRead])
            if let envelope = try? JSONDecoder().decode(BroadcastWireEnvelope.self, from: packetData) {
                lock.lock()
                receivedPacketCount += 1
                lock.unlock()
                onEnvelopeReceived(envelope)

                let cfg = configProvider()
                if let ackData = try? JSONEncoder().encode(cfg) {
                    _ = ackData.withUnsafeBytes { ackRaw in
                        withUnsafePointer(to: &senderAddr) { ptr in
                            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
                                Darwin.sendto(fd, ackRaw.baseAddress, ackData.count, 0, saPtr, senderLen)
                            }
                        }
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
    private let probeQueue = DispatchQueue(label: "com.doudizhucounter.posixudp.probe", qos: .userInitiated)
    private let ackQueue = DispatchQueue(label: "com.doudizhucounter.posixudp.ack", qos: .userInitiated)
    private let lock = NSLock()

    private var socketFD: Int32 = -1
    private var ackReadSource: DispatchSourceRead?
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
        let source = ackReadSource
        ackReadSource = nil
        let fd = socketFD
        socketFD = -1
        lock.unlock()

        if let source {
            source.cancel() // cancelHandler will close fd safely
        } else if fd >= 0 {
            Darwin.close(fd)
        }
    }

    private func ensureSocketLocked() -> Result<Int32, NSError> {
        if socketFD >= 0 {
            return .success(socketFD)
        }
        let fd = Darwin.socket(AF_INET, SOCK_DGRAM, 0)
        guard fd >= 0 else {
            let err = errno
            return .failure(NSError(
                domain: NSPOSIXErrorDomain,
                code: Int(err),
                userInfo: [NSLocalizedDescriptionKey: "POSIX socket() 创建失败 errno=\(err) (\(String(cString: strerror(err))))"]
            ))
        }
        var yes: Int32 = 1
        _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))
        let flags = Darwin.fcntl(fd, F_GETFL, 0)
        if flags >= 0 {
            _ = Darwin.fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        }

        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: ackQueue)
        source.setEventHandler { [weak self] in
            self?.drainIncomingAck(fd: fd)
        }
        source.setCancelHandler {
            Darwin.close(fd)
        }
        socketFD = fd
        ackReadSource = source
        source.resume()
        return .success(fd)
    }

    private func drainIncomingAck(fd: Int32) {
        var buf = [UInt8](repeating: 0, count: 4096)
        while true {
            let n = buf.withUnsafeMutableBytes { rawPtr in
                Darwin.recv(fd, rawPtr.baseAddress, rawPtr.count, MSG_DONTWAIT)
            }
            if n <= 0 { break }
            let ackData = Data(buf[0..<n])
            if let cfg = try? JSONDecoder().decode(BroadcastSessionConfig.self, from: ackData) {
                onConfigUpdated?(cfg)
            }
        }
    }

    func send(
        envelope: BroadcastWireEnvelope,
        completion: (@Sendable (Result<Void, Error>) -> Void)? = nil
    ) {
        guard let data = try? JSONEncoder().encode(envelope) else {
            completion?(.failure(NSError(
                domain: "LocalBroadcastLoopbackClient.POSIXUDP",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: "UDP 报文 JSON 编码失败"]
            )))
            return
        }

        lock.lock()
        let fdResult = ensureSocketLocked()
        var addrCopy = targetAddr
        lock.unlock()

        switch fdResult {
        case .failure(let err):
            completion?(.failure(err))
        case .success(let fd):
            let sent = data.withUnsafeBytes { rawPtr in
                withUnsafePointer(to: &addrCopy) { ptr in
                    ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
                        Darwin.sendto(fd, rawPtr.baseAddress, data.count, 0, saPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
                    }
                }
            }
            if sent < 0 {
                let err = errno
                let nsErr = NSError(
                    domain: NSPOSIXErrorDomain,
                    code: Int(err),
                    userInfo: [NSLocalizedDescriptionKey: "POSIX sendto(\(host):\(port)) 失败 errno=\(err) (\(String(cString: strerror(err))))"]
                )
                completion?(.failure(nsErr))
                return
            }
            completion?(.success(()))
        }
    }

    func sendStartupProbeWithRetries(
        envelope: BroadcastWireEnvelope,
        maxAttempts: Int = 3,
        timeoutInterval: TimeInterval = 0.6,
        retryDelaySeconds: TimeInterval = 0.2,
        completion: @escaping @Sendable (Result<BroadcastSessionConfig, Error>) -> Void
    ) {
        guard let data = try? JSONEncoder().encode(envelope) else {
            completion(.failure(NSError(
                domain: "LocalBroadcastLoopbackClient.POSIXUDP",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: "UDP 启动包编码失败"]
            )))
            return
        }
        let clampedAttempts = max(1, maxAttempts)
        let addrCopy = targetAddr
        let portCopy = port

        probeQueue.async {
            var attemptErrors: [String] = []
            var lastErr = NSError(
                domain: NSPOSIXErrorDomain,
                code: Int(ETIMEDOUT),
                userInfo: [NSLocalizedDescriptionKey: "未收到 UDP ACK"]
            )

            for attempt in 1...clampedAttempts {
                let probeFD = Darwin.socket(AF_INET, SOCK_DGRAM, 0)
                if probeFD < 0 {
                    let err = errno
                    lastErr = NSError(
                        domain: NSPOSIXErrorDomain,
                        code: Int(err),
                        userInfo: [NSLocalizedDescriptionKey: "socket() 失败 errno=\(err) (\(String(cString: strerror(err))))"]
                    )
                    attemptErrors.append("第\(attempt)次[errno=\(err)] \(lastErr.localizedDescription)")
                } else {
                    defer { Darwin.close(probeFD) }
                    var yes: Int32 = 1
                    _ = Darwin.setsockopt(probeFD, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))
                    let sec = Int(timeoutInterval)
                    let usec = Int32(max(10_000, (timeoutInterval - Double(sec)) * 1_000_000))
                    var tv = timeval(tv_sec: sec, tv_usec: usec)
                    _ = Darwin.setsockopt(probeFD, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

                    var dest = addrCopy
                    let sent = data.withUnsafeBytes { rawPtr in
                        withUnsafePointer(to: &dest) { ptr in
                            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
                                Darwin.sendto(probeFD, rawPtr.baseAddress, data.count, 0, saPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
                            }
                        }
                    }

                    if sent < 0 {
                        let err = errno
                        lastErr = NSError(
                            domain: NSPOSIXErrorDomain,
                            code: Int(err),
                            userInfo: [NSLocalizedDescriptionKey: "sendto() 返回 \(sent), errno=\(err) (\(String(cString: strerror(err))))"]
                        )
                        attemptErrors.append("第\(attempt)次[sendto errno=\(err)] \(lastErr.localizedDescription)")
                    } else {
                        var ackBuf = [UInt8](repeating: 0, count: 4096)
                        let n = ackBuf.withUnsafeMutableBytes { rawBuf in
                            Darwin.recvfrom(probeFD, rawBuf.baseAddress, rawBuf.count, 0, nil, nil)
                        }
                        if n > 0,
                           let cfg = try? JSONDecoder().decode(BroadcastSessionConfig.self, from: Data(ackBuf[0..<n])) {
                            completion(.success(cfg))
                            return
                        } else if n < 0 {
                            let err = errno
                            lastErr = NSError(
                                domain: NSPOSIXErrorDomain,
                                code: Int(err),
                                userInfo: [NSLocalizedDescriptionKey: "recvfrom() 超时/拒收 errno=\(err) (\(String(cString: strerror(err))))"]
                            )
                            attemptErrors.append("第\(attempt)次[recvfrom errno=\(err)] \(lastErr.localizedDescription)")
                        } else {
                            lastErr = NSError(
                                domain: "LocalBroadcastLoopbackClient.POSIXUDP",
                                code: -2,
                                userInfo: [NSLocalizedDescriptionKey: "收到无效 UDP ACK 数据(len=\(n))"]
                            )
                            attemptErrors.append("第\(attempt)次[\(lastErr.code)] \(lastErr.localizedDescription)")
                        }
                    }
                }
                if attempt < clampedAttempts {
                    Thread.sleep(forTimeInterval: retryDelaySeconds)
                }
            }

            let summary = "POSIX UDP(127.0.0.1:\(portCopy)) 连续重试 \(clampedAttempts) 次均失败：\n" + attemptErrors.joined(separator: "\n")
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
