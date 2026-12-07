//
// PureCardCounterEngine.swift
// DoudizhuCounterCore (v2.1.0 - 陕西挖坑 52张 & 陕西三代 51张 独立纯记牌引擎：0ms 推理、零 DouZero、零语音)
//
import Combine
import Foundation

enum PureCounterPhase: String, Codable, Sendable {
    case waiting = "待开局"
    case bidding = "叫分锁定期"
    case playing = "对局记牌中"
    case settlement = "已结算"
}

struct PureCounterOutcome: Equatable, Sendable {
    let didMutate: Bool
    let didResetRound: Bool
    let didMergeKitty: Bool
    let deductedSummary: String
    let phase: PureCounterPhase
    let outsideRemainingTotal: Int
}

@MainActor
final class PureCardCounterEngine: ObservableObject {
    @Published private(set) var variant: GameVariant
    @Published private(set) var ruleProfile: GameRuleProfile
    @Published private(set) var roundSequence: Int = 1
    @Published private(set) var roundId: String
    @Published private(set) var phase: PureCounterPhase = .waiting
    @Published private(set) var initialSelfHand: [CardRank: Int] = CardRank.emptyCountMap()
    @Published private(set) var liveSelfHand: [CardRank: Int] = CardRank.emptyCountMap()
    @Published private(set) var opponentPlayedCards: [CardRank: Int] = CardRank.emptyCountMap()
    @Published private(set) var selfPlayedCards: [CardRank: Int] = CardRank.emptyCountMap()
    @Published private(set) var manualDeltaByRank: [CardRank: Int] = CardRank.emptyCountMap()
    @Published private(set) var hasSelfHand: Bool = false
    @Published private(set) var leftRemainingCount: Int? = nil
    @Published private(set) var rightRemainingCount: Int? = nil
    @Published private(set) var isBadgeHiddenRoom: Bool = false
    @Published private(set) var missingDelta: Int = 0
    @Published private(set) var alertBanner: String? = nil
    @Published private(set) var lastStatusSummary: String = "就绪"
    @Published private(set) var canUndo: Bool = false

    private var hasMergedWakengKitty: Bool = false
    private var activeTablePlayBySeat: [PlayerSeat: (fingerprint: String?, cards: [CardRank], badgeAtDeduction: Int?)] = [:]
    private var lastObservedBadgeBySeat: [PlayerSeat: Int] = [:]
    private var lastProcessedFingerprint: String? = nil
    private var lastProcessedAt: Date? = nil
    private var consecutiveSettlementOrEmptyCount: Int = 0
    private var firstEmptyFrameAt: Date? = nil
    private var badgeMissingStreakWhileSelfVisible: Int = 0
    private var manualUndoStack: [(rank: CardRank, delta: Int)] = []

    var onRoundDidReset: (() -> Void)?

    init(variant: GameVariant = .wakeng, roundId: String = UUID().uuidString) {
        let safeVariant: GameVariant = (variant == .doudizhu) ? .wakeng : variant
        self.variant = safeVariant
        self.ruleProfile = GameRuleProfile.profile(for: safeVariant)
        self.roundId = roundId
        self.lastStatusSummary = "\(safeVariant.displayName) \(self.ruleProfile.totalCards) 张就绪"
    }

    var unknownOutsideHand: [CardRank: Int] {
        var out = CardRank.emptyCountMap()
        for rank in CardRank.allCases {
            let cap = ruleProfile.maxCount(for: rank)
            guard cap > 0 else {
                out[rank] = 0
                continue
            }
            let raw = cap - (initialSelfHand[rank] ?? 0) - (opponentPlayedCards[rank] ?? 0) + (manualDeltaByRank[rank] ?? 0)
            out[rank] = min(cap, max(0, raw))
        }
        return out
    }

    var unknownOutsideHandTotal: Int {
        unknownOutsideHand.values.reduce(0, +)
    }

    var initialSelfHandTotal: Int {
        initialSelfHand.values.reduce(0, +)
    }

    var liveSelfHandTotal: Int {
        liveSelfHand.values.reduce(0, +)
    }

    var opponentPlayedTotal: Int {
        opponentPlayedCards.values.reduce(0, +)
    }

    var totalPlayedAllSeats: Int {
        opponentPlayedTotal + selfPlayedCards.values.reduce(0, +)
    }

    func switchVariant(_ nextVariant: GameVariant) {
        let normalized: GameVariant = (nextVariant == .doudizhu) ? .wakeng : nextVariant
        variant = normalized
        ruleProfile = GameRuleProfile.profile(for: normalized)
        resetRound(reason: "切换模式 \(normalized.displayName)", triggerHaptic: false)
    }

    func resetRound(reason: String, triggerHaptic: Bool = true) {
        roundSequence += 1
        roundId = UUID().uuidString
        phase = .waiting
        initialSelfHand = CardRank.emptyCountMap()
        liveSelfHand = CardRank.emptyCountMap()
        opponentPlayedCards = CardRank.emptyCountMap()
        selfPlayedCards = CardRank.emptyCountMap()
        manualDeltaByRank = CardRank.emptyCountMap()
        hasSelfHand = false
        hasMergedWakengKitty = false
        leftRemainingCount = nil
        rightRemainingCount = nil
        isBadgeHiddenRoom = false
        missingDelta = 0
        alertBanner = nil
        activeTablePlayBySeat = [:]
        lastObservedBadgeBySeat = [:]
        lastProcessedFingerprint = nil
        lastProcessedAt = nil
        consecutiveSettlementOrEmptyCount = 0
        firstEmptyFrameAt = nil
        badgeMissingStreakWhileSelfVisible = 0
        manualUndoStack.removeAll()
        canUndo = false
        lastStatusSummary = "第\(roundSequence)局 · \(variant.shortBadgeTitle)\(ruleProfile.totalCards)张（\(reason)）"
        if triggerHaptic {
            onRoundDidReset?()
        }
    }

    @discardableResult
    func processReport(_ report: ScreenshotRecognitionReport, receivedAt: Date = Date()) -> PureCounterOutcome {
        // 1. 屏蔽大小王并按规则上限统计清晰手牌
        let filteredHandCards = sanitizeCards(report.confirmedHandCards)
        let hasUnrecognizedHand = report.handRanks.contains { $0 == nil }
        let handCountMap = countMap(from: filteredHandCards)
        let handTotal = filteredHandCards.count
        let leftBadge = report.leftRemainingCount
        let rightBadge = report.rightRemainingCount

        // 2. 结算 / 双空屏连续 2 帧（>=2.5s）自动换局
        let isEmptyOrSettlement = (report.tableStatus == "settlement")
            || (handTotal == 0 && leftBadge == nil && rightBadge == nil && report.tablePlays.isEmpty)
        if isEmptyOrSettlement {
            if phase == .playing || phase == .bidding {
                consecutiveSettlementOrEmptyCount += 1
                if firstEmptyFrameAt == nil {
                    firstEmptyFrameAt = receivedAt
                }
                let elapsed = receivedAt.timeIntervalSince(firstEmptyFrameAt ?? receivedAt)
                if consecutiveSettlementOrEmptyCount >= 2 && (elapsed >= 2.5 || report.tableStatus == "settlement") {
                    resetRound(reason: "终局自动换局")
                    return PureCounterOutcome(
                        didMutate: true,
                        didResetRound: true,
                        didMergeKitty: false,
                        deductedSummary: "换局重置",
                        phase: phase,
                        outsideRemainingTotal: unknownOutsideHandTotal
                    )
                }
            }
            return PureCounterOutcome(
                didMutate: false,
                didResetRound: false,
                didMergeKitty: false,
                deductedSummary: "结算/空屏防抖等待",
                phase: phase,
                outsideRemainingTotal: unknownOutsideHandTotal
            )
        } else {
            consecutiveSettlementOrEmptyCount = 0
            firstEmptyFrameAt = nil
        }

        // 3. 对局结束后角标回满开局满牌区（挖坑 16/16，三代 17/17）自动切新局
        let fullOppCount = ruleProfile.initialSelfHandCount
        if (phase == .playing || phase == .settlement),
           opponentPlayedTotal > 0,
           leftBadge == fullOppCount,
           rightBadge == fullOppCount {
            resetRound(reason: "对手角标回满新局")
        }

        // 4. 整副换牌新局检测（已入局中出现 >= 3 张超出初始锚点的新牌，挖坑收底 16->20 除外）
        var didReset = false
        var didMergeKitty = false
        if hasSelfHand && !hasUnrecognizedHand && handTotal > 0 {
            let excessCards = excessCardCount(observed: handCountMap, anchor: initialSelfHand)
            let isLikelyWakengKittyPickup = (variant == .wakeng)
                && (phase == .bidding)
                && !hasMergedWakengKitty
                && (initialSelfHandTotal >= 14 && initialSelfHandTotal <= 16)
                && (handTotal >= 17 && handTotal <= 20)
                && (excessCards >= 1 && excessCards <= 4)

            if phase == .playing && excessCards >= 3 {
                resetRound(reason: "手牌整体换新局")
                didReset = true
            } else if isLikelyWakengKittyPickup {
                mergeWakengKitty(observedHand: handCountMap)
                didMergeKitty = true
            }
        }

        // 5. 锚定开局己方手牌
        var didMutate = didReset || didMergeKitty
        if !hasSelfHand && !hasUnrecognizedHand && handTotal >= max(12, ruleProfile.initialSelfHandCount - 3) {
            initialSelfHand = ruleProfile.clampCounts(handCountMap)
            liveSelfHand = initialSelfHand
            hasSelfHand = true
            didMutate = true
            if variant == .sandai {
                // 三代 51 张：0 底牌、无叫分锁，首帧立即进入对局扣牌态
                phase = .playing
            } else {
                // 挖坑 52 张：首帧若己手已 >=17（晚开启）直接 Playing，否则进入叫分锁定期
                if handTotal >= 17 {
                    hasMergedWakengKitty = true
                    phase = .playing
                } else {
                    phase = .bidding
                }
            }
        } else if !hasUnrecognizedHand && handTotal > 0 {
            liveSelfHand = ruleProfile.clampCounts(handCountMap)
        }

        // 6. 无角标亲友房自适应检测（持续看到清晰手牌但双对手角标均 nil）
        if hasSelfHand && leftBadge == nil && rightBadge == nil {
            badgeMissingStreakWhileSelfVisible += 1
            if badgeMissingStreakWhileSelfVisible >= 2 {
                isBadgeHiddenRoom = true
            }
        } else if leftBadge != nil || rightBadge != nil {
            badgeMissingStreakWhileSelfVisible = 0
            isBadgeHiddenRoom = false
        }

        if let leftBadge { leftRemainingCount = leftBadge }
        if let rightBadge { rightRemainingCount = rightBadge }

        // 7. 清理本帧已退场的桌面滞留缓存
        let visibleSeats = Set(report.tablePlays.filter { $0.status == "visible" && !$0.cards.isEmpty }.map(\.seat))
        for seat in PlayerSeat.allCases where !visibleSeats.contains(seat) {
            activeTablePlayBySeat[seat] = nil
        }

        // 8. 挖坑叫分解锁判定（防止红心4叫分 1/2/3 分气泡误扣）
        let visibleOppPlays = report.tablePlays.filter {
            ($0.seat == .left || $0.seat == .right) && $0.status == "visible" && !sanitizeCards($0.cards).isEmpty
        }
        if variant == .wakeng && phase == .bidding {
            let oppPickedKittyBadge = (leftBadge == 20 || rightBadge == 20)
            let oppCountChangedWithPlay = !visibleOppPlays.isEmpty && (
                (leftBadge != nil && leftBadge != 16)
                || (rightBadge != nil && rightBadge != 16)
                || (isBadgeHiddenRoom && !visibleOppPlays.contains(where: { play in
                    let sanitized = sanitizeCards(play.cards)
                    return sanitized.count == 1 && (sanitized[0] == .two || sanitized[0] == .three)
                }))
            )
            if oppPickedKittyBadge || oppCountChangedWithPlay {
                phase = .playing
                didMutate = true
            }
        }

        // 9. 执行桌面出牌幂等扣减（仅 Playing 状态开放）
        var deductedLabels: [String] = []
        if phase == .playing {
            let isShowdownSuspected = !isBadgeHiddenRoom
                && leftBadge == nil
                && rightBadge == nil
                && report.tablePlays.contains { sanitizeCards($0.cards).count >= 7 }

            if !isShowdownSuspected {
                for seatPlay in report.tablePlays {
                    guard seatPlay.status == "visible" else { continue }
                    let cards = sanitizeCards(seatPlay.cards)
                    guard !cards.isEmpty else { continue }

                    let seat = seatPlay.seat
                    let currentSeatBadge: Int? = (seat == .left) ? leftBadge : (seat == .right ? rightBadge : nil)
                    let prevObservedBadge = lastObservedBadgeBySeat[seat]

                    if let active = activeTablePlayBySeat[seat] {
                        if let fp = seatPlay.fingerprint, let prevFp = active.fingerprint, fp == prevFp {
                            continue
                        }
                        let sameSortedCards = cards.sorted(by: { $0.power < $1.power }) == active.cards.sorted(by: { $0.power < $1.power })
                        if sameSortedCards {
                            let badgeDroppedEnough: Bool = {
                                guard !isBadgeHiddenRoom,
                                      let nowB = currentSeatBadge,
                                      let baseB = prevObservedBadge ?? active.badgeAtDeduction else {
                                    return false
                                }
                                return (baseB - nowB) >= cards.count
                            }()
                            if !badgeDroppedEnough {
                                continue
                            }
                        }
                    }

                    activeTablePlayBySeat[seat] = (fingerprint: seatPlay.fingerprint, cards: cards, badgeAtDeduction: currentSeatBadge)
                    if seat == .selfSeat {
                        for card in cards {
                            selfPlayedCards[card, default: 0] += 1
                        }
                    } else {
                        for card in cards {
                            let maxCap = ruleProfile.maxCount(for: card)
                            let curUsed = (initialSelfHand[card] ?? 0) + (opponentPlayedCards[card] ?? 0)
                            if curUsed < maxCap {
                                opponentPlayedCards[card, default: 0] += 1
                            }
                        }
                        didMutate = true
                        let seatTag = seat == .left ? "左" : "右"
                        deductedLabels.append("\(seatTag):\(cards.map(\.displayTitle).joined())")
                    }
                }
            }
        }

        if let leftBadge { lastObservedBadgeBySeat[.left] = leftBadge }
        if let rightBadge { lastObservedBadgeBySeat[.right] = rightBadge }

        // 10. 帧间差额提示（有角标且无恶意熔断）
        updateMissingDeltaAndAlert(leftBadge: leftBadge, rightBadge: rightBadge)
        lastProcessedFingerprint = report.tableFingerprint
        lastProcessedAt = receivedAt

        let summary: String = {
            if !deductedLabels.isEmpty {
                return "已记 " + deductedLabels.joined(separator: " ")
            }
            if didMergeKitty {
                return "挖坑收4底牌入锚 · 余\(unknownOutsideHandTotal)张"
            }
            if phase == .bidding {
                return "叫分锁定(16) · 外余\(unknownOutsideHandTotal)张"
            }
            return "\(variant.shortBadgeTitle) · 外余\(unknownOutsideHandTotal)张"
        }()
        lastStatusSummary = summary

        return PureCounterOutcome(
            didMutate: didMutate,
            didResetRound: didReset,
            didMergeKitty: didMergeKitty,
            deductedSummary: summary,
            phase: phase,
            outsideRemainingTotal: unknownOutsideHandTotal
        )
    }

    // MARK: - 手动记牌微调（轻点 -1 / 长按 +1）与撤销

    @discardableResult
    func applyManualDecrement(rank: CardRank) -> Bool {
        let cap = ruleProfile.maxCount(for: rank)
        guard cap > 0 else { return false }
        let current = unknownOutsideHand[rank] ?? 0
        guard current > 0 else { return false }
        manualDeltaByRank[rank, default: 0] -= 1
        manualUndoStack.append((rank: rank, delta: -1))
        canUndo = true
        lastStatusSummary = "手动 \(rank.displayTitle) -1 · 余\(unknownOutsideHandTotal)张"
        return true
    }

    @discardableResult
    func applyManualIncrement(rank: CardRank) -> Bool {
        let cap = ruleProfile.maxCount(for: rank)
        guard cap > 0 else { return false }
        let current = unknownOutsideHand[rank] ?? 0
        guard current < cap else { return false }
        manualDeltaByRank[rank, default: 0] += 1
        manualUndoStack.append((rank: rank, delta: +1))
        canUndo = true
        lastStatusSummary = "手动 \(rank.displayTitle) +1 · 余\(unknownOutsideHandTotal)张"
        return true
    }

    @discardableResult
    func undoLastManualChange() -> Bool {
        guard let last = manualUndoStack.popLast() else {
            canUndo = false
            return false
        }
        manualDeltaByRank[last.rank, default: 0] -= last.delta
        canUndo = !manualUndoStack.isEmpty
        lastStatusSummary = "撤销手动微调 \(last.rank.displayTitle) · 余\(unknownOutsideHandTotal)张"
        return true
    }

    // MARK: - Helpers

    private func sanitizeCards(_ cards: [CardRank]) -> [CardRank] {
        var result: [CardRank] = []
        var counts = CardRank.emptyCountMap()
        for rank in cards {
            let cap = ruleProfile.maxCount(for: rank)
            guard cap > 0 else { continue }
            let next = (counts[rank] ?? 0) + 1
            if next <= cap {
                counts[rank] = next
                result.append(rank)
            }
        }
        return result
    }

    private func countMap(from cards: [CardRank]) -> [CardRank: Int] {
        var map = CardRank.emptyCountMap()
        for rank in cards {
            let cap = ruleProfile.maxCount(for: rank)
            if cap > 0 {
                map[rank] = min(cap, (map[rank] ?? 0) + 1)
            }
        }
        return map
    }

    private func excessCardCount(observed: [CardRank: Int], anchor: [CardRank: Int]) -> Int {
        var excess = 0
        for rank in CardRank.allCases {
            let diff = (observed[rank] ?? 0) - (anchor[rank] ?? 0)
            if diff > 0 { excess += diff }
        }
        return excess
    }

    private func mergeWakengKitty(observedHand: [CardRank: Int]) {
        for rank in CardRank.allCases {
            let cap = ruleProfile.maxCount(for: rank)
            guard cap > 0 else { continue }
            let extra = max(0, (observedHand[rank] ?? 0) - (initialSelfHand[rank] ?? 0))
            if extra > 0 {
                initialSelfHand[rank] = min(cap, (initialSelfHand[rank] ?? 0) + extra)
            }
        }
        liveSelfHand = ruleProfile.clampCounts(observedHand)
        hasMergedWakengKitty = true
        phase = .playing
    }

    private func updateMissingDeltaAndAlert(leftBadge: Int?, rightBadge: Int?) {
        guard phase == .playing,
              !isBadgeHiddenRoom,
              let l = leftBadge,
              let r = rightBadge else {
            missingDelta = 0
            alertBanner = nil
            return
        }
        let delta = unknownOutsideHandTotal - (l + r)
        missingDelta = delta
        if delta > 0 {
            alertBanner = "漏\(delta)张"
        } else if delta < 0 {
            alertBanner = "多扣\(abs(delta))"
        } else {
            alertBanner = nil
        }
    }
}
