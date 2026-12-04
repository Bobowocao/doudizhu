//
// SessionPersistence.swift
// DoudizhuCounter (Alpha v0.4.0 - Version-isolated atomic persistence with roundSequence)
//
import Foundation

struct RoundBaselineState: Codable, Sendable, Equatable {
    var validSelfHand: [String: Int] = [:]
    var validSelfCount: Int? = nil
    var validLeftCount: Int? = nil
    var validRightCount: Int? = nil

    static let empty = RoundBaselineState()

    var hasAnyBaseline: Bool {
        validSelfCount != nil || validLeftCount != nil || validRightCount != nil || !validSelfHand.isEmpty
    }

    func decodedSelfHandMap() -> [CardRank: Int] {
        var map = CardRank.emptyCountMap()
        for (raw, count) in validSelfHand where count > 0 {
            if let rank = CardRank(rawValue: raw) {
                map[rank] = count
            }
        }
        return map
    }

    static func encodeHandMap(_ counts: [CardRank: Int]) -> [String: Int] {
        var dict: [String: Int] = [:]
        for (rank, count) in counts where count > 0 {
            dict[rank.rawValue] = count
        }
        return dict
    }
}

struct PendingSelfHandHeal: Codable, Sendable, Equatable {
    let eventId: String
    let removedCards: [CardRank]
    let createdAt: Date
    let roundId: String
}

struct PipelineRuntimeSnapshot: Codable, Sendable {
    var liveSelfHand: [String: Int] = [:]
    var landlordSeat: LandlordSeat = .unknown
    var landlordLockSource: LandlordLockSource = .none
    var lockedPublicKitty: [CardRank] = []
    var publicKittyLockSource: PublicKittySource? = nil
    var landlordGuaranteedKitty: [CardRank] = []
    var isKittyPending: Bool = false
    var ledgerSnapshot: AtomicCardLedgerSnapshot? = nil
    var exclusionLastValidLeft: Int? = nil
    var exclusionLastValidRight: Int? = nil
    var exclusionMinLeft: Int? = nil
    var exclusionMinRight: Int? = nil
    var exclusionFormalLatched: Bool = false
    var exclusionMysteries: [PendingMissingPlay] = []
    var exclusionRecLeft: Int = 0
    var exclusionRecRight: Int = 0
    var baseline: RoundBaselineState? = nil
    var lastRecommendation: DouZeroRecommendation? = nil
    var pendingSelfHandHeals: [PendingSelfHandHeal]? = nil
}

struct GameTrackerSnapshot: Codable {
    let formatVersion: String
    let appVersion: String
    let appBuild: String
    let savedAt: Date
    let roundSequence: Int
    let roundId: String
    let phaseRaw: String
    let landlordRaw: String?
    let hasSelfHand: Bool
    let kittyMerged: Bool
    let knownHand: [String: Int]
    let publicKitty: [String]
    let playedCards: [String: Int]
    let confirmedEventIds: [String]
    let consecutivePasses: Int
    let viewModeRaw: String
    var playHistory: [DouZeroPlayRecord]? = nil
    var pipelineState: PipelineRuntimeSnapshot? = nil
}

enum SessionPersistence {
    static let formatVersion = "ios-tracker-session-v2"
    static let defaultMaxIdleAgeSeconds: TimeInterval = 15 * 60

    static var currentAppVersion: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "1.0.2"
    }

    static var currentAppBuild: String {
        (Bundle.main.infoDictionary?["CFBundleVersion"] as? String) ?? "28"
    }

    static var sessionFileURL: URL? {
        guard let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return nil
        }
        let appDir = dir.appendingPathComponent("DoudizhuCounter", isDirectory: true)
        try? FileManager.default.createDirectory(at: appDir, withIntermediateDirectories: true)
        return appDir.appendingPathComponent("active_session.json")
    }

    static func save(_ snapshot: GameTrackerSnapshot, to customURL: URL? = nil) throws {
        guard let url = customURL ?? sessionFileURL else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(snapshot)
        try data.write(to: url, options: .atomic)
    }

    static func load(
        from customURL: URL? = nil,
        expectedVersion: String? = nil,
        expectedBuild: String? = nil,
        maxIdleAgeSeconds: TimeInterval? = defaultMaxIdleAgeSeconds,
        now: Date = Date()
    ) -> GameTrackerSnapshot? {
        guard let url = customURL ?? sessionFileURL,
              FileManager.default.fileExists(atPath: url.path),
              let data = try? Data(contentsOf: url) else {
            return nil
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let targetVer = expectedVersion ?? currentAppVersion
        let targetBuild = expectedBuild ?? currentAppBuild

        guard let decoded = try? decoder.decode(GameTrackerSnapshot.self, from: data),
              decoded.formatVersion == formatVersion,
              decoded.appVersion == targetVer,
              decoded.appBuild == targetBuild else {
            clear(at: url)
            return nil
        }
        if let maxIdle = maxIdleAgeSeconds, now.timeIntervalSince(decoded.savedAt) > maxIdle {
            clear(at: url)
            return nil
        }
        return decoded
    }

    static func clear(at customURL: URL? = nil) {
        guard let url = customURL ?? sessionFileURL else { return }
        try? FileManager.default.removeItem(at: url)
    }
}
