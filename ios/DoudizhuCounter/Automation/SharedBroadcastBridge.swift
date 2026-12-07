//
// SharedBroadcastBridge.swift
// DoudizhuCounterCore (v2.1.3 - IPv4 UDP 127.0.0.1:18999 主通道 + App Group 备用跨进程通信桥)
//
import Foundation
#if canImport(Network)
import Network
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
        targetFPS: Double = 3.5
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
            engineVersion: "broadcast-ext-udp-v2.1.3",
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
            visionSourceTag: "[Vision:ExtUDP]"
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
    private var darwinObserverToken: UnsafeMutableRawPointer?
    let isAppGroupAvailable: Bool
    let appGroupDiagnosticDetail: String

    static func checkAppGroupAvailability() -> (available: Bool, detail: String) {
        if let containerURL = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupIdentifier) {
            return (true, "App Group 容器可用（\(containerURL.lastPathComponent)）")
        }
        return (
            false,
            "App Group 不可用（免费签名已剥离组权限），主通道：UDP 127.0.0.1:\(defaultLoopbackPort)"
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
        #if os(iOS)
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        CFNotificationCenterPostNotification(
            center,
            CFNotificationName(Self.darwinNotificationName as CFString),
            nil,
            nil,
            true
        )
        #endif
    }

    #if os(iOS)
    func registerDarwinObserver(callback: @escaping @Sendable () -> Void) {
        lock.lock()
        if darwinObserverToken != nil {
            lock.unlock()
            return
        }
        let box = DarwinCallbackBox(callback: callback)
        let retained = Unmanaged.passRetained(box).toOpaque()
        darwinObserverToken = retained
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
            Self.darwinNotificationName as CFString,
            nil,
            .deliverImmediately
        )
    }

    func unregisterDarwinObserver() {
        lock.lock()
        guard let token = darwinObserverToken else {
            lock.unlock()
            return
        }
        darwinObserverToken = nil
        lock.unlock()
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        CFNotificationCenterRemoveObserver(
            center,
            token,
            CFNotificationName(Self.darwinNotificationName as CFString),
            nil
        )
        Unmanaged<DarwinCallbackBox>.fromOpaque(token).release()
    }
    #endif
}

private final class DarwinCallbackBox {
    let callback: @Sendable () -> Void
    init(callback: @escaping @Sendable () -> Void) {
        self.callback = callback
    }
}

#if canImport(Network) && !EXTENSION_LIGHTWEIGHT_VISION
final class LocalBroadcastLoopbackServer: @unchecked Sendable {
    private let requestedPort: UInt16
    private let configProvider: @Sendable () -> BroadcastSessionConfig
    private let onEnvelopeReceived: @Sendable (BroadcastWireEnvelope) -> Void
    private let onStateChanged: (@Sendable (String, Bool) -> Void)?
    private let queue = DispatchQueue(label: "com.doudizhucounter.udp.server", qos: .userInitiated)
    private let lock = NSLock()

    private var listener: NWListener?
    private var activeConnections: [ObjectIdentifier: NWConnection] = [:]
    private var shouldBeRunning: Bool = false
    private(set) var isListening: Bool = false
    private(set) var boundPort: UInt16 = 0
    private(set) var statusDescription: String = "UDP 未启动"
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
        if listener != nil && isListening {
            lock.unlock()
            return
        }
        startListenerLocked()
        lock.unlock()
    }

    func ensureRunning() {
        lock.lock()
        guard shouldBeRunning else {
            lock.unlock()
            return
        }
        if listener == nil || !isListening {
            startListenerLocked()
        }
        lock.unlock()
    }

    func stop() {
        lock.lock()
        shouldBeRunning = false
        listener?.stateUpdateHandler = nil
        listener?.newConnectionHandler = nil
        listener?.cancel()
        listener = nil
        let conns = Array(activeConnections.values)
        activeConnections.removeAll()
        isListening = false
        boundPort = 0
        statusDescription = "UDP 已停止"
        lock.unlock()
        for c in conns {
            c.cancel()
        }
    }

    private func startListenerLocked() {
        listener?.stateUpdateHandler = nil
        listener?.newConnectionHandler = nil
        listener?.cancel()
        listener = nil
        let oldConns = Array(activeConnections.values)
        activeConnections.removeAll()
        for c in oldConns {
            c.cancel()
        }
        isListening = false

        let params = NWParameters.udp
        params.allowLocalEndpointReuse = true
        let endpointPort: NWEndpoint.Port = (requestedPort == 0)
            ? .any
            : (NWEndpoint.Port(rawValue: requestedPort) ?? .any)
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: endpointPort)

        do {
            let newListener = try NWListener(using: params)
            newListener.stateUpdateHandler = { [weak self] state in
                self?.handleListenerState(state, expectedListener: newListener)
            }
            newListener.newConnectionHandler = { [weak self] connection in
                self?.handleIncomingUDPConnection(connection)
            }
            listener = newListener
            statusDescription = "正在绑定 UDP 127.0.0.1:\(requestedPort == 0 ? "自动" : String(requestedPort))"
            newListener.start(queue: queue)
        } catch {
            isListening = false
            lastErrorDescription = error.localizedDescription
            statusDescription = "UDP 监听启动失败: \(error.localizedDescription)"
            onStateChanged?(statusDescription, false)
        }
    }

    private func handleListenerState(_ state: NWListener.State, expectedListener: NWListener) {
        lock.lock()
        guard listener === expectedListener else {
            lock.unlock()
            return
        }
        let desc: String
        let ready: Bool
        switch state {
        case .ready:
            let actualPort = expectedListener.port?.rawValue ?? requestedPort
            boundPort = actualPort
            isListening = true
            lastErrorDescription = nil
            desc = "UDP 监听中 127.0.0.1:\(actualPort)"
            ready = true
        case .waiting(let err):
            isListening = false
            lastErrorDescription = err.localizedDescription
            desc = "UDP 等待恢复: \(err.localizedDescription)"
            ready = false
        case .failed(let err):
            isListening = false
            lastErrorDescription = err.localizedDescription
            desc = "UDP 监听失败: \(err.localizedDescription)"
            ready = false
            expectedListener.cancel()
            listener = nil
        case .cancelled:
            isListening = false
            desc = "UDP 已取消"
            ready = false
        default:
            desc = "UDP 初始化中"
            ready = false
        }
        statusDescription = desc
        lock.unlock()
        onStateChanged?(desc, ready)
    }

    private func handleIncomingUDPConnection(_ connection: NWConnection) {
        let key = ObjectIdentifier(connection)
        lock.lock()
        // 清理过老连接句柄避免长期堆积
        if activeConnections.count > 16, let firstKey = activeConnections.keys.first {
            let stale = activeConnections.removeValue(forKey: firstKey)
            stale?.cancel()
        }
        activeConnections[key] = connection
        lock.unlock()

        connection.stateUpdateHandler = { [weak self] state in
            if case .failed = state {
                self?.removeConnection(key: key, connection: connection)
            } else if case .cancelled = state {
                self?.removeConnection(key: key, connection: connection)
            }
        }
        connection.start(queue: queue)
        receiveNextDatagram(on: connection, key: key)
    }

    private func removeConnection(key: ObjectIdentifier, connection: NWConnection) {
        lock.lock()
        activeConnections.removeValue(forKey: key)
        lock.unlock()
        connection.cancel()
    }

    private func receiveNextDatagram(on connection: NWConnection, key: ObjectIdentifier) {
        connection.receiveMessage { [weak self] data, _, _, error in
            guard let self else {
                connection.cancel()
                return
            }
            if error != nil {
                self.removeConnection(key: key, connection: connection)
                return
            }
            if let data, !data.isEmpty,
               let envelope = try? JSONDecoder().decode(BroadcastWireEnvelope.self, from: data) {
                self.lock.lock()
                self.receivedPacketCount += 1
                self.lock.unlock()
                self.onEnvelopeReceived(envelope)

                let cfg = self.configProvider()
                if let ackData = try? JSONEncoder().encode(cfg) {
                    connection.send(content: ackData, completion: .contentProcessed { _ in })
                }
            }
            self.receiveNextDatagram(on: connection, key: key)
        }
    }
}
#endif

#if canImport(Network)
final class LocalBroadcastLoopbackClient: @unchecked Sendable {
    private let host: String
    private let port: UInt16
    private let queue = DispatchQueue(label: "com.doudizhucounter.udp.client", qos: .userInitiated)
    private let stateLock = NSLock()

    private var connection: NWConnection?
    private var latestAckConfig: BroadcastSessionConfig?
    private var lastConnectionError: NSError?
    private var pendingAckWaiters: [(Int, (Result<BroadcastSessionConfig, Error>) -> Void)] = []
    private var nextWaiterId: Int = 0
    var onConfigUpdated: (@Sendable (BroadcastSessionConfig) -> Void)?

    init(host: String = "127.0.0.1", port: UInt16 = SharedBroadcastBridge.defaultLoopbackPort) {
        self.host = host
        self.port = port
    }

    deinit {
        close()
    }

    func close() {
        stateLock.lock()
        let old = connection
        connection = nil
        let waiters = pendingAckWaiters
        pendingAckWaiters.removeAll()
        stateLock.unlock()

        old?.stateUpdateHandler = nil
        old?.cancel()

        let closedErr = NSError(
            domain: "LocalBroadcastLoopbackClient.UDP",
            code: -999,
            userInfo: [NSLocalizedDescriptionKey: "UDP 客户端已关闭"]
        )
        for (_, cb) in waiters {
            cb(.failure(closedErr))
        }
    }

    func send(
        envelope: BroadcastWireEnvelope,
        completion: (@Sendable (Result<Void, Error>) -> Void)? = nil
    ) {
        guard let data = try? JSONEncoder().encode(envelope) else {
            completion?(.failure(NSError(
                domain: "LocalBroadcastLoopbackClient.UDP",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: "UDP 报文 JSON 编码失败"]
            )))
            return
        }

        let conn = ensureConnection()
        stateLock.lock()
        let cachedErr = lastConnectionError
        stateLock.unlock()
        if let cachedErr {
            completion?(.failure(cachedErr))
            return
        }

        conn.send(content: data, completion: .contentProcessed { [weak self] nwErr in
            if let nwErr {
                let nsErr = Self.wrapNWError(nwErr, context: "UDP 发送失败")
                self?.stateLock.lock()
                self?.lastConnectionError = nsErr
                self?.stateLock.unlock()
                completion?(.failure(nsErr))
                return
            }
            completion?(.success(()))
        })
    }

    func sendStartupProbeWithRetries(
        envelope: BroadcastWireEnvelope,
        maxAttempts: Int = 3,
        timeoutInterval: TimeInterval = 0.7,
        retryDelaySeconds: TimeInterval = 0.25,
        completion: @escaping @Sendable (Result<BroadcastSessionConfig, Error>) -> Void
    ) {
        let clampedAttempts = max(1, maxAttempts)
        performProbeAttempt(
            envelope: envelope,
            attempt: 1,
            maxAttempts: clampedAttempts,
            timeoutInterval: timeoutInterval,
            retryDelaySeconds: retryDelaySeconds,
            attemptErrors: [],
            completion: completion
        )
    }

    private func performProbeAttempt(
        envelope: BroadcastWireEnvelope,
        attempt: Int,
        maxAttempts: Int,
        timeoutInterval: TimeInterval,
        retryDelaySeconds: TimeInterval,
        attemptErrors: [String],
        completion: @escaping @Sendable (Result<BroadcastSessionConfig, Error>) -> Void
    ) {
        resetConnection()
        guard let data = try? JSONEncoder().encode(envelope) else {
            completion(.failure(NSError(
                domain: "LocalBroadcastLoopbackClient.UDP",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: "UDP 启动包编码失败"]
            )))
            return
        }

        let conn = ensureConnection()
        let finishedLock = NSLock()
        var didCompleteAttempt = false

        let waiterId: Int = {
            stateLock.lock()
            nextWaiterId += 1
            let wid = nextWaiterId
            pendingAckWaiters.append((wid, { result in
                finishedLock.lock()
                if didCompleteAttempt {
                    finishedLock.unlock()
                    return
                }
                didCompleteAttempt = true
                finishedLock.unlock()

                switch result {
                case .success(let cfg):
                    completion(.success(cfg))
                case .failure(let err):
                    handleAttemptFailure(err)
                }
            }))
            stateLock.unlock()
            return wid
        }()

        func handleAttemptFailure(_ err: Error) {
            let nsErr = err as NSError
            let entry = "第\(attempt)次[\(nsErr.domain):\(nsErr.code)] \(nsErr.localizedDescription)"
            let nextErrors = attemptErrors + [entry]
            if attempt >= maxAttempts {
                let message = "UDP(127.0.0.1:\(port)) 启动探测连续重试 \(maxAttempts) 次均失败：\n" + nextErrors.joined(separator: "\n")
                let wrapped = NSError(
                    domain: nsErr.domain,
                    code: nsErr.code,
                    userInfo: [
                        NSLocalizedDescriptionKey: message,
                        NSUnderlyingErrorKey: nsErr,
                    ]
                )
                completion(.failure(wrapped))
                return
            }
            queue.asyncAfter(deadline: .now() + retryDelaySeconds) { [weak self] in
                self?.performProbeAttempt(
                    envelope: envelope,
                    attempt: attempt + 1,
                    maxAttempts: maxAttempts,
                    timeoutInterval: timeoutInterval,
                    retryDelaySeconds: retryDelaySeconds,
                    attemptErrors: nextErrors,
                    completion: completion
                )
            }
        }

        conn.send(content: data, completion: .contentProcessed { [weak self] nwErr in
            guard let self, let nwErr else { return }
            let nsErr = Self.wrapNWError(nwErr, context: "UDP 启动包发送异常")
            self.failWaiter(id: waiterId, error: nsErr)
        })

        queue.asyncAfter(deadline: .now() + timeoutInterval) { [weak self] in
            guard let self else { return }
            self.stateLock.lock()
            let connErr = self.lastConnectionError
            self.stateLock.unlock()
            let timeoutErr = connErr ?? NSError(
                domain: "LocalBroadcastLoopbackClient.UDP",
                code: -1001,
                userInfo: [NSLocalizedDescriptionKey: "未收到主 App UDP(127.0.0.1:\(self.port)) 回包 ACK（超时 \(timeoutInterval)s）"]
            )
            self.failWaiter(id: waiterId, error: timeoutErr)
        }
    }

    private func failWaiter(id: Int, error: Error) {
        stateLock.lock()
        guard let idx = pendingAckWaiters.firstIndex(where: { $0.0 == id }) else {
            stateLock.unlock()
            return
        }
        let cb = pendingAckWaiters.remove(at: idx).1
        stateLock.unlock()
        cb(.failure(error))
    }

    private func resetConnection() {
        stateLock.lock()
        let old = connection
        connection = nil
        lastConnectionError = nil
        stateLock.unlock()
        old?.stateUpdateHandler = nil
        old?.cancel()
    }

    private func ensureConnection() -> NWConnection {
        stateLock.lock()
        if let existing = connection {
            stateLock.unlock()
            return existing
        }
        let nwHost = NWEndpoint.Host(host)
        let nwPort = NWEndpoint.Port(rawValue: port) ?? NWEndpoint.Port(rawValue: SharedBroadcastBridge.defaultLoopbackPort)!
        let params = NWParameters.udp
        params.allowLocalEndpointReuse = true
        let newConn = NWConnection(host: nwHost, port: nwPort, using: params)
        lastConnectionError = nil
        newConn.stateUpdateHandler = { [weak self] state in
            self?.handleConnectionState(state, expected: newConn)
        }
        connection = newConn
        stateLock.unlock()

        newConn.start(queue: queue)
        receiveAckLoop(on: newConn)
        return newConn
    }

    private func handleConnectionState(_ state: NWConnection.State, expected: NWConnection) {
        switch state {
        case .failed(let err):
            let wrapped = Self.wrapNWError(err, context: "NWConnection(.udp) failed")
            stateLock.lock()
            if connection === expected {
                lastConnectionError = wrapped
                let waiters = pendingAckWaiters
                pendingAckWaiters.removeAll()
                stateLock.unlock()
                for (_, cb) in waiters {
                    cb(.failure(wrapped))
                }
            } else {
                stateLock.unlock()
            }
        case .waiting(let err):
            let wrapped = Self.wrapNWError(err, context: "NWConnection(.udp) waiting")
            stateLock.lock()
            if connection === expected {
                lastConnectionError = wrapped
            }
            stateLock.unlock()
        case .ready:
            stateLock.lock()
            if connection === expected {
                lastConnectionError = nil
            }
            stateLock.unlock()
        default:
            break
        }
    }

    private func receiveAckLoop(on conn: NWConnection) {
        conn.receiveMessage { [weak self] data, _, _, error in
            guard let self else { return }
            if let error {
                let wrapped = Self.wrapNWError(error, context: "UDP 接收 ACK 失败")
                self.stateLock.lock()
                if self.connection === conn {
                    self.lastConnectionError = wrapped
                    let waiters = self.pendingAckWaiters
                    self.pendingAckWaiters.removeAll()
                    self.stateLock.unlock()
                    for (_, cb) in waiters {
                        cb(.failure(wrapped))
                    }
                } else {
                    self.stateLock.unlock()
                }
                return
            }

            if let data, !data.isEmpty,
               let cfg = try? JSONDecoder().decode(BroadcastSessionConfig.self, from: data) {
                self.stateLock.lock()
                self.latestAckConfig = cfg
                self.lastConnectionError = nil
                let waiters = self.pendingAckWaiters
                self.pendingAckWaiters.removeAll()
                self.stateLock.unlock()

                self.onConfigUpdated?(cfg)
                for (_, cb) in waiters {
                    cb(.success(cfg))
                }
            }

            self.stateLock.lock()
            let stillActive = (self.connection === conn)
            self.stateLock.unlock()
            if stillActive {
                self.receiveAckLoop(on: conn)
            }
        }
    }

    private static func wrapNWError(_ error: NWError, context: String) -> NSError {
        switch error {
        case .posix(let code):
            return NSError(
                domain: NSPOSIXErrorDomain,
                code: Int(code.rawValue),
                userInfo: [NSLocalizedDescriptionKey: "\(context): POSIX(\(code.rawValue)) \(error.localizedDescription)"]
            )
        case .dns(let dnsCode):
            return NSError(
                domain: "NWError.DNS",
                code: Int(dnsCode),
                userInfo: [NSLocalizedDescriptionKey: "\(context): DNS(\(dnsCode)) \(error.localizedDescription)"]
            )
        case .tls(let osStatus):
            return NSError(
                domain: "NWError.TLS",
                code: Int(osStatus),
                userInfo: [NSLocalizedDescriptionKey: "\(context): TLS(\(osStatus)) \(error.localizedDescription)"]
            )
        @unknown default:
            return NSError(
                domain: "NWError.Unknown",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: "\(context): \(error.localizedDescription)"]
            )
        }
    }
}
#endif
