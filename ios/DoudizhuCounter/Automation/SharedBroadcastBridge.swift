//
// SharedBroadcastBridge.swift
// DoudizhuCounterCore (v2.1.1 - 本地回环 127.0.0.1 主通道 + App Group 备用跨进程通信桥)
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
        isBroadcastActive: Bool = true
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
            engineVersion: "broadcast-ext-template-v2.1.1",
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
            visionSourceTag: "[Vision:ExtLoopback]"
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
            "App Group 不可用（containerURL(\(appGroupIdentifier)) 返回 nil，免费签名已剥离组权限；已切用 127.0.0.1:\(defaultLoopbackPort) 本地回环主通道）"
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
    private let queue = DispatchQueue(label: "com.doudizhucounter.loopback.server", qos: .userInitiated)
    private let lock = NSLock()

    private var listener: NWListener?
    private var shouldBeRunning: Bool = false
    private(set) var isListening: Bool = false
    private(set) var boundPort: UInt16 = 0
    private(set) var statusDescription: String = "未启动"
    private(set) var lastErrorDescription: String? = nil
    private(set) var receivedRequestCount: Int = 0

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
        isListening = false
        boundPort = 0
        statusDescription = "已停止"
        lock.unlock()
    }

    private func startListenerLocked() {
        listener?.stateUpdateHandler = nil
        listener?.newConnectionHandler = nil
        listener?.cancel()
        listener = nil
        isListening = false

        let params = NWParameters.tcp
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
                self?.handleIncomingConnection(connection)
            }
            listener = newListener
            statusDescription = "正在绑定 127.0.0.1:\(requestedPort == 0 ? "自动" : String(requestedPort))"
            newListener.start(queue: queue)
        } catch {
            isListening = false
            lastErrorDescription = error.localizedDescription
            statusDescription = "监听启动失败: \(error.localizedDescription)"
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
            desc = "监听中 127.0.0.1:\(actualPort)"
            ready = true
        case .waiting(let err):
            isListening = false
            lastErrorDescription = err.localizedDescription
            desc = "等待端口恢复: \(err.localizedDescription)"
            ready = false
        case .failed(let err):
            isListening = false
            lastErrorDescription = err.localizedDescription
            desc = "监听失败: \(err.localizedDescription)"
            ready = false
            expectedListener.cancel()
            listener = nil
        case .cancelled:
            isListening = false
            desc = "已取消"
            ready = false
        default:
            desc = "初始化中"
            ready = false
        }
        statusDescription = desc
        lock.unlock()
        onStateChanged?(desc, ready)
    }

    private func handleIncomingConnection(_ connection: NWConnection) {
        connection.start(queue: queue)
        receiveHTTPRequest(on: connection, buffer: Data())
    }

    private func receiveHTTPRequest(on connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] chunk, _, isComplete, error in
            guard let self else {
                connection.cancel()
                return
            }
            if error != nil {
                connection.cancel()
                return
            }
            var nextBuffer = buffer
            if let chunk, !chunk.isEmpty {
                nextBuffer.append(chunk)
            }
            if nextBuffer.count > 262_144 {
                self.sendHTTPResponse(status: "413 Payload Too Large", body: Data(), on: connection)
                return
            }

            if let parsed = Self.extractCompleteHTTPBody(from: nextBuffer) {
                self.processEnvelopeData(parsed, on: connection)
                return
            }
            if isComplete {
                self.sendHTTPResponse(status: "400 Bad Request", body: Data(), on: connection)
                return
            }
            self.receiveHTTPRequest(on: connection, buffer: nextBuffer)
        }
    }

    private func processEnvelopeData(_ bodyData: Data, on connection: NWConnection) {
        if let envelope = try? JSONDecoder().decode(BroadcastWireEnvelope.self, from: bodyData) {
            lock.lock()
            receivedRequestCount += 1
            lock.unlock()
            onEnvelopeReceived(envelope)
            let cfg = configProvider()
            let responseBody = (try? JSONEncoder().encode(cfg)) ?? Data("{}".utf8)
            sendHTTPResponse(status: "200 OK", body: responseBody, on: connection)
        } else {
            let cfg = configProvider()
            let responseBody = (try? JSONEncoder().encode(cfg)) ?? Data("{}".utf8)
            sendHTTPResponse(status: "400 Bad Request", body: responseBody, on: connection)
        }
    }

    private func sendHTTPResponse(status: String, body: Data, on connection: NWConnection) {
        let header = "HTTP/1.1 \(status)\r\nContent-Type: application/json\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        var response = Data(header.utf8)
        response.append(body)
        connection.send(content: response, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    private static func extractCompleteHTTPBody(from buffer: Data) -> Data? {
        let separator = Data("\r\n\r\n".utf8)
        guard let headerEndRange = buffer.range(of: separator) else {
            return nil
        }
        let headerData = buffer[..<headerEndRange.lowerBound]
        guard let headerText = String(data: headerData, encoding: .utf8) else {
            return nil
        }
        var contentLength = 0
        for line in headerText.split(separator: "\r\n") {
            if let colon = line.firstIndex(of: ":") {
                let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                if key == "content-length" {
                    let val = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                    contentLength = max(0, Int(val) ?? 0)
                }
            }
        }
        let bodyStart = headerEndRange.upperBound
        let available = buffer.count - bodyStart
        guard available >= contentLength else {
            return nil
        }
        return Data(buffer[bodyStart..<(bodyStart + contentLength)])
    }
}
#endif

final class LocalBroadcastLoopbackClient: @unchecked Sendable {
    let endpointURL: URL
    private let session: URLSession
    private let lock = NSLock()
    private var isRequestInFlight = false
    private let retryQueue = DispatchQueue(label: "com.doudizhucounter.loopback.probe", qos: .userInitiated)

    init(host: String = "127.0.0.1", port: UInt16 = SharedBroadcastBridge.defaultLoopbackPort) {
        self.endpointURL = URL(string: "http://\(host):\(port)/frame")!
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 1.5
        cfg.timeoutIntervalForResource = 1.5
        cfg.waitsForConnectivity = false
        cfg.urlCache = nil
        cfg.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        cfg.httpMaximumConnectionsPerHost = 1
        cfg.connectionProxyDictionary = [:]
        cfg.allowsExpensiveNetworkAccess = true
        cfg.allowsConstrainedNetworkAccess = true
        self.session = URLSession(configuration: cfg)
    }

    deinit {
        session.invalidateAndCancel()
    }

    func send(
        envelope: BroadcastWireEnvelope,
        allowDropWhenBusy: Bool = true,
        timeoutInterval: TimeInterval = 0.3,
        completion: (@Sendable (Result<BroadcastSessionConfig, Error>) -> Void)? = nil
    ) {
        guard let jsonData = try? JSONEncoder().encode(envelope) else {
            completion?(.failure(NSError(
                domain: "LocalBroadcastLoopbackClient",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: "JSON 编码失败"]
            )))
            return
        }

        if allowDropWhenBusy {
            lock.lock()
            if isRequestInFlight {
                lock.unlock()
                return
            }
            isRequestInFlight = true
            lock.unlock()
        }

        var request = URLRequest(url: endpointURL)
        request.httpMethod = "POST"
        request.timeoutInterval = timeoutInterval
        request.httpBody = jsonData
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("close", forHTTPHeaderField: "Connection")

        let task = session.dataTask(with: request) { [weak self] data, response, error in
            if allowDropWhenBusy, let self {
                self.lock.lock()
                self.isRequestInFlight = false
                self.lock.unlock()
            }
            if let error {
                completion?(.failure(error))
                return
            }
            if let http = response as? HTTPURLResponse,
               !(200...299).contains(http.statusCode) {
                completion?(.failure(NSError(
                    domain: "LocalBroadcastLoopbackClient.HTTP",
                    code: http.statusCode,
                    userInfo: [NSLocalizedDescriptionKey: "HTTP 状态码异常: \(http.statusCode)"]
                )))
                return
            }
            if let data,
               let config = try? JSONDecoder().decode(BroadcastSessionConfig.self, from: data) {
                completion?(.success(config))
            } else {
                completion?(.failure(NSError(
                    domain: "LocalBroadcastLoopbackClient",
                    code: -2,
                    userInfo: [NSLocalizedDescriptionKey: "响应体解析 BroadcastSessionConfig 失败"]
                )))
            }
        }
        task.resume()
    }

    func sendWithRetries(
        envelope: BroadcastWireEnvelope,
        maxAttempts: Int = 3,
        timeoutInterval: TimeInterval = 1.0,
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
        send(envelope: envelope, allowDropWhenBusy: false, timeoutInterval: timeoutInterval) { [weak self] result in
            switch result {
            case .success(let config):
                completion(.success(config))
            case .failure(let error):
                let nsErr = error as NSError
                let entry = "第\(attempt)次[\(nsErr.domain):\(nsErr.code)] \(nsErr.localizedDescription)"
                let nextErrors = attemptErrors + [entry]
                if attempt >= maxAttempts {
                    let endpointStr = self?.endpointURL.absoluteString ?? "http://127.0.0.1:18999/frame"
                    let message = "无法连接主App本地监听(\(endpointStr))，已连续重试 \(maxAttempts) 次均失败：\n" + nextErrors.joined(separator: "\n")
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
                guard let self else { return }
                self.retryQueue.asyncAfter(deadline: .now() + retryDelaySeconds) {
                    self.performProbeAttempt(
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
        }
    }
}
