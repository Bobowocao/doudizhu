//
// DouZeroStateSnapshot.swift
// DoudizhuCounterCore (Alpha v0.9.1 - Read-only state contract with mild missing tolerance & hard-fuse classification)
//
import Foundation

struct DouZeroPlayRecord: Codable, Sendable, Equatable {
    let seq: Int
    let seat: PlayerSeat
    let cards: [CardRank]
    let timestamp: Date
}

enum DouZeroLedgerSafetyState: Equatable, Sendable {
    case clean
    case mildMissing(Int) // delta == 1 or 2: allow advice with explicit orange "参·漏N" badge
    case hardFuse(String) // delta >= 3, over-deduction (delta < 0), or logic conflict: pause AI advice

    /// v2.0.1：只要己方手牌有效，大脑 100% 在线输出推荐（极端差额/矛盾自动回退 WP+ResNet 直觉主脑，永不熔断停摆）。
    var allowsRecommendation: Bool {
        switch self {
        case .clean, .mildMissing, .hardFuse:
            return true
        }
    }

    var mildMissingCount: Int {
        switch self {
        case .mildMissing(let n): return n
        case .clean, .hardFuse: return 0
        }
    }

    var isHardFuse: Bool {
        if case .hardFuse = self { return true }
        return false
    }
}

struct DouZeroStateSnapshot: Codable, Sendable, Equatable {
    let roundSequence: Int
    let roundId: String
    let selfHand: [CardRank: Int]
    let selfHandCards: [CardRank]
    let landlordSeat: LandlordSeat
    let selfRole: SelfPlayerRole
    let publicKittyCards: [CardRank]
    let landlordGuaranteedKitty: [CardRank]
    let unknownOutsideHand: [CardRank: Int]
    let leftRemainingCount: Int?
    let rightRemainingCount: Int?
    let playHistory: [DouZeroPlayRecord]
    let lastValidPlay: DouZeroPlayRecord?
    let isLedgerClean: Bool
    let reconciliationDelta: Int?
    let hasLedgerConflict: Bool
    let ledgerAlertText: String?
    let isFreeLead: Bool

    init(
        roundSequence: Int,
        roundId: String,
        selfHand: [CardRank: Int],
        selfHandCards: [CardRank],
        landlordSeat: LandlordSeat,
        selfRole: SelfPlayerRole,
        publicKittyCards: [CardRank],
        landlordGuaranteedKitty: [CardRank],
        unknownOutsideHand: [CardRank: Int],
        leftRemainingCount: Int?,
        rightRemainingCount: Int?,
        playHistory: [DouZeroPlayRecord],
        lastValidPlay: DouZeroPlayRecord?,
        isLedgerClean: Bool,
        reconciliationDelta: Int? = nil,
        hasLedgerConflict: Bool = false,
        ledgerAlertText: String? = nil,
        isFreeLead: Bool = false
    ) {
        self.roundSequence = roundSequence
        self.roundId = roundId
        self.selfHand = selfHand
        self.selfHandCards = selfHandCards
        self.landlordSeat = landlordSeat
        self.selfRole = selfRole
        self.publicKittyCards = publicKittyCards
        self.landlordGuaranteedKitty = landlordGuaranteedKitty
        self.unknownOutsideHand = unknownOutsideHand
        self.leftRemainingCount = leftRemainingCount
        self.rightRemainingCount = rightRemainingCount
        self.playHistory = playHistory
        self.lastValidPlay = lastValidPlay
        self.isLedgerClean = isLedgerClean
        self.reconciliationDelta = reconciliationDelta
        self.hasLedgerConflict = hasLedgerConflict
        self.ledgerAlertText = ledgerAlertText
        self.isFreeLead = isFreeLead
    }

    /// v0.9.6 熔断策略：漏记（delta > 0，任意张数）只降级为「参·漏N」参考建议，不再罢工；
    /// 多扣（delta < 0）与逻辑矛盾才硬熔断。
    var ledgerSafetyState: DouZeroLedgerSafetyState {
        if hasLedgerConflict {
            return .hardFuse(ledgerAlertText ?? "账本矛盾")
        }
        if let d = reconciliationDelta {
            if d > 0 { return .mildMissing(d) }
            if d < 0 { return .hardFuse(ledgerAlertText ?? "多扣\(abs(d))张") }
        }
        if isLedgerClean {
            return .clean
        }
        return .hardFuse(ledgerAlertText ?? "账本异常")
    }
}
