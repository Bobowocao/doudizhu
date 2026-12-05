//
// V092FreeLeadAndTurnAuditTests.swift
// DoudizhuCounterCoreTests (Alpha v0.9.2 - Free-lead resurrection fix, liveSelfHand/zero-stale gate, dual zero-bias modes, tight bidding & 9 real screenshots)
//
import Foundation
import XCTest
@testable import DoudizhuCounterCore
#if canImport(CoreGraphics) && canImport(CoreVideo) && canImport(CoreText)
import CoreGraphics
import CoreText
import CoreVideo
#endif

private struct RealTurnStateManifestEntry: Decodable {
    let filename: String
    let category: String
    let width: Int
    let height: Int
    let expected_hand_count: Int
    let expected_self_action_turn: Bool
    let expected_free_lead: Bool
    let expected_cannot_beat: Bool
    let expected_bidding_or_doubling: Bool
}

final class V092FreeLeadAndTurnAuditTests: XCTestCase {
    private func projectRootURL() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // DoudizhuCounter
            .deletingLastPathComponent() // ios
            .deletingLastPathComponent() // project
    }

    private func makeSynthReport(
        hand: [CardRank],
        leftCount: Int,
        rightCount: Int,
        tablePlays: [TableSeatPlay] = [],
        tableStatus: String = "empty",
        isBiddingOrDoublingStage: Bool = false,
        isSelfActionTurnVisible: Bool = false,
        isFreeLeadTurn: Bool = false,
        isCannotBeatVisible: Bool = false,
        sourceLabel: String
    ) -> ScreenshotRecognitionReport {
        let readings = hand.enumerated().map { idx, rank in
            RecognizedCardReading(
                id: UUID(),
                rank: rank,
                count: 1,
                box: IntRect(x: 120 + idx * 90, y: 700, width: 60, height: 90),
                confidence: 0.96,
                margin: 0.28,
                gameRegion: .hand,
                sourceLabel: sourceLabel,
                recognizedAt: Date(),
                status: .confirmed,
                anomalyNote: nil
            )
        }
        let mergedTable = tablePlays.flatMap(\.cards)
        return ScreenshotRecognitionReport(
            engineVersion: "v092-test",
            readings: readings,
            handRanks: hand.map { Optional($0) },
            tableStatus: tableStatus,
            tableCards: mergedTable,
            tableBox: tablePlays.first?.box,
            tableGuide: nil,
            tableFingerprint: tablePlays.first?.fingerprint,
            tablePlays: tablePlays,
            leftRemainingCount: leftCount,
            rightRemainingCount: rightCount,
            leftCountConfidence: 0.97,
            rightCountConfidence: 0.97,
            normalized: false,
            imageWidth: 2556,
            imageHeight: 1179,
            sourceLabel: sourceLabel,
            recognizedAt: Date(),
            processingTimeMs: 10.0,
            anomalyState: nil,
            isBiddingOrDoublingStage: isBiddingOrDoublingStage,
            isSelfActionTurnVisible: isSelfActionTurnVisible,
            isFreeLeadTurn: isFreeLeadTurn,
            isCannotBeatVisible: isCannotBeatVisible
        )
    }

    // T_V092_1: 真实复现链端到端回归（20张开局 -> 13张自由先手 -> 左家出对J -> 9张自由先手）
    @MainActor
    func testT_V092_1_FreeLeadReplayChainNeverStallsOrKeepsStaleRecommendation() async throws {
        let tracker = GameTrackerState(roundId: "v092-replay")
        let pipeline = AutoFramePipeline(traceLogURL: nil)
        pipeline.setDouZeroEnabled(true)
        pipeline.setDouZeroPlayStyle(.balanced) // 胜率优先 (WP)

        // Frame 1: 地主 20 张开局手牌 (222 AA K JJ 101010 9 888 7 6 5 4 3)
        let hand20: [CardRank] = [
            .two, .two, .two, .ace, .ace, .king, .jack, .jack,
            .ten, .ten, .ten, .nine, .eight, .eight, .eight, .seven, .six, .five, .four, .three,
        ]
        _ = pipeline.processReport(
            makeSynthReport(
                hand: hand20,
                leftCount: 17,
                rightCount: 17,
                isSelfActionTurnVisible: true,
                isFreeLeadTurn: true,
                sourceLabel: "r-open-20"
            ),
            tracker: tracker,
            sourceKind: .appIntent
        )
        await pipeline.waitForPendingInferenceForTesting()
        XCTAssertEqual(tracker.knownHandTotal, 20)
        XCTAssertEqual(tracker.unknownOutsideHandTotal, 34)
        XCTAssertEqual(pipeline.liveSelfHand, tracker.knownHand)
        let openRec = try XCTUnwrap(pipeline.currentRecommendation)
        XCTAssertEqual(openRec.kind, .playMove)
        XCTAssertTrue(DouZeroDecisionEngine.isRecommendationStillValid(openRec, forHand: pipeline.liveSelfHand))

        // Frame 2 (IMG_4956): 玩家打出 3-9 顺子，左右两家都「不出」(角标仍为 17/17，桌面空白) -> 13 张自由先手
        let hand13: [CardRank] = [
            .two, .two, .two, .ace, .ace, .king, .jack, .jack,
            .ten, .ten, .ten, .eight, .eight,
        ]
        let out2 = pipeline.processReport(
            makeSynthReport(
                hand: hand13,
                leftCount: 17,
                rightCount: 17,
                isSelfActionTurnVisible: true,
                isFreeLeadTurn: true,
                sourceLabel: "IMG_4956-free13"
            ),
            tracker: tracker,
            sourceKind: .appIntent
        )
        await pipeline.waitForPendingInferenceForTesting()

        XCTAssertFalse(out2.diagnostic.dedupBlocked, "Must NEVER skip when liveSelfHand shrinks 20 -> 13")
        XCTAssertEqual(tracker.knownHandTotal, 13)
        XCTAssertEqual(tracker.unknownOutsideHandTotal, 34, "Self play healing must NEVER double-deduct unknown outside cards")
        XCTAssertEqual(pipeline.liveSelfHand, LegalMoveGenerator.countMap(from: hand13))
        XCTAssertEqual(tracker.playHistory.last?.seat, .selfSeat)
        let normSeq13 = DouZeroOfficialFeatureBuilder.normalizedTurnSequence(from: tracker.playHistory, isFreeLead: true)
        XCTAssertEqual(normSeq13.suffix(2).map(\.cards), [[], []], "Free lead after self play must pad two opponent PASS turns")

        let rec13 = try XCTUnwrap(pipeline.currentRecommendation)
        XCTAssertEqual(rec13.kind, .playMove)
        XCTAssertTrue(
            DouZeroDecisionEngine.isRecommendationStillValid(rec13, forHand: pipeline.liveSelfHand),
            "Recommendation at 13 cards MUST be subset of live 13-card hand (no stale 3-9 straight!)"
        )
        XCTAssertFalse(rec13.recommendedCards.contains(.three), "Must never suggest already-played 3-9")

        // Frame 3: 左家出 对J (17 -> 15)，右家未出 -> 我方跟牌得荐 对A
        let leftPairJack = TableSeatPlay(
            seat: .left,
            status: "visible",
            cards: [.jack, .jack],
            box: IntRect(x: 420, y: 260, width: 200, height: 180),
            fingerprint: "left-jj",
            minConfidence: 0.96,
            minMargin: 0.28
        )
        _ = pipeline.processReport(
            makeSynthReport(
                hand: hand13,
                leftCount: 15,
                rightCount: 17,
                tablePlays: [leftPairJack],
                tableStatus: "visible",
                isSelfActionTurnVisible: true,
                isFreeLeadTurn: false,
                sourceLabel: "left-jj"
            ),
            tracker: tracker,
            sourceKind: .appIntent
        )
        await pipeline.waitForPendingInferenceForTesting()
        XCTAssertEqual(tracker.unknownOutsideHandTotal, 32)
        let followSnap = pipeline.makeDouZeroStateSnapshot(tracker: tracker, isFreeLead: false)
        XCTAssertEqual(followSnap.lastValidPlay?.cards, [.jack, .jack])

        // Frame 4 (IMG_4958): 玩家打出 对A 压制且双对手不要 -> 剩 9 张 (222 K JJ 101010)，左右 15/17，桌面空，自由先手
        // v0.9.6.1: 跳帧非法集合 [A A 8 8] 需连续 2 帧无遮挡确认后安全降级自愈
        let hand9: [CardRank] = [
            .two, .two, .two, .king, .jack, .jack, .ten, .ten, .ten,
        ]
        _ = pipeline.processReport(
            makeSynthReport(
                hand: hand9,
                leftCount: 15,
                rightCount: 17,
                isSelfActionTurnVisible: true,
                isFreeLeadTurn: true,
                sourceLabel: "IMG_4958-free9-frame1"
            ),
            tracker: tracker,
            sourceKind: .appIntent
        )
        let out4 = pipeline.processReport(
            makeSynthReport(
                hand: hand9,
                leftCount: 15,
                rightCount: 17,
                isSelfActionTurnVisible: true,
                isFreeLeadTurn: true,
                sourceLabel: "IMG_4958-free9"
            ),
            tracker: tracker,
            sourceKind: .appIntent
        )
        await pipeline.waitForPendingInferenceForTesting()

        XCTAssertFalse(out4.diagnostic.dedupBlocked)
        XCTAssertEqual(tracker.knownHandTotal, 9)
        XCTAssertEqual(tracker.unknownOutsideHandTotal, 32, "Outside unknown cards must stay conserved at 32")
        let rec9 = try XCTUnwrap(pipeline.currentRecommendation)
        XCTAssertEqual(rec9.kind, .playMove)
        XCTAssertFalse(rec9.recommendedCards.contains(.ace), "Stale 对A MUST NEVER persist when Aces are gone")
        XCTAssertTrue(DouZeroDecisionEngine.isRecommendationStillValid(rec9, forHand: pipeline.liveSelfHand))
    }

    // T_V092_2: 零过期硬门禁（即使缓存残余对A而手牌已无A，或遇到 要不起 / 20张加倍，画中画绝不显示过期牌）
    @MainActor
    func testT_V092_2_ZeroStaleRecommendationHardGateAndTurnResets() async throws {
        let hand9: [CardRank] = [.two, .two, .two, .king, .jack, .jack, .ten, .ten, .ten]
        let hand9Map = LegalMoveGenerator.countMap(from: hand9)
        let stalePairAce = DouZeroRecommendation(
            kind: .playMove,
            primaryLabel: "对A",
            winProbability: 0.72,
            style: .balanced,
            engineBadge: "kwai/douzero_WP-landlord",
            candidateMovesCount: 3,
            recommendedCards: [.ace, .ace],
            alternativeLabel: nil
        )
        XCTAssertFalse(DouZeroDecisionEngine.isRecommendationStillValid(stalePairAce, forHand: hand9Map))

        let validPairJack = DouZeroRecommendation(
            kind: .playMove,
            primaryLabel: "对J",
            winProbability: 0.68,
            style: .balanced,
            engineBadge: "kwai/douzero_WP-landlord",
            candidateMovesCount: 3,
            recommendedCards: [.jack, .jack],
            alternativeLabel: nil
        )
        XCTAssertTrue(DouZeroDecisionEngine.isRecommendationStillValid(validPairJack, forHand: hand9Map))

        // 验证 "要不起" 立即清空旧建议至待命
        let tracker = GameTrackerState(roundId: "v092-cant")
        let pipeline = AutoFramePipeline(traceLogURL: nil)
        pipeline.setDouZeroEnabled(true)
        let hand17: [CardRank] = [
            .two, .ace, .king, .king, .queen, .queen, .nine, .nine, .eight,
            .seven, .six, .five, .five, .four, .four, .three, .three,
        ]
        _ = pipeline.processReport(
            makeSynthReport(hand: hand17, leftCount: 20, rightCount: 17, isSelfActionTurnVisible: false, isFreeLeadTurn: false, sourceLabel: "deal17"),
            tracker: tracker,
            sourceKind: .appIntent
        )
        _ = pipeline.processReport(
            makeSynthReport(
                hand: hand17,
                leftCount: 18,
                rightCount: 17,
                tablePlays: [
                    TableSeatPlay(
                        seat: .left,
                        status: "visible",
                        cards: [.ten, .ten],
                        box: IntRect(x: 420, y: 290, width: 120, height: 150),
                        fingerprint: "fp-l1010",
                        minConfidence: 0.99,
                        minMargin: 0.30
                    )
                ],
                tableStatus: "visible",
                isSelfActionTurnVisible: false,
                isFreeLeadTurn: false,
                sourceLabel: "left1010"
            ),
            tracker: tracker,
            sourceKind: .appIntent
        )
        _ = pipeline.processReport(
            makeSynthReport(hand: hand17, leftCount: 18, rightCount: 17, isSelfActionTurnVisible: true, isFreeLeadTurn: true, sourceLabel: "init17"),
            tracker: tracker,
            sourceKind: .appIntent
        )
        await pipeline.waitForPendingInferenceForTesting()
        XCTAssertNotNil(pipeline.currentRecommendation)

        _ = pipeline.processReport(
            makeSynthReport(
                hand: hand17,
                leftCount: 16,
                rightCount: 17,
                isSelfActionTurnVisible: false,
                isFreeLeadTurn: false,
                isCannotBeatVisible: true,
                sourceLabel: "cant-beat"
            ),
            tracker: tracker,
            sourceKind: .appIntent
        )
        await pipeline.waitForPendingInferenceForTesting()
        XCTAssertNil(pipeline.currentRecommendation, "Cannot-beat state must clear stale recommendation to standby")
    }

    // T_V092_3: 逆时针农民角色映射（左地->landlord_down / 右地->landlord_up）与 DouZero 特征方位核验
    func testT_V092_3_CounterClockwiseFarmerRoleAndFeatureOrientationAudit() {
        XCTAssertEqual(SelfPlayerRole.derived(from: .selfPlayer), .landlord)
        XCTAssertEqual(SelfPlayerRole.derived(from: .leftOpponent), .landlordDownriver)
        XCTAssertEqual(SelfPlayerRole.derived(from: .rightOpponent), .landlordUpriver)

        XCTAssertEqual(DouZeroModelRole.from(selfRole: .landlord), .landlord)
        XCTAssertEqual(DouZeroModelRole.from(selfRole: .landlordDownriver), .landlordDown)
        XCTAssertEqual(DouZeroModelRole.from(selfRole: .landlordUpriver), .landlordUp)

        let hand: [CardRank] = [.two, .ace, .king, .queen, .jack]
        let outside = LegalMoveGenerator.countMap(from: [.bigJoker, .ten, .nine, .eight, .seven, .six])
        let history: [DouZeroPlayRecord] = [
            DouZeroPlayRecord(seq: 1, seat: .left, cards: [.four, .four], timestamp: Date()),
            DouZeroPlayRecord(seq: 2, seat: .selfSeat, cards: [.queen, .queen], timestamp: Date()),
        ]

        // 场景 A: 左家是地主 -> 己方为 landlord_down (ll=.left(leftCount=4), tm=.right(rightCount=9))
        let downSnap = DouZeroStateSnapshot(
            roundSequence: 1,
            roundId: "role-down",
            selfHand: LegalMoveGenerator.countMap(from: hand),
            selfHandCards: hand,
            landlordSeat: .leftOpponent,
            selfRole: .landlordDownriver,
            publicKittyCards: [],
            landlordGuaranteedKitty: [],
            unknownOutsideHand: outside,
            leftRemainingCount: 4,
            rightRemainingCount: 9,
            playHistory: history,
            lastValidPlay: nil,
            isLedgerClean: true,
            isFreeLead: true
        )
        let builtDown = DouZeroOfficialFeatureBuilder.buildBatchInputs(snapshot: downSnap, candidates: [.pass])
        XCTAssertEqual(builtDown.role, .landlordDown)
        // Landlord cards left one-hot (20 dims) starts at offset 54*7 = 378 -> index 3 (for count=4) must be 1.0
        XCTAssertEqual(builtDown.xBatch[378 + 3], 1.0)
        // Teammate cards left one-hot (17 dims) starts at offset 378 + 20 = 398 -> index 8 (for count=9) must be 1.0
        XCTAssertEqual(builtDown.xBatch[398 + 8], 1.0)
        // Global last_move (offset 54*4 = 216..270) must be all zeros on free lead
        XCTAssertEqual(builtDown.xBatch[216..<270].reduce(0, +), 0.0)

        // 场景 B: 右家是地主 -> 己方为 landlord_up (ll=.right(rightCount=6), tm=.left(leftCount=11))
        let upSnap = DouZeroStateSnapshot(
            roundSequence: 1,
            roundId: "role-up",
            selfHand: LegalMoveGenerator.countMap(from: hand),
            selfHandCards: hand,
            landlordSeat: .rightOpponent,
            selfRole: .landlordUpriver,
            publicKittyCards: [],
            landlordGuaranteedKitty: [],
            unknownOutsideHand: outside,
            leftRemainingCount: 11,
            rightRemainingCount: 6,
            playHistory: history,
            lastValidPlay: nil,
            isLedgerClean: true,
            isFreeLead: false
        )
        let builtUp = DouZeroOfficialFeatureBuilder.buildBatchInputs(snapshot: upSnap, candidates: [.pass])
        XCTAssertEqual(builtUp.role, .landlordUp)
        // Landlord = right (6 cards) -> offset 378 + 5 == 1.0
        XCTAssertEqual(builtUp.xBatch[378 + 5], 1.0)
        // Teammate = left (11 cards) -> offset 398 + 10 == 1.0
        XCTAssertEqual(builtUp.xBatch[398 + 10], 1.0)
    }

    // T_V092_4: 收紧后的叫地主门槛 + 纯原生 WP/ADP 双模零人工偏置校验
    func testT_V092_4_TightBiddingThresholdsAndPureZeroBiasDualModes() throws {
        let engine = DouZeroDecisionEngine(provider: DouZeroRealNeuralPolicyProvider.shared)
        XCTAssertTrue(engine.isUsingRealWeights)
        XCTAssertEqual(DouZeroPlayStyle.userSelectableStyles, [.balanced, .aggressive])
        XCTAssertEqual(DouZeroPlayStyle.balanced.displayTitle, "强攻夺胜")
        XCTAssertEqual(DouZeroPlayStyle.aggressive.displayTitle, "稳健控倍(ADP)")

        // 1. 弱牌：无王、仅 1 张 2、多散牌 -> 全部模式一律 不叫
        let weak17: [CardRank] = [
            .two, .ace, .king, .queen, .jack, .jack, .ten, .ten,
            .nine, .eight, .seven, .six, .five, .four, .three, .three, .six,
        ]
        for style in DouZeroPlayStyle.allCases {
            let rec = try XCTUnwrap(engine.recommendBidding(selfHand: LegalMoveGenerator.countMap(from: weak17), style: style))
            XCTAssertEqual(rec.primaryLabel, "不叫", "Weak hand must NEVER bid under style \(style.rawValue)")
        }

        // 2. 平庸散牌（无王、1张2、3张A、几张K）-> 仍缺大控场且多散牌，三档一律 不叫
        let mediocre17: [CardRank] = [
            .two, .ace, .ace, .king, .king, .queen, .ten, .nine,
            .eight, .seven, .six, .five, .four, .four, .three, .eight, .queen,
        ]
        for style in DouZeroPlayStyle.allCases {
            let rec = try XCTUnwrap(engine.recommendBidding(selfHand: LegalMoveGenerator.countMap(from: mediocre17), style: style))
            XCTAssertEqual(rec.primaryLabel, "不叫", "Mediocre no-joker hand must return 不叫 under \(style.rawValue)")
        }

        // 3. 强控场牌（双王 + 双2 + 炸弹）-> 全部模式稳定「必抢」（v0.9.6 真 WP 蒙特卡洛，官方参考 p_hat=96.41%）
        let strong17: [CardRank] = [
            .bigJoker, .smallJoker, .two, .two, .ace, .ace, .king, .queen,
            .jack, .ten, .ten, .ten, .ten, .nine, .eight, .seven, .six,
        ]
        for style in DouZeroPlayStyle.allCases {
            let rec = try XCTUnwrap(engine.recommendBidding(selfHand: LegalMoveGenerator.countMap(from: strong17), style: style))
            XCTAssertEqual(rec.primaryLabel, "抢地主", "Strong rocket+bomb hand must return 抢地主 under \(style.rawValue)")
        }
    }

    // T_V092_5: 9 张真实 iPhone 15 实拍原图硬回归（4 类回合状态 + isFreeLead + 抬牌兼容 = 100% 命中）
    func testT_V092_5_NineRealScreenshotsTurnStateAndRaisedCardParity() throws {
        #if canImport(ImageIO) && canImport(CoreGraphics)
        let root = projectRootURL()
        let regressionDir = root.appendingPathComponent("real_regression_v092_turn_states")
        let manifestURL = regressionDir.appendingPathComponent("manifest.json")
        let entries = try JSONDecoder().decode([RealTurnStateManifestEntry].self, from: Data(contentsOf: manifestURL))
        XCTAssertEqual(entries.count, 9)

        let metaURL = root
            .appendingPathComponent("ios")
            .appendingPathComponent("DoudizhuCounter")
            .appendingPathComponent("Resources")
            .appendingPathComponent("known_layout_v1_meta.json")
        let binURL = root
            .appendingPathComponent("ios")
            .appendingPathComponent("DoudizhuCounter")
            .appendingPathComponent("Resources")
            .appendingPathComponent("known_layout_v1.bin")
        let bank = try TemplateBank(metaURL: metaURL, binURL: binURL)
        let recognizer = KnownLayoutCardRecognizer(templateBank: bank)

        for entry in entries {
            let imgURL = regressionDir.appendingPathComponent(entry.filename)
            let decoded = try XCTUnwrap(BGRImageBuffer.load(fileURL: imgURL), "Failed to decode \(entry.filename)")
            let inputBuffer = decoded.isCompatibleLayout
                ? decoded
                : decoded.resized(toWidth: BGRImageBuffer.calibratedWidth, height: BGRImageBuffer.calibratedHeight)

            let report = try recognizer.buildReport(from: inputBuffer, sourceLabel: entry.filename)
            print(
                "[V092RealCalibration] \(entry.filename): hand=\(report.confirmedHandCards.count)/\(report.handRanks.count) "
                    + "turn=\(report.isSelfActionTurnVisible) free=\(report.isFreeLeadTurn) "
                    + "cant=\(report.isCannotBeatVisible) bidOrDouble=\(report.isBiddingOrDoublingStage) "
                    + "table=\(report.tableStatus)"
            )

            XCTAssertEqual(report.isSelfActionTurnVisible, entry.expected_self_action_turn, "Turn mismatch on \(entry.filename)")
            XCTAssertEqual(report.isFreeLeadTurn, entry.expected_free_lead, "FreeLead mismatch on \(entry.filename)")
            XCTAssertEqual(report.isCannotBeatVisible, entry.expected_cannot_beat, "CannotBeat mismatch on \(entry.filename)")
            XCTAssertEqual(report.isBiddingOrDoublingStage, entry.expected_bidding_or_doubling, "Doubling mismatch on \(entry.filename)")
            XCTAssertEqual(report.confirmedHandCards.count, entry.expected_hand_count, "Raised/hand count mismatch on \(entry.filename)")
        }
        #else
        throw XCTSkip("ImageIO/CoreGraphics required for real JPEG calibration tests")
        #endif
    }
}
