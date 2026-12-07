//
// SharedBroadcastBridge.swift
// DoudizhuCounterCore (v2.1.0 - ReplayKit Broadcast Extension <-> 主 App 轻量 App Group 通信桥)
//
import Foundation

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

struct BroadcastSeatPlayPayload: Codable, Equatable, Sendable {
    let seatRaw: String
    let status: String
    let cardRawValues: [String]
    let box: IntRect
    let fingerprint: String?
}

struct BroadcastRecognitionPayload: Codable, Equatable, Sendable {
    let seq: Int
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

    static func from(
        report: ScreenshotRecognitionReport,
        seq: Int,
        variant: GameVariant,
        platform: PlatformPreset
    ) -> BroadcastRecognitionPayload {
        BroadcastRecognitionPayload(
            seq: seq,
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
            visionElapsedMs: report.processingTimeMs
        )
    }

    func toScreenshotRecognitionReport() -> ScreenshotRecognitionReport {
        let recognizedAt = Date(timeIntervalSince1970: timestampEpoch)
        let handRanks: [CardRank?] = handRankRawValues.map { raw in
            guard let raw else { return nil }
            return CardRank(rawValue: raw)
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
                minConfidence: nil,
                minMargin: nil,
                isCoreMLRescued: false
            )
        }
        let kitty = publicKittyRaw.compactMap { CardRank(rawValue: $0) }
        return ScreenshotRecognitionReport(
            engineVersion: "broadcast-ext-template-v2.1.0",
            readings: [],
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
            visionSourceTag: "[Vision:ExtTemplate]"
        )
    }
}

final class SharedBroadcastBridge: @unchecked Sendable {
    static let appGroupIdentifier = "group.com.doudizhucounter.shared"
    static let darwinNotificationName = "com.doudizhucounter.shared.broadcastFrameReady"

    private enum Keys {
        static let configData = "broadcast.bridge.config.v1"
        static let latestPayloadData = "broadcast.bridge.latest_payload.v1"
        static let latestSeq = "broadcast.bridge.latest_seq.v1"
        static let extensionHeartbeatEpoch = "broadcast.bridge.ext_heartbeat.v1"
    }

    private let defaults: UserDefaults
    private let lock = NSLock()
    private var darwinObserverToken: UnsafeMutableRawPointer?

    init(userDefaults: UserDefaults? = nil) {
        if let userDefaults {
            self.defaults = userDefaults
        } else if let groupDefaults = UserDefaults(suiteName: Self.appGroupIdentifier) {
            self.defaults = groupDefaults
        } else {
            self.defaults = .standard
        }
    }

    func writeConfig(_ config: BroadcastSessionConfig) {
        let encoder = JSONEncoder()
        guard let data = try? encoder.encode(config) else { return }
        lock.lock()
        defaults.set(data, forKey: Keys.configData)
        lock.unlock()
    }

    func readConfig() -> BroadcastSessionConfig {
        lock.lock()
        let data = defaults.data(forKey: Keys.configData)
        lock.unlock()
        guard let data,
              let decoded = try? JSONDecoder().decode(BroadcastSessionConfig.self, from: data) else {
            return BroadcastSessionConfig()
        }
        return decoded
    }

    func nextSequenceAndPublishPayload(_ payloadBuilder: (Int) -> BroadcastRecognitionPayload) {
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
        lock.lock()
        let epoch = defaults.double(forKey: Keys.extensionHeartbeatEpoch)
        lock.unlock()
        return epoch > 0 ? Date(timeIntervalSince1970: epoch) : nil
    }

    func resetSequence() {
        lock.lock()
        defaults.removeObject(forKey: Keys.latestSeq)
        defaults.removeObject(forKey: Keys.latestPayloadData)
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
