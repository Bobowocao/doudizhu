//
// V0961HotfixRegressionTests.swift
// DoudizhuCounterCoreTests (v0.9.6.1 / Build 25 - 遮挡悬案次帧补认领 / 非自由先手防幻觉兜底 / 炸弹特效防误自愈)
//
import Foundation
import XCTest
@testable import DoudizhuCounterCore

final class V0961HotfixRegressionTests: XCTestCase {
    private func makeReport(
        label: String,
        hand: [CardRank],
        tablePlays: [TableSeatPlay] = [],
        leftCount: Int?,
        rightCount: Int?,
        isSelfTurn: Bool = false,
        isFreeLead: Bool = false,
        recognizedAt: Date
    ) -> ScreenshotRecognitionReport {
        let readings = hand.enumerated().map { idx, r in
            RecognizedCardReading(
                id: UUID(),
                rank: r,
                count: 1,
                box: IntRect(x: 140 + idx * 75, y: 740, width: 65, height: 110),
                confidence: 0.96,
                margin: 0.28,
                gameRegion: .hand,
                sourceLabel: label,
                recognizedAt: recognizedAt,
                status: .confirmed,
                anomalyNote: nil
            )
        }
        let visible = tablePlays.filter { $0.status == "visible" && !$0.cards.isEmpty }
        let fp = visible.isEmpty ? nil : visible.map { "\($0.seat.rawValue):\($0.fingerprint ?? "")" }.joined(separator: "|")
        return ScreenshotRecognitionReport(
            engineVersion: "known-layout-v1-swift",
            readings: readings,
            handRanks: hand.map { Optional($0) },
            tableStatus: tablePlays.isEmpty ? "empty" : (visible.isEmpty ? "obscured" : "visible"),
            tableCards: visible.flatMap(\.cards),
            tableBox: visible.first?.box,
            tableGuide: nil,
            tableFingerprint: fp,
            tablePlays: tablePlays,
            leftRemainingCount: leftCount,
            rightRemainingCount: rightCount,
            leftCountConfidence: leftCount == nil ? nil : 0.98,
            rightCountConfidence: rightCount == nil ? nil : 0.98,
            publicKittyDetected: [],
            normalized: false,
            imageWidth: 2556,
            imageHeight: 1179,
            sourceLabel: label,
            recognizedAt: recognizedAt,
            processingTimeMs: 12.0,
            anomalyState: nil,
            isBiddingOrDoublingStage: false,
            isSelfActionTurnVisible: isSelfTurn,
            isFreeLeadTurn: isFreeLead,
            isCannotBeatVisible: false,
            selfTurnHitFeatures: isSelfTurn ? ["出牌键"] : []
        )
    }

    private func seatPlay(_ seat: PlayerSeat, _ cards: [CardRank], tag: String?) -> TableSeatPlay {
        let midX: Int = {
            switch seat {
            case .left: return 620
            case .right: return 1930
            case .selfSeat, .top: return 1278
            }
        }()
        return TableSeatPlay(
            seat: seat,
            status: "visible",
            cards: cards,
            box: IntRect(x: midX - 80, y: 310, width: 160, height: 110),
            fingerprint: tag.map { "\(seat.rawValue)-\($0)" },
            minConfidence: 0.96,
            minMargin: 0.25
        )
    }

    private func obscuredSeatPlay(_ seat: PlayerSeat) -> TableSeatPlay {
        let midX = (seat == .left) ? 620 : ((seat == .right) ? 1930 : 1278)
        return TableSeatPlay(
            seat: seat,
            status: "obscured",
            cards: [],
            box: IntRect(x: midX - 80, y: 310, width: 160, height: 110),
            fingerprint: nil,
            minConfidence: nil,
            minMargin: nil
        )
    }

    private func remove(_ cards: [CardRank], from hand: [CardRank]) -> [CardRank] {
        var rest = hand
        for c in cards {
            if let i = rest.firstIndex(of: c) { rest.remove(at: i) }
        }
        return rest
    }

    // MARK: - T_V0961_1 遮挡悬案次帧补认领（严禁被「角标未降跳过」误杀）

    @MainActor
    func testT_V0961_1_ObscuredMysteryReclaimedOnNextFrameClearsDeltaAndBlocksIllegalPlay() async throws {
        let tracker = GameTrackerState(roundId: "v0961-reclaim-202135")
        let pipeline = AutoFramePipeline(traceLogURL: nil)
        pipeline.setDouZeroEnabled(true)
        pipeline.setDouZeroPlayStyle(.balanced)

        let t0 = Date(timeIntervalSince1970: 1_764_764_480)
        // 我方农民 17 张（含 小、7 7 7 7、3 3，不含 大）：左家地主 20 张、右家农民 17 张
        let hand17: [CardRank] = [
            .smallJoker, .two, .ace, .king, .queen, .jack, .ten, .nine,
            .eight, .seven, .seven, .seven, .seven, .six, .five, .three, .three,
        ]
        _ = pipeline.processReport(
            makeReport(label: "deal_17", hand: hand17, leftCount: 20, rightCount: 17, recognizedAt: t0),
            tracker: tracker,
            sourceKind: .appIntent
        )
        XCTAssertEqual(pipeline.landlordSeat, .leftOpponent)

        // 左地主先出 3 (20 -> 19)，随后右家接 4 (17 -> 16)
        _ = pipeline.processReport(
            makeReport(
                label: "left_3",
                hand: hand17,
                tablePlays: [seatPlay(.left, [.three], tag: "l3")],
                leftCount: 19,
                rightCount: 17,
                recognizedAt: t0.addingTimeInterval(2)
            ),
            tracker: tracker,
            sourceKind: .appIntent
        )
        _ = pipeline.processReport(
            makeReport(
                label: "right_4",
                hand: hand17,
                tablePlays: [seatPlay(.right, [.four], tag: "r4")],
                leftCount: 19,
                rightCount: 16,
                recognizedAt: t0.addingTimeInterval(5)
            ),
            tracker: tracker,
            sourceKind: .appIntent
        )
        XCTAssertEqual(pipeline.reconciliationSummary.delta, 0)

        // 20:21:30：己方出 小（手牌少 小 剩 16 张），右家打出 大（右角标 16 -> 15），但右家桌面被动画遮挡
        let hand16 = remove([.smallJoker], from: hand17)
        _ = pipeline.processReport(
            makeReport(
                label: "20:21:30_right_obscured",
                hand: hand16,
                tablePlays: [seatPlay(.selfSeat, [.smallJoker], tag: "ssj"), obscuredSeatPlay(.right)],
                leftCount: 19,
                rightCount: 15,
                isSelfTurn: false,
                isFreeLead: false,
                recognizedAt: t0.addingTimeInterval(10)
            ),
            tracker: tracker,
            sourceKind: .appIntent
        )
        XCTAssertEqual(pipeline.reconciliationSummary.delta, 1, "20:21:30 应暂存 1 张右家悬案")
        XCTAssertEqual(pipeline.reconciliationSummary.activeMysteriesCount, 1)
        XCTAssertEqual(pipeline.activeLedger?.unresolvedMissingCount(for: .right), 1)
        XCTAssertEqual(tracker.playedCards[.bigJoker], 0)

        // 20:21:35：动画散去，桌面清晰识别出 右:大，右角标仍 15，轮到己方跟牌 (isSelfTurn=true, isFreeLead=false)
        let out2135 = pipeline.processReport(
            makeReport(
                label: "20:21:35_right_bigjoker_visible",
                hand: hand16,
                tablePlays: [seatPlay(.right, [.bigJoker], tag: "rbj")],
                leftCount: 19,
                rightCount: 15,
                isSelfTurn: true,
                isFreeLead: false,
                recognizedAt: t0.addingTimeInterval(15)
            ),
            tracker: tracker,
            sourceKind: .appIntent
        )
        XCTAssertEqual(out2135.decision, .acceptedAutoRegistered, "次帧看清右:大 必须补认领入账，严禁被角标未降跳过")
        XCTAssertFalse(out2135.diagnostic.dedupStatus.contains("角标未降跳过"))
        XCTAssertEqual(tracker.playedCards[.bigJoker], 1, "大王必须成功扣账")
        XCTAssertEqual(pipeline.reconciliationSummary.delta, 0, "外边差额必须从 1 归 0")
        XCTAssertEqual(pipeline.reconciliationSummary.activeMysteriesCount, 0, "悬案必须全部核销结案")
        XCTAssertEqual(pipeline.activeLedger?.audit().missingDelta, 0)
        XCTAssertEqual(tracker.lastValidPlay?.seat, .right)
        XCTAssertEqual(tracker.lastValidPlay?.cards, [.bigJoker])
        XCTAssertTrue(tracker.verifyFiveViewConservation())

        await pipeline.waitForPendingInferenceForTesting()
        let rec = try XCTUnwrap(pipeline.currentRecommendation)
        let isAllowedMove = (rec.recommendedCards.isEmpty && rec.primaryLabel == "不要")
            || (rec.recommendedCards == [.seven, .seven, .seven, .seven])
        XCTAssertTrue(isAllowedMove, "对着右:大 仅允许推荐 不要 或 炸弹7，实际推荐了 \(rec.primaryLabel) \(rec.recommendedCards)")
        XCTAssertNotEqual(rec.recommendedCards, [.three, .three], "严禁推荐非法 对3")
        XCTAssertNotEqual(rec.primaryLabel, "对3")
        XCTAssertTrue(rec.decisionAudit?.lastMoveDescription.contains("大") == true)
        XCTAssertTrue(rec.decisionAudit?.zBatchRecent6.contains("右:大") == true)

        // 20:21:40：若右:大 仍滞留桌上且无指纹，不得因补认领而重复扣牌
        _ = pipeline.processReport(
            makeReport(
                label: "20:21:40_right_bigjoker_linger",
                hand: hand16,
                tablePlays: [seatPlay(.right, [.bigJoker], tag: nil)],
                leftCount: 19,
                rightCount: 15,
                isSelfTurn: true,
                isFreeLead: false,
                recognizedAt: t0.addingTimeInterval(20)
            ),
            tracker: tracker,
            sourceKind: .appIntent
        )
        XCTAssertEqual(tracker.playedCards[.bigJoker], 1)
        XCTAssertEqual(pipeline.reconciliationSummary.delta, 0)
    }

    // MARK: - T_V0961_2 炸弹/特效单帧遮挡严禁误触发 syncSelfHandReduction

    @MainActor
    func testT_V0961_2_BombOcclusionBlocksIllegalSelfHandHealAndPreventsFalseReset() {
        let tracker = GameTrackerState(roundId: "v0961-bomb-heal-202236")
        let pipeline = AutoFramePipeline(traceLogURL: nil)

        let t0 = Date(timeIntervalSince1970: 1_764_764_550)
        // 我方地主 20 张（含 J J、7 7 7 7、6 6 6、3 3；不含 4）
        let hand20: [CardRank] = [
            .two, .two, .ace, .king, .queen, .jack, .jack, .ten, .nine, .eight,
            .seven, .seven, .seven, .seven, .six, .six, .six, .five, .three, .three,
        ]
        XCTAssertEqual(hand20.count, 20)
        _ = pipeline.processReport(
            makeReport(label: "deal_20", hand: hand20, leftCount: 17, rightCount: 17, recognizedAt: t0),
            tracker: tracker,
            sourceKind: .appIntent
        )
        XCTAssertEqual(tracker.roundSequence, 1)

        // 我方先打 3 3 -> 18 张
        let hand18 = remove([.three, .three], from: hand20)
        _ = pipeline.processReport(
            makeReport(
                label: "self_33",
                hand: hand18,
                tablePlays: [seatPlay(.selfSeat, [.three, .three], tag: "s33")],
                leftCount: 17,
                rightCount: 17,
                recognizedAt: t0.addingTimeInterval(5)
            ),
            tracker: tracker,
            sourceKind: .appIntent
        )
        XCTAssertEqual(tracker.knownHandTotal, 18)

        // 20:22:36：右家打出炸弹 4 4 4 4 (17->13)，特效同时遮挡己方 7 7 6 6，且己方实际出掉 J J，
        // 导致本帧仅识别到 12 张（瞬时缺失非法集合 J J 7 7 6 6），本方桌面为 空。
        let occludedHand12 = remove([.jack, .jack, .seven, .seven, .six, .six], from: hand18)
        XCTAssertEqual(occludedHand12.count, 12)
        let out2236 = pipeline.processReport(
            makeReport(
                label: "20:22:36_bomb_4444_occludes_hand",
                hand: occludedHand12,
                tablePlays: [seatPlay(.right, [.four, .four, .four, .four], tag: "r4444")],
                leftCount: 17,
                rightCount: 13,
                recognizedAt: t0.addingTimeInterval(10)
            ),
            tracker: tracker,
            sourceKind: .appIntent
        )
        XCTAssertEqual(out2236.decision, .acceptedAutoRegistered, "右家炸弹 4 4 4 4 仍须正常入账")
        XCTAssertEqual(tracker.playedCards[.four], 4)
        XCTAssertEqual(tracker.playedCards[.seven], 0, "严禁把被遮挡的 7 7 误扣为已出")
        XCTAssertEqual(tracker.playedCards[.six], 0, "严禁把被遮挡的 6 6 误扣为已出")
        XCTAssertEqual(tracker.knownHand[.seven], 4)
        XCTAssertEqual(tracker.knownHand[.six], 3)
        XCTAssertEqual(tracker.knownHandTotal, 18, "非法缺失集合被冻结后己方手牌数量应保持 18 张")

        // 20:22:41：特效散去，7 7 7 7 与 6 6 6 恢复可见（16 张，仅真实打出的 J J 不在）
        let recoveredHand16 = remove([.jack, .jack], from: hand18)
        XCTAssertEqual(recoveredHand16.count, 16)
        let out2241 = pipeline.processReport(
            makeReport(
                label: "20:22:41_hand_recovered_16",
                hand: recoveredHand16,
                tablePlays: [],
                leftCount: 17,
                rightCount: 13,
                isSelfTurn: true,
                isFreeLead: false,
                recognizedAt: t0.addingTimeInterval(15)
            ),
            tracker: tracker,
            sourceKind: .appIntent
        )
        XCTAssertFalse(out2241.diagnostic.autoResetTriggered, "手牌恢复 16 张绝不能触发物理牌库冲突假重置")
        XCTAssertEqual(tracker.roundSequence, 1)
        XCTAssertEqual(tracker.knownHandTotal, 16)
        XCTAssertEqual(tracker.knownHand[.seven], 4)
        XCTAssertEqual(tracker.knownHand[.six], 3)
        XCTAssertEqual(tracker.playedCards[.jack], 2)
        XCTAssertEqual(tracker.playedCards[.seven], 0)
        XCTAssertEqual(tracker.playedCards[.six], 0)
        XCTAssertTrue(tracker.verifyFiveViewConservation())

        // 额外校验：非炸弹干净帧若缺失非法 2 张 [A 10]，第 1 帧拦截、连续第 2 帧无遮挡稳定缺失时允许降级自愈
        let hand14Illegal = remove([.ace, .ten], from: recoveredHand16)
        _ = pipeline.processReport(
            makeReport(label: "clean_illegal_1", hand: hand14Illegal, leftCount: 17, rightCount: 13, recognizedAt: t0.addingTimeInterval(20)),
            tracker: tracker,
            sourceKind: .appIntent
        )
        XCTAssertEqual(tracker.knownHandTotal, 16, "干净单帧非法牌型缺失必须先拦截")
        _ = pipeline.processReport(
            makeReport(label: "clean_illegal_2", hand: hand14Illegal, leftCount: 17, rightCount: 13, recognizedAt: t0.addingTimeInterval(25)),
            tracker: tracker,
            sourceKind: .appIntent
        )
        XCTAssertEqual(tracker.knownHandTotal, 14, "连续 2 帧无遮挡稳定缺失才允许降级自愈")
    }

    // MARK: - T_V0961_3 非自由先手可见对手牌兜底保护

    @MainActor
    func testT_V0961_3_NonFreeLeadVisibleOpponentFallbackGuard() async throws {
        let tracker = GameTrackerState(roundId: "v0961-nonfreelead-guard")
        let pipeline = AutoFramePipeline(traceLogURL: nil)
        pipeline.setDouZeroEnabled(true)
        pipeline.setDouZeroPlayStyle(.balanced)

        let t0 = Date(timeIntervalSince1970: 1_764_764_600)
        let hand17: [CardRank] = [
            .smallJoker, .two, .ace, .king, .queen, .jack, .ten, .nine,
            .eight, .seven, .seven, .seven, .seven, .six, .five, .three, .three,
        ]
        _ = pipeline.processReport(
            makeReport(label: "deal_17", hand: hand17, leftCount: 20, rightCount: 17, recognizedAt: t0),
            tracker: tracker,
            sourceKind: .appIntent
        )
        // 左地主先出 4 (20 -> 19)，随后我方出 小 -> 此时 tracker.lastValidPlay?.seat == .selfSeat，并且右家角标未变
        _ = pipeline.processReport(
            makeReport(
                label: "left_4",
                hand: hand17,
                tablePlays: [seatPlay(.left, [.four], tag: "l4")],
                leftCount: 19,
                rightCount: 17,
                recognizedAt: t0.addingTimeInterval(2)
            ),
            tracker: tracker,
            sourceKind: .appIntent
        )
        let hand16 = remove([.smallJoker], from: hand17)
        _ = pipeline.processReport(
            makeReport(
                label: "self_sj",
                hand: hand16,
                tablePlays: [seatPlay(.selfSeat, [.smallJoker], tag: "ssj")],
                leftCount: 19,
                rightCount: 17,
                recognizedAt: t0.addingTimeInterval(5)
            ),
            tracker: tracker,
            sourceKind: .appIntent
        )
        XCTAssertEqual(tracker.lastValidPlay?.seat, .selfSeat)

        // 构造极端帧：isSelfTurn=true, isFreeLead=false，桌面可见 右:大（例如漏角标同步停留在17导致未入历史），
        // 非自由先手兜底守卫也必须严禁传 last_move = 空 给斗零！
        _ = pipeline.processReport(
            makeReport(
                label: "follow_with_visible_bigjoker",
                hand: hand16,
                tablePlays: [seatPlay(.right, [.bigJoker], tag: "rbj-visible")],
                leftCount: 19,
                rightCount: 17,
                isSelfTurn: true,
                isFreeLead: false,
                recognizedAt: t0.addingTimeInterval(10)
            ),
            tracker: tracker,
            sourceKind: .appIntent
        )
        await pipeline.waitForPendingInferenceForTesting()
        let rec = try XCTUnwrap(pipeline.currentRecommendation)
        let isAllowed = (rec.recommendedCards.isEmpty && rec.primaryLabel == "不要")
            || (rec.recommendedCards == [.seven, .seven, .seven, .seven])
        XCTAssertTrue(isAllowed, "非自由先手兜底后不得推荐非法对3，实际推荐：\(rec.primaryLabel)")
        XCTAssertNotEqual(rec.recommendedCards, [.three, .three])
    }
}
