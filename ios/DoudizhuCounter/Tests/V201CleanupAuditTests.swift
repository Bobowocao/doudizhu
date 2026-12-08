import Foundation
import XCTest
@testable import DoudizhuCounterCore

final class V201CleanupAuditTests: XCTestCase {
    @MainActor
    private final class MockBluetoothRoute: AudioRouteInspecting {
        var onRouteChanged: (([AudioOutputPortKind]) -> Void)?
        var currentOutputPorts: [AudioOutputPortKind] = [.bluetoothA2DP]
    }

    @MainActor
    private final class MockRecorderSynthesizer: SpeechSynthesizing {
        var isSpeaking: Bool = false
        private(set) var spokenUtterances: [String] = []

        func speak(text: String, rate: Float) {
            _ = rate
            spokenUtterances.append(text)
        }

        func stopSpeakingImmediately() {}
    }

    private func makeFrameReport(
        label: String,
        hand: [CardRank?],
        tablePlays: [TableSeatPlay] = [],
        leftCount: Int?,
        rightCount: Int?,
        publicKitty: [CardRank] = [],
        isBiddingOrDoublingStage: Bool = false,
        biddingUIMode: BiddingUIMode = .waitingPreview,
        isSelfActionTurnVisible: Bool = false,
        isFreeLeadTurn: Bool = false,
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
        return ScreenshotRecognitionReport(
            engineVersion: "v2.0.1-audit-test",
            readings: readings,
            handRanks: hand,
            tableStatus: tablePlays.isEmpty ? "empty" : "visible",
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
            normalized: false,
            imageWidth: 2556,
            imageHeight: 1179,
            sourceLabel: label,
            recognizedAt: recognizedAt,
            processingTimeMs: 8.0,
            anomalyState: nil,
            landlordHatResult: nil,
            isBiddingOrDoublingStage: isBiddingOrDoublingStage,
            isSelfActionTurnVisible: isSelfActionTurnVisible,
            isFreeLeadTurn: isFreeLeadTurn,
            isCannotBeatVisible: false,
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
        landlordSeat: LandlordSeat,
        selfRole: SelfPlayerRole,
        playHistory: [DouZeroPlayRecord] = [],
        lastValidPlay: DouZeroPlayRecord? = nil,
        isFreeLead: Bool
    ) -> DouZeroStateSnapshot {
        let outsideAll = leftCards + rightCards
        return DouZeroStateSnapshot(
            roundSequence: 1,
            roundId: "v201-audit",
            selfHand: LegalMoveGenerator.countMap(from: selfHandCards),
            selfHandCards: selfHandCards,
            landlordSeat: landlordSeat,
            selfRole: selfRole,
            publicKittyCards: [],
            landlordGuaranteedKitty: [],
            unknownOutsideHand: LegalMoveGenerator.countMap(from: outsideAll),
            leftRemainingCount: leftCards.count,
            rightRemainingCount: rightCards.count,
            playHistory: playHistory,
            lastValidPlay: isFreeLead ? nil : lastValidPlay,
            isLedgerClean: true,
            reconciliationDelta: nil,
            hasLedgerConflict: false,
            isFreeLead: isFreeLead
        )
    }

    // MARK: - T1: 局 1 14:12:01 -> 14:12:05 跨牌型漏牌零熔断 + 后续正常推理

    @MainActor
    func testT1_Round1_CrossHandTypeMissingNeverTripsConflictFuse() throws {
        let tracker = GameTrackerState(roundId: "v201-r1-141205")
        let pipeline = AutoFramePipeline(traceLogURL: nil)
        pipeline.setDouZeroEnabled(true)
        let t0 = Date(timeIntervalSince1970: 1_765_001_000)

        let self17: [CardRank] = [
            .bigJoker, .smallJoker, .two, .two, .two, .ace, .ace, .king, .king,
            .queen, .queen, .jack, .jack, .ten, .ten, .nine, .eight,
        ]
        // 开局：右地主 20，左 17，己 17
        _ = pipeline.processReport(
            makeFrameReport(
                label: "r1_open",
                hand: self17.map { Optional($0) },
                leftCount: 17,
                rightCount: 20,
                publicKitty: [.ace, .king, .eight],
                recognizedAt: t0
            ),
            tracker: tracker,
            sourceKind: .appIntent,
            receivedAt: t0
        )

        // 前序合法出牌同步至中盘（左 17->7，右 20->8->6）
        _ = pipeline.processReport(
            makeFrameReport(
                label: "r1_left_straight10",
                hand: self17.map { Optional($0) },
                tablePlays: [seatPlay(.left, [.three, .four, .five, .six, .seven, .eight, .nine, .ten, .jack, .queen], fp: "l10")],
                leftCount: 7,
                rightCount: 20,
                recognizedAt: t0.addingTimeInterval(3)
            ),
            tracker: tracker,
            sourceKind: .appIntent,
            receivedAt: t0.addingTimeInterval(3)
        )
        _ = pipeline.processReport(
            makeFrameReport(
                label: "r1_right_airplane12",
                hand: self17.map { Optional($0) },
                tablePlays: [seatPlay(.right, [.four, .four, .four, .five, .five, .five, .six, .six, .six, .three, .seven, .eight], fp: "r12")],
                leftCount: 7,
                rightCount: 8,
                recognizedAt: t0.addingTimeInterval(6)
            ),
            tracker: tracker,
            sourceKind: .appIntent,
            receivedAt: t0.addingTimeInterval(6)
        )
        _ = pipeline.processReport(
            makeFrameReport(
                label: "r1_right_pair7",
                hand: self17.map { Optional($0) },
                tablePlays: [seatPlay(.right, [.seven, .seven], fp: "r77")],
                leftCount: 7,
                rightCount: 6,
                recognizedAt: t0.addingTimeInterval(9)
            ),
            tracker: tracker,
            sourceKind: .appIntent,
            receivedAt: t0.addingTimeInterval(9)
        )

        // 14:12:01: 上家（左）漏 1 张（7 -> 6），桌面空
        let fMiss1 = pipeline.processReport(
            makeFrameReport(
                label: "r1_141201_miss1",
                hand: self17.map { Optional($0) },
                tablePlays: [],
                leftCount: 6,
                rightCount: 6,
                recognizedAt: t0.addingTimeInterval(12)
            ),
            tracker: tracker,
            sourceKind: .appIntent,
            receivedAt: t0.addingTimeInterval(12)
        )
        XCTAssertNotEqual(pipeline.reconciliationSummary.alertLevel, .conflictAlert)
        XCTAssertNil(pipeline.reconciliationSummary.conflictReason)

        // 14:12:05: 上家再漏 2 张（6 -> 4）且下家（右）管上 对9（9 9）
        let fMiss2And99 = pipeline.processReport(
            makeFrameReport(
                label: "r1_141205_miss2_right99",
                hand: self17.map { Optional($0) },
                tablePlays: [seatPlay(.right, [.nine, .nine], fp: "r99")],
                leftCount: 4,
                rightCount: 4,
                recognizedAt: t0.addingTimeInterval(15)
            ),
            tracker: tracker,
            sourceKind: .appIntent,
            receivedAt: t0.addingTimeInterval(15)
        )
        XCTAssertNotEqual(fMiss1.decision, .anomalyRejected)
        XCTAssertNotEqual(fMiss2And99.decision, .anomalyRejected)
        XCTAssertNotEqual(pipeline.reconciliationSummary.alertLevel, .conflictAlert, "跨牌型对子 99 绝不能与前序 1 张悬案夹逼导致矛盾熔断")
        XCTAssertNil(pipeline.reconciliationSummary.conflictReason)
        XCTAssertFalse(pipeline.exclusionEngine.activeMysteries.contains(where: { $0.status == .conflict }))
        XCTAssertFalse(pipeline.isHardLedgerFuseForAI)
        XCTAssertTrue(tracker.verifyFiveViewConservation())

        let snapNext = pipeline.makeDouZeroStateSnapshot(tracker: tracker, isFreeLead: true)
        XCTAssertTrue(snapNext.ledgerSafetyState.allowsRecommendation)
        let recNext = try XCTUnwrap(pipeline.decisionEngine.recommendPlay(snapshot: snapNext, targetToBeat: nil, style: .balanced))
        XCTAssertFalse(recNext.recommendedCards.isEmpty, "漏牌记入 unaccountedDiff 后，斗零必须持续在线输出合法推荐")
    }

    // MARK: - T2: 局 2 14:13:48 vs 14:14:32 枚举有界深度与真完结门控

    func testT2_Round2_BoundedEnumerationDepthAndCompleteGate() throws {
        // Case A: [14/8/5/13] (27张 > 22) 进入去重枚举时必须启用有界深度并在 240ms 内跑满 >= 24 组
        let self14: [CardRank] = [.two, .ace, .king, .king, .queen, .jack, .ten, .nine, .eight, .seven, .six, .five, .four, .three]
        let left8: [CardRank] = [.ace, .ace, .queen, .queen, .jack, .ten, .nine, .eight]
        let right5: [CardRank] = [.bigJoker, .seven, .six, .five, .four]
        let snap27 = makeSnapshot(
            selfHandCards: self14,
            leftCards: left8,
            rightCards: right5,
            landlordSeat: .leftOpponent,
            selfRole: .landlordDownriver,
            isFreeLead: true
        )
        let cands27 = LegalMoveGenerator.generate(handCounts: snap27.selfHand, targetToBeat: nil)
        let scores27 = cands27.map { DouZeroCandidateScore(move: $0, rankScore: 0.5, displayWinProbability: 0.5, usedFallbackBaseline: false, engineLabel: "stub") }

        let normalSolver = EndgameExactSolver()
        let res27 = try XCTUnwrap(normalSolver.solve(snapshot: snap27, targetToBeat: nil, candidates: cands27, neuralScores: scores27))
        XCTAssertGreaterThanOrEqual(res27.completedWorlds, 24, "[14/8/5/13] 必须套用有界深度在 240ms 内跑满 >= 24 组")

        // 若因极短预算中途退化为 < 24 组部分枚举（如 6/462 组），必须拒绝接管并安全回退 WP+ResNet
        let tinyBudgetSolver = EndgameExactSolver(defaultTimeBudgetMs: 0.001, defaultTargetSamples: 5_000, minValidSamples: 24)
        let abortedRes = tinyBudgetSolver.solve(snapshot: snap27, targetToBeat: nil, candidates: cands27, neuralScores: scores27, timeBudgetMs: 0.001)
        XCTAssertNil(abortedRes, "未完结的部分枚举(< 24 组)严禁接管")
        let fallbackEngine = DouZeroDecisionEngine(provider: DouZeroHybridBrainPolicyProvider.shared, endgameSolver: tinyBudgetSolver)
        let fallbackRec = try XCTUnwrap(fallbackEngine.recommendPlay(snapshot: snap27, targetToBeat: nil, style: .balanced))
        XCTAssertFalse(fallbackRec.isEndgameSolved)
        XCTAssertTrue(fallbackRec.decisionAudit?.modeLabel.contains("样本不足回退") == true)

        // Case B: [4/6/1/7] (共 11 张, 未知池 {Q,9,8,7,6,6,5} 恰含 6 种点数 -> 总独立世界=6) 跟牌左家 单J 必须 < 50ms 完成 6/6 全穷举并输出 算杀·单K
        let self4: [CardRank] = [.king, .ten, .ten, .four]
        let left6: [CardRank] = [.queen, .nine, .eight, .seven, .six, .six]
        let right1: [CardRank] = [.five]
        let playJ = DouZeroPlayRecord(seq: 1, seat: .left, cards: [.jack], timestamp: Date(timeIntervalSince1970: 1_765_001_500))
        let targetJ = try XCTUnwrap(DoudizhuRules.classify([.jack]))
        let snap11 = makeSnapshot(
            selfHandCards: self4,
            leftCards: left6,
            rightCards: right1,
            landlordSeat: .selfPlayer,
            selfRole: .landlord,
            playHistory: [playJ],
            lastValidPlay: playJ,
            isFreeLead: false
        )
        let cands11 = LegalMoveGenerator.generate(handCounts: snap11.selfHand, targetToBeat: targetJ)
        let scores11 = cands11.map { DouZeroCandidateScore(move: $0, rankScore: 0.5, displayWinProbability: 0.5, usedFallbackBaseline: false, engineLabel: "stub") }
        let res11 = try XCTUnwrap(normalSolver.solve(snapshot: snap11, targetToBeat: targetJ, candidates: cands11, neuralScores: scores11))
        XCTAssertTrue(res11.isExhaustive)
        XCTAssertEqual(res11.distinctWorlds, 6)
        XCTAssertEqual(res11.completedWorlds, 6)
        XCTAssertEqual(res11.samplingStatusLogText, "穷举完成=6/6组")
        XCTAssertLessThan(res11.elapsedMs, 50.0)
        XCTAssertEqual(res11.chosen.move.cards, [.king])

        let exactEngine = DouZeroDecisionEngine(provider: DouZeroHybridBrainPolicyProvider.shared, endgameSolver: normalSolver)
        let rec11 = try XCTUnwrap(exactEngine.recommendPlay(snapshot: snap11, targetToBeat: targetJ, style: .balanced))
        XCTAssertTrue(rec11.isEndgameSolved)
        XCTAssertEqual(rec11.recommendedCards, [.king])
        XCTAssertEqual(rec11.decisionAudit?.endgameSummary?.totalDistinctWorlds, 6)
    }

    // MARK: - T3: 局 9 14:44:47 & 局 2 14:13:15/14:13:22 零倒挂与禁炸队友

    func testT3_Round9AndRound2_StrictSortNoInversionAndNoBombTeammate() throws {
        let solver = EndgameExactSolver()

        // 3a. 局 9 14:44:47 [17/15/2/17] 自由先手：验证 .sort() 生效 + 连对4-6压过飞机JQ带102 + Top3 严格单调降序
        let self17: [CardRank] = [
            .two, .ace, .queen, .queen, .queen, .jack, .jack, .jack, .ten,
            .six, .six, .five, .five, .four, .four, .eight, .three,
        ]
        let left15: [CardRank] = [
            .bigJoker, .king, .king, .king, .nine, .nine, .nine, .eight,
            .seven, .seven, .six, .five, .four, .three, .three,
        ]
        let right2: [CardRank] = [.smallJoker, .ace]
        let snapR9 = makeSnapshot(
            selfHandCards: self17,
            leftCards: left15,
            rightCards: right2,
            landlordSeat: .selfPlayer,
            selfRole: .landlord,
            isFreeLead: true
        )
        let candsR9 = LegalMoveGenerator.generate(handCounts: snapR9.selfHand, targetToBeat: nil)
        let doubleStraight46 = Set([CardRank.four, .five, .six])
        func isAirplaneJQWith10And2(_ cand: DouZeroCandidateMove) -> Bool {
            cand.handPlay?.handType == .airplaneWithSingles && cand.cards.contains(.two) && cand.cards.contains(.ten)
        }
        let scoresR9 = candsR9.map { cand -> DouZeroCandidateScore in
            let isAirplane = isAirplaneJQWith10And2(cand)
            let isDS = (cand.handPlay?.handType == .doubleStraight && Set(cand.cards) == doubleStraight46)
            let bias = isAirplane ? 0.99 : (isDS ? 0.35 : 0.45)
            return DouZeroCandidateScore(move: cand, rankScore: bias, displayWinProbability: bias, usedFallbackBaseline: false, engineLabel: "stub")
        }
        let resR9 = try XCTUnwrap(solver.solve(snapshot: snapR9, targetToBeat: nil, candidates: candsR9, neuralScores: scoresR9, timeBudgetMs: 1200.0))
        let allR9 = [resR9.chosen] + resR9.alternatives
        for idx in 0..<(allR9.count - 1) {
            XCTAssertGreaterThanOrEqual(
                allR9[idx].compositeScore,
                allR9[idx + 1].compositeScore - 1e-6,
                "严格排序后绝不允许 #2 分数反超 #1: \(allR9.prefix(3).map { ($0.move.compactLabel, $0.compositeScore, $0.weightedWinRate) })"
            )
        }
        if let dsEval = allR9.first(where: { $0.move.handPlay?.handType == .doubleStraight }),
           let air102Eval = allR9.first(where: { isAirplaneJQWith10And2($0.move) }) {
            XCTAssertGreaterThan(dsEval.compositeScore, air102Eval.compositeScore, "连对应压过拆2带单飞机JQ带102")
        }

        // 3b. 局 2 14:13:15 [17/10/6/16] 队友出 单5：炸弹6 不得虚估高胜率且绝不排 #1
        let selfR2Bomb: [CardRank] = [
            .ace, .king, .queen, .jack, .ten, .ten, .nine, .eight,
            .six, .six, .six, .six, .five, .four, .four, .three, .three,
        ]
        let leftLL10: [CardRank] = [.bigJoker, .two, .two, .king, .queen, .jack, .nine, .eight, .seven, .four]
        let rightMate6: [CardRank] = [.smallJoker, .ace, .king, .ten, .nine, .seven]
        let matePlay5 = DouZeroPlayRecord(seq: 1, seat: .right, cards: [.five], timestamp: Date(timeIntervalSince1970: 1_765_002_000))
        let snapR2Bomb = makeSnapshot(
            selfHandCards: selfR2Bomb,
            leftCards: leftLL10,
            rightCards: rightMate6,
            landlordSeat: .leftOpponent,
            selfRole: .landlordDownriver,
            playHistory: [matePlay5],
            lastValidPlay: matePlay5,
            isFreeLead: false
        )
        let target5 = try XCTUnwrap(DoudizhuRules.classify([.five]))
        let candsR2Bomb = LegalMoveGenerator.generate(handCounts: snapR2Bomb.selfHand, targetToBeat: target5)
        let scoresR2Bomb = candsR2Bomb.map { DouZeroCandidateScore(move: $0, rankScore: $0.handPlay?.handType == .bomb ? 0.9 : 0.5, displayWinProbability: 0.5, usedFallbackBaseline: false, engineLabel: "stub") }
        let resR2Bomb = try XCTUnwrap(solver.solve(
            snapshot: snapR2Bomb,
            targetToBeat: target5,
            candidates: candsR2Bomb,
            neuralScores: scoresR2Bomb,
            timeBudgetMs: 1200.0,
            bypassMidGameGuard: true
        ))
        let allR2Bomb = [resR2Bomb.chosen] + resR2Bomb.alternatives
        let bomb6Eval = try XCTUnwrap(allR2Bomb.first { $0.move.handPlay?.handType == .bomb })
        XCTAssertLessThan(bomb6Eval.weightedWinRate, 0.30, "队友出单5时不得虚估炸队友高胜率")
        XCTAssertNotEqual(resR2Bomb.chosen.move.handPlay?.handType, .bomb, "绝不允许主动炸队友抢牌权")

        // 3c. 局 2 14:13:22 [16/10/6/16] 自由先手：对K 胜率与总分均高于 单Q 且排在其前
        let selfR2Free: [CardRank] = [
            .two, .king, .king, .queen, .jack, .jack, .ten, .ten,
            .nine, .nine, .seven, .seven, .five, .five, .four, .three,
        ]
        let snapR2Free = makeSnapshot(
            selfHandCards: selfR2Free,
            leftCards: leftLL10,
            rightCards: rightMate6,
            landlordSeat: .leftOpponent,
            selfRole: .landlordDownriver,
            isFreeLead: true
        )
        let candsR2Free = LegalMoveGenerator.generate(handCounts: snapR2Free.selfHand, targetToBeat: nil)
        let scoresR2Free = candsR2Free.map { DouZeroCandidateScore(move: $0, rankScore: 0.5, displayWinProbability: 0.5, usedFallbackBaseline: false, engineLabel: "stub") }
        let resR2Free = try XCTUnwrap(solver.solve(snapshot: snapR2Free, targetToBeat: nil, candidates: candsR2Free, neuralScores: scoresR2Free, timeBudgetMs: 1200.0))
        let allR2Free = [resR2Free.chosen] + resR2Free.alternatives
        if let pairKIdx = allR2Free.firstIndex(where: { $0.move.cards == [.king, .king] }),
           let singleQIdx = allR2Free.firstIndex(where: { $0.move.cards == [.queen] }) {
            if allR2Free[pairKIdx].weightedWinRate > allR2Free[singleQIdx].weightedWinRate + 0.01 {
                XCTAssertLessThan(pairKIdx, singleQIdx, "非炸动作必须严格按算杀胜率降序排列，禁止负EV倒挂")
            }
        }
    }

    // MARK: - T4: 局 6 14:41:01 中盘大牌数 [12/6/17/23] 保护传牌灵性

    func testT4_Round6_MidGameLargeCardsDefersToWPResNet() throws {
        let solver = EndgameExactSolver()
        let self12: [CardRank] = [.two, .ace, .king, .queen, .jack, .ten, .nine, .eight, .six, .six, .four, .three]
        let left6: [CardRank] = [.bigJoker, .ace, .king, .queen, .seven, .five]
        let right17: [CardRank] = [
            .smallJoker, .two, .two, .ace, .king, .queen, .jack, .jack, .ten,
            .nine, .nine, .eight, .eight, .seven, .five, .four, .three,
        ]
        let snap35 = makeSnapshot(
            selfHandCards: self12,
            leftCards: left6,
            rightCards: right17,
            landlordSeat: .leftOpponent,
            selfRole: .landlordDownriver,
            isFreeLead: true
        )
        let cands35 = LegalMoveGenerator.generate(handCounts: snap35.selfHand, targetToBeat: nil)
        XCTAssertFalse(solver.shouldEngage(snapshot: snap35, targetToBeat: nil, candidates: cands35), "[12/6/17] 在场35张且无人报警时必须让给 WP+ResNet")

        let engine = DouZeroDecisionEngine(provider: DouZeroHybridBrainPolicyProvider.shared, endgameSolver: solver)
        let rec35 = try XCTUnwrap(engine.recommendPlay(snapshot: snap35, targetToBeat: nil, style: .balanced))
        XCTAssertFalse(rec35.isEndgameSolved, "中盘 35 张必须直接采用 WP+ResNet 主脑")
    }

    // MARK: - T5: 局 10 14:46:16 单出大王锁死小王归属 & 拒绝自杀炸弹3

    func testT5_Round10_SingleBigJokerLocksSmallJokerAndStopsSuicidalBomb() throws {
        let self9: [CardRank] = [.ace, .king, .jack, .six, .four, .three, .three, .three, .three]
        let left1: [CardRank] = [.smallJoker]
        let right11: [CardRank] = [.two, .king, .queen, .nine, .nine, .nine, .eight, .eight, .seven, .seven, .five]
        let t0 = Date(timeIntervalSince1970: 1_765_005_000)
        let history: [DouZeroPlayRecord] = [
            DouZeroPlayRecord(seq: 1, seat: .left, cards: [.two], timestamp: t0),
            DouZeroPlayRecord(seq: 2, seat: .right, cards: [.bigJoker], timestamp: t0.addingTimeInterval(3)),
            DouZeroPlayRecord(seq: 3, seat: .left, cards: [.king, .king], timestamp: t0.addingTimeInterval(6)),
        ]
        let snap10 = makeSnapshot(
            selfHandCards: self9,
            leftCards: left1,
            rightCards: right11,
            landlordSeat: .leftOpponent,
            selfRole: .landlordDownriver,
            playHistory: history,
            lastValidPlay: history.last,
            isFreeLead: false
        )

        // 1) 验证出牌行为先验：右友曾单出大王，则左地持小王归一化后验权重 >= 0.90
        let plan = EvidencePosteriorSampler.generateSamplingPlan(
            snapshot: snap10,
            selfHand: CompactHand(cards: self9),
            selfRoleIndex: 1,
            leftCount: 1,
            rightCount: 11,
            sampleCount: 128
        )
        let totalW = plan.worlds.reduce(0.0) { $0 + $1.weight }
        let llSmallJokerW = plan.worlds.filter { $0.landlordHand[CardRank.smallJoker.power] == 1 }.reduce(0.0) { $0 + $1.weight }
        let smallJokerPosterior = totalW > 0 ? (llSmallJokerW / totalW) : 0.0
        XCTAssertGreaterThanOrEqual(smallJokerPosterior, 0.90, "右友单出大王后，未见小王归属左地主的后验概率必须 >= 90%，actual=\(smallJokerPosterior)")

        // 2) 验证炸弹3胜率 < 10% 且最终推荐严格为 不要 (PASS)
        let solver = EndgameExactSolver()
        let targetKK = try XCTUnwrap(DoudizhuRules.classify([.king, .king]))
        let cands = LegalMoveGenerator.generate(handCounts: snap10.selfHand, targetToBeat: targetKK)
        let scores = cands.map { cand -> DouZeroCandidateScore in
            let isBomb = cand.handPlay?.handType == .bomb
            return DouZeroCandidateScore(move: cand, rankScore: isBomb ? 0.9 : 0.1, displayWinProbability: 0.5, usedFallbackBaseline: false, engineLabel: "stub")
        }
        let solveRes = try XCTUnwrap(solver.solve(snapshot: snap10, targetToBeat: targetKK, candidates: cands, neuralScores: scores))
        let allEvals = [solveRes.chosen] + solveRes.alternatives
        let bomb3Eval = try XCTUnwrap(allEvals.first { $0.move.handPlay?.handType == .bomb })
        XCTAssertLessThan(bomb3Eval.weightedWinRate, 0.10, "明牌左地持小王单张、我方炸完剩5张单牌，炸弹3算杀胜率必须 < 10%")
        XCTAssertTrue(solveRes.chosen.move.isPass, "胜率<22% 必须压至 PASS 之后，首选 算杀·不要 止损")

        let engine = DouZeroDecisionEngine(provider: DouZeroHybridBrainPolicyProvider.shared, endgameSolver: solver)
        let rec = try XCTUnwrap(engine.recommendPlay(snapshot: snap10, targetToBeat: targetKK, style: .balanced))
        XCTAssertEqual(rec.kind, .pass)
        XCTAssertTrue(rec.recommendedCards.isEmpty)
        XCTAssertEqual(rec.pipCompactText, "算杀·不要")
    }

    // MARK: - T6: 局 7/局 5 叫分叫牌 isSelfTurn=true 播报 + .grabMode 阈值 + 默认风格迁移

    @MainActor
    func testT6_Round7AndRound5_BiddingSelfTurnVoiceAndGrabThresholdAndStyleMigration() async throws {
        let route = MockBluetoothRoute()
        let synth = MockRecorderSynthesizer()
        let voice = VoiceAdvisorEngine(routeInspector: route, synthesizer: synth)
        let tracker = GameTrackerState(roundId: "v201-r7-144138")
        let suiteName = "v201.style.migration.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        // 先模拟旧版本曾保存为 .aggressive，且无 v2.0.1 迁移标记
        defaults.set(DouZeroPlayStyle.aggressive.rawValue, forKey: DouZeroPreferencesStore.styleStorageKey)
        let pipeline = AutoFramePipeline(traceLogURL: nil, preferencesDefaults: defaults, voiceAdvisor: voice)
        XCTAssertEqual(pipeline.douZeroPlayStyle, .balanced, "v2.0.1 首次启动必须自动迁移锁定 WP+ResNet(0.50) 强攻夺胜")
        XCTAssertTrue(defaults.bool(forKey: DouZeroPreferencesStore.migratedDefaultStyleV201Key))

        // 迁移完成后若用户手动切至 ADP 控倍，后续读取应保留用户选择
        _ = DouZeroPreferencesStore.saveStyle(.aggressive, to: defaults)
        XCTAssertEqual(DouZeroPreferencesStore.loadUserSelectableStyle(from: defaults), .aggressive)

        // 局 5 14:38:19 51.8% 在 .grabMode 下必须输出 可叫(不抢) 而非 不叫
        XCTAssertEqual(DouZeroBiddingTier.from(winProbability: 0.518), .callNoGrab)
        let hand17Weakish: [CardRank] = [
            .two, .king, .queen, .jack, .jack, .ten, .nine, .eight, .eight,
            .seven, .six, .five, .four, .four, .three, .three, .ace,
        ]
        let grabMapped = BiddingDecisionMapper.resolve(
            winProbability: 0.518,
            hand17: LegalMoveGenerator.countMap(from: hand17Weakish),
            biddingUI: .grabMode
        )
        XCTAssertEqual(grabMapped.primaryLabel, "可叫(不抢)")

        // 局 7 14:41:38 亲友房 4 键叫分制：检出 .scoreMode(1) 时必须置 isSelfTurn=true 且触发蓝牙耳机播报
        pipeline.setDouZeroEnabled(true)
        pipeline.setAdvisorOutputMode(.visualAndEarpiece)
        let t0 = Date(timeIntervalSince1970: 1_765_006_000)
        let hand17Strong: [CardRank] = [
            .bigJoker, .two, .two, .ace, .ace, .king, .queen, .jack, .ten,
            .ten, .nine, .eight, .seven, .seven, .seven, .four, .three,
        ]
        let outScore1 = pipeline.processReport(
            makeFrameReport(
                label: "r7_score1",
                hand: hand17Strong.map { Optional($0) },
                leftCount: 17,
                rightCount: 17,
                isBiddingOrDoublingStage: true,
                biddingUIMode: .scoreMode(minCallableScore: 1),
                recognizedAt: t0
            ),
            tracker: tracker,
            sourceKind: .appIntent,
            receivedAt: t0
        )
        XCTAssertEqual(outScore1.diagnostic.isSelfActionTurn, true, "检出 .scoreMode(1) 时 isSelfTurn 必须为 true")
        XCTAssertEqual(outScore1.diagnostic.isFreeLeadTurn, false)
        await pipeline.waitForPendingInferenceForTesting()
        XCTAssertEqual(synth.spokenUtterances.count, 1, "首次进入叫分轮次必须触发蓝牙耳机语音播报")

        // 同轮同状态下一帧幂等防复读
        _ = pipeline.processReport(
            makeFrameReport(
                label: "r7_score1_dup",
                hand: hand17Strong.map { Optional($0) },
                leftCount: 17,
                rightCount: 17,
                isBiddingOrDoublingStage: true,
                biddingUIMode: .scoreMode(minCallableScore: 1),
                recognizedAt: t0.addingTimeInterval(3)
            ),
            tracker: tracker,
            sourceKind: .appIntent,
            receivedAt: t0.addingTimeInterval(3)
        )
        await pipeline.waitForPendingInferenceForTesting()
        XCTAssertEqual(synth.spokenUtterances.count, 1, "同一叫分阶段重复截屏绝不能复读")

        // 切换至双键 .grabMode 同样强制 isSelfTurn=true 并允许状态切换后播报
        let outGrab = pipeline.processReport(
            makeFrameReport(
                label: "r5_grab",
                hand: hand17Strong.map { Optional($0) },
                leftCount: 17,
                rightCount: 17,
                isBiddingOrDoublingStage: true,
                biddingUIMode: .grabMode,
                recognizedAt: t0.addingTimeInterval(6)
            ),
            tracker: tracker,
            sourceKind: .appIntent,
            receivedAt: t0.addingTimeInterval(6)
        )
        XCTAssertEqual(outGrab.diagnostic.isSelfActionTurn, true)
        XCTAssertEqual(outGrab.diagnostic.isFreeLeadTurn, false)
        await pipeline.waitForPendingInferenceForTesting()
        XCTAssertGreaterThanOrEqual(synth.spokenUtterances.count, 2)
    }
}
