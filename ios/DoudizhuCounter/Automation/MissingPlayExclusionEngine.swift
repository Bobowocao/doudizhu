//
// MissingPlayExclusionEngine.swift
// DoudizhuCounterCore (Alpha v0.7.0 - Opponent count reconciliation & unique-solution dynamic exclusion engine)
//
import Foundation

enum MissingPlayStatus: String, Codable, Sendable {
    case pending = "待排除"
    case opaque = "跨度不明/已降级预警"
    case resolved = "唯一解已自动补扣"
    case conflict = "逻辑矛盾熔断"
}

struct CandidatePlay: Codable, Sendable, Equatable, Hashable {
    let cards: [CardRank]

    init(cards: [CardRank]) {
        self.cards = cards.sorted { $0.power < $1.power }
    }

    var countMap: [CardRank: Int] {
        var map: [CardRank: Int] = [:]
        for c in cards { map[c, default: 0] += 1 }
        return map
    }

    var displayText: String {
        cards.map(\.displayTitle).joined(separator: " ")
    }
}

struct PendingMissingPlay: Identifiable, Codable, Sendable, Equatable {
    let id: UUID
    let roundId: String
    let seat: PlayerSeat
    let createdAt: Date
    var missingCount: Int
    var status: MissingPlayStatus
    var singleHandVerified: Bool
    var lowerBoundBeat: HandPlay?
    var upperBoundBeatenBy: HandPlay?
    var candidates: [CandidatePlay]
    var ruleHits: [String]
    var conflictReason: String?
    var resolvedCards: [CardRank]?
    var hadNonEmptyCandidates: Bool = false

    init(
        id: UUID = UUID(),
        roundId: String,
        seat: PlayerSeat,
        createdAt: Date = Date(),
        missingCount: Int,
        status: MissingPlayStatus,
        singleHandVerified: Bool,
        lowerBoundBeat: HandPlay?,
        upperBoundBeatenBy: HandPlay?,
        candidates: [CandidatePlay],
        ruleHits: [String],
        conflictReason: String?,
        resolvedCards: [CardRank]?,
        hadNonEmptyCandidates: Bool = false
    ) {
        self.id = id
        self.roundId = roundId
        self.seat = seat
        self.createdAt = createdAt
        self.missingCount = missingCount
        self.status = status
        self.singleHandVerified = singleHandVerified
        self.lowerBoundBeat = lowerBoundBeat
        self.upperBoundBeatenBy = upperBoundBeatenBy
        self.candidates = candidates
        self.ruleHits = ruleHits
        self.conflictReason = conflictReason
        self.resolvedCards = resolvedCards
        self.hadNonEmptyCandidates = hadNonEmptyCandidates
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(UUID.self, forKey: .id)
        self.roundId = try c.decode(String.self, forKey: .roundId)
        self.seat = try c.decode(PlayerSeat.self, forKey: .seat)
        self.createdAt = try c.decode(Date.self, forKey: .createdAt)
        self.missingCount = try c.decode(Int.self, forKey: .missingCount)
        self.status = try c.decode(MissingPlayStatus.self, forKey: .status)
        self.singleHandVerified = try c.decode(Bool.self, forKey: .singleHandVerified)
        self.lowerBoundBeat = try c.decodeIfPresent(HandPlay.self, forKey: .lowerBoundBeat)
        self.upperBoundBeatenBy = try c.decodeIfPresent(HandPlay.self, forKey: .upperBoundBeatenBy)
        self.candidates = try c.decode([CandidatePlay].self, forKey: .candidates)
        self.ruleHits = try c.decode([String].self, forKey: .ruleHits)
        self.conflictReason = try c.decodeIfPresent(String.self, forKey: .conflictReason)
        self.resolvedCards = try c.decodeIfPresent([CardRank].self, forKey: .resolvedCards)
        self.hadNonEmptyCandidates = try c.decodeIfPresent(Bool.self, forKey: .hadNonEmptyCandidates) ?? false
    }
}

struct AutoDeductionUndoSnapshot: Codable, Sendable {
    let trackerSnapshot: GameTrackerSnapshot
    let roundHistory: [RoundArchiveEntry]
    let mysteries: [PendingMissingPlay]
    let lastValidLeftCount: Int?
    let lastValidRightCount: Int?
    let deducedSeat: PlayerSeat
    let deducedCards: [CardRank]
    let ruleHits: [String]
    let triggeredAt: Date
    var recordedLeftPlaysCount: Int = 0
    var recordedRightPlaysCount: Int = 0
    var ledgerSnapshot: AtomicCardLedgerSnapshot? = nil
    var minObservedLeftCount: Int? = nil
    var minObservedRightCount: Int? = nil
    var leftConfirmedPlayedRaw: [String: Int]? = nil
    var rightConfirmedPlayedRaw: [String: Int]? = nil
}

enum ReconciliationAlertLevel: String, Codable, Sendable {
    case normal = "正常"
    case missingWarning = "漏记预警"
    case overDeductWarning = "多扣异常预警"
    case conflictAlert = "排除矛盾熔断"
}

struct ReconciliationSummary: Codable, Sendable, Equatable {
    var isFormalPlayStage: Bool = false
    var bookUnknownTotal: Int = 54
    var screenOpponentTotal: Int? = nil
    var leftCount: Int? = nil
    var rightCount: Int? = nil
    var delta: Int = 0
    var activeMysteriesCount: Int = 0
    var alertLevel: ReconciliationAlertLevel = .normal
    var pipAlertText: String? = nil
    var statusDetail: String = "尚未进入对账或牌数一致"
    var exclusionRuleHits: [String] = []
    var autoDeducedPlays: [String] = []
    var highlightedCandidateRanks: [CardRank] = []
    var conflictReason: String? = nil
    var skippedReconciliationReason: String? = nil
    var landlordGuaranteedKitty: [CardRank] = []
    var landlordEndgameKittyLocked: Bool = false

    static let empty = ReconciliationSummary()
}

struct ExclusionStepResult: Sendable {
    let didMutateDeck: Bool
    let summary: ReconciliationSummary
    let deducedPlays: [(seat: PlayerSeat, cards: [CardRank], ruleHits: [String])]
}

@MainActor
final class MissingPlayExclusionEngine {
    static let maxExplicitCandidates = 200
    static let maxActiveExplicitMysteries = 3

    private(set) var mysteries: [PendingMissingPlay] = []
    private(set) var lastValidLeftCount: Int?
    private(set) var lastValidRightCount: Int?
    private(set) var minObservedLeftCount: Int?
    private(set) var minObservedRightCount: Int?
    private(set) var lastObservedPlayOnTable: HandPlay?
    private(set) var lastObservedPlaySeat: PlayerSeat?
    private(set) var lastDeducedPlayDescription: String?
    private(set) var lastDeductionUndoSnapshot: AutoDeductionUndoSnapshot?
    private(set) var isFormalStageLatched: Bool = false
    private(set) var inferredOpponentLandlord: PlayerSeat?
    private(set) var recordedLeftPlaysCount: Int = 0
    private(set) var recordedRightPlaysCount: Int = 0
    private(set) var leftConfirmedPlayedMap: [CardRank: Int] = [:]
    private(set) var rightConfirmedPlayedMap: [CardRank: Int] = [:]
    private(set) var leftInitialBaseline: Int? = nil
    private(set) var rightInitialBaseline: Int? = nil
    private(set) var lockedPublicKittyCards: [CardRank] = []
    private(set) var seqCounter: Int = 0

    func resetForNewRound() {
        mysteries.removeAll()
        lastValidLeftCount = nil
        lastValidRightCount = nil
        minObservedLeftCount = nil
        minObservedRightCount = nil
        lastObservedPlayOnTable = nil
        lastObservedPlaySeat = nil
        lastDeducedPlayDescription = nil
        lastDeductionUndoSnapshot = nil
        isFormalStageLatched = false
        inferredOpponentLandlord = nil
        recordedLeftPlaysCount = 0
        recordedRightPlaysCount = 0
        leftConfirmedPlayedMap.removeAll()
        rightConfirmedPlayedMap.removeAll()
        leftInitialBaseline = nil
        rightInitialBaseline = nil
        lockedPublicKittyCards.removeAll()
        seqCounter = 0
    }

    func maxLegalRemainingCount(for seat: PlayerSeat) -> Int? {
        switch seat {
        case .left:
            guard let base = leftInitialBaseline else { return nil }
            return max(0, base - recordedLeftPlaysCount)
        case .right:
            guard let base = rightInitialBaseline else { return nil }
            return max(0, base - recordedRightPlaysCount)
        case .selfSeat:
            return nil
        }
    }

    func registerExternalConfirmedPlay(seat: PlayerSeat, cards: [CardRank]) {
        switch seat {
        case .left:
            recordedLeftPlaysCount += cards.count
            for c in cards { leftConfirmedPlayedMap[c, default: 0] += 1 }
        case .right:
            recordedRightPlaysCount += cards.count
            for c in cards { rightConfirmedPlayedMap[c, default: 0] += 1 }
        case .selfSeat:
            break
        }
    }

    func restore(
        mysteries: [PendingMissingPlay],
        lastValidLeftCount: Int?,
        lastValidRightCount: Int?,
        minObservedLeftCount: Int? = nil,
        minObservedRightCount: Int? = nil,
        recordedLeftPlaysCount: Int? = nil,
        recordedRightPlaysCount: Int? = nil,
        markUniquePendingAsOpaque: Bool = false,
        clearUndo: Bool = true
    ) {
        if markUniquePendingAsOpaque {
            self.mysteries = mysteries.map { item in
                guard item.status == .pending, item.candidates.count == 1 else {
                    return item
                }
                var updated = item
                updated.status = .opaque
                updated.candidates = []
                updated.singleHandVerified = false
                updated.ruleHits.append("用户已撤销自动推算，转为人工核对")
                return updated
            }
        } else {
            self.mysteries = mysteries
        }
        self.lastValidLeftCount = lastValidLeftCount
        self.lastValidRightCount = lastValidRightCount
        self.minObservedLeftCount = minObservedLeftCount ?? lastDeductionUndoSnapshot?.minObservedLeftCount ?? lastValidLeftCount
        self.minObservedRightCount = minObservedRightCount ?? lastDeductionUndoSnapshot?.minObservedRightCount ?? lastValidRightCount
        if let rl = recordedLeftPlaysCount {
            self.recordedLeftPlaysCount = rl
        } else if let snap = lastDeductionUndoSnapshot {
            self.recordedLeftPlaysCount = snap.recordedLeftPlaysCount
        }
        if let rr = recordedRightPlaysCount {
            self.recordedRightPlaysCount = rr
        } else if let snap = lastDeductionUndoSnapshot {
            self.recordedRightPlaysCount = snap.recordedRightPlaysCount
        }
        if let lMapRaw = lastDeductionUndoSnapshot?.leftConfirmedPlayedRaw {
            var map: [CardRank: Int] = [:]
            for (k, v) in lMapRaw {
                if let rank = CardRank(rawValue: k) { map[rank] = v }
            }
            self.leftConfirmedPlayedMap = map
        }
        if let rMapRaw = lastDeductionUndoSnapshot?.rightConfirmedPlayedRaw {
            var map: [CardRank: Int] = [:]
            for (k, v) in rMapRaw {
                if let rank = CardRank(rawValue: k) { map[rank] = v }
            }
            self.rightConfirmedPlayedMap = map
        }
        if clearUndo {
            self.lastDeductionUndoSnapshot = nil
        }
    }

    func clearUndoSnapshot() {
        lastDeductionUndoSnapshot = nil
    }

    var activeMysteries: [PendingMissingPlay] {
        mysteries.filter { $0.status == .pending || $0.status == .opaque || $0.status == .conflict }
    }

    /// Primary entry point used by AutoFramePipeline and XCTest reconciliation scenarios.
    func reconcileAndResolve(
        tracker: GameTrackerState,
        roundHistory: [RoundArchiveEntry],
        screenLeftCount: Int?,
        screenRightCount: Int?,
        leftRejectionReason: String?,
        rightRejectionReason: String?,
        registeredPlaysThisFrame: [(seat: PlayerSeat, cards: [CardRank])],
        selfHealedCountThisFrame: Int,
        selfInferredPlay: HandPlay? = nil,
        publicKittyOnTable: [CardRank] = [],
        lockedPublicKitty: [CardRank] = [],
        previousActivePlayBeforeFrame: HandPlay? = nil,
        previousActiveSeatBeforeFrame: PlayerSeat? = nil
    ) -> ExclusionStepResult {
        if lockedPublicKitty.count == 3 && lockedPublicKittyCards.isEmpty {
            lockedPublicKittyCards = lockedPublicKitty
        } else if tracker.publicKitty.count == 3 && lockedPublicKittyCards.isEmpty {
            lockedPublicKittyCards = tracker.publicKitty
        }
        var ruleHits: [String] = []
        var deducedPlays: [(seat: PlayerSeat, cards: [CardRank], ruleHits: [String])] = []
        var didMutateDeck = false
        var skippedReason: String?

        let priorLeft = lastValidLeftCount
        let priorRight = lastValidRightCount
        let priorPlay: HandPlay?
        let priorPlaySeat: PlayerSeat?
        if let explicit = previousActivePlayBeforeFrame {
            priorPlay = explicit
            priorPlaySeat = previousActiveSeatBeforeFrame
        } else if let inferredSelf = selfInferredPlay {
            priorPlay = inferredSelf
            priorPlaySeat = .selfSeat
        } else {
            priorPlay = lastObservedPlayOnTable
            priorPlaySeat = lastObservedPlaySeat
        }

        // Track cumulative logged opponent play counts & rank maps per seat for physical upper bounds and public kitty lower bounds.
        let regLeftCount = countForSeat(.left, in: registeredPlaysThisFrame)
        let regRightCount = countForSeat(.right, in: registeredPlaysThisFrame)
        recordedLeftPlaysCount += regLeftCount
        recordedRightPlaysCount += regRightCount
        for play in registeredPlaysThisFrame {
            if play.seat == .left {
                for c in play.cards { leftConfirmedPlayedMap[c, default: 0] += 1 }
            } else if play.seat == .right {
                for c in play.cards { rightConfirmedPlayedMap[c, default: 0] += 1 }
            }
        }

        // Update formal-play stage gate (suppress alerts during deal / grab-landlord phase,
        // but unconditionally latch as soon as formal play starts — including mid-game fallback when opponents < 17 or legal table plays arrive).
        let unattributedKitty = (!publicKittyOnTable.isEmpty && tracker.landlord == nil)
        let hasLegalOpponentPlayThisFrame = registeredPlaysThisFrame.contains {
            ($0.seat == .left || $0.seat == .right) && !$0.cards.isEmpty
        }
        let opponentCountEnteredPlay = (screenLeftCount.map { $0 >= 0 && $0 != 17 && $0 != 20 } ?? false)
            || (screenRightCount.map { $0 >= 0 && $0 != 17 && $0 != 20 } ?? false)
        if hasLegalOpponentPlayThisFrame
            || opponentCountEnteredPlay
            || tracker.playedCardsTotal > 0
            || (!unattributedKitty && (
                tracker.landlord != nil
                || tracker.knownHandTotal == 20
                || screenLeftCount == 20
                || screenRightCount == 20
            )) {
            isFormalStageLatched = true
        }
        if tracker.landlord == nil {
            if screenLeftCount == 20 { inferredOpponentLandlord = .left }
            else if screenRightCount == 20 { inferredOpponentLandlord = .right }
        }

        // Validate left/right readings with occlusion & monotonic non-increasing guards.
        var usableLeft: Int?
        var usableRight: Int?

        if let rawL = screenLeftCount {
            let isLegitimateLeftKittyPickup = (tracker.playedCardsTotal == 0
                && registeredPlaysThisFrame.isEmpty
                && priorLeft == 17
                && rawL == 20
                && (screenRightCount ?? priorRight ?? 17) == 17)
            if isLegitimateLeftKittyPickup {
                leftInitialBaseline = 20
            } else if leftInitialBaseline == nil {
                leftInitialBaseline = priorLeft ?? rawL
            }
            if isFormalStageLatched, let prevL = priorLeft, rawL > prevL, !isLegitimateLeftKittyPickup {
                if let maxLegalL = maxLegalRemainingCount(for: .left), rawL <= maxLegalL {
                    usableLeft = rawL
                    lastValidLeftCount = rawL
                    minObservedLeftCount = minObservedLeftCount.map { $0 < rawL ? rawL : $0 } ?? rawL
                    rollbackReboundMysteries(for: .left, recoveredCount: rawL - prevL, ruleHits: &ruleHits)
                    ruleHits.append("角标回弹自愈(左:\(prevL)→\(rawL))")
                } else {
                    skippedReason = appendNote(skippedReason, "左家张数异常跳升(\(prevL)→\(rawL))，判定视觉误读已忽略")
                }
            } else {
                usableLeft = rawL
                lastValidLeftCount = rawL
                minObservedLeftCount = minObservedLeftCount.map { min($0, rawL) } ?? rawL
            }
        } else {
            if leftInitialBaseline == nil, let prevL = priorLeft {
                leftInitialBaseline = prevL
            }
            if regLeftCount > 0, let prevL = priorLeft {
                let inferredL = max(0, prevL - regLeftCount)
                lastValidLeftCount = inferredL
                minObservedLeftCount = minObservedLeftCount.map { min($0, inferredL) } ?? inferredL
            }
            if let why = leftRejectionReason {
                skippedReason = appendNote(skippedReason, "左家角标跳过：\(why)")
            }
        }

        if let rawR = screenRightCount {
            let isLegitimateRightKittyPickup = (tracker.playedCardsTotal == 0
                && registeredPlaysThisFrame.isEmpty
                && priorRight == 17
                && rawR == 20
                && (screenLeftCount ?? priorLeft ?? 17) == 17)
            if isLegitimateRightKittyPickup {
                rightInitialBaseline = 20
            } else if rightInitialBaseline == nil {
                rightInitialBaseline = priorRight ?? rawR
            }
            if isFormalStageLatched, let prevR = priorRight, rawR > prevR, !isLegitimateRightKittyPickup {
                if let maxLegalR = maxLegalRemainingCount(for: .right), rawR <= maxLegalR {
                    usableRight = rawR
                    lastValidRightCount = rawR
                    minObservedRightCount = minObservedRightCount.map { $0 < rawR ? rawR : $0 } ?? rawR
                    rollbackReboundMysteries(for: .right, recoveredCount: rawR - prevR, ruleHits: &ruleHits)
                    ruleHits.append("角标回弹自愈(右:\(prevR)→\(rawR))")
                } else {
                    skippedReason = appendNote(skippedReason, "右家张数异常跳升(\(prevR)→\(rawR))，判定视觉误读已忽略")
                }
            } else {
                usableRight = rawR
                lastValidRightCount = rawR
                minObservedRightCount = minObservedRightCount.map { min($0, rawR) } ?? rawR
            }
        } else {
            if rightInitialBaseline == nil, let prevR = priorRight {
                rightInitialBaseline = prevR
            }
            if regRightCount > 0, let prevR = priorRight {
                let inferredR = max(0, prevR - regRightCount)
                lastValidRightCount = inferredR
                minObservedRightCount = minObservedRightCount.map { min($0, inferredR) } ?? inferredR
            }
            if let why = rightRejectionReason {
                skippedReason = appendNote(skippedReason, "右家角标跳过：\(why)")
            }
        }

        if let inferredSelf = selfInferredPlay,
           !registeredPlaysThisFrame.contains(where: { $0.seat == .selfSeat }) {
            lastObservedPlayOnTable = inferredSelf
            lastObservedPlaySeat = .selfSeat
        }
        if let lastReg = registeredPlaysThisFrame.last,
           let classified = DoudizhuRules.classify(lastReg.cards) {
            lastObservedPlayOnTable = classified
            lastObservedPlaySeat = lastReg.seat
        }

        // Opening zero-play zero-blame iron rule: before any card is played on table, never blame opponents or fire conflictAlert.
        if tracker.playedCardsTotal == 0,
           let currL = usableLeft,
           let currR = usableRight,
           ((currL == 17 && currR == 17) || (currL == 20 && currR == 17) || (currL == 17 && currR == 20)) {
            let bookTotal = tracker.unknownOutsideHandTotal
            let screenTotal = currL + currR
            let rawDelta = bookTotal - screenTotal
            let hasKitty = !publicKittyOnTable.isEmpty
            let pipMsg: String? = (rawDelta > 0 && !hasKitty) ? "⚠️ 开局手牌待核对" : nil
            let detail: String
            if rawDelta <= 0 {
                detail = "开局牌数与屏幕对账一致"
            } else if hasKitty {
                detail = "加倍亮底牌阶段，等待底牌落入后自动对账"
            } else {
                detail = "开局尚未出牌，己方手牌待核对（差\(rawDelta)张），绝不归因对手"
            }
            let summary = ReconciliationSummary(
                isFormalPlayStage: isFormalStageLatched,
                bookUnknownTotal: bookTotal,
                screenOpponentTotal: screenTotal,
                leftCount: currL,
                rightCount: currR,
                delta: max(0, rawDelta),
                activeMysteriesCount: 0,
                alertLevel: .normal,
                pipAlertText: pipMsg,
                statusDetail: detail,
                exclusionRuleHits: [],
                autoDeducedPlays: [],
                highlightedCandidateRanks: [],
                conflictReason: nil,
                skippedReconciliationReason: skippedReason
            )
            return ExclusionStepResult(didMutateDeck: false, summary: summary, deducedPlays: [])
        }

        guard isFormalStageLatched else {
            let summary = ReconciliationSummary(
                isFormalPlayStage: false,
                bookUnknownTotal: tracker.unknownOutsideHandTotal,
                screenOpponentTotal: (usableLeft != nil && usableRight != nil) ? (usableLeft! + usableRight!) : nil,
                leftCount: usableLeft,
                rightCount: usableRight,
                delta: 0,
                activeMysteriesCount: 0,
                alertLevel: .normal,
                pipAlertText: nil,
                statusDetail: "发牌/抢地主阶段，未启用漏记报警",
                exclusionRuleHits: [],
                autoDeducedPlays: [],
                highlightedCandidateRanks: [],
                conflictReason: nil,
                skippedReconciliationReason: skippedReason
            )
            return ExclusionStepResult(didMutateDeck: false, summary: summary, deducedPlays: [])
        }

        // If either opponent's count is unavailable (nil due to occlusion or end-of-round), skip creating new delta alarms,
        // while still re-evaluating any existing active mysteries if new cards entered playedCards.
        let bothCountsValid = (usableLeft != nil && usableRight != nil)
        var overDeductedDelta: Int? = nil

        if bothCountsValid, let currL = usableLeft, let currR = usableRight {
            let tBook = tracker.unknownOutsideHandTotal
            let tScreen = currL + currR
            let totalDelta = tBook - tScreen

            if totalDelta < 0 {
                overDeductedDelta = -totalDelta
            } else if totalDelta > 37 {
                // Global physical hard bound (Defect 3): missing cards can never exceed 37.
                if !activeMysteries.contains(where: { $0.status == .conflict }) {
                    var overflowConflict = makeOpaqueMystery(
                        seat: .left,
                        missingCount: totalDelta,
                        tracker: tracker,
                        reason: "全局对账差额越界"
                    )
                    overflowConflict.status = .conflict
                    overflowConflict.conflictReason = "全局漏记数 \(totalDelta) 超过物理上限 37 张，已安全熔断禁止归属"
                    mysteries.append(overflowConflict)
                }
                ruleHits.append("物理上限熔断(delta=\(totalDelta)>37)")
            } else if totalDelta == 0 {
                // Close any lingering open mysteries if user manually reconciled the deck to match screen.
                closePendingMysteriesOnManualClear()
            } else {
                let alreadyTrackedMissing = activeMysteries.reduce(0) { $0 + $1.missingCount }
                var newMissing = totalDelta - alreadyTrackedMissing
                if newMissing < 0 {
                    // User partially manually compensated missing cards: trim opaque/oldest mysteries to match delta.
                    trimActiveMysteriesToMatch(targetMissingTotal: totalDelta)
                    newMissing = 0
                }

                if newMissing > 0 {
                    let rawDropL = priorLeft.map { max(0, $0 - currL) } ?? 0
                    let rawDropR = priorRight.map { max(0, $0 - currR) } ?? 0
                    let unloggedL = max(0, rawDropL - regLeftCount)
                    let unloggedR = max(0, rawDropR - regRightCount)

                    let trackedL = activeMysteries.filter { $0.seat == .left }.reduce(0) { $0 + $1.missingCount }
                    let trackedR = activeMysteries.filter { $0.seat == .right }.reduce(0) { $0 + $1.missingCount }
                    let leftPhysicalRoom = max(0, 20 - currL - recordedLeftPlaysCount - trackedL)
                    let rightPhysicalRoom = max(0, 20 - currR - recordedRightPlaysCount - trackedR)

                    createMysteriesForMissingDelta(
                        newMissing: newMissing,
                        unloggedL: unloggedL,
                        unloggedR: unloggedR,
                        leftPhysicalRoom: leftPhysicalRoom,
                        rightPhysicalRoom: rightPhysicalRoom,
                        registeredPlaysThisFrame: registeredPlaysThisFrame,
                        selfHealedCountThisFrame: selfHealedCountThisFrame,
                        selfInferredPlay: selfInferredPlay,
                        priorPlay: priorPlay,
                        priorPlaySeat: priorPlaySeat,
                        tracker: tracker,
                        ruleHits: &ruleHits
                    )
                }
            }
        } else {
            if skippedReason == nil {
                skippedReason = "至少一侧余牌角标未高置信识别，本帧跳过张数对账"
            }
        }

        // Link immediate next counter-play as Rule 2 upper bound if strictly eligible.
        attachUpperBoundIfEligible(
            registeredPlaysThisFrame: registeredPlaysThisFrame,
            selfHealedCountThisFrame: selfHealedCountThisFrame,
            selfInferredPlay: selfInferredPlay
        )

        // Run fixed-point exclusion propagation across all active mysteries (Rules 1-5) and auto-deduct unique solutions.
        let loopOutcome = runExclusionFixedPoint(
            tracker: tracker,
            roundHistory: roundHistory,
            currLeft: usableLeft,
            currRight: usableRight
        )
        if loopOutcome.didMutateDeck {
            didMutateDeck = true
        }
        ruleHits.append(contentsOf: loopOutcome.ruleHits)
        deducedPlays.append(contentsOf: loopOutcome.deducedPlays)

        let summary = buildSummary(
            tracker: tracker,
            currLeft: usableLeft,
            currRight: usableRight,
            overDeductedDelta: overDeductedDelta,
            ruleHits: Array(NSOrderedSet(array: ruleHits)) as? [String] ?? ruleHits,
            deducedPlays: deducedPlays,
            skippedReason: skippedReason
        )
        return ExclusionStepResult(
            didMutateDeck: didMutateDeck,
            summary: summary,
            deducedPlays: deducedPlays
        )
    }

    /// Creates one or more mysteries depending on attribution certainty, physical room caps & single-hand gating.
    private func createMysteriesForMissingDelta(
        newMissing: Int,
        unloggedL: Int,
        unloggedR: Int,
        leftPhysicalRoom: Int,
        rightPhysicalRoom: Int,
        registeredPlaysThisFrame: [(seat: PlayerSeat, cards: [CardRank])],
        selfHealedCountThisFrame: Int,
        selfInferredPlay: HandPlay?,
        priorPlay: HandPlay?,
        priorPlaySeat: PlayerSeat?,
        tracker: GameTrackerState,
        ruleHits: inout [String]
    ) {
        let tooManyMysteries = activeMysteries.count >= Self.maxActiveExplicitMysteries
        let selfGapSafe = (selfHealedCountThisFrame == 0 || selfInferredPlay != nil)

        // Strict single-hand verification with per-seat physical room guard (20 - curr - recorded - tracked).
        if !tooManyMysteries && selfGapSafe {
            if unloggedL == newMissing && unloggedR == 0 && newMissing <= leftPhysicalRoom {
                let mystery = buildMystery(
                    seat: .left,
                    missingCount: newMissing,
                    registeredPlaysThisFrame: registeredPlaysThisFrame,
                    priorPlay: priorPlay,
                    priorPlaySeat: priorPlaySeat,
                    tracker: tracker,
                    ruleHits: &ruleHits
                )
                mysteries.append(mystery)
                return
            }
            if unloggedR == newMissing && unloggedL == 0 && newMissing <= rightPhysicalRoom {
                let mystery = buildMystery(
                    seat: .right,
                    missingCount: newMissing,
                    registeredPlaysThisFrame: registeredPlaysThisFrame,
                    priorPlay: priorPlay,
                    priorPlaySeat: priorPlaySeat,
                    tracker: tracker,
                    ruleHits: &ruleHits
                )
                mysteries.append(mystery)
                return
            }
        }

        // Unclear multi-seat / cross-round span -> safe downgrade to opaque mystery bounded by per-seat physical room.
        if unloggedL > 0 && unloggedR > 0 && (unloggedL + unloggedR == newMissing)
            && unloggedL <= leftPhysicalRoom && unloggedR <= rightPhysicalRoom {
            mysteries.append(makeOpaqueMystery(seat: .left, missingCount: unloggedL, tracker: tracker, reason: "多玩家同时变化，降级为不透明悬案"))
            mysteries.append(makeOpaqueMystery(seat: .right, missingCount: unloggedR, tracker: tracker, reason: "多玩家同时变化，降级为不透明悬案"))
            ruleHits.append("安全降级(opaque): 多家同时漏记")
            return
        }

        let preferRight = unloggedR > unloggedL
        let firstSeat: PlayerSeat = preferRight ? .right : .left
        let secondSeat: PlayerSeat = preferRight ? .left : .right
        let firstCap = preferRight ? rightPhysicalRoom : leftPhysicalRoom
        let secondCap = preferRight ? leftPhysicalRoom : rightPhysicalRoom

        let assignFirst = min(newMissing, firstCap)
        let assignSecond = min(newMissing - assignFirst, secondCap)
        if assignFirst + assignSecond < newMissing {
            var conflictMystery = makeOpaqueMystery(
                seat: firstSeat,
                missingCount: newMissing,
                tracker: tracker,
                reason: "单家归属超物理上限，安全熔断"
            )
            conflictMystery.status = .conflict
            conflictMystery.conflictReason = "漏记 \(newMissing) 张超过两家物理余量上限(左≤\(leftPhysicalRoom),右≤\(rightPhysicalRoom))，已安全熔断"
            mysteries.append(conflictMystery)
            ruleHits.append("单家物理上限熔断")
            return
        }
        if assignFirst > 0 {
            mysteries.append(makeOpaqueMystery(seat: firstSeat, missingCount: assignFirst, tracker: tracker, reason: "跨越多轮或跨度不明，安全降级不套牌型"))
        }
        if assignSecond > 0 {
            mysteries.append(makeOpaqueMystery(seat: secondSeat, missingCount: assignSecond, tracker: tracker, reason: "按物理上限拆分余量，安全降级不套牌型"))
        }
        ruleHits.append("安全降级(opaque): 跨度不明")
    }

    private func buildMystery(
        seat: PlayerSeat,
        missingCount: Int,
        registeredPlaysThisFrame: [(seat: PlayerSeat, cards: [CardRank])],
        priorPlay: HandPlay?,
        priorPlaySeat: PlayerSeat?,
        tracker: GameTrackerState,
        ruleHits: inout [String]
    ) -> PendingMissingPlay {
        // Check if current frame has a single follow-up play by the NEXT seat acting as Rule 2 upper bound.
        var upperBound: HandPlay? = nil
        var lowerBound: HandPlay? = nil

        if registeredPlaysThisFrame.count == 1,
           let reg = registeredPlaysThisFrame.first,
           reg.seat != seat,
           let classifiedUpper = DoudizhuRules.classify(reg.cards) {
            upperBound = classifiedUpper
        }

        if let prevPlay = priorPlay, let prevSeat = priorPlaySeat, prevSeat != seat {
            // If an upper bound already exists in the same frame and is compatible with beating priorPlay
            // OR priorPlay is recent active play without reset:
            lowerBound = prevPlay
        }

        // Rule 2 & 3 gating: require bounded single-hand count (<= 6 or explicit Rule 2 bracket) and <= 200 candidates.
        guard missingCount <= 6 || (lowerBound != nil && (upperBound != nil || missingCount <= 12)) else {
            ruleHits.append("安全降级(opaque): 漏记张数 \(missingCount) 超单手安全枚举上限")
            return makeOpaqueMystery(seat: seat, missingCount: missingCount, tracker: tracker, reason: "漏记张数过多安全降级")
        }

        let candidates = generateSingleHandCandidates(
            count: missingCount,
            pool: tracker.unknownOutsideHand,
            lowerBound: lowerBound,
            upperBound: upperBound,
            cap: Self.maxExplicitCandidates
        )

        guard let validCandidates = candidates else {
            ruleHits.append("安全降级(opaque): 候选集超过 \(Self.maxExplicitCandidates) 个组合上限")
            return makeOpaqueMystery(seat: seat, missingCount: missingCount, tracker: tracker, reason: "候选超过组合预算")
        }

        var hits = ["规则1(余量守恒)", "规则3(单手合法牌型)"]
        if lowerBound != nil || upperBound != nil {
            hits.append("规则2(前后夹逼)")
        }
        ruleHits.append(contentsOf: hits)

        return PendingMissingPlay(
            id: UUID(),
            roundId: tracker.roundId,
            seat: seat,
            createdAt: Date(),
            missingCount: missingCount,
            status: .pending,
            singleHandVerified: true,
            lowerBoundBeat: lowerBound,
            upperBoundBeatenBy: upperBound,
            candidates: validCandidates,
            ruleHits: hits,
            conflictReason: nil,
            resolvedCards: nil,
            hadNonEmptyCandidates: !validCandidates.isEmpty
        )
    }

    private func makeOpaqueMystery(
        seat: PlayerSeat,
        missingCount: Int,
        tracker: GameTrackerState,
        reason: String
    ) -> PendingMissingPlay {
        PendingMissingPlay(
            id: UUID(),
            roundId: tracker.roundId,
            seat: seat,
            createdAt: Date(),
            missingCount: missingCount,
            status: .opaque,
            singleHandVerified: false,
            lowerBoundBeat: nil,
            upperBoundBeatenBy: nil,
            candidates: [],
            ruleHits: [reason],
            conflictReason: nil,
            resolvedCards: nil
        )
    }

    private func attachUpperBoundIfEligible(
        registeredPlaysThisFrame: [(seat: PlayerSeat, cards: [CardRank])],
        selfHealedCountThisFrame: Int,
        selfInferredPlay: HandPlay? = nil
    ) {
        // Attach immediate counter-play as Rule 2 upper bound only when a single explicit mystery is still open,
        // no unclear self-healing gap happened, and a different seat played a valid play that could plausibly follow it.
        guard (selfHealedCountThisFrame == 0 || selfInferredPlay != nil),
              registeredPlaysThisFrame.count == 1,
              let reg = registeredPlaysThisFrame.first,
              let nextPlay = DoudizhuRules.classify(reg.cards),
              let idx = mysteries.lastIndex(where: { $0.status == .pending && $0.singleHandVerified && $0.upperBoundBeatenBy == nil }) else {
            return
        }
        guard mysteries[idx].seat != reg.seat else { return }
        let anyBeaten = mysteries[idx].candidates.contains { cand in
            guard let p = DoudizhuRules.classify(cand.cards) else { return false }
            return DoudizhuRules.canBeat(nextPlay, target: p)
        }
        // Only tighten upper bound if the follow-up play can actually beat at least one candidate (guards against a fresh lead after 2 passes!).
        if anyBeaten {
            mysteries[idx].upperBoundBeatenBy = nextPlay
            if !mysteries[idx].ruleHits.contains("规则2(前后夹逼)") {
                mysteries[idx].ruleHits.append("规则2(前后夹逼)")
            }
        }
    }

    /// Runs iterative constraint propagation across Rules 1, 2, 3, 4, 5 until fixed point.
    private func runExclusionFixedPoint(
        tracker: GameTrackerState,
        roundHistory: [RoundArchiveEntry],
        currLeft: Int?,
        currRight: Int?
    ) -> (didMutateDeck: Bool, ruleHits: [String], deducedPlays: [(seat: PlayerSeat, cards: [CardRank], ruleHits: [String])]) {
        var didMutate = false
        var ruleHits: [String] = []
        var deducedPlays: [(seat: PlayerSeat, cards: [CardRank], ruleHits: [String])] = []

        var changed = true
        var guardPasses = 0
        while changed && guardPasses < 8 {
            changed = false
            guardPasses += 1

            let pool = tracker.unknownOutsideHand
            let effectiveLandlord = tracker.landlord ?? inferredOpponentLandlord
            let unplayedKitty = computeLandlordGuaranteedKittyCards(
                tracker: tracker,
                landlordSeat: effectiveLandlord,
                lockedPublicKitty: lockedPublicKittyCards
            )
            let unplayedKittyMap = countMap(unplayedKitty)
            let landlordHasOpenMystery = (effectiveLandlord == .left || effectiveLandlord == .right)
                && activeMysteries.contains { $0.seat == effectiveLandlord }
            let landlordScreenCount: Int? = {
                guard let ll = effectiveLandlord else { return nil }
                switch ll {
                case .left: return currLeft ?? lastValidLeftCount
                case .right: return currRight ?? lastValidRightCount
                case .selfSeat: return tracker.knownHandTotal
                }
            }()

            // Step A: Filter each pending explicit mystery independently via Rule 1 + Rule 2 + Rule 3.
            for idx in mysteries.indices where mysteries[idx].status == .pending {
                let beforeCount = mysteries[idx].candidates.count
                mysteries[idx].candidates = mysteries[idx].candidates.filter { cand in
                    let map = cand.countMap
                    // Rule 1: Deck pool conservation
                    for (rank, need) in map where need > (pool[rank] ?? 0) {
                        return false
                    }
                    // Rule 3 + Rule 2 bounds
                    guard let play = DoudizhuRules.classify(cand.cards) else { return false }
                    if let lb = mysteries[idx].lowerBoundBeat, !DoudizhuRules.canBeat(play, target: lb) {
                        return false
                    }
                    if let ub = mysteries[idx].upperBoundBeatenBy, !DoudizhuRules.canBeat(ub, target: play) {
                        return false
                    }
                    return true
                }
                if mysteries[idx].candidates.count != beforeCount {
                    changed = true
                    ruleHits.append("规则1/2/3剪枝(\(seatLabel(mysteries[idx].seat)): \(beforeCount)→\(mysteries[idx].candidates.count))")
                }
            }

            // Step B1: Rule 5 Farmer Pool Pruning (only when landlord has NO unresolved open mystery — conservative 0% mis-deduct guard).
            if let ll = effectiveLandlord,
               (ll == .left || ll == .right),
               !landlordHasOpenMystery,
               !unplayedKittyMap.isEmpty {
                for idx in mysteries.indices where mysteries[idx].status == .pending && mysteries[idx].seat != ll {
                    let before = mysteries[idx].candidates.count
                    mysteries[idx].candidates = mysteries[idx].candidates.filter { cand in
                        for (rank, need) in cand.countMap {
                            let farmerMax = max(0, (pool[rank] ?? 0) - (unplayedKittyMap[rank] ?? 0))
                            if need > farmerMax { return false }
                        }
                        return true
                    }
                    if mysteries[idx].candidates.count != before {
                        changed = true
                        if !mysteries[idx].ruleHits.contains("规则5(明底牌农民池剪枝)") {
                            mysteries[idx].ruleHits.append("规则5(明底牌农民池剪枝)")
                        }
                        ruleHits.append("规则5(明底牌农民池剪枝 \(seatLabel(mysteries[idx].seat)): \(before)→\(mysteries[idx].candidates.count))")
                    }
                }
            }

            // Step B2: Rule 5 (Public kitty capacity squeeze on opponent landlord).
            if let ll = effectiveLandlord, ll != .selfSeat, !unplayedKitty.isEmpty, let llScreen = landlordScreenCount {
                let requiredFromKitty = max(0, unplayedKitty.count - llScreen)
                let opaqueCapacityOnLandlord = mysteries
                    .filter { $0.seat == ll && $0.status == .opaque }
                    .reduce(0) { $0 + $1.missingCount }
                let minExplicitKittyRequired = max(0, requiredFromKitty - opaqueCapacityOnLandlord)

                if minExplicitKittyRequired > 0 {
                    let llIndices = mysteries.indices.filter { mysteries[$0].seat == ll && mysteries[$0].status == .pending }
                    if llIndices.count == 1, let singleIdx = llIndices.first {
                        let before = mysteries[singleIdx].candidates.count
                        mysteries[singleIdx].candidates = mysteries[singleIdx].candidates.filter { cand in
                            countOverlap(cand.countMap, unplayedKittyMap) >= minExplicitKittyRequired
                        }
                        if mysteries[singleIdx].candidates.count != before {
                            changed = true
                            if !mysteries[singleIdx].ruleHits.contains("规则5(明底牌挤压)") {
                                mysteries[singleIdx].ruleHits.append("规则5(明底牌挤压)")
                            }
                            ruleHits.append("规则5(明底牌挤压: 至少含底牌\(minExplicitKittyRequired)张, \(before)→\(mysteries[singleIdx].candidates.count))")
                        }
                    } else if llIndices.count >= 2 && llIndices.count <= Self.maxActiveExplicitMysteries {
                        // Joint kitty check handled inside Rule 4 joint propagation below.
                        ruleHits.append("规则5(明底牌联合下界≥\(minExplicitKittyRequired))")
                    }
                }
            }

            // Step C: Rule 4 (Multi-mystery joint conservation + joint Rule 5 propagation).
            let pendingIndices = mysteries.indices.filter { mysteries[$0].status == .pending }
            if pendingIndices.count >= 2 && pendingIndices.count <= Self.maxActiveExplicitMysteries {
                let landlordRequiredExplicit: (seat: PlayerSeat, minKitty: Int)? = {
                    guard let ll = effectiveLandlord, ll != .selfSeat, !unplayedKitty.isEmpty, let llScreen = landlordScreenCount else {
                        return nil
                    }
                    let req = max(0, unplayedKitty.count - llScreen)
                    let opaqueCap = mysteries.filter { $0.seat == ll && $0.status == .opaque }.reduce(0) { $0 + $1.missingCount }
                    let need = max(0, req - opaqueCap)
                    return need > 0 ? (ll, need) : nil
                }()

                for targetIdx in pendingIndices {
                    let otherIndices = pendingIndices.filter { $0 != targetIdx }
                    let before = mysteries[targetIdx].candidates.count
                    mysteries[targetIdx].candidates = mysteries[targetIdx].candidates.filter { cand in
                        var nextPool = pool
                        for (rank, need) in cand.countMap {
                            guard (nextPool[rank] ?? 0) >= need else { return false }
                            nextPool[rank, default: 0] -= need
                        }
                        let initialKittyHit = (landlordRequiredExplicit?.seat == mysteries[targetIdx].seat)
                            ? countOverlap(cand.countMap, unplayedKittyMap)
                            : 0
                        return canAssignJointly(
                            mysteryIndices: otherIndices,
                            pos: 0,
                            remainingPool: nextPool,
                            landlordSeat: landlordRequiredExplicit?.seat,
                            minKittyTotal: landlordRequiredExplicit?.minKitty ?? 0,
                            accumulatedKitty: initialKittyHit,
                            unplayedKittyMap: unplayedKittyMap
                        )
                    }
                    if mysteries[targetIdx].candidates.count != before {
                        changed = true
                        if !mysteries[targetIdx].ruleHits.contains("规则4(联合守恒传播)") {
                            mysteries[targetIdx].ruleHits.append("规则4(联合守恒传播)")
                        }
                        ruleHits.append("规则4(联合剪枝 \(seatLabel(mysteries[targetIdx].seat)): \(before)→\(mysteries[targetIdx].candidates.count))")
                    }
                }
            }

            // Step D: Three-state resolution (0 -> conflict circuit-breaker; 1 -> atomic deduct with undo; >=2 -> hold).
            for idx in mysteries.indices where mysteries[idx].status == .pending {
                let cands = mysteries[idx].candidates
                if cands.isEmpty {
                    let missingCnt = mysteries[idx].missingCount
                    let shouldDegradeToOpaque = missingCnt >= 3 || (missingCnt >= 2 && mysteries[idx].hadNonEmptyCandidates)
                    if shouldDegradeToOpaque {
                        mysteries[idx].status = .opaque
                        mysteries[idx].singleHandVerified = false
                        mysteries[idx].conflictReason = nil
                        if !mysteries[idx].ruleHits.contains("安全降级(opaque): 多张漏牌0解不熔断") {
                            mysteries[idx].ruleHits.append("安全降级(opaque): 多张漏牌0解不熔断")
                        }
                        changed = true
                        ruleHits.append("安全降级(opaque): 多张漏牌0解不熔断")
                    } else {
                        mysteries[idx].status = .conflict
                        mysteries[idx].conflictReason = "\(seatLabel(mysteries[idx].seat))漏 \(missingCnt) 张悬案候选归零（疑为角标/手牌/规则冲突），已熔断交人工核查"
                        changed = true
                        ruleHits.append("三态C(0解矛盾熔断)")
                    }
                    continue
                }
                if cands.count == 1, let unique = cands.first {
                    let beforeUndoSnap = AutoDeductionUndoSnapshot(
                        trackerSnapshot: tracker.makeSnapshot(),
                        roundHistory: roundHistory,
                        mysteries: mysteries,
                        lastValidLeftCount: lastValidLeftCount,
                        lastValidRightCount: lastValidRightCount,
                        deducedSeat: mysteries[idx].seat,
                        deducedCards: unique.cards,
                        ruleHits: mysteries[idx].ruleHits,
                        triggeredAt: Date(),
                        recordedLeftPlaysCount: recordedLeftPlaysCount,
                        recordedRightPlaysCount: recordedRightPlaysCount,
                        minObservedLeftCount: minObservedLeftCount,
                        minObservedRightCount: minObservedRightCount,
                        leftConfirmedPlayedRaw: Dictionary(uniqueKeysWithValues: leftConfirmedPlayedMap.map { ($0.key.rawValue, $0.value) }),
                        rightConfirmedPlayedRaw: Dictionary(uniqueKeysWithValues: rightConfirmedPlayedMap.map { ($0.key.rawValue, $0.value) })
                    )
                    seqCounter += 1
                    let eid = "deduce:\(tracker.roundId):\(mysteries[idx].id.uuidString):\(seqCounter)"
                    let ok = tracker.recordPlay(
                        eventId: eid,
                        player: mysteries[idx].seat,
                        cards: unique.cards,
                        confidence: 1.0,
                        enforceBeatRule: false
                    )
                    if ok && tracker.verifyFiveViewConservation() {
                        lastDeductionUndoSnapshot = beforeUndoSnap
                        if mysteries[idx].seat == .left {
                            recordedLeftPlaysCount += unique.cards.count
                            for c in unique.cards { leftConfirmedPlayedMap[c, default: 0] += 1 }
                        } else if mysteries[idx].seat == .right {
                            recordedRightPlaysCount += unique.cards.count
                            for c in unique.cards { rightConfirmedPlayedMap[c, default: 0] += 1 }
                        }
                        mysteries[idx].status = .resolved
                        mysteries[idx].resolvedCards = unique.cards
                        let hits = Array(NSOrderedSet(array: mysteries[idx].ruleHits + ["三态A(唯一解自动补扣)"])) as? [String] ?? mysteries[idx].ruleHits
                        mysteries[idx].ruleHits = hits
                        lastDeducedPlayDescription = "\(seatLabel(mysteries[idx].seat)):\(unique.displayText)"
                        deducedPlays.append((seat: mysteries[idx].seat, cards: unique.cards, ruleHits: hits))
                        ruleHits.append("唯一解补扣(\(seatLabel(mysteries[idx].seat)): \(unique.displayText))")
                        didMutate = true
                        changed = true
                    } else {
                        if mysteries[idx].missingCount >= 2 {
                            mysteries[idx].status = .opaque
                            mysteries[idx].singleHandVerified = false
                            mysteries[idx].conflictReason = nil
                            ruleHits.append("安全降级(opaque): 守恒拦截多张漏牌不熔断")
                        } else {
                            mysteries[idx].status = .conflict
                            mysteries[idx].conflictReason = tracker.anomalies.last?.detail ?? "唯一解扣牌触发54张守恒拦截，已安全熔断"
                            ruleHits.append("三态C(守恒熔断)")
                        }
                        changed = true
                    }
                }
            }
        }

        return (didMutate, ruleHits, deducedPlays)
    }

    private func canAssignJointly(
        mysteryIndices: [Int],
        pos: Int,
        remainingPool: [CardRank: Int],
        landlordSeat: PlayerSeat?,
        minKittyTotal: Int,
        accumulatedKitty: Int,
        unplayedKittyMap: [CardRank: Int]
    ) -> Bool {
        if pos >= mysteryIndices.count {
            if landlordSeat != nil && accumulatedKitty < minKittyTotal {
                return false
            }
            return true
        }
        let mIdx = mysteryIndices[pos]
        let isLL = (landlordSeat == mysteries[mIdx].seat)
        for cand in mysteries[mIdx].candidates {
            var nextPool = remainingPool
            var feasible = true
            for (rank, need) in cand.countMap {
                if (nextPool[rank] ?? 0) < need {
                    feasible = false
                    break
                }
                nextPool[rank, default: 0] -= need
            }
            if !feasible { continue }
            let kittyAdd = isLL ? countOverlap(cand.countMap, unplayedKittyMap) : 0
            if canAssignJointly(
                mysteryIndices: mysteryIndices,
                pos: pos + 1,
                remainingPool: nextPool,
                landlordSeat: landlordSeat,
                minKittyTotal: minKittyTotal,
                accumulatedKitty: accumulatedKitty + kittyAdd,
                unplayedKittyMap: unplayedKittyMap
            ) {
                return true
            }
        }
        return false
    }

    /// Builds a read-only reconciliation summary without re-running fixed-point auto-deduction.
    func buildCurrentSummary(tracker: GameTrackerState) -> ReconciliationSummary {
        let overDeductedDelta: Int? = (lastValidLeftCount != nil && lastValidRightCount != nil)
            ? max(0, (lastValidLeftCount! + lastValidRightCount!) - tracker.unknownOutsideHandTotal).nilIfZero
            : nil
        return buildSummary(
            tracker: tracker,
            currLeft: lastValidLeftCount,
            currRight: lastValidRightCount,
            overDeductedDelta: overDeductedDelta,
            ruleHits: [],
            deducedPlays: [],
            skippedReason: nil
        )
    }

    /// Re-runs constraints cleanly after manual decrement (`快捷补记`) to resolve mysteries / clear alert.
    func refreshAfterManualAdjustment(
        tracker: GameTrackerState,
        roundHistory: [RoundArchiveEntry]
    ) -> ExclusionStepResult {
        if let l = lastValidLeftCount, let r = lastValidRightCount {
            let delta = tracker.unknownOutsideHandTotal - (l + r)
            if delta <= 0 {
                closePendingMysteriesOnManualClear()
            } else {
                trimActiveMysteriesToMatch(targetMissingTotal: delta)
            }
        }
        let loop = runExclusionFixedPoint(
            tracker: tracker,
            roundHistory: roundHistory,
            currLeft: lastValidLeftCount,
            currRight: lastValidRightCount
        )
        let summary = buildSummary(
            tracker: tracker,
            currLeft: lastValidLeftCount,
            currRight: lastValidRightCount,
            overDeductedDelta: (lastValidLeftCount != nil && lastValidRightCount != nil)
                ? max(0, (lastValidLeftCount! + lastValidRightCount!) - tracker.unknownOutsideHandTotal).nilIfZero
                : nil,
            ruleHits: loop.ruleHits,
            deducedPlays: loop.deducedPlays,
            skippedReason: nil
        )
        return ExclusionStepResult(didMutateDeck: loop.didMutateDeck, summary: summary, deducedPlays: loop.deducedPlays)
    }

    func pendingMissingCount(for seat: PlayerSeat) -> Int {
        activeMysteries
            .filter { $0.seat == seat }
            .reduce(0) { $0 + $1.missingCount }
    }

    func reclaimMysteryCards(seat: PlayerSeat, cards: [CardRank]) {
        guard (seat == .left || seat == .right), !cards.isEmpty else { return }
        if let exactIdx = mysteries.lastIndex(where: {
            $0.seat == seat
                && ($0.status == .pending || $0.status == .opaque)
                && $0.missingCount == cards.count
        }) {
            mysteries[exactIdx].missingCount = 0
            mysteries[exactIdx].status = .resolved
            mysteries[exactIdx].resolvedCards = cards
            mysteries[exactIdx].ruleHits.append("悬案次帧看清补认领结案")
            return
        }

        var remaining = cards.count
        for idx in mysteries.indices.reversed() where mysteries[idx].seat == seat && (mysteries[idx].status == .pending || mysteries[idx].status == .opaque) {
            guard remaining > 0 else { break }
            let reduce = min(mysteries[idx].missingCount, remaining)
            mysteries[idx].missingCount -= reduce
            remaining -= reduce
            if mysteries[idx].missingCount == 0 {
                mysteries[idx].status = .resolved
                mysteries[idx].resolvedCards = cards
                mysteries[idx].ruleHits.append("悬案次帧看清补认领结案")
            } else {
                mysteries[idx].status = .opaque
                mysteries[idx].candidates.removeAll()
                mysteries[idx].singleHandVerified = false
                mysteries[idx].ruleHits.append("悬案次帧部分补认领(-\(reduce)张)")
            }
        }
    }

    private func closePendingMysteriesOnManualClear() {
        for idx in mysteries.indices where mysteries[idx].status == .pending || mysteries[idx].status == .opaque || mysteries[idx].status == .conflict {
            mysteries[idx].missingCount = 0
            mysteries[idx].status = .resolved
            mysteries[idx].conflictReason = nil
            mysteries[idx].ruleHits.append("人工补记/对账差额归零结案")
        }
    }

    private func rollbackReboundMysteries(for seat: PlayerSeat, recoveredCount: Int, ruleHits: inout [String]) {
        guard recoveredCount > 0 else { return }
        var remaining = recoveredCount
        // Prioritize clearing/downgrading false conflict mysteries first, then opaque/pending mysteries for this seat.
        let orderedIndices = mysteries.indices.reversed().sorted { lhs, rhs in
            let lIsConflict = mysteries[lhs].status == .conflict
            let rIsConflict = mysteries[rhs].status == .conflict
            if lIsConflict != rIsConflict { return lIsConflict }
            return lhs > rhs
        }
        for idx in orderedIndices where mysteries[idx].seat == seat
            && (mysteries[idx].status == .conflict || mysteries[idx].status == .opaque || mysteries[idx].status == .pending) {
            guard remaining > 0 else { break }
            let reduce = min(mysteries[idx].missingCount, remaining)
            mysteries[idx].missingCount -= reduce
            remaining -= reduce
            if mysteries[idx].missingCount == 0 {
                mysteries[idx].status = .resolved
                mysteries[idx].conflictReason = nil
                mysteries[idx].ruleHits.append("角标回弹自愈销案")
            } else {
                if mysteries[idx].status == .conflict {
                    mysteries[idx].status = .opaque
                    mysteries[idx].conflictReason = nil
                    mysteries[idx].ruleHits.append("角标回弹缩减熔断解除(-\(reduce)张)")
                    ruleHits.append("角标回弹解封熔断")
                } else {
                    mysteries[idx].status = .opaque
                }
                mysteries[idx].candidates.removeAll()
                mysteries[idx].singleHandVerified = false
            }
        }
    }

    private func trimActiveMysteriesToMatch(targetMissingTotal: Int) {
        var tracked = activeMysteries.reduce(0) { $0 + $1.missingCount }
        guard tracked > targetMissingTotal else { return }
        let orderedIndices = mysteries.indices.reversed().sorted { lhs, rhs in
            let lIsConflict = mysteries[lhs].status == .conflict
            let rIsConflict = mysteries[rhs].status == .conflict
            if lIsConflict != rIsConflict { return lIsConflict }
            return lhs > rhs
        }
        for idx in orderedIndices where mysteries[idx].status == .conflict || mysteries[idx].status == .opaque || mysteries[idx].status == .pending {
            guard tracked > targetMissingTotal else { break }
            let reduce = min(mysteries[idx].missingCount, tracked - targetMissingTotal)
            mysteries[idx].missingCount -= reduce
            tracked -= reduce
            if mysteries[idx].missingCount == 0 {
                mysteries[idx].status = .resolved
                mysteries[idx].conflictReason = nil
                mysteries[idx].ruleHits.append("差额缩减结案")
            } else {
                if mysteries[idx].status == .conflict {
                    mysteries[idx].status = .opaque
                    mysteries[idx].conflictReason = nil
                    mysteries[idx].ruleHits.append("差额缩减解除熔断")
                } else {
                    mysteries[idx].status = .opaque
                }
                mysteries[idx].candidates.removeAll()
                mysteries[idx].singleHandVerified = false
            }
        }
    }

    private func buildSummary(
        tracker: GameTrackerState,
        currLeft: Int?,
        currRight: Int?,
        overDeductedDelta: Int?,
        ruleHits: [String],
        deducedPlays: [(seat: PlayerSeat, cards: [CardRank], ruleHits: [String])],
        skippedReason: String?
    ) -> ReconciliationSummary {
        let bookTotal = tracker.unknownOutsideHandTotal
        let screenTotal: Int? = (currLeft != nil && currRight != nil) ? (currLeft! + currRight!) : nil
        let rawDelta = screenTotal.map { bookTotal - $0 } ?? 0
        let active = activeMysteries
        let conflictItem = active.first(where: { $0.status == .conflict })
        let openMissingSum = active.reduce(0) { $0 + $1.missingCount }
        let effectiveDelta = screenTotal != nil ? rawDelta : openMissingSum

        let resolvedOver = overDeductedDelta ?? ((screenTotal != nil && rawDelta < 0) ? -rawDelta : nil)
        var alertLevel: ReconciliationAlertLevel = .normal
        var pipText: String? = nil
        var detail = "账面未知牌 \(bookTotal) 张与屏幕对账一致"

        if let conflict = conflictItem {
            alertLevel = .conflictAlert
            if effectiveDelta > 0 {
                pipText = "漏\(effectiveDelta)张"
            } else if rawDelta < 0 {
                pipText = "多扣\(-rawDelta)张"
            } else {
                pipText = "⚠️ 账目需核对"
            }
            detail = conflict.conflictReason ?? "悬案逻辑矛盾，已安全熔断等待人工核查"
        } else if let over = resolvedOver, over > 0 {
            alertLevel = .overDeductWarning
            pipText = "多扣\(over)张"
            detail = "账面未知 \(bookTotal) < 屏幕 \(screenTotal ?? 0)，疑似存在多扣或误扣，严禁强行补牌"
        } else if effectiveDelta > 0 {
            alertLevel = .missingWarning
            pipText = "漏\(effectiveDelta)张"
            let seatSummary: String
            if active.count <= 1, let only = active.first {
                seatSummary = "\(seatLabel(only.seat))漏\(effectiveDelta)张"
            } else if let latest = active.last {
                seatSummary = "共漏\(effectiveDelta)张(\(seatLabel(latest.seat))刚漏\(latest.missingCount))"
            } else {
                seatSummary = "漏记\(effectiveDelta)张"
            }
            detail = "\(seatSummary) · 活跃悬案 \(active.count) 起"
        } else if !deducedPlays.isEmpty {
            let desc = deducedPlays.map { "\(seatLabel($0.seat))[\($0.cards.map(\.displayTitle).joined(separator: " "))]" }.joined(separator: "、")
            detail = "唯一解自动补扣 \(desc)，账面已自动平衡"
        }

        // Collect candidate rank hints when active pending mysteries have concise candidate sets (<= 8 candidates).
        var hintRankSet: Set<CardRank> = []
        for m in active where m.status == .pending && !m.candidates.isEmpty && m.candidates.count <= 8 {
            for cand in m.candidates {
                for c in cand.cards { hintRankSet.insert(c) }
            }
        }
        let highlightedRanks = CardRank.allCases.filter { hintRankSet.contains($0) }
        let effectiveLandlord = tracker.landlord ?? inferredOpponentLandlord
        let guaranteedKitty = computeLandlordGuaranteedKittyCards(
            tracker: tracker,
            landlordSeat: effectiveLandlord,
            lockedPublicKitty: lockedPublicKittyCards
        )
        let landlordHasOpenMystery = (effectiveLandlord == .left || effectiveLandlord == .right)
            && active.contains { $0.seat == effectiveLandlord }
        let llScreen: Int? = {
            guard let ll = effectiveLandlord else { return nil }
            switch ll {
            case .left: return currLeft ?? lastValidLeftCount
            case .right: return currRight ?? lastValidRightCount
            case .selfSeat: return nil
            }
        }()
        let endgameLocked = !landlordHasOpenMystery
            && !guaranteedKitty.isEmpty
            && (llScreen == guaranteedKitty.count)
            && conflictItem == nil
        if endgameLocked && alertLevel == .normal {
            detail += " · 残局锁定地主手牌即剩余底牌"
        }

        return ReconciliationSummary(
            isFormalPlayStage: isFormalStageLatched,
            bookUnknownTotal: bookTotal,
            screenOpponentTotal: screenTotal,
            leftCount: currLeft,
            rightCount: currRight,
            delta: effectiveDelta,
            activeMysteriesCount: active.count,
            alertLevel: alertLevel,
            pipAlertText: pipText,
            statusDetail: detail,
            exclusionRuleHits: ruleHits,
            autoDeducedPlays: deducedPlays.map { "\(seatLabel($0.seat)):\($0.cards.map(\.displayTitle).joined(separator: " "))" },
            highlightedCandidateRanks: highlightedRanks,
            conflictReason: conflictItem?.conflictReason,
            skippedReconciliationReason: skippedReason,
            landlordGuaranteedKitty: guaranteedKitty,
            landlordEndgameKittyLocked: endgameLocked
        )
    }

    // MARK: - Structural Candidate Generator (Sub-millisecond enumeration without combinatorial explosion)

    private func generateSingleHandCandidates(
        count k: Int,
        pool: [CardRank: Int],
        lowerBound: HandPlay?,
        upperBound: HandPlay?,
        cap: Int
    ) -> [CandidatePlay]? {
        guard k >= 1 else { return [] }
        var seen: Set<CandidatePlay> = []
        var overflow = false

        func addIfValid(_ cards: [CardRank]) {
            if overflow { return }
            guard cards.count == k else { return }
            let cand = CandidatePlay(cards: cards)
            guard !seen.contains(cand) else { return }
            for (rank, need) in cand.countMap where need > (pool[rank] ?? 0) {
                return
            }
            guard let play = DoudizhuRules.classify(cand.cards) else { return }
            if let lb = lowerBound, !DoudizhuRules.canBeat(play, target: lb) { return }
            if let ub = upperBound, !DoudizhuRules.canBeat(ub, target: play) { return }
            seen.insert(cand)
            if seen.count > cap {
                overflow = true
            }
        }

        // Rocket (always k == 2)
        if k == 2 && (pool[.bigJoker] ?? 0) >= 1 && (pool[.smallJoker] ?? 0) >= 1 {
            addIfValid([.bigJoker, .smallJoker])
        }

        // Bombs (always k == 4)
        if k == 4 {
            for r in CardRank.allCases where (pool[r] ?? 0) >= 4 {
                addIfValid([r, r, r, r])
            }
        }

        switch k {
        case 1:
            for r in CardRank.allCases where (pool[r] ?? 0) >= 1 {
                addIfValid([r])
            }
        case 2:
            for r in CardRank.allCases where (pool[r] ?? 0) >= 2 {
                addIfValid([r, r])
            }
        case 3:
            for r in CardRank.allCases where (pool[r] ?? 0) >= 3 {
                addIfValid([r, r, r])
            }
        case 4:
            for r in CardRank.allCases where (pool[r] ?? 0) >= 3 {
                for wing in CardRank.allCases where wing != r && (pool[wing] ?? 0) >= 1 {
                    addIfValid([r, r, r, wing])
                }
            }
        case 5:
            // Triple + Pair
            for r in CardRank.allCases where (pool[r] ?? 0) >= 3 {
                for wing in CardRank.allCases where wing != r && (pool[wing] ?? 0) >= 2 {
                    addIfValid([r, r, r, wing, wing])
                }
            }
            generateStraights(length: 5, multiplicity: 1, pool: pool, add: addIfValid)
        default:
            // Straight (k >= 5)
            generateStraights(length: k, multiplicity: 1, pool: pool, add: addIfValid)
            // Double straight (k >= 6, even)
            if k >= 6 && k % 2 == 0 {
                generateStraights(length: k / 2, multiplicity: 2, pool: pool, add: addIfValid)
            }
            // Pure airplane (k >= 6, multiple of 3)
            if k >= 6 && k % 3 == 0 {
                generateStraights(length: k / 3, multiplicity: 3, pool: pool, add: addIfValid)
            }
            // Four with two singles (k == 6)
            if k == 6 {
                let singlePoolRanks = CardRank.allCases.filter { (pool[$0] ?? 0) >= 1 }
                for r in CardRank.allCases where (pool[r] ?? 0) >= 4 {
                    for i in singlePoolRanks.indices {
                        let w1 = singlePoolRanks[i]
                        if w1 == r { continue }
                        for j in i..<singlePoolRanks.count {
                            let w2 = singlePoolRanks[j]
                            if w2 == r { continue }
                            if w1 == w2 && (pool[w1] ?? 0) < 2 { continue }
                            addIfValid([r, r, r, r, w1, w2])
                            if overflow { break }
                        }
                        if overflow { break }
                    }
                    if overflow { break }
                }
            }
            // Four with two pairs (k == 8)
            if k == 8 {
                let pairRanks = CardRank.allCases.filter { $0 != .bigJoker && $0 != .smallJoker && (pool[$0] ?? 0) >= 2 }
                for r in CardRank.allCases where (pool[r] ?? 0) >= 4 {
                    for i in pairRanks.indices {
                        let p1 = pairRanks[i]
                        if p1 == r { continue }
                        for j in (i + 1)..<pairRanks.count {
                            let p2 = pairRanks[j]
                            if p2 == r { continue }
                            addIfValid([r, r, r, r, p1, p1, p2, p2])
                            if overflow { break }
                        }
                        if overflow { break }
                    }
                    if overflow { break }
                }
            }
        }

        if overflow {
            return nil
        }
        return Array(seen).sorted { $0.displayText < $1.displayText }
    }

    private func generateStraights(
        length seqLen: Int,
        multiplicity m: Int,
        pool: [CardRank: Int],
        add: ([CardRank]) -> Void
    ) {
        let seqRanks = CardRank.allCases
            .filter { $0.canFormSequence }
            .sorted { $0.power < $1.power }
        guard seqLen >= 2, seqRanks.count >= seqLen else { return }
        for i in 0...(seqRanks.count - seqLen) {
            let slice = Array(seqRanks[i..<(i + seqLen)])
            let consecutive = (0..<(slice.count - 1)).allSatisfy { slice[$0].power + 1 == slice[$0 + 1].power }
            guard consecutive, slice.allSatisfy({ (pool[$0] ?? 0) >= m }) else { continue }
            var cards: [CardRank] = []
            for r in slice { cards.append(contentsOf: repeatElement(r, count: m)) }
            add(cards)
        }
    }

    func computeLandlordGuaranteedKittyMap(
        tracker: GameTrackerState,
        landlordSeat: PlayerSeat?,
        lockedPublicKitty: [CardRank]
    ) -> [CardRank: Int] {
        guard let ll = landlordSeat, ll == .left || ll == .right else { return [:] }
        let baseKitty = lockedPublicKitty.count == 3
            ? lockedPublicKitty
            : (tracker.publicKitty.count == 3 ? tracker.publicKitty : [])
        guard baseKitty.count == 3 else { return [:] }

        let kittyCounts = countMap(baseKitty)
        let llPlayed = (ll == .left) ? leftConfirmedPlayedMap : rightConfirmedPlayedMap
        let unk = tracker.unknownOutsideHand
        var result: [CardRank: Int] = [:]
        for rank in CardRank.allCases {
            let kInit = kittyCounts[rank] ?? 0
            guard kInit > 0 else { continue }
            let playedByLL = llPlayed[rank] ?? 0
            let minRemain = min(unk[rank] ?? 0, max(0, kInit - playedByLL))
            if minRemain > 0 {
                result[rank] = minRemain
            }
        }
        return result
    }

    func computeLandlordGuaranteedKittyCards(
        tracker: GameTrackerState,
        landlordSeat: PlayerSeat?,
        lockedPublicKitty: [CardRank]
    ) -> [CardRank] {
        let map = computeLandlordGuaranteedKittyMap(
            tracker: tracker,
            landlordSeat: landlordSeat,
            lockedPublicKitty: lockedPublicKitty
        )
        var cards: [CardRank] = []
        for rank in CardRank.allCases {
            let c = map[rank] ?? 0
            if c > 0 {
                cards.append(contentsOf: repeatElement(rank, count: c))
            }
        }
        return cards
    }

    private func computeUnplayedKitty(tracker: GameTrackerState) -> [CardRank] {
        guard !tracker.publicKitty.isEmpty else { return [] }
        // In classical 3-player Dou Dizhu, any public kitty card whose remaining unplayed count == 0 was definitely played.
        // More generally, how many copies of kitty rank r MUST still be unplayed? Not necessarily all played cards came from kitty,
        // wait: if all copies of kitty card r have been played (`unplayedTotal[r] == 0`), it cannot be in landlord's hand.
        // Even tighter & 100% sound: if a specific kitty rank `r` has `unplayedTotal[r] == 0` -> played.
        // Wait: what if `publicKitty` is `[BJ, A, 7]` and none of `BJ, A, 7` was played (`playedCards[r] == 0`) or fewer than unknown?
        // Actually if `playedCards[r] + knownHand[r] == r.initialCount`, then `unknownOutsideHand[r] == 0`, so ZERO copies exist outside self hand!
        // Sound rule: count per-rank `min(kittyCount[r], unknownOutsideHand[r])`? Wait: if 1 of 4 Aces was played by Left, could landlord STILL hold A in kitty? YES!
        // Only if `unknownOutsideHand[r] == 0` is kitty card `r` guaranteed gone; wait: if 1 A was played earlier and landlord still has the other A, `unknown[A]` >= 1.
        // If `min(kittyCount[r], unknownOutsideHand[r])` vs checking `playedCards` against non-kitty plays: wait: in T4:
        // "地主明底牌 {大王, A, 7} 均未出，地主残局剩 2 张且此前有漏记 1 张的悬案": none of BJ/A/7 were played (`playedCards[r] == 0`), so ALL 3 of `{BJ, A, 7}` are guaranteed in `K_unplayed`!
        // And what if someone played `A` once, could landlord have picked `A` in kitty and already played that `A`? YES! So soundly, rank `r` from `publicKitty` is GUARANTEED unplayed iff `playedCards[r] == 0` (no copy of `r` was played anywhere by anyone yet — or all other copies are in `knownHand` and none played)!
        var result: [CardRank] = []
        var usedFromUnknown = CardRank.emptyCountMap()
        let unk = tracker.unknownOutsideHand
        for card in tracker.publicKitty {
            let played = tracker.playedCards[card] ?? 0
            let remainOutside = (unk[card] ?? 0) - (usedFromUnknown[card] ?? 0)
            if played == 0 && remainOutside > 0 {
                result.append(card)
                usedFromUnknown[card, default: 0] += 1
            }
        }
        return result
    }

    private func countMap(_ cards: [CardRank]) -> [CardRank: Int] {
        var map: [CardRank: Int] = [:]
        for c in cards { map[c, default: 0] += 1 }
        return map
    }

    private func countOverlap(_ lhs: [CardRank: Int], _ rhs: [CardRank: Int]) -> Int {
        var overlap = 0
        for (rank, a) in lhs {
            overlap += min(a, rhs[rank] ?? 0)
        }
        return overlap
    }

    private func countForSeat(_ seat: PlayerSeat, in plays: [(seat: PlayerSeat, cards: [CardRank])]) -> Int {
        plays.filter { $0.seat == seat }.reduce(0) { $0 + $1.cards.count }
    }

    private func appendNote(_ existing: String?, _ next: String) -> String {
        guard let existing, !existing.isEmpty else { return next }
        return "\(existing)；\(next)"
    }

    private func seatLabel(_ seat: PlayerSeat) -> String {
        switch seat {
        case .selfSeat: return "本方"
        case .left: return "上家"
        case .right: return "下家"
        }
    }
}

private extension Int {
    var nilIfZero: Int? {
        self == 0 ? nil : self
    }
}
