//
// NewRoundDetector.swift
// DoudizhuCounterCore (Alpha v0.7.2 - Hand-composition replacement + mid-game lock new-round detector)
//
import Foundation

enum AutoResetRule: String, Codable, Sendable {
    case biddingOrThreeSeventeenOpening = "叫地主/三家17张开局重置"
    case opponentBadgeOpeningRebound = "对手角标开局回弹(双满牌区)"
    case threeSeatRebound = "三家牌数回涨强制换局"
    case physicalDeckConflict = "物理牌库冲突(超54张上限)"
    case handCountRefill = "手牌数大幅回满(17/20张开局)"
    case handCompositionReplaced = "手牌整体换牌(开局新牌≥4张)"
    case settlementScreen = "终局/结算画面"
    case handGrowthRestart = "手牌重发切换"
}

struct NewRoundDecision: Equatable, Sendable {
    let shouldReset: Bool
    let rule: AutoResetRule?
    let detail: String?
    let midGameConflictDetail: String?

    init(
        shouldReset: Bool,
        rule: AutoResetRule?,
        detail: String?,
        midGameConflictDetail: String? = nil
    ) {
        self.shouldReset = shouldReset
        self.rule = rule
        self.detail = detail
        self.midGameConflictDetail = midGameConflictDetail
    }

    static let none = NewRoundDecision(shouldReset: false, rule: nil, detail: nil, midGameConflictDetail: nil)
}

enum NewRoundDetector {
    /// Unconditional high-certainty round-reset trigger fired BEFORE monotonic badge filtering
    /// and BEFORE hand completeness gates when opponents or >=2 seats rebound into a new deal.
    @MainActor
    static func evaluateOpponentOpeningRebound(
        report: ScreenshotRecognitionReport,
        tracker: GameTrackerState,
        priorLeftCount: Int?,
        priorRightCount: Int?,
        minObservedLeftCount: Int?,
        minObservedRightCount: Int?,
        baseline: RoundBaselineState? = nil,
        handMinConfidence: Double? = nil,
        initialRoundSelfHand: [CardRank: Int]? = nil,
        maxLegalLeftCount: Int? = nil,
        maxLegalRightCount: Int? = nil
    ) -> NewRoundDecision {
        guard report.tableStatus != "settlement" else {
            return .none
        }

        let validLeft: Int? = {
            guard let c = report.leftRemainingCount, (report.leftCountConfidence ?? 1.0) >= 0.80 else { return nil }
            return c
        }()
        let validRight: Int? = {
            guard let c = report.rightRemainingCount, (report.rightCountConfidence ?? 1.0) >= 0.80 else { return nil }
            return c
        }()
        let validSelfCount: Int? = {
            guard report.handUnrecognizedCount == 0,
                  !report.confirmedHandCards.isEmpty,
                  report.confirmedHandCards.count <= 20,
                  (handMinConfidence ?? 1.0) >= tracker.confidenceThreshold else {
                return nil
            }
            return report.confirmedHandCards.count
        }()

        let refL = baseline?.validLeftCount ?? priorLeftCount ?? minObservedLeftCount
        let refR = baseline?.validRightCount ?? priorRightCount ?? minObservedRightCount
        let refSelf: Int? = {
            if let bSelf = baseline?.validSelfCount, bSelf > 0 { return bSelf }
            return tracker.knownHandTotal > 0 ? tracker.knownHandTotal : nil
        }()

        // Legitimate landlord 3-card kitty pickup exception: ONLY one seat jumps 17 -> 20 (+3) while neither other seat increases.
        let leftDelta = (validLeft != nil && refL != nil) ? (validLeft! - refL!) : nil
        let rightDelta = (validRight != nil && refR != nil) ? (validRight! - refR!) : nil
        let selfDelta = (validSelfCount != nil && refSelf != nil) ? (validSelfCount! - refSelf!) : nil

        let isLeftKittyPickupOnly = (refL == 17 && validLeft == 20)
            && (rightDelta ?? 0) <= 0
            && (selfDelta ?? 0) <= 0
        let isRightKittyPickupOnly = (refR == 17 && validRight == 20)
            && (leftDelta ?? 0) <= 0
            && (selfDelta ?? 0) <= 0
        let isSelfKittyPickupOnly: Bool = {
            guard refSelf == 17 && validSelfCount == 20,
                  (leftDelta ?? 0) <= 0,
                  (rightDelta ?? 0) <= 0,
                  tracker.playedCardsTotal == 0,
                  !tracker.isKittyMerged else {
                return false
            }
            let currMap = countMap(report.confirmedHandCards)
            let baseMap = (baseline?.hasAnyBaseline == true && !(baseline?.validSelfHand.isEmpty ?? true))
                ? (baseline?.decodedSelfHandMap() ?? tracker.knownHand)
                : tracker.knownHand
            let added = diffCards(from: currMap, minus: baseMap)
            return added.count <= 3
        }()
        let isLegitimateKittyPickup = isLeftKittyPickupOnly || isRightKittyPickupOnly || isSelfKittyPickupOnly

        // Full 1...20 same-hand anti-reset lock: if the player's current recognized hand (any valid size 1..20)
        // introduces ZERO new cards relative to tracker.knownHand or initialRoundSelfHand, opponent badge rebounds
        // (e.g., 5->15, 3->8) are 100% occlusion recoveries and MUST NEVER force a new round!
        let isSameRoundHandLocked: Bool = {
            guard tracker.knownHandTotal > 0,
                  report.handUnrecognizedCount == 0,
                  (1...20).contains(report.confirmedHandCards.count),
                  (handMinConfidence ?? 1.0) >= tracker.confidenceThreshold else {
                return false
            }
            let currMap = countMap(report.confirmedHandCards)
            if diffCards(from: currMap, minus: tracker.knownHand).isEmpty {
                return true
            }
            if let initHand = initialRoundSelfHand, !initHand.isEmpty,
               diffCards(from: currMap, minus: initHand).isEmpty {
                return true
            }
            return false
        }()

        let leftWithinBaseline = (validLeft != nil) && (maxLegalLeftCount.map { validLeft! <= $0 } ?? false)
        let rightWithinBaseline = (validRight != nil) && (maxLegalRightCount.map { validRight! <= $0 } ?? false)

        if !isSameRoundHandLocked, !isLegitimateKittyPickup, let rawL = validLeft, let rawR = validRight {
            // 1) Preserve primary high-jump opponent badge rebound rule first (ensures R9 compatibility).
            let reboundProgressed = (tracker.playedCardsTotal > 0)
                || (minObservedLeftCount.map { $0 <= 12 } ?? false)
                || (minObservedRightCount.map { $0 <= 12 } ?? false)
                || (priorLeftCount.map { $0 <= 12 } ?? false)
                || (priorRightCount.map { $0 <= 12 } ?? false)

            if reboundProgressed, rawL >= 16, rawR >= 16 {
                let leftJumped = !leftWithinBaseline && ((priorLeftCount ?? minObservedLeftCount).map { (rawL - $0) >= 4 } ?? false)
                let rightJumped = !rightWithinBaseline && ((priorRightCount ?? minObservedRightCount).map { (rawR - $0) >= 4 } ?? false)
                if leftJumped || rightJumped {
                    let prevDesc = "左\((priorLeftCount ?? minObservedLeftCount).map(String.init) ?? "-")/右\((priorRightCount ?? minObservedRightCount).map(String.init) ?? "-")"
                    return NewRoundDecision(
                        shouldReset: true,
                        rule: .opponentBadgeOpeningRebound,
                        detail: "对手角标开局回弹（\(prevDesc)→左\(rawL)/右\(rawR)），无条件切换第 \(tracker.roundSequence + 1) 局"
                    )
                }
            }
        }

        // 2) Mathematical three-seat rebound hard rules (guards skipped settlement screens cleanly).
        //    Disabled unconditionally when same-round hand holds zero new cards or opponent count stays within seat baseline.
        if !isSameRoundHandLocked && !isLegitimateKittyPickup && (validLeft != nil || validRight != nil) {
            var increasedDesc: [String] = []
            if !leftWithinBaseline, let ld = leftDelta, ld > 0, let lNow = validLeft, let lRef = refL {
                increasedDesc.append("左\(lRef)→\(lNow)")
            }
            if !rightWithinBaseline, let rd = rightDelta, rd > 0, let rNow = validRight, let rRef = refR {
                increasedDesc.append("右\(rRef)→\(rNow)")
            }
            if let sd = selfDelta, sd > 0, let sNow = validSelfCount, let sRef = refSelf {
                increasedDesc.append("己\(sRef)→\(sNow)")
            }

            if increasedDesc.count >= 2 {
                return NewRoundDecision(
                    shouldReset: true,
                    rule: .threeSeatRebound,
                    detail: "检测到 \(increasedDesc.count) 家牌数同时回涨（\(increasedDesc.joined(separator: "、"))），跳过结算直接切换第 \(tracker.roundSequence + 1) 局"
                )
            }

            let leftBigJump = !leftWithinBaseline && (leftDelta ?? 0) >= 4 && validLeft.map { (15...20).contains($0) } == true
            let rightBigJump = !rightWithinBaseline && (rightDelta ?? 0) >= 4 && validRight.map { (15...20).contains($0) } == true
            let selfBigJump = (selfDelta ?? 0) >= 4 && validSelfCount.map { (15...20).contains($0) } == true
            if leftBigJump || rightBigJump || selfBigJump {
                return NewRoundDecision(
                    shouldReset: true,
                    rule: .threeSeatRebound,
                    detail: "检测到单家牌数激增≥4且回满至开局区间（\(increasedDesc.joined(separator: "、"))），强制切换第 \(tracker.roundSequence + 1) 局"
                )
            }
        }

        guard let rawL = validLeft, let rawR = validRight else {
            return .none
        }

        // 3) Bidding / 17-17-17 / full-hand opening trigger — strictly require opening opponent counts (>= 16)
        //    so mid-game button misreads can NEVER wipe an active 5/4/6 endgame back to 54 cards!
        let priorRoundProgressed = (tracker.playedCardsTotal > 0)
            || (tracker.confirmedEventCount > 0)
            || (tracker.phase == .settlement)
            || (minObservedLeftCount.map { $0 < 17 } ?? false)
            || (minObservedRightCount.map { $0 < 17 } ?? false)
            || (priorLeftCount.map { $0 < 17 } ?? false)
            || (priorRightCount.map { $0 < 17 } ?? false)

        guard priorRoundProgressed else {
            return .none
        }

        let hasVisibleOpponentPlay = report.tablePlays.contains {
            ($0.seat == .left || $0.seat == .right) && $0.status == "visible" && !$0.cards.isEmpty
        }
        let hasTableCardsOnBoard = hasVisibleOpponentPlay || !report.tableCards.isEmpty
        let newHandCount = report.confirmedHandCards.count
        let handContainsBrandNewCardOrGrew: Bool = {
            guard tracker.knownHandTotal > 0, newHandCount > 0 else { return true }
            if newHandCount > tracker.knownHandTotal { return true }
            let tracked = tracker.knownHand
            var current: [CardRank: Int] = [:]
            for c in report.confirmedHandCards { current[c, default: 0] += 1 }
            for (rank, cnt) in current where cnt > (tracked[rank] ?? 0) {
                return true
            }
            return false
        }()

        let isBiddingCleanOpening = report.isBiddingOrDoublingStage
            && !hasVisibleOpponentPlay
            && !hasTableCardsOnBoard
            && rawL >= 16
            && rawR >= 16
            && (newHandCount == 0 || newHandCount >= 16)
        let isThreeSeventeenOpening = !hasTableCardsOnBoard
            && newHandCount == 17
            && rawL == 17
            && rawR == 17
            && handContainsBrandNewCardOrGrew
        let isFullHandCleanOpening = !hasTableCardsOnBoard
            && (17...20).contains(newHandCount)
            && handContainsBrandNewCardOrGrew
            && ((rawL == 17 && rawR == 17) || (rawL == 20 && rawR == 17) || (rawL == 17 && rawR == 20))

        if !isLegitimateKittyPickup && (isBiddingCleanOpening || isThreeSeventeenOpening || isFullHandCleanOpening) {
            return NewRoundDecision(
                shouldReset: true,
                rule: .biddingOrThreeSeventeenOpening,
                detail: "检测到叫地主/三家满牌开局信号（己\(newHandCount)/左\(rawL)/右\(rawR)），无条件切换第 \(tracker.roundSequence + 1) 局"
            )
        }

        return .none
    }

    /// Evaluates whether an incoming recognition frame marks the start of a new round (or end settlement)
    /// against the active tracker state, preventing both round-switch deadlock and mid-game false resets.
    @MainActor
    static func evaluate(
        report: ScreenshotRecognitionReport,
        tracker: GameTrackerState,
        previousReport: ScreenshotRecognitionReport?,
        handMinConfidence: Double?,
        priorLeftCount: Int? = nil,
        priorRightCount: Int? = nil,
        minObservedLeftCount: Int? = nil,
        minObservedRightCount: Int? = nil,
        baseline: RoundBaselineState? = nil,
        initialRoundSelfHand: [CardRank: Int]? = nil,
        maxLegalLeftCount: Int? = nil,
        maxLegalRightCount: Int? = nil
    ) -> NewRoundDecision {
        let reboundDecision = evaluateOpponentOpeningRebound(
            report: report,
            tracker: tracker,
            priorLeftCount: priorLeftCount,
            priorRightCount: priorRightCount,
            minObservedLeftCount: minObservedLeftCount,
            minObservedRightCount: minObservedRightCount,
            baseline: baseline,
            handMinConfidence: handMinConfidence,
            initialRoundSelfHand: initialRoundSelfHand,
            maxLegalLeftCount: maxLegalLeftCount,
            maxLegalRightCount: maxLegalRightCount
        )
        if reboundDecision.shouldReset {
            return reboundDecision
        }

        let hasProgress = tracker.playedCardsTotal > 0
            || tracker.knownHandTotal > 0
            || !tracker.publicKitty.isEmpty
            || tracker.confirmedEventCount > 0
            || tracker.phase == .settlement

        guard hasProgress else {
            return .none
        }

        // Auxiliary trigger 1: Previous frame marked settlement and a fresh non-settlement frame arrived.
        if report.tableStatus != "settlement" && (tracker.phase == .settlement || previousReport?.tableStatus == "settlement") {
            return NewRoundDecision(
                shouldReset: true,
                rule: .settlementScreen,
                detail: "上一帧为结算界面，自动切换第 \(tracker.roundSequence + 1) 局"
            )
        }

        // Auxiliary trigger 2 (conservative): High-confidence settlement banner with empty/cleared hand region.
        if report.tableStatus == "settlement"
            && report.confirmedHandCards.isEmpty
            && tracker.phase != .settlement {
            return NewRoundDecision(
                shouldReset: true,
                rule: .settlementScreen,
                detail: "检测到无手牌区终局结算画面，已备份并重置为标准 54 张等待新局"
            )
        }

        // Require complete, high-confidence hand recognition before triggering main new-round rules.
        guard report.tableStatus != "settlement",
              report.handUnrecognizedCount == 0,
              !report.confirmedHandCards.isEmpty,
              report.confirmedHandCards.count <= 20,
              (handMinConfidence ?? 1.0) >= tracker.confidenceThreshold else {
            return .none
        }

        let newHandCounts = countMap(report.confirmedHandCards)
        let trackedCounts = tracker.knownHand
        let baselineHandMap = (baseline != nil && !(baseline?.validSelfHand.isEmpty ?? true))
            ? (baseline?.decodedSelfHandMap() ?? trackedCounts)
            : trackedCounts
        let addedFromTracked = diffCards(from: newHandCounts, minus: trackedCounts)
        let addedFromBase = diffCards(from: newHandCounts, minus: baselineHandMap)
        let removedFromTracked = diffCards(from: trackedCounts, minus: newHandCounts)

        let oldCount = tracker.knownHandTotal
        let baseCountTotal = baseline?.validSelfCount ?? oldCount
        let newCount = report.confirmedHandCards.count
        let leftCount = report.leftRemainingCount
        let rightCount = report.rightRemainingCount

        let hasOpeningHandCount = (newCount >= 17 && newCount <= 20)
        let bothOpponentsOpening: Bool = {
            guard let l = leftCount, let r = rightCount else { return false }
            return (l == 17 && r == 17) || (l == 20 && r == 17) || (l == 17 && r == 20)
        }()
        let bothOpponentsRefilled = (leftCount != nil && rightCount != nil && leftCount! >= 16 && rightCount! >= 16)
        let significantHandSurge = (oldCount > 0 && (newCount - oldCount) >= 4 && newCount >= 15)
        let isOpeningFrame = hasOpeningHandCount || bothOpponentsOpening || bothOpponentsRefilled
        let hasOpeningSignature = isOpeningFrame || significantHandSurge

        // Subset safeguard after deal: excluding 17->20 (+3) kitty pickup, >= 4 brand-new cards absent
        // from the valid baseline hand MUST trigger new round even if remaining counts happen to match.
        let isKittyWindow = (tracker.playedCardsTotal == 0 && !tracker.isKittyMerged && oldCount == 17 && newCount <= 20 && addedFromTracked.count <= 3)
        let isCompositionReplaced = (baseCountTotal > 0 && !isKittyWindow && addedFromBase.count >= 4)

        let bothOpponentsMidEndGame = (leftCount != nil && rightCount != nil && leftCount! <= 15 && rightCount! <= 15)
        let isMidGameHardLocked = !isCompositionReplaced && (
            (oldCount > 0 && newCount <= oldCount && newCount <= 15)
            || (bothOpponentsMidEndGame && !hasOpeningHandCount)
        )

        // Primary trigger A: Physical 54-card deck conflict MUST satisfy opening signature or hand replacement, and pass mid-game hard lock.
        var conflicts: [String] = []
        for rank in CardRank.allCases {
            let newRankCount = newHandCounts[rank] ?? 0
            let played = tracker.playedCards[rank] ?? 0
            if newRankCount + played > rank.initialCount {
                conflicts.append("\(rank.displayTitle)(新\(newRankCount)+已出\(played)>\(rank.initialCount))")
            }
        }
        if !conflicts.isEmpty {
            if isCompositionReplaced || (!isMidGameHardLocked && hasOpeningSignature) {
                return NewRoundDecision(
                    shouldReset: true,
                    rule: .physicalDeckConflict,
                    detail: "牌库物理冲突（\(conflicts.joined(separator: "、"))），自动开启第 \(tracker.roundSequence + 1) 局"
                )
            }
            return NewRoundDecision(
                shouldReset: false,
                rule: nil,
                detail: nil,
                midGameConflictDetail: "局中牌库冲突硬锁拦截（\(conflicts.joined(separator: "、"))；手牌\(oldCount)→\(newCount)张），严禁误重置"
            )
        }

        // Primary trigger C (early check): even if no 54-card conflict yet, >= 4 brand-new cards absent from baseline force new round.
        if isCompositionReplaced && oldCount > 0 {
            let hasLowSurgeToOpening = (newCount == 17 || newCount == 20) && (oldCount <= 12 || (newCount - oldCount) >= 5)
            if !hasLowSurgeToOpening {
                return NewRoundDecision(
                    shouldReset: true,
                    rule: .handCompositionReplaced,
                    detail: "检测到开局新牌整体替换（新增 \(addedFromBase.count) 张），自动开启第 \(tracker.roundSequence + 1) 局"
                )
            }
        }

        guard tracker.knownHandTotal > 0 else {
            return .none
        }

        // Smooth opening growth guards (17->20 kitty or 18/19->20 opening missed-card heal; never reset).
        let isExactLandlordKitty =
            tracker.playedCardsTotal == 0
            && oldCount == 17
            && newCount == 20
            && removedFromTracked.isEmpty
            && addedFromTracked.count == 3
            && !tracker.isKittyMerged

        if isExactLandlordKitty {
            return .none
        }

        let isOpeningHandTopUp =
            tracker.playedCardsTotal == 0
            && (15...19).contains(oldCount)
            && newCount <= 20
            && removedFromTracked.isEmpty
            && (1...3).contains(addedFromTracked.count)

        if isOpeningHandTopUp {
            return .none
        }

        let isKittyPlusImmediatePlay =
            tracker.playedCardsTotal == 0
            && oldCount == 17
            && !tracker.isKittyMerged
            && (1...3).contains(addedFromTracked.count)
            && !removedFromTracked.isEmpty

        if isKittyPlusImmediatePlay {
            return .none
        }

        // Primary trigger B: Hand refilled back to starting 17 (farmer) or 20 (landlord) from low hand or +>=5 surge.
        if !isMidGameHardLocked && (newCount == 17 || newCount == 20) && (oldCount <= 12 || (newCount - oldCount) >= 5) {
            return NewRoundDecision(
                shouldReset: true,
                rule: .handCountRefill,
                detail: "己方手牌从 \(oldCount) 张回满至 \(newCount) 张，自动开启第 \(tracker.roundSequence + 1) 局"
            )
        }

        // Primary trigger C: Unconditional new round when hand composition was replaced (>= 4 brand-new cards in opening frame).
        if isCompositionReplaced {
            return NewRoundDecision(
                shouldReset: true,
                rule: .handCompositionReplaced,
                detail: "检测到开局新牌整体替换（新增 \(addedFromTracked.count) 张），自动开启第 \(tracker.roundSequence + 1) 局"
            )
        }

        // Guarded fallback for redeal when hand grows significantly (>= 3 brand-new cards) with opening signature.
        if !isMidGameHardLocked && hasOpeningSignature && addedFromTracked.count >= 3 {
            return NewRoundDecision(
                shouldReset: true,
                rule: .handGrowthRestart,
                detail: "手牌结构重大重发（新增 \(addedFromTracked.count) 张），自动开启第 \(tracker.roundSequence + 1) 局"
            )
        }

        return .none
    }

    private static func countMap(_ cards: [CardRank]) -> [CardRank: Int] {
        var map: [CardRank: Int] = [:]
        for c in cards { map[c, default: 0] += 1 }
        return map
    }

    private static func diffCards(from lhs: [CardRank: Int], minus rhs: [CardRank: Int]) -> [CardRank] {
        var result: [CardRank] = []
        for rank in CardRank.allCases {
            let delta = (lhs[rank] ?? 0) - (rhs[rank] ?? 0)
            if delta > 0 {
                result.append(contentsOf: repeatElement(rank, count: delta))
            }
        }
        return result
    }
}
