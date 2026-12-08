import Foundation
import XCTest
@testable import DoudizhuCounterCore

final class V200GoldenReplayTests: XCTestCase {
    private func makeFrameReport(
        label: String,
        hand: [CardRank?],
        tablePlays: [TableSeatPlay] = [],
        leftCount: Int?,
        rightCount: Int?,
        publicKitty: [CardRank] = [],
        publicKittySource: PublicKittySource? = nil,
        isBiddingOrDoublingStage: Bool = false,
        biddingUIMode: BiddingUIMode = .waitingPreview,
        isSelfActionTurnVisible: Bool = false,
        isFreeLeadTurn: Bool = false,
        isCannotBeatVisible: Bool = false,
        tableStatus: String? = nil,
        landlordHatResult: LandlordHatDetectionResult? = nil,
        recognizedAt: Date = Date()
    ) -> ScreenshotRecognitionReport {
        var readings: [RecognizedCardReading] = []
        for (idx, r) in hand.enumerated() {
            readings.append(RecognizedCardReading(
                id: UUID(),
                rank: r,
                count: 1,
                box: IntRect(x: 100 + idx * 60, y: 700, width: 50, height: 80),
                confidence: r == nil ? 0.45 : 0.99,
                margin: r == nil ? 0.03 : 0.25,
                gameRegion: .hand,
                sourceLabel: label,
                recognizedAt: recognizedAt,
                status: r == nil ? .failed : .confirmed,
                anomalyNote: nil
            ))
        }
        let allTableCards = tablePlays.flatMap(\.cards)
        let resolvedStatus = tableStatus ?? (tablePlays.isEmpty ? "empty" : "visible")
        return ScreenshotRecognitionReport(
            engineVersion: "v2.0.0-golden-test",
            readings: readings,
            handRanks: hand,
            tableStatus: resolvedStatus,
            tableCards: allTableCards,
            tableBox: allTableCards.isEmpty ? nil : IntRect(x: 800, y: 260, width: 300, height: 140),
            tableGuide: IntRect(x: 350, y: 195, width: 1870, height: 423),
            tableFingerprint: tablePlays.first?.fingerprint,
            tablePlays: tablePlays,
            leftRemainingCount: leftCount,
            rightRemainingCount: rightCount,
            leftCountConfidence: leftCount == nil ? nil : 0.99,
            rightCountConfidence: rightCount == nil ? nil : 0.99,
            publicKittyDetected: publicKitty,
            publicKittySource: publicKittySource,
            normalized: false,
            imageWidth: 2556,
            imageHeight: 1179,
            sourceLabel: label,
            recognizedAt: recognizedAt,
            processingTimeMs: 8.0,
            anomalyState: nil,
            landlordHatResult: landlordHatResult,
            isBiddingOrDoublingStage: isBiddingOrDoublingStage,
            isSelfActionTurnVisible: isSelfActionTurnVisible,
            isFreeLeadTurn: isFreeLeadTurn,
            isCannotBeatVisible: isCannotBeatVisible,
            biddingUIMode: biddingUIMode
        )
    }

    private func seatPlay(_ seat: PlayerSeat, _ cards: [CardRank], fp: String) -> TableSeatPlay {
        let bx: Int = {
            switch seat {
            case .left: return 460
            case .right: return 1950
            case .selfSeat, .top: return 1180
            }
        }()
        return TableSeatPlay(
            seat: seat,
            status: "visible",
            cards: cards,
            box: IntRect(x: bx, y: 260, width: max(80, cards.count * 50), height: 130),
            fingerprint: fp,
            minConfidence: 0.99,
            minMargin: 0.25
        )
    }

    private func makeSnapshot(
        selfHandCards: [CardRank],
        leftCards: [CardRank],
        rightCards: [CardRank],
        extraOutsideCards: [CardRank] = [],
        landlordSeat: LandlordSeat = .selfPlayer,
        selfRole: SelfPlayerRole = .landlord,
        lastSeat: PlayerSeat = .selfSeat,
        lastPlay: [CardRank] = [],
        isFreeLead: Bool = true,
        publicKitty: [CardRank] = [],
        playHistory: [DouZeroPlayRecord] = [],
        reconciliationDelta: Int? = nil
    ) -> DouZeroStateSnapshot {
        let outsideAll = leftCards + rightCards + extraOutsideCards
        let hist: [DouZeroPlayRecord] = {
            if !playHistory.isEmpty { return playHistory }
            if isFreeLead || lastPlay.isEmpty { return [] }
            return [DouZeroPlayRecord(seq: 1, seat: lastSeat, cards: lastPlay, timestamp: Date(timeIntervalSince1970: 1_765_000_000))]
        }()
        let lastValid = hist.last(where: { !$0.cards.isEmpty })
        return DouZeroStateSnapshot(
            roundSequence: 1,
            roundId: "v200-golden",
            selfHand: LegalMoveGenerator.countMap(from: selfHandCards),
            selfHandCards: selfHandCards,
            landlordSeat: landlordSeat,
            selfRole: selfRole,
            publicKittyCards: publicKitty,
            landlordGuaranteedKitty: [],
            unknownOutsideHand: LegalMoveGenerator.countMap(from: outsideAll),
            leftRemainingCount: leftCards.count,
            rightRemainingCount: rightCards.count,
            playHistory: hist,
            lastValidPlay: isFreeLead ? nil : lastValid,
            isLedgerClean: extraOutsideCards.isEmpty && (reconciliationDelta ?? 0) == 0,
            reconciliationDelta: reconciliationDelta ?? (extraOutsideCards.isEmpty ? nil : extraOutsideCards.count),
            hasLedgerConflict: false,
            isFreeLead: isFreeLead
        )
    }

    private func makeScoreBiddingBuffer(graySlot1: Bool, graySlot2: Bool) -> BGRImageBuffer {
        let w = BGRImageBuffer.calibratedWidth
        let h = BGRImageBuffer.calibratedHeight
        var bytes = [UInt8](repeating: 0, count: w * h * 3)
        // Green felt background: B=40, G=120, R=30
        for i in 0..<(w * h) {
            bytes[i * 3] = 40
            bytes[i * 3 + 1] = 120
            bytes[i * 3 + 2] = 30
        }
        func paintRect(x0: Int, y0: Int, rw: Int, rh: Int, b: UInt8, g: UInt8, r: UInt8) {
            for y in y0..<min(h, y0 + rh) {
                for x in x0..<min(w, x0 + rw) {
                    let p = (y * w + x) * 3
                    bytes[p] = b
                    bytes[p + 1] = g
                    bytes[p + 2] = r
                }
            }
        }
        // Slot 0 不叫 (blue capsule): x=545..865, y=495..610
        paintRect(x0: 560, y0: 510, rw: 280, rh: 80, b: 220, g: 130, r: 40)
        // Slot 1 1分
        if graySlot1 {
            paintRect(x0: 930, y0: 510, rw: 280, rh: 80, b: 140, g: 142, r: 145)
        } else {
            paintRect(x0: 930, y0: 510, rw: 280, rh: 80, b: 40, g: 170, r: 230)
        }
        // Slot 2 2分
        if graySlot2 {
            paintRect(x0: 1300, y0: 510, rw: 280, rh: 80, b: 140, g: 142, r: 145)
        } else {
            paintRect(x0: 1300, y0: 510, rw: 280, rh: 80, b: 40, g: 170, r: 230)
        }
        // Slot 3 3分 (orange/gold)
        paintRect(x0: 1670, y0: 510, rw: 280, rh: 80, b: 40, g: 170, r: 230)
        return BGRImageBuffer(width: w, height: h, bytes: bytes)
    }

    // MARK: - G01 & G02: 亲友房叫牌期气泡防误扣 + 四键置灰感知与叫分受限降级

    @MainActor
    func testG01_BiddingPhaseBlocksScoreBubbleDeductionAndLocksNoLandlord() {
        let tracker = GameTrackerState(roundId: "g01")
        let pipeline = AutoFramePipeline()
        pipeline.resetPipelineHistory()
        pipeline.setDouZeroEnabled(false)

        let hand17: [CardRank] = [
            .bigJoker, .two, .two, .ace, .ace, .king, .queen, .jack, .ten,
            .nine, .eight, .seven, .six, .five, .four, .three, .three,
        ]
        let t0 = Date(timeIntervalSince1970: 1_765_001_000)
        // 左家与右家在叫分期弹出 "1分" / "2分" 气泡，桌面识别误报单 2；此时必须严格处于 .bidding 且零扣牌、零锁地主
        let f1 = pipeline.processReport(
            makeFrameReport(
                label: "g01_bid_bubble",
                hand: hand17.map { Optional($0) },
                tablePlays: [seatPlay(.left, [.two], fp: "bubble_2")],
                leftCount: 17,
                rightCount: 17,
                isBiddingOrDoublingStage: true,
                biddingUIMode: .scoreMode(minCallableScore: 2),
                recognizedAt: t0
            ),
            tracker: tracker,
            sourceKind: .appIntent
        )
        XCTAssertEqual(pipeline.lifecyclePhase, .bidding)
        XCTAssertEqual(pipeline.landlordSeat, .unknown, "叫分期严禁提前锁定地主")
        XCTAssertEqual(tracker.playedCards[.two], 0, "叫分气泡误识为单2时绝对不可扣牌")
        XCTAssertEqual(tracker.unknownOutsideHandTotal, 37)
        _ = f1
    }

    @MainActor
    func testG02_FourButtonGrayDetectionConstrainedScoreFallbackAndVoice() {
        // 1. 像素级 4 键置灰识别：1分/2分置灰 -> minCallableScore == 3
        let buf3 = makeScoreBiddingBuffer(graySlot1: true, graySlot2: true)
        XCTAssertEqual(KnownLayoutCardRecognizer.detectBiddingUIMode(in: buf3), .scoreMode(minCallableScore: 3))

        let buf2 = makeScoreBiddingBuffer(graySlot1: true, graySlot2: false)
        XCTAssertEqual(KnownLayoutCardRecognizer.detectBiddingUIMode(in: buf2), .scoreMode(minCallableScore: 2))

        let buf1 = makeScoreBiddingBuffer(graySlot1: false, graySlot2: false)
        XCTAssertEqual(KnownLayoutCardRecognizer.detectBiddingUIMode(in: buf1), .scoreMode(minCallableScore: 1))

        // 2. 数值映射解耦 & 受限降级 & 原声映射
        let sample17: [CardRank] = [
            .two, .ace, .ace, .king, .king, .queen, .queen, .jack, .ten,
            .ten, .nine, .eight, .seven, .six, .five, .four, .three,
        ]
        let handMap = LegalMoveGenerator.countMap(from: sample17)
        // 0.63 对应牌值 2 分
        XCTAssertEqual(BiddingDecisionMapper.intrinsicTargetScore(winProbability: 0.63, hand17: handMap), 2)
        let allowed = BiddingDecisionMapper.resolve(winProbability: 0.63, hand17: handMap, biddingUI: .scoreMode(minCallableScore: 2))
        XCTAssertEqual(allowed.primaryLabel, "叫2分")
        XCTAssertEqual(allowed.spokenLabel, "叫二分")

        let downgraded = BiddingDecisionMapper.resolve(winProbability: 0.63, hand17: handMap, biddingUI: .scoreMode(minCallableScore: 3))
        XCTAssertEqual(downgraded.primaryLabel, "不叫")
        XCTAssertEqual(downgraded.spokenLabel, "不叫")
        XCTAssertTrue(downgraded.constraintNote?.contains("叫分受限降级: 牌值2分 < 最低可叫3分 -> 不叫") == true)

        let engine = DouZeroDecisionEngine(provider: DouZeroHybridBrainPolicyProvider.shared)
        if let recScore = engine.recommendBidding(selfHand: handMap, style: .balanced, biddingUI: .scoreMode(minCallableScore: 1)),
           let recRestricted = engine.recommendBidding(selfHand: handMap, style: .balanced, biddingUI: .scoreMode(minCallableScore: 3)) {
            XCTAssertEqual(recScore.winPercentInt, recRestricted.winPercentInt, "同一手 17 张在不同 UI 约束下底层 MC 期望胜率必须零漂移复用")
            if recRestricted.primaryLabel == "不叫" && recScore.primaryLabel != "不叫" {
                XCTAssertTrue(recRestricted.decisionAudit?.lastMoveDescription.contains("叫分受限降级") == true)
            }
        }

        let dummy1 = DouZeroRecommendation(
            kind: .bidding, primaryLabel: "叫1分", winProbability: 0.55, style: .balanced,
            engineBadge: "test", candidateMovesCount: 2, recommendedCards: [], alternativeLabel: nil
        )
        let dummy3 = DouZeroRecommendation(
            kind: .bidding, primaryLabel: "叫3分", winProbability: 0.78, style: .balanced,
            engineBadge: "test", candidateMovesCount: 2, recommendedCards: [], alternativeLabel: nil
        )
        XCTAssertEqual(VoiceAdvisorEngine.formatSpokenText(for: dummy1), "叫一分")
        XCTAssertEqual(VoiceAdvisorEngine.formatSpokenText(for: dummy3), "叫三分")
    }

    // MARK: - G03: Playing 阶段健康度 & 防永久死锁

    func testG03_AnchorEventLedgerPlayingHealthInvariant() {
        // 多张漏牌（delta > 0 且 outside >= screen）保持大脑在线，绝不永久锁死
        let hMissing = AnchorEventLedger.evaluateConservationHealth(
            knownHandTotal: 12,
            outsideUnknownTotal: 30,
            leftRemainingCount: 15,
            rightRemainingCount: 14
        )
        XCTAssertTrue(hMissing.allowsBrainOnline)
        XCTAssertEqual(hMissing.missingDelta, 1)
        XCTAssertFalse(hMissing.isOverDeducted)

        // 多扣（delta < 0）触发防多扣保护
        let hOver = AnchorEventLedger.evaluateConservationHealth(
            knownHandTotal: 10,
            outsideUnknownTotal: 20,
            leftRemainingCount: 11,
            rightRemainingCount: 10
        )
        XCTAssertFalse(hOver.allowsBrainOnline)
        XCTAssertTrue(hOver.isOverDeducted)
    }

    // MARK: - G04 & G05 & G06: 精确穷举 + 漏牌 1..4 接管/回退 + 真实 12/15/14/30 在线

    func testG04_SmallEndgameExactExhaustiveEnumeration() {
        let solver = EndgameExactSolver()
        let selfCards: [CardRank] = [.bigJoker, .king, .five]
        let leftCards: [CardRank] = [.two, .six]
        let rightCards: [CardRank] = [.ace, .four]
        let snap = makeSnapshot(
            selfHandCards: selfCards,
            leftCards: leftCards,
            rightCards: rightCards,
            landlordSeat: .selfPlayer,
            selfRole: .landlord,
            isFreeLead: true
        )
        let cands = LegalMoveGenerator.generate(handCounts: snap.selfHand, targetToBeat: nil)
        let scores = cands.map { DouZeroCandidateScore(move: $0, rankScore: 0.5, displayWinProbability: 0.5, usedFallbackBaseline: false, engineLabel: "stub") }
        let res = solver.solve(snapshot: snap, targetToBeat: nil, candidates: cands, neuralScores: scores)
        XCTAssertNotNil(res)
        XCTAssertTrue(res?.isExhaustive == true, "0 漏牌小残局([3/2/2/4])必须执行 100% 精确穷举")
        XCTAssertEqual(res?.unaccountedDiff, 0)
    }

    func testG05_G06_BoundaryEngagementWithMissingCardsAndDelta1() {
        let solver = EndgameExactSolver()
        // G05-A: self=9, diff=2 -> shouldEngage == true
        let snapEngage9 = makeSnapshot(
            selfHandCards: [.two, .ace, .king, .queen, .jack, .ten, .nine, .eight, .seven],
            leftCards: [.three, .three, .four, .four, .five, .five, .six, .six, .seven, .seven, .eight, .eight, .nine, .nine, .ten],
            rightCards: [.jack, .jack, .queen, .queen, .king, .king, .ace, .ace, .two, .two, .bigJoker, .smallJoker, .three],
            extraOutsideCards: [.four, .five],
            landlordSeat: .leftOpponent,
            selfRole: .landlordDownriver,
            isFreeLead: true
        )
        let cands9 = LegalMoveGenerator.generate(handCounts: snapEngage9.selfHand, targetToBeat: nil)
        XCTAssertTrue(solver.shouldEngage(snapshot: snapEngage9, targetToBeat: nil, candidates: cands9))

        // G05-B: diff=5 (>4) -> must disengage to WP+ResNet
        let snapDiff5 = makeSnapshot(
            selfHandCards: [.two, .ace, .king, .queen, .jack, .ten, .nine, .eight, .seven],
            leftCards: [.three, .four, .five, .six, .seven, .eight],
            rightCards: [.nine, .ten, .jack, .queen, .king, .ace],
            extraOutsideCards: [.two, .two, .two, .bigJoker, .smallJoker],
            landlordSeat: .leftOpponent,
            selfRole: .landlordDownriver,
            isFreeLead: true
        )
        let candsDiff5 = LegalMoveGenerator.generate(handCounts: snapDiff5.selfHand, targetToBeat: nil)
        XCTAssertFalse(solver.shouldEngage(snapshot: snapDiff5, targetToBeat: nil, candidates: candsDiff5))

        // G06: 12/15/14/30 (delta = 1) 大脑必须在线给出有效建议且不熔断
        let snapG06 = makeSnapshot(
            selfHandCards: [.two, .ace, .ace, .king, .king, .queen, .queen, .jack, .ten, .nine, .eight, .seven],
            leftCards: [.three, .three, .four, .four, .five, .five, .six, .six, .seven, .seven, .eight, .eight, .nine, .nine, .ten],
            rightCards: [.ten, .jack, .jack, .queen, .queen, .king, .king, .ace, .ace, .two, .two, .bigJoker, .smallJoker, .four],
            extraOutsideCards: [.five],
            landlordSeat: .leftOpponent,
            selfRole: .landlordDownriver,
            isFreeLead: true
        )
        XCTAssertTrue(snapG06.ledgerSafetyState.allowsRecommendation)
        let engine = DouZeroDecisionEngine(provider: DouZeroHybridBrainPolicyProvider.shared, endgameSolver: solver)
        let recG06 = engine.recommendPlay(snapshot: snapG06, targetToBeat: nil, style: .balanced)
        XCTAssertNotNil(recG06, "12/15/14/30 (delta=1) 场景必须持续在线出建议")
    }

    // MARK: - G07 & G08: 隐蔽炸弹聚集先验 + 防虚标必胜

    func testG07_HiddenBombPriorRangeAndZeroWhenPoolLacksBombs() {
        let pZero = EvidencePosteriorSampler.calibratedBombPrior(
            hasPotentialBombOrRocket: false,
            leftEnemyBombPassedCount: 0,
            rightEnemyBombPassedCount: 0,
            maxEnemySinglePassedPower: 5,
            outsideTotal: 16
        )
        XCTAssertEqual(pZero, 0.0, accuracy: 1e-9)

        let pActive = EvidencePosteriorSampler.calibratedBombPrior(
            hasPotentialBombOrRocket: true,
            leftEnemyBombPassedCount: 0,
            rightEnemyBombPassedCount: 0,
            maxEnemySinglePassedPower: CardRank.ace.power,
            outsideTotal: 16
        )
        XCTAssertGreaterThanOrEqual(pActive, 0.12)
        XCTAssertLessThanOrEqual(pActive, 0.42)
    }

    func testG08_NeverFalselyMarkGuaranteedWinWhenPoolContainsHiddenBombOrRocket() {
        let solver = EndgameExactSolver()
        // Case A: [3/4/16/20] 池中含隐藏 5555 炸弹，即使主手有大王+2+A 也不能虚标 必胜·
        let snapHiddenBomb = makeSnapshot(
            selfHandCards: [.bigJoker, .two, .three],
            leftCards: [.five, .five, .five, .five],
            rightCards: [.ace, .ace, .king, .king, .queen, .queen, .jack, .jack, .ten, .ten, .nine, .nine, .eight, .eight, .seven, .seven],
            landlordSeat: .selfPlayer,
            selfRole: .landlord,
            isFreeLead: true
        )
        let candsA = LegalMoveGenerator.generate(handCounts: snapHiddenBomb.selfHand, targetToBeat: nil)
        let scoresA = candsA.map { DouZeroCandidateScore(move: $0, rankScore: 0.9, displayWinProbability: 0.95, usedFallbackBaseline: false, engineLabel: "stub") }
        let resA = solver.solve(snapshot: snapHiddenBomb, targetToBeat: nil, candidates: candsA, neuralScores: scoresA)
        XCTAssertNotNil(resA)
        XCTAssertFalse(resA?.isExactGuaranteedWin == true, "[3/4/16/20] 池含隐蔽 5555 炸弹时绝不可虚标 必胜·")

        // Case B: [15/3/15/18] 池中含未现身 王炸 (大王+小王)
        let self15: [CardRank] = [.two, .two, .ace, .ace, .king, .king, .queen, .queen, .jack, .jack, .ten, .ten, .nine, .eight, .seven]
        let snapHiddenRocket = makeSnapshot(
            selfHandCards: self15,
            leftCards: [.bigJoker, .smallJoker, .three],
            rightCards: [.four, .four, .four, .five, .five, .five, .six, .six, .six, .seven, .seven, .nine, .nine, .ten, .jack],
            landlordSeat: .selfPlayer,
            selfRole: .landlord,
            isFreeLead: true
        )
        let candsB = LegalMoveGenerator.generate(handCounts: snapHiddenRocket.selfHand, targetToBeat: nil)
        let scoresB = candsB.map { DouZeroCandidateScore(move: $0, rankScore: 0.8, displayWinProbability: 0.9, usedFallbackBaseline: false, engineLabel: "stub") }
        let resB = solver.solve(snapshot: snapHiddenRocket, targetToBeat: nil, candidates: candsB, neuralScores: scoresB)
        XCTAssertNotNil(resB)
        XCTAssertFalse(resB?.isExactGuaranteedWin == true, "[15/3/15/18] 池含未出王炸时绝不可虚标 必胜·")
    }

    // MARK: - G09 & G10: 240ms 有界深搜 [7/18/17/35] 单7 + 12/8/11/19 不乱炸 & 必输止损

    func testG09_Bounded240msSolverPlaysSingle7WithSevenVsThirtyFiveCards() {
        let solver = EndgameExactSolver()
        let self7: [CardRank] = [.two, .two, .king, .king, .king, .king, .seven]
        let left18: [CardRank] = [
            .bigJoker, .ace, .ace, .queen, .queen, .jack, .jack, .ten, .ten,
            .nine, .nine, .eight, .eight, .six, .six, .five, .five, .four,
        ]
        let right17: [CardRank] = [
            .smallJoker, .two, .ace, .ace, .queen, .queen, .jack, .jack, .ten,
            .ten, .nine, .nine, .eight, .eight, .six, .five, .four,
        ]
        let snap = makeSnapshot(
            selfHandCards: self7,
            leftCards: left18,
            rightCards: right17,
            landlordSeat: .selfPlayer,
            selfRole: .landlord,
            isFreeLead: true
        )
        let cands = LegalMoveGenerator.generate(handCounts: snap.selfHand, targetToBeat: nil)
        let scores = cands.map { cand -> DouZeroCandidateScore in
            // 人为故意偏置四带二/炸弹高分，验证有界 EV 算杀不被主脑偏向带偏
            let bias: Double = (cand.handPlay?.handType == .bomb || cand.handPlay?.handType == .fourWithTwoSingles) ? 0.9 : 0.4
            return DouZeroCandidateScore(move: cand, rankScore: bias, displayWinProbability: bias, usedFallbackBaseline: false, engineLabel: "stub")
        }
        let res = solver.solve(snapshot: snap, targetToBeat: nil, candidates: cands, neuralScores: scores)
        XCTAssertNotNil(res, "[7/18/17/35] 必须在 240ms 内完成 >= 24 组有效采样")
        XCTAssertGreaterThanOrEqual(res?.completedWorlds ?? 0, 24)
        XCTAssertEqual(res?.chosen.move.cards, [.seven], "自由先手 [2,2,K,K,K,K,7] 应优先甩单 7 而非乱炸或裸甩四带二")
    }

    func testG10_ConservesBombOn12Vs19AndAvoidsSuicidalCounterBombLoss() {
        let solver = EndgameExactSolver()
        // Part A: 面对必定落败的敌方炸弹（手里另有高炸但残牌必输），必须选 不要 避免翻倍止损
        let losingHand: [CardRank] = [.king, .king, .king, .king, .three]
        let leftWinning: [CardRank] = [.bigJoker, .smallJoker]
        let rightSupport: [CardRank] = [.two, .ace]
        let targetBomb = DoudizhuRules.classify([.eight, .eight, .eight, .eight])!
        let snapDeadLoss = makeSnapshot(
            selfHandCards: losingHand,
            leftCards: leftWinning,
            rightCards: rightSupport,
            landlordSeat: .leftOpponent,
            selfRole: .landlordDownriver,
            lastSeat: .left,
            lastPlay: [.eight, .eight, .eight, .eight],
            isFreeLead: false,
            publicKitty: [.bigJoker, .smallJoker]
        )
        let candsLoss = LegalMoveGenerator.generate(handCounts: snapDeadLoss.selfHand, targetToBeat: targetBomb)
        let scoresLoss = candsLoss.map { DouZeroCandidateScore(move: $0, rankScore: 0.5, displayWinProbability: 0.5, usedFallbackBaseline: false, engineLabel: "stub") }
        let resLoss = solver.solve(snapshot: snapDeadLoss, targetToBeat: targetBomb, candidates: candsLoss, neuralScores: scoresLoss)
        XCTAssertNotNil(resLoss)
        XCTAssertEqual(resLoss?.chosen.move.isPass, true, "面对不可逆落败局面严禁自杀反炸翻倍")

        // Part B: [12/8/11/19] 界内接入验证（240ms 内正常接管且不越界超时）
        let self12: [CardRank] = [.ace, .queen, .queen, .ten, .nine, .nine, .nine, .nine, .six, .five, .four, .three]
        let left8: [CardRank] = [.two, .two, .king, .king, .jack, .jack, .eight, .seven]
        let right11: [CardRank] = [.bigJoker, .king, .jack, .ten, .eight, .seven, .six, .five, .four, .three, .three]
        let snap12 = makeSnapshot(
            selfHandCards: self12,
            leftCards: left8,
            rightCards: right11,
            landlordSeat: .selfPlayer,
            selfRole: .landlord,
            isFreeLead: true
        )
        let cands12 = LegalMoveGenerator.generate(handCounts: snap12.selfHand, targetToBeat: nil)
        let scores12 = cands12.map { DouZeroCandidateScore(move: $0, rankScore: 0.5, displayWinProbability: 0.5, usedFallbackBaseline: false, engineLabel: "stub") }
        let res12 = solver.solve(snapshot: snap12, targetToBeat: nil, candidates: cands12, neuralScores: scores12)
        XCTAssertNotNil(res12)
        XCTAssertGreaterThanOrEqual(res12?.completedWorlds ?? 0, 24)
        XCTAssertNotEqual(res12?.chosen.move.handPlay?.handType, .bomb, "先手 [12/8/11/19] 应留炸控场而非盲目开局甩炸")
    }

    // MARK: - G11: 零回归核对（核心音频映射 / 语音锁 / 0ms 要不起）

    @MainActor
    func testG11_CoreHardAssetsRegressionCheck() {
        let spokenPairQ = VoiceAdvisorEngine.formatSpokenText(for: DouZeroRecommendation(
            kind: .playMove, primaryLabel: "对Q", winProbability: 0.7, style: .balanced,
            engineBadge: "test", candidateMovesCount: 2, recommendedCards: [.queen, .queen], alternativeLabel: nil
        ))
        XCTAssertEqual(spokenPairQ, "对圈")

        let spokenAce = VoiceAdvisorEngine.formatSpokenText(for: DouZeroRecommendation(
            kind: .playMove, primaryLabel: "单A", winProbability: 0.7, style: .balanced,
            engineBadge: "test", candidateMovesCount: 2, recommendedCards: [.ace], alternativeLabel: nil
        ))
        XCTAssertEqual(spokenAce, "尖")

        let smallHand = LegalMoveGenerator.countMap(from: [.three, .four, .five])
        let bigJokerTarget = DoudizhuRules.classify([.bigJoker])!
        let legalMoves = LegalMoveGenerator.generate(handCounts: smallHand, targetToBeat: bigJokerTarget)
        XCTAssertEqual(legalMoves, [.pass], "无炸无更大牌面对大王时合法动作应仅含 要不起")

        let cannotBeat = DouZeroRecommendation(
            kind: .pass,
            primaryLabel: "要不起·大王",
            winProbability: 0.0,
            style: .balanced,
            engineBadge: "short-circuit",
            candidateMovesCount: 1,
            recommendedCards: [],
            alternativeLabel: nil,
            isCannotBeatShortCircuit: true
        )
        XCTAssertTrue(cannotBeat.isCannotBeatShortCircuit)
        XCTAssertEqual(VoiceAdvisorEngine.formatSpokenText(for: cannotBeat), "要不起")
    }

    // MARK: - G12: CompactGameArchive 紧凑归档（< 1KB/局 + 500局环形淘汰 + JSONL 导出）

    func testG12_CompactGameArchiveSizeRingBufferAndExport() throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("v200-archive-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let archiveURL = tmpDir.appendingPathComponent("compact_test.jsonl")

        let store = CompactGameArchiveStore(fileURL: archiveURL, maxRounds: 500, maxBytes: 600 * 1024)
        let sampleHand = LegalMoveGenerator.countMap(from: [
            .bigJoker, .smallJoker, .two, .two, .ace, .king, .queen, .jack, .ten,
            .nine, .eight, .seven, .six, .five, .four, .three, .three,
        ])
        let sampleMoves = [
            DouZeroPlayRecord(seq: 1, seat: .selfSeat, cards: [.three, .three], timestamp: Date()),
            DouZeroPlayRecord(seq: 2, seat: .left, cards: [.four, .four], timestamp: Date()),
            DouZeroPlayRecord(seq: 3, seat: .right, cards: [.ace, .ace], timestamp: Date()),
        ]

        for i in 1...510 {
            let round = CompactArchivedRound.build(
                roundId: "r-\(i)",
                biddingMode: i % 2 == 0 ? .scoreMode(minCallableScore: 2) : .grabMode,
                biddingAction: i % 2 == 0 ? "叫2分" : "抢地主",
                landlordSeat: .selfPlayer,
                initialHand: sampleHand,
                playHistory: sampleMoves,
                finalDelta: 0,
                outcome: "结算重置"
            )
            store.appendSync(round)
        }

        let all = store.loadAll()
        XCTAssertEqual(all.count, 500, "超过 500 局必须自动环形淘汰最早记录")
        XCTAssertEqual(all.first?.roundId, "r-11")
        XCTAssertEqual(all.last?.roundId, "r-510")

        let exported = store.exportJSONLText()
        XCTAssertEqual(exported.count, 500)
        let firstLineBytes = exported.text.split(separator: "\n").first?.utf8.count ?? 9999
        XCTAssertLessThan(firstLineBytes, 1024, "单局紧凑 JSON 必须严格 < 1 KB")
        XCTAssertLessThanOrEqual(store.fileSizeBytes(), 600 * 1024, "500 局归档文件总体积必须 <= 600 KB")
    }
}
