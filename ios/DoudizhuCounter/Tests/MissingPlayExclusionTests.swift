//
// MissingPlayExclusionTests.swift
// DoudizhuCounterCoreTests (Alpha v0.7.0 - T1..T8 reconciliation & unique-solution exclusion regression suite)
//
import Foundation
import XCTest
@testable import DoudizhuCounterCore

final class MissingPlayExclusionTests: XCTestCase {
    @MainActor
    private func makeFrameReport(
        label: String,
        hand: [CardRank?],
        tablePlays: [TableSeatPlay] = [],
        leftCount: Int?,
        rightCount: Int?,
        leftReason: String? = nil,
        rightReason: String? = nil,
        kitty: [CardRank] = []
    ) -> ScreenshotRecognitionReport {
        let handReadings = hand.enumerated().map { idx, rank in
            RecognizedCardReading(
                id: UUID(),
                rank: rank,
                count: 1,
                box: IntRect(x: 100 + idx * 80, y: 700, width: 55, height: 85),
                confidence: rank == nil ? 0.35 : 0.96,
                margin: rank == nil ? 0.02 : 0.30,
                gameRegion: .hand,
                sourceLabel: label,
                recognizedAt: Date(),
                status: rank == nil ? .failed : .confirmed,
                anomalyNote: nil
            )
        }
        let mergedTableCards = tablePlays.filter { $0.status == "visible" }.flatMap(\.cards)
        let tableStatus = tablePlays.isEmpty ? "empty" : (tablePlays.contains(where: { $0.status == "visible" }) ? "visible" : "obscured")
        return ScreenshotRecognitionReport(
            engineVersion: "known-layout-v1-swift",
            readings: handReadings,
            handRanks: hand,
            tableStatus: tableStatus,
            tableCards: mergedTableCards,
            tableBox: tablePlays.first?.box,
            tableGuide: nil,
            tableFingerprint: tablePlays.isEmpty ? nil : "fp-\(label)",
            tablePlays: tablePlays,
            leftRemainingCount: leftCount,
            rightRemainingCount: rightCount,
            leftCountConfidence: leftCount != nil ? 0.98 : 0.0,
            rightCountConfidence: rightCount != nil ? 0.98 : 0.0,
            leftCountRejectionReason: leftReason,
            rightCountRejectionReason: rightReason,
            publicKittyDetected: kitty,
            normalized: false,
            imageWidth: 2556,
            imageHeight: 1179,
            sourceLabel: label,
            recognizedAt: Date(),
            processingTimeMs: 40.0,
            anomalyState: nil
        )
    }

    private func seatPlay(_ seat: PlayerSeat, _ cards: [CardRank], tag: String) -> TableSeatPlay {
        let x: Int = seat == .left ? 450 : (seat == .right ? 1750 : 1100)
        return TableSeatPlay(
            seat: seat,
            status: "visible",
            cards: cards,
            box: IntRect(x: x, y: 260, width: 320, height: 240),
            fingerprint: "fp-\(tag)-\(seat.rawValue)",
            minConfidence: 0.95,
            minMargin: 0.25
        )
    }

    // T1: 前后夹逼（对8 < v < 对Q => {对9, 对10, 对J} 3解挂起亮黄灯）+ 事后余量排除锁死唯一解「对J」自动补扣消警
    @MainActor
    func testT1_BracketingAndPosteriorPoolExhaustionSolvesUniquePairJack() {
        let tracker = GameTrackerState(roundId: "t1")
        let pipeline = AutoFramePipeline(traceLogURL: nil)

        // Self holds 17 cards including Pair 8, excluding 9/10/J so 4 copies each start in unknown pool.
        let self17: [CardRank] = [.bigJoker, .two, .two, .ace, .king, .king, .queen, .queen, .eight, .eight, .seven, .six, .five, .four, .four, .three, .three]
        let selfAfter88: [CardRank] = [.bigJoker, .two, .two, .ace, .king, .king, .queen, .queen, .seven, .six, .five, .four, .four, .three, .three]

        let f1 = pipeline.processReport(
            makeFrameReport(label: "t1_f1", hand: self17.map { Optional($0) }, leftCount: 17, rightCount: 20),
            tracker: tracker,
            sourceKind: .appIntent
        ) { (true, 0.5) }
        XCTAssertEqual(f1.decision, .acceptedAutoRegistered)
        XCTAssertEqual(pipeline.reconciliationSummary.alertLevel, .normal)

        // Self plays 8 8
        let f2 = pipeline.processReport(
            makeFrameReport(
                label: "t1_f2_self_88",
                hand: selfAfter88.map { Optional($0) },
                tablePlays: [seatPlay(.selfSeat, [.eight, .eight], tag: "f2")],
                leftCount: 17,
                rightCount: 20
            ),
            tracker: tracker,
            sourceKind: .appIntent
        ) { (true, 0.5) }
        XCTAssertEqual(f2.decision, .acceptedAutoRegistered)
        XCTAssertEqual(pipeline.reconciliationSummary.alertLevel, .normal)

        // Right missed playing 2 cards (20 -> 18); Left then plays Q Q (17 -> 15).
        // Bracket: 对8 < v < 对Q => {对9, 对10, 对J} (3 candidates) -> MUST NOT auto-deduct, MUST light amber warning!
        let f3 = pipeline.processReport(
            makeFrameReport(
                label: "t1_f3_bracket_QQ",
                hand: selfAfter88.map { Optional($0) },
                tablePlays: [seatPlay(.left, [.queen, .queen], tag: "f3")],
                leftCount: 15,
                rightCount: 18
            ),
            tracker: tracker,
            sourceKind: .appIntent
        ) { (true, 0.6) }
        XCTAssertEqual(f3.decision, .acceptedAutoRegistered)
        XCTAssertEqual(tracker.playedCards[.nine], 0)
        XCTAssertEqual(tracker.playedCards[.ten], 0)
        XCTAssertEqual(tracker.playedCards[.jack], 0)
        XCTAssertEqual(pipeline.reconciliationSummary.alertLevel, .missingWarning)
        XCTAssertEqual(pipeline.reconciliationSummary.delta, 2)
        XCTAssertEqual(pipeline.reconciliationSummary.pipAlertText, "漏2张")
        XCTAssertEqual(pipeline.exclusionEngine.activeMysteries.first?.candidates.count, 3)

        // Frame 4: Left plays 9 9 9 (pool 9s drops to 1) -> candidates shrink to {对10, 对J} (2 candidates) -> STILL MUST NOT deduct!
        let f4 = pipeline.processReport(
            makeFrameReport(
                label: "t1_f4_left_999",
                hand: selfAfter88.map { Optional($0) },
                tablePlays: [seatPlay(.left, [.nine, .nine, .nine], tag: "f4")],
                leftCount: 12,
                rightCount: 18
            ),
            tracker: tracker,
            sourceKind: .appIntent
        ) { (true, 0.6) }
        XCTAssertEqual(f4.decision, .acceptedAutoRegistered)
        XCTAssertEqual(tracker.playedCards[.ten], 0)
        XCTAssertEqual(tracker.playedCards[.jack], 0)
        XCTAssertEqual(pipeline.reconciliationSummary.alertLevel, .missingWarning)
        XCTAssertEqual(pipeline.exclusionEngine.activeMysteries.first?.candidates.count, 2)

        // Frame 5: Left plays 10 10 10 (pool 10s drops to 1) -> ONLY Pair Jack remains -> unique solution auto-deducts & clears alert!
        let f5 = pipeline.processReport(
            makeFrameReport(
                label: "t1_f5_left_101010",
                hand: selfAfter88.map { Optional($0) },
                tablePlays: [seatPlay(.left, [.ten, .ten, .ten], tag: "f5")],
                leftCount: 9,
                rightCount: 18
            ),
            tracker: tracker,
            sourceKind: .appIntent
        ) { (true, 0.6) }
        XCTAssertEqual(f5.decision, .autoDeductionApplied)
        XCTAssertEqual(tracker.playedCards[.jack], 2)
        XCTAssertEqual(pipeline.reconciliationSummary.delta, 0)
        XCTAssertEqual(pipeline.reconciliationSummary.alertLevel, .normal)
        XCTAssertNil(pipeline.reconciliationSummary.pipAlertText)
        XCTAssertEqual(pipeline.exclusionEngine.activeMysteries.count, 0)
        XCTAssertTrue(tracker.verifyFiveViewConservation())
    }

    // T2: 炸弹后对手漏 2 张 -> 瞬间唯一解锁死王炸并自动补扣
    @MainActor
    func testT2_BombFollowedByTwoMissingCardsInstantlyDeducesRocket() {
        let tracker = GameTrackerState(roundId: "t2")
        let pipeline = AutoFramePipeline(traceLogURL: nil)

        let self17: [CardRank] = [.two, .two, .ace, .ace, .king, .king, .queen, .queen, .jack, .ten, .nine, .eight, .seven, .six, .five, .four, .four]
        _ = pipeline.processReport(
            makeFrameReport(label: "t2_f1", hand: self17.map { Optional($0) }, leftCount: 17, rightCount: 20),
            tracker: tracker,
            sourceKind: .appIntent
        )
        _ = pipeline.processReport(
            makeFrameReport(
                label: "t2_f2_bomb3",
                hand: self17.map { Optional($0) },
                tablePlays: [seatPlay(.left, [.three, .three, .three, .three], tag: "f2")],
                leftCount: 13,
                rightCount: 20
            ),
            tracker: tracker,
            sourceKind: .appIntent
        )

        // Right drops 20 -> 18 silently (only Rocket can beat Bomb 3333 in 2 cards).
        let f3 = pipeline.processReport(
            makeFrameReport(
                label: "t2_f3_rocket_missing",
                hand: self17.map { Optional($0) },
                leftCount: 13,
                rightCount: 18
            ),
            tracker: tracker,
            sourceKind: .appIntent
        ) { (true, 0.5) }
        XCTAssertEqual(f3.decision, .autoDeductionApplied)
        XCTAssertEqual(tracker.playedCards[.bigJoker], 1)
        XCTAssertEqual(tracker.playedCards[.smallJoker], 1)
        XCTAssertEqual(pipeline.reconciliationSummary.delta, 0)
        XCTAssertEqual(pipeline.reconciliationSummary.alertLevel, .normal)
        XCTAssertTrue(tracker.verifyFiveViewConservation())
    }

    // T3: 多悬案联合守恒多米诺（牌池剩2K，悬案A{对K,对Q}与悬案B{单K}联合剪枝，同时解出 A=对Q、B=单K）
    @MainActor
    func testT3_MultiMysteryJointConservationSolvesDominoPairQAndSingleK() {
        let tracker = GameTrackerState(roundId: "t3")
        let pipeline = AutoFramePipeline(traceLogURL: nil)

        // Self holds 2 Kings (leaving exactly 2 Kings outside) + 4 Twos (no 2s outside) + Pair J + single Q.
        let self17: [CardRank] = [.two, .two, .two, .two, .king, .king, .queen, .jack, .jack, .ten, .nine, .eight, .seven, .six, .five, .three, .smallJoker]
        let self15: [CardRank] = [.two, .two, .two, .two, .king, .king, .queen, .ten, .nine, .eight, .seven, .six, .five, .three, .smallJoker]
        let self14: [CardRank] = [.two, .two, .two, .two, .king, .king, .ten, .nine, .eight, .seven, .six, .five, .three, .smallJoker]

        _ = pipeline.processReport(
            makeFrameReport(label: "t3_f1", hand: self17.map { Optional($0) }, leftCount: 17, rightCount: 20),
            tracker: tracker,
            sourceKind: .appIntent
        )
        _ = pipeline.processReport(
            makeFrameReport(
                label: "t3_f2_self_JJ",
                hand: self15.map { Optional($0) },
                tablePlays: [seatPlay(.selfSeat, [.jack, .jack], tag: "f2")],
                leftCount: 17,
                rightCount: 20
            ),
            tracker: tracker,
            sourceKind: .appIntent
        )

        // Mystery A: Right missed 2 cards between 对J and 对A => {对Q, 对K} (2 candidates).
        let f3 = pipeline.processReport(
            makeFrameReport(
                label: "t3_f3_mysteryA",
                hand: self15.map { Optional($0) },
                tablePlays: [seatPlay(.left, [.ace, .ace], tag: "f3")],
                leftCount: 15,
                rightCount: 18
            ),
            tracker: tracker,
            sourceKind: .appIntent
        )
        XCTAssertEqual(pipeline.exclusionEngine.activeMysteries.count, 1)
        XCTAssertEqual(pipeline.exclusionEngine.activeMysteries.first?.candidates.count, 2)
        XCTAssertEqual(tracker.playedCards[.queen], 0)
        _ = f3

        // Self plays single Queen -> sets lower bound 单Q.
        _ = pipeline.processReport(
            makeFrameReport(
                label: "t3_f4_self_Q",
                hand: self14.map { Optional($0) },
                tablePlays: [seatPlay(.selfSeat, [.queen], tag: "f4")],
                leftCount: 15,
                rightCount: 18
            ),
            tracker: tracker,
            sourceKind: .appIntent
        )

        // Mystery B: Left missed 1 card between 单Q and 单A (zero Twos in unknown pool) => {单K}.
        // Joint Rule 4 eliminates 对K from Mystery A => solves A=对Q and B=单K simultaneously!
        let f5 = pipeline.processReport(
            makeFrameReport(
                label: "t3_f5_mysteryB_domino",
                hand: self14.map { Optional($0) },
                tablePlays: [seatPlay(.right, [.ace], tag: "f5")],
                leftCount: 14,
                rightCount: 17
            ),
            tracker: tracker,
            sourceKind: .appIntent
        ) { (true, 0.7) }
        XCTAssertEqual(f5.decision, .autoDeductionApplied)
        XCTAssertEqual(tracker.playedCards[.queen], 3) // 1 from self + 2 from Mystery A!
        XCTAssertEqual(tracker.playedCards[.king], 1)  // 1 from Mystery B!
        XCTAssertEqual(pipeline.reconciliationSummary.delta, 0)
        XCTAssertEqual(pipeline.reconciliationSummary.alertLevel, .normal)
        XCTAssertTrue(pipeline.reconciliationSummary.exclusionRuleHits.contains(where: { $0.contains("规则4") }))
        XCTAssertTrue(tracker.verifyFiveViewConservation())
    }

    // T4: 明底牌容量挤压（地主明底牌 {大王, A, 7} 均未出，地主残局剩 2 张且此前有漏记 1 张悬案 => 非底牌候选全部剔除）
    @MainActor
    func testT4_PublicKittySqueezeEliminatesAllNonKittyCandidates() {
        let tracker = GameTrackerState(roundId: "t4")
        let engine = MissingPlayExclusionEngine()

        // Self holds 17 cards containing none of {bigJoker, ace, seven}.
        let self17: [CardRank] = [.smallJoker, .two, .two, .king, .king, .queen, .queen, .jack, .jack, .ten, .ten, .nine, .nine, .eight, .eight, .four, .three]
        XCTAssertTrue(tracker.setSelfHand(self17))
        XCTAssertTrue(tracker.setPublicKitty([.bigJoker, .ace, .seven], landlord: .right))

        // Initialize baseline screen count for right landlord (20 -> step down to 3 cards via valid plays).
        _ = engine.reconcileAndResolve(
            tracker: tracker,
            roundHistory: [],
            screenLeftCount: 17,
            screenRightCount: 20,
            leftRejectionReason: nil,
            rightRejectionReason: nil,
            registeredPlaysThisFrame: [],
            selfHealedCountThisFrame: 0
        )

        // Right plays 17 legitimate cards leaving Right at 3 cards (none of bigJoker, ace, seven, six played).
        let rightBatch1: [CardRank] = [.three, .three, .three, .four, .four, .four, .five, .five, .five, .five, .eight, .eight, .nine, .nine, .ten, .ten, .jack]
        for (i, c) in rightBatch1.enumerated() {
            XCTAssertTrue(tracker.recordPlay(eventId: "rb-\(i)", player: .right, cards: [c], confidence: 1.0, enforceBeatRule: false))
        }
        // Left plays 6 -> sets lower bound single 6.
        XCTAssertTrue(tracker.recordPlay(eventId: "lb-6", player: .left, cards: [.six], confidence: 1.0, enforceBeatRule: false))
        _ = engine.reconcileAndResolve(
            tracker: tracker,
            roundHistory: [],
            screenLeftCount: 16,
            screenRightCount: 3,
            leftRejectionReason: nil,
            rightRejectionReason: nil,
            registeredPlaysThisFrame: [(.left, [.six])],
            selfHealedCountThisFrame: 0
        )

        // Right plays 1 card undetected (3 -> 2): unplayedKitty has 3 cards {BJ, A, 7}, screenRight=2 => >=1 card MUST be from kitty!
        let stepRes = engine.reconcileAndResolve(
            tracker: tracker,
            roundHistory: [],
            screenLeftCount: 16,
            screenRightCount: 2,
            leftRejectionReason: nil,
            rightRejectionReason: nil,
            registeredPlaysThisFrame: [],
            selfHealedCountThisFrame: 0
        )

        XCTAssertFalse(stepRes.didMutateDeck)
        let active = engine.activeMysteries
        XCTAssertEqual(active.count, 1)
        let remainingCandidates = Set(active[0].candidates.flatMap(\.cards))
        XCTAssertEqual(remainingCandidates, Set([.seven, .ace, .bigJoker]))
        XCTAssertTrue(active[0].ruleHits.contains("规则5(明底牌挤压)"))
        XCTAssertTrue(stepRes.summary.alertLevel == .missingWarning)
    }

    // T5: 多解（2 个候选）严禁猜牌乱扣
    @MainActor
    func testT5_TwoCandidatesStrictlyForbidsDeduction() {
        let tracker = GameTrackerState(roundId: "t5")
        let pipeline = AutoFramePipeline(traceLogURL: nil)

        let self17: [CardRank] = [.bigJoker, .two, .two, .ace, .king, .king, .queen, .queen, .ten, .ten, .eight, .seven, .six, .five, .four, .four, .three]
        let self15: [CardRank] = [.bigJoker, .two, .two, .ace, .king, .king, .queen, .queen, .eight, .seven, .six, .five, .four, .four, .three]

        _ = pipeline.processReport(
            makeFrameReport(label: "t5_f1", hand: self17.map { Optional($0) }, leftCount: 17, rightCount: 20),
            tracker: tracker,
            sourceKind: .appIntent
        )
        _ = pipeline.processReport(
            makeFrameReport(
                label: "t5_f2_self1010",
                hand: self15.map { Optional($0) },
                tablePlays: [seatPlay(.selfSeat, [.ten, .ten], tag: "f2")],
                leftCount: 17,
                rightCount: 20
            ),
            tracker: tracker,
            sourceKind: .appIntent
        )

        // Between 对10 and 对A, with only {J, Q, K} ranks, force Q unavailable by putting 3 Qs played or 2 in self + Left plays AA while pool lacks Q:
        // Self already holds 2 Qs (and suppose Self also played none of K/J, wait put 3 Qs or Left holds -> simpler: Self already had 3 Queens so only 1 Q outside!).
        // With Self holding 2 Twos, wait Self has 4xJ & 4xK outside => 2 candidates {对J, 对K} once Left plays 对A! Wait let's make Q impossible by using bracket 对Q < v < 对2 => {对K, 对A} (exactly 2 candidates!).
        let tracker2 = GameTrackerState(roundId: "t5-exact2")
        let pipeline2 = AutoFramePipeline(traceLogURL: nil)
        let s17: [CardRank] = [.bigJoker, .queen, .queen, .jack, .jack, .ten, .ten, .nine, .eight, .seven, .six, .five, .four, .four, .three, .three, .smallJoker]
        let s15: [CardRank] = [.bigJoker, .jack, .jack, .ten, .ten, .nine, .eight, .seven, .six, .five, .four, .four, .three, .three, .smallJoker]
        _ = pipeline2.processReport(
            makeFrameReport(label: "t5b_f1", hand: s17.map { Optional($0) }, leftCount: 17, rightCount: 20),
            tracker: tracker2,
            sourceKind: .appIntent
        )
        _ = pipeline2.processReport(
            makeFrameReport(
                label: "t5b_f2_QQ",
                hand: s15.map { Optional($0) },
                tablePlays: [seatPlay(.selfSeat, [.queen, .queen], tag: "qq")],
                leftCount: 17,
                rightCount: 20
            ),
            tracker: tracker2,
            sourceKind: .appIntent
        )
        let f3 = pipeline2.processReport(
            makeFrameReport(
                label: "t5b_f3_two_cands",
                hand: s15.map { Optional($0) },
                tablePlays: [seatPlay(.left, [.two, .two], tag: "22")],
                leftCount: 15,
                rightCount: 18
            ),
            tracker: tracker2,
            sourceKind: .appIntent
        )
        XCTAssertEqual(pipeline2.exclusionEngine.activeMysteries.first?.candidates.count, 2) // {对K, 对A}
        XCTAssertEqual(tracker2.playedCards[.king], 0)
        XCTAssertEqual(tracker2.playedCards[.ace], 0)
        XCTAssertEqual(pipeline2.reconciliationSummary.alertLevel, .missingWarning)
        XCTAssertNil(pipeline2.lastAutoDeductionSnapshot)
        XCTAssertTrue(tracker2.verifyFiveViewConservation())
        _ = (f3, pipeline, tracker)
    }

    // T6: 0 候选逻辑矛盾安全熔断（不崩溃、不强行扣牌）
    @MainActor
    func testT6_ZeroCandidatesConflictTripsCircuitBreakerSafely() {
        let tracker = GameTrackerState(roundId: "t6")
        let pipeline = AutoFramePipeline(traceLogURL: nil)

        let s17: [CardRank] = [.bigJoker, .queen, .queen, .jack, .ten, .nine, .eight, .seven, .six, .five, .four, .four, .three, .three, .three, .smallJoker, .ace]
        let s15: [CardRank] = [.bigJoker, .jack, .ten, .nine, .eight, .seven, .six, .five, .four, .four, .three, .three, .three, .smallJoker, .ace]
        _ = pipeline.processReport(
            makeFrameReport(label: "t6_f1", hand: s17.map { Optional($0) }, leftCount: 17, rightCount: 20),
            tracker: tracker,
            sourceKind: .appIntent
        )
        _ = pipeline.processReport(
            makeFrameReport(
                label: "t6_f2_QQ",
                hand: s15.map { Optional($0) },
                tablePlays: [seatPlay(.selfSeat, [.queen, .queen], tag: "qq")],
                leftCount: 17,
                rightCount: 20
            ),
            tracker: tracker,
            sourceKind: .appIntent
        )

        // Contradiction: Right lost 2 cards after Self Q Q, while Left played Pair J (cannot beat anything > Pair Q!).
        let f3 = pipeline.processReport(
            makeFrameReport(
                label: "t6_f3_conflict",
                hand: s15.map { Optional($0) },
                tablePlays: [seatPlay(.left, [.jack, .jack], tag: "jj")],
                leftCount: 15,
                rightCount: 18
            ),
            tracker: tracker,
            sourceKind: .appIntent
        ) { (true, 0.5) }
        XCTAssertEqual(pipeline.reconciliationSummary.alertLevel, .missingWarning, "0解必须降级预警(.opaque)，严禁触发矛盾熔断")
        XCTAssertEqual(pipeline.exclusionEngine.activeMysteries.first?.status, .opaque)
        XCTAssertNil(pipeline.reconciliationSummary.conflictReason)
        XCTAssertEqual(tracker.playedCards[.king], 0)
        XCTAssertEqual(tracker.playedCards[.ace], 0)
        XCTAssertTrue(tracker.verifyFiveViewConservation())
        _ = f3
    }

    // T7: 防误报（抢地主不报、跨轮安全降级 opaque、遮挡 nil 跳过、单调跳升忽略、新局清零全部悬案）
    @MainActor
    func testT7_GuardsBiddingSilentOpaqueDegradationNilSkipMonotonicAndRoundReset() {
        let tracker = GameTrackerState(roundId: "t7")
        let pipeline = AutoFramePipeline(traceLogURL: nil)

        // 7a. Grab-landlord phase with 3 public kitty cards on table -> zero alert!
        let deal17: [CardRank] = [.bigJoker, .two, .ace, .king, .queen, .queen, .jack, .ten, .nine, .eight, .seven, .six, .five, .four, .four, .three, .three]
        _ = pipeline.processReport(
            makeFrameReport(label: "t7_bid", hand: deal17.map { Optional($0) }, leftCount: 17, rightCount: 17, kitty: [.smallJoker, .ace, .seven]),
            tracker: tracker,
            sourceKind: .appIntent
        )
        XCTAssertFalse(pipeline.reconciliationSummary.isFormalPlayStage)
        XCTAssertEqual(pipeline.reconciliationSummary.alertLevel, .normal)
        XCTAssertNil(pipeline.reconciliationSummary.pipAlertText)

        // Enter formal play stage (self plays 3 3)
        let after33 = Array(deal17.dropLast(2))
        _ = pipeline.processReport(
            makeFrameReport(
                label: "t7_open33",
                hand: after33.map { Optional($0) },
                tablePlays: [seatPlay(.selfSeat, [.three, .three], tag: "33")],
                leftCount: 17,
                rightCount: 20
            ),
            tracker: tracker,
            sourceKind: .appIntent
        )

        // 7b. Occluded count (nil) -> skips reconciliation cleanly with no false alarm
        let fNil = pipeline.processReport(
            makeFrameReport(
                label: "t7_occluded_badge",
                hand: after33.map { Optional($0) },
                leftCount: nil,
                rightCount: 20,
                leftReason: "暖色特效/提示遮挡角标"
            ),
            tracker: tracker,
            sourceKind: .appIntent
        )
        XCTAssertEqual(pipeline.reconciliationSummary.alertLevel, .normal)
        XCTAssertNotNil(fNil.diagnostic.failureOrRejectionReason)

        // 7c. Multi-round unclear span (self healed 3 cards AND both opponents changed counts) -> MUST downgrade safely to .opaque!
        let afterHeal = Array(after33.dropLast(3))
        _ = pipeline.processReport(
            makeFrameReport(
                label: "t7_opaque_span",
                hand: afterHeal.map { Optional($0) },
                leftCount: 14,
                rightCount: 17
            ),
            tracker: tracker,
            sourceKind: .appIntent
        )
        XCTAssertTrue(pipeline.exclusionEngine.activeMysteries.allSatisfy { $0.status == .opaque && $0.candidates.isEmpty })
        XCTAssertEqual(pipeline.reconciliationSummary.alertLevel, .missingWarning)

        // 7d. Rebound within seat baseline (left 14 -> 17 with 0 logged plays) heals cleanly per v1.2.2,
        //     while jumping ABOVE seat baseline (17 -> 19) is still strictly ignored as visual misread.
        let fJump = pipeline.processReport(
            makeFrameReport(
                label: "t7_rebound_within_baseline",
                hand: afterHeal.map { Optional($0) },
                leftCount: 17,
                rightCount: 17
            ),
            tracker: tracker,
            sourceKind: .appIntent
        )
        XCTAssertEqual(pipeline.exclusionEngine.lastValidLeftCount, 17)
        XCTAssertEqual(pipeline.reconciliationSummary.delta, 3)
        _ = fJump

        let fOverCapJump = pipeline.processReport(
            makeFrameReport(
                label: "t7_monotonic_over_cap_jump",
                hand: afterHeal.map { Optional($0) },
                leftCount: 19,
                rightCount: 17
            ),
            tracker: tracker,
            sourceKind: .appIntent
        )
        XCTAssertEqual(pipeline.exclusionEngine.lastValidLeftCount, 17)
        XCTAssertEqual(pipeline.reconciliationSummary.delta, 3)
        _ = fOverCapJump

        // 7e. New round auto-reset MUST wipe all mysteries, undo snapshots & opponent counts
        let nextRound17: [CardRank] = [.two, .two, .ace, .ace, .king, .queen, .jack, .ten, .nine, .eight, .seven, .six, .five, .four, .three, .three, .bigJoker]
        let fReset = pipeline.processReport(
            makeFrameReport(label: "t7_round2_open", hand: nextRound17.map { Optional($0) }, leftCount: 17, rightCount: 17),
            tracker: tracker,
            sourceKind: .appIntent
        )
        XCTAssertTrue(fReset.diagnostic.autoResetTriggered)
        XCTAssertEqual(tracker.roundSequence, 2)
        XCTAssertEqual(pipeline.exclusionEngine.activeMysteries.count, 0)
        XCTAssertNil(pipeline.lastAutoDeductionSnapshot)
        XCTAssertEqual(pipeline.reconciliationSummary.alertLevel, .normal)
    }

    // T8: 撤销唯一解自动推算，100% 恢复账面状态、悬案列表与画中画警示
    @MainActor
    func testT8_UndoAutoDeductionRestoresExactStateMysteryAndPiPWarning() {
        let tracker = GameTrackerState(roundId: "t8")
        let pipeline = AutoFramePipeline(traceLogURL: nil)

        let self17: [CardRank] = [.two, .two, .ace, .ace, .king, .king, .queen, .queen, .jack, .ten, .nine, .eight, .seven, .six, .five, .four, .four]
        _ = pipeline.processReport(
            makeFrameReport(label: "t8_f1", hand: self17.map { Optional($0) }, leftCount: 17, rightCount: 20),
            tracker: tracker,
            sourceKind: .appIntent
        )
        _ = pipeline.processReport(
            makeFrameReport(
                label: "t8_f2_bomb",
                hand: self17.map { Optional($0) },
                tablePlays: [seatPlay(.left, [.three, .three, .three, .three], tag: "b3")],
                leftCount: 13,
                rightCount: 20
            ),
            tracker: tracker,
            sourceKind: .appIntent
        )
        let f3 = pipeline.processReport(
            makeFrameReport(label: "t8_f3_rocket", hand: self17.map { Optional($0) }, leftCount: 13, rightCount: 18),
            tracker: tracker,
            sourceKind: .appIntent
        )
        XCTAssertEqual(f3.decision, .autoDeductionApplied)
        XCTAssertEqual(tracker.playedCards[.bigJoker], 1)
        XCTAssertEqual(tracker.playedCards[.smallJoker], 1)
        XCTAssertNotNil(pipeline.lastAutoDeductionSnapshot)

        var pipRefreshCalls = 0
        let undone = pipeline.undoLastAutoDeduction(tracker: tracker) {
            pipRefreshCalls += 1
            return (true, 0.8)
        }
        XCTAssertTrue(undone)
        XCTAssertEqual(pipRefreshCalls, 1)
        XCTAssertNil(pipeline.lastAutoDeductionSnapshot)
        XCTAssertEqual(tracker.playedCards[.bigJoker], 0)
        XCTAssertEqual(tracker.playedCards[.smallJoker], 0)
        XCTAssertEqual(tracker.playedCardsTotal, 4)
        XCTAssertEqual(pipeline.exclusionEngine.activeMysteries.count, 1)
        XCTAssertEqual(pipeline.reconciliationSummary.alertLevel, .missingWarning)
        XCTAssertEqual(pipeline.reconciliationSummary.pipAlertText, "漏2张")
        XCTAssertTrue(tracker.verifyFiveViewConservation())
    }
}
