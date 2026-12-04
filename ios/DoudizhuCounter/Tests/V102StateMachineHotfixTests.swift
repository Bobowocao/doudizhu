//
// V102StateMachineHotfixTests.swift
// DoudizhuCounterCoreTests (v1.0.2 Build 28 - 修复角标nil恢复重复扣牌、农民加倍误推与炸弹/孤立单键误判自由先手)
//
@testable import DoudizhuCounterCore
import Foundation
import XCTest

final class V102StateMachineHotfixTests: XCTestCase {
    private func projectRootURL() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private func makeReport(
        label: String,
        hand: [CardRank],
        tablePlays: [TableSeatPlay] = [],
        leftCount: Int?,
        rightCount: Int?,
        isBidding: Bool = false,
        isSelfTurn: Bool = false,
        isFreeLead: Bool = false,
        hitFeatures: [String] = [],
        recognizedAt: Date = Date()
    ) -> ScreenshotRecognitionReport {
        let readings = hand.enumerated().map { idx, rank in
            RecognizedCardReading(
                id: UUID(),
                rank: rank,
                count: 1,
                box: IntRect(x: 140 + idx * 75, y: 740, width: 65, height: 110),
                confidence: 0.99,
                margin: 0.35,
                gameRegion: .hand,
                sourceLabel: label,
                recognizedAt: recognizedAt,
                status: .confirmed,
                anomalyNote: nil
            )
        }
        let visiblePlays = tablePlays.filter { $0.status == "visible" && !$0.cards.isEmpty }
        let hasObscured = tablePlays.contains { $0.status != "visible" }
        let tStatus: String = {
            if hasObscured { return "obscured" }
            if !visiblePlays.isEmpty { return "visible" }
            return "empty"
        }()
        let fp = visiblePlays.isEmpty ? nil : visiblePlays.map { "\($0.seat.rawValue):\($0.fingerprint ?? "")" }.joined(separator: "|")
        return ScreenshotRecognitionReport(
            engineVersion: "known-layout-v1-swift",
            readings: readings,
            handRanks: hand.map { Optional($0) },
            tableStatus: tStatus,
            tableCards: visiblePlays.flatMap(\.cards),
            tableBox: visiblePlays.first?.box,
            tableGuide: nil,
            tableFingerprint: fp,
            tablePlays: tablePlays,
            leftRemainingCount: leftCount,
            rightRemainingCount: rightCount,
            leftCountConfidence: leftCount == nil ? nil : 0.98,
            rightCountConfidence: rightCount == nil ? nil : 0.98,
            leftCountRejectionReason: leftCount == nil ? "动画遮挡" : nil,
            rightCountRejectionReason: rightCount == nil ? "动画遮挡" : nil,
            publicKittyDetected: [],
            publicKittySource: nil,
            normalized: false,
            imageWidth: 2556,
            imageHeight: 1179,
            sourceLabel: label,
            recognizedAt: recognizedAt,
            processingTimeMs: 9.0,
            anomalyState: nil,
            landlordHatResult: nil,
            isBiddingOrDoublingStage: isBidding,
            isSelfActionTurnVisible: isSelfTurn,
            isFreeLeadTurn: isFreeLead,
            isCannotBeatVisible: false,
            selfTurnHitFeatures: hitFeatures
        )
    }

    private func seatPlay(_ seat: PlayerSeat, _ cards: [CardRank], tag: String?) -> TableSeatPlay {
        let x: Int
        switch seat {
        case .left: x = 420
        case .right: x = 1850
        case .selfSeat: x = 1120
        }
        return TableSeatPlay(
            seat: seat,
            status: "visible",
            cards: cards,
            box: IntRect(x: x, y: 290, width: 120, height: 150),
            fingerprint: tag,
            minConfidence: 0.99,
            minMargin: 0.35
        )
    }

    private func remove(_ cards: [CardRank], from hand: [CardRank]) -> [CardRank] {
        var copy = hand
        for card in cards {
            if let i = copy.firstIndex(of: card) {
                copy.remove(at: i)
            }
        }
        return copy
    }

    // T_V102_1: 局4(09:25:57 -> 09:26:00) 右家角标 nil 期间常规扣 2（35->34），次帧右家角标恢复 18 且桌面仍滞留 2 时严禁重复扣牌
    @MainActor
    func testT_V102_1_NilBadgeExternalPlayThenBadgeRecoveryDoesNotDoubleDeduct() async throws {
        let tracker = GameTrackerState(roundId: "v102-t1-nil-recover")
        let pipeline = AutoFramePipeline(traceLogURL: nil)
        pipeline.setDouZeroEnabled(true)

        let t0 = Date(timeIntervalSince1970: 1_764_811_550)
        // 我方农民 17 张（含 0 张 2，方便外边有充足 2 且不冲突），左家地主 20 张 -> 16 张、右家 19 张？
        // 为精确复现：开局 17 / 左地主 20 / 右 17 -> 左出 3 张顺/单后，或直接从 17 / 左17 / 右20 -> 左出1张、右出1张进入右19/左16/余35
        let hand17: [CardRank] = [
            .bigJoker, .ace, .king, .king, .queen, .queen, .jack, .jack, .ten,
            .ten, .nine, .eight, .seven, .six, .five, .four, .four,
        ]
        _ = pipeline.processReport(
            makeReport(label: "deal_17", hand: hand17, leftCount: 17, rightCount: 20, recognizedAt: t0),
            tracker: tracker,
            sourceKind: .appIntent
        )
        // 右地主先出 3 (20 -> 19)，随后左家出 9 (17 -> 16) -> 外边余牌正好 16 + 19 = 35 张
        _ = pipeline.processReport(
            makeReport(
                label: "right_3",
                hand: hand17,
                tablePlays: [seatPlay(.right, [.three], tag: "r3")],
                leftCount: 17,
                rightCount: 19,
                recognizedAt: t0.addingTimeInterval(2)
            ),
            tracker: tracker,
            sourceKind: .appIntent
        )
        _ = pipeline.processReport(
            makeReport(
                label: "left_9",
                hand: hand17,
                tablePlays: [seatPlay(.left, [.nine], tag: "l9")],
                leftCount: 16,
                rightCount: 19,
                recognizedAt: t0.addingTimeInterval(4)
            ),
            tracker: tracker,
            sourceKind: .appIntent
        )
        XCTAssertEqual(tracker.unknownOutsideHandTotal, 35)
        XCTAssertEqual(pipeline.activeLedger?.rightCount, 19)

        // 帧 1 (09:25:57)：右家出 2，右角标被挡为 nil -> 常规桌面扣牌扣 1 张（外边余牌 35 -> 34）
        let outNil = pipeline.processReport(
            makeReport(
                label: "09:25:57_right_2_nil_badge",
                hand: hand17,
                tablePlays: [seatPlay(.right, [.two], tag: "fp-r2-1")],
                leftCount: 16,
                rightCount: nil,
                recognizedAt: t0.addingTimeInterval(7)
            ),
            tracker: tracker,
            sourceKind: .appIntent
        )
        XCTAssertEqual(outNil.decision, .acceptedAutoRegistered)
        XCTAssertEqual(tracker.unknownOutsideHandTotal, 34)
        XCTAssertEqual(tracker.playedCards[.two], 1)
        XCTAssertEqual(pipeline.activeLedger?.rightCount, 18, "角标 nil 扣牌后账本右家预期基线必须同步推进到 18")

        // 帧 2 (09:26:00, 3秒后)：桌面仍滞留同一张 右:2（即使像素指纹抖动变了），右角标从 nil 恢复为 18（较更早 19 下降 1）
        let outRecover = pipeline.processReport(
            makeReport(
                label: "09:26:00_right_2_badge_18",
                hand: hand17,
                tablePlays: [seatPlay(.right, [.two], tag: "fp-r2-jitter")],
                leftCount: 16,
                rightCount: 18,
                recognizedAt: t0.addingTimeInterval(10)
            ),
            tracker: tracker,
            sourceKind: .appIntent
        )
        XCTAssertEqual(outRecover.decision, .duplicateSkipped, "恢复角标正好等于推算余牌 18 时必须去重跳过")
        XCTAssertEqual(tracker.unknownOutsideHandTotal, 34, "严禁二次扣除 2 导致外边余牌跌成 33")
        XCTAssertEqual(tracker.playedCards[.two], 1, "2 只能扣 1 张")
        XCTAssertEqual(pipeline.reconciliationSummary.delta, 0, "差额必须保持 0，不得出现 差额=-1")
        XCTAssertEqual(pipeline.activeLedger?.audit().missingDelta, 0)
        XCTAssertFalse(pipeline.reconciliationSummary.pipAlertText?.contains("多扣") == true)
        XCTAssertTrue(tracker.verifyFiveViewConservation())

        // 帧 3：左家接 A（16 -> 15），轮到我方跟牌，确认后续回合斗零照常触发（未被多扣锁死）
        _ = pipeline.processReport(
            makeReport(
                label: "follow_left_A_self_turn",
                hand: hand17,
                tablePlays: [seatPlay(.left, [.ace], tag: "fp-lA")],
                leftCount: 15,
                rightCount: 18,
                isSelfTurn: true,
                isFreeLead: false,
                hitFeatures: ["亮绿提示键", "灰色出牌键"],
                recognizedAt: t0.addingTimeInterval(13)
            ),
            tracker: tracker,
            sourceKind: .appIntent
        )
        await pipeline.waitForPendingInferenceForTesting()
        XCTAssertNotNil(pipeline.currentRecommendation, "账本无多扣锁死，后续回合斗零必须正常输出推荐")
    }

    // T_V102_2: 农民开局/加倍阶段（左地主或右地主仍剩 20 张且出牌历史为空）误检出牌键时严禁触发推理
    @MainActor
    func testT_V102_2_PeasantAwaitingLandlordFirstPlayBlocksDoublingFalseTurn() async {
        let hand17: [CardRank] = [
            .smallJoker, .two, .ace, .king, .queen, .jack, .ten, .nine,
            .eight, .seven, .six, .five, .four, .four, .three, .three, .nine,
        ]
        let t0 = Date(timeIntervalSince1970: 1_764_811_600)

        // 场景 A：局3 09:24:07 —— 右家地主 20 张、历史为空、加倍界面误检「亮黄橙出牌键」
        let trackerR = GameTrackerState(roundId: "v102-t2-right20")
        let pipeR = AutoFramePipeline(traceLogURL: nil)
        pipeR.setDouZeroEnabled(true)
        let outR = pipeR.processReport(
            makeReport(
                label: "right_20_doubling_false_turn",
                hand: hand17,
                leftCount: 17,
                rightCount: 20,
                isBidding: false,
                isSelfTurn: true,
                isFreeLead: true,
                hitFeatures: ["亮黄橙出牌键"],
                recognizedAt: t0
            ),
            tracker: trackerR,
            sourceKind: .appIntent
        )
        await pipeR.waitForPendingInferenceForTesting()
        XCTAssertEqual(pipeR.landlordSeat, .rightOpponent)
        XCTAssertEqual(outR.diagnostic.isSelfActionTurn, false)
        XCTAssertEqual(outR.diagnostic.isFreeLeadTurn, false)
        XCTAssertNil(pipeR.currentRecommendation, "右地主 20 张尚未出首牌时严禁农民触发出牌推理")

        // 场景 B：局5 09:27:18 —— 左家地主 20 张、历史为空、前帧先叫牌再切入加倍误检「暗橙出牌键」，必须即时清屏且禁止出牌推理
        let trackerL = GameTrackerState(roundId: "v102-t2-left20")
        let pipeL = AutoFramePipeline(traceLogURL: nil)
        pipeL.setDouZeroEnabled(true)
        let strongBid17: [CardRank] = [
            .bigJoker, .smallJoker, .two, .two, .ace, .ace, .king, .queen,
            .jack, .ten, .ten, .ten, .ten, .nine, .eight, .seven, .six,
        ]
        _ = pipeL.processReport(
            makeReport(
                label: "bid_17",
                hand: strongBid17,
                leftCount: 17,
                rightCount: 17,
                isBidding: true,
                recognizedAt: t0
            ),
            tracker: trackerL,
            sourceKind: .appIntent
        )
        await pipeL.waitForPendingInferenceForTesting()
        XCTAssertEqual(pipeL.currentRecommendation?.kind, .bidding)

        let outL = pipeL.processReport(
            makeReport(
                label: "left_20_doubling_false_turn",
                hand: strongBid17,
                leftCount: 20,
                rightCount: 17,
                isBidding: false,
                isSelfTurn: true,
                isFreeLead: true,
                hitFeatures: ["暗橙出牌键"],
                recognizedAt: t0.addingTimeInterval(3)
            ),
            tracker: trackerL,
            sourceKind: .appIntent
        )
        await pipeL.waitForPendingInferenceForTesting()
        XCTAssertEqual(pipeL.landlordSeat, .leftOpponent)
        XCTAssertEqual(outL.diagnostic.isSelfActionTurn, false)
        XCTAssertEqual(outL.diagnostic.isFreeLeadTurn, false)
        XCTAssertNil(pipeL.currentRecommendation, "左地主 20 张加倍阶段必须清掉前序叫牌建议并禁止出牌推理")
    }

    // T_V102_3: 局3(09:24:18) 左家刚出 3333 + 炸弹/特效遮挡保护 + 孤立「亮黄橙出牌键」误判自由先手时硬拦截，严禁推 单6
    @MainActor
    func testT_V102_3_LeftBomb3333WithEffectGuardAndIsolatedYellowButtonForbidsFreeLead() async throws {
        let tracker = GameTrackerState(roundId: "v102-t3-left-bomb-3333")
        let pipeline = AutoFramePipeline(traceLogURL: nil)
        pipeline.setDouZeroEnabled(true)

        let t0 = Date(timeIntervalSince1970: 1_764_811_700)
        // 我方手牌（无王炸、无大于3的炸弹，有单6等小牌），右家20张地主首出后轮到左家炸 3333
        let hand17: [CardRank] = [
            .two, .ace, .king, .queen, .jack, .ten, .nine, .eight,
            .seven, .six, .five, .four, .four, .nine, .eight, .seven, .five,
        ]
        _ = pipeline.processReport(
            makeReport(label: "deal", hand: hand17, leftCount: 17, rightCount: 20, recognizedAt: t0),
            tracker: tracker,
            sourceKind: .appIntent
        )
        _ = pipeline.processReport(
            makeReport(
                label: "right_lead_5",
                hand: hand17,
                tablePlays: [seatPlay(.right, [.five], tag: "r5")],
                leftCount: 17,
                rightCount: 19,
                recognizedAt: t0.addingTimeInterval(2)
            ),
            tracker: tracker,
            sourceKind: .appIntent
        )

        // 爆炸特效帧：手牌瞬间少 2 张非合法散牌 [6, 9]（触发 炸弹/特效遮挡保护），同时左家出 [3,3,3,3] 且误检孤立「亮黄橙出牌键」+ isFreeLead=true
        let occludedHand15 = remove([.six, .nine], from: hand17)
        let outBomb = pipeline.processReport(
            makeReport(
                label: "09:24:18_left_bomb_3333_effect",
                hand: occludedHand15,
                tablePlays: [seatPlay(.left, [.three, .three, .three, .three], tag: "fp-l3333")],
                leftCount: 13,
                rightCount: 19,
                isSelfTurn: true,
                isFreeLead: true,
                hitFeatures: ["亮黄橙出牌键"],
                recognizedAt: t0.addingTimeInterval(5)
            ),
            tracker: tracker,
            sourceKind: .appIntent
        )
        await pipeline.waitForPendingInferenceForTesting()

        XCTAssertTrue(outBomb.summary.contains("炸弹/特效遮挡保护"), "必须命中炸弹/特效遮挡保护保留 17 张手牌")
        XCTAssertEqual(tracker.knownHandTotal, 17, "炸弹特效不得扣掉己方散牌")
        XCTAssertEqual(outBomb.diagnostic.isFreeLeadTurn, false, "存在左家炸弹+特效保护+孤立黄键时严禁 isFreeLead=true")

        let rec = try XCTUnwrap(pipeline.currentRecommendation)
        XCTAssertTrue(rec.recommendedCards.isEmpty && rec.primaryLabel == "不要", "对着 3333 且手无更大炸弹仅允许推荐 不要，实际推荐了 \(rec.primaryLabel)")
        XCTAssertNotEqual(rec.recommendedCards, [.six], "严禁推荐非法 单6")
        XCTAssertTrue(rec.decisionAudit?.lastMoveDescription.contains("3 3 3 3") == true)
    }

    // T_V102_4: 局6(07:23:57) 右家刚出 8888 + 孤立「亮绿提示键」误检自由先手时严禁推 单5 / 必胜·单5；同时锁死视觉识别器单键禁止自由先手
    @MainActor
    func testT_V102_4_RightBomb8888WithIsolatedGreenButtonForbidsFreeLeadAndIllegalWinningSingle() async throws {
        let t0 = Date(timeIntervalSince1970: 1_764_811_800)
        let cleanTracker = GameTrackerState(roundId: "v102-t4-clean")
        let cleanPipe = AutoFramePipeline(traceLogURL: nil)
        cleanPipe.setDouZeroEnabled(true)

        // 17 张牌完全不含 2 与 8：顺子(9-A, 6张) + 四带两单(777733, 6张) + 炸弹(6666, 4张) + 末张单 5 = 17 张
        let clean17: [CardRank] = [
            .nine, .ten, .jack, .queen, .king, .ace,
            .seven, .seven, .seven, .seven, .three, .three,
            .six, .six, .six, .six,
            .five,
        ]
        _ = cleanPipe.processReport(
            makeReport(label: "clean_deal", hand: clean17, leftCount: 20, rightCount: 17, recognizedAt: t0),
            tracker: cleanTracker,
            sourceKind: .appIntent
        )
        _ = cleanPipe.processReport(
            makeReport(
                label: "clean_left_2",
                hand: clean17,
                tablePlays: [seatPlay(.left, [.two], tag: "cl2")],
                leftCount: 19,
                rightCount: 17,
                recognizedAt: t0.addingTimeInterval(1)
            ),
            tracker: cleanTracker,
            sourceKind: .appIntent
        )
        // 我方打出 9-A 顺（6张）
        let run6: [CardRank] = [.nine, .ten, .jack, .queen, .king, .ace]
        let c11 = remove(run6, from: clean17)
        _ = cleanPipe.processReport(
            makeReport(label: "self_run6", hand: c11, tablePlays: [seatPlay(.selfSeat, run6, tag: "srun6")], leftCount: 19, rightCount: 17, recognizedAt: t0.addingTimeInterval(2)),
            tracker: cleanTracker,
            sourceKind: .appIntent
        )
        // 我方打出 777733（四带两单）
        let fourWith2: [CardRank] = [.seven, .seven, .seven, .seven, .three, .three]
        let c5 = remove(fourWith2, from: c11)
        _ = cleanPipe.processReport(
            makeReport(label: "self_742s", hand: c5, tablePlays: [seatPlay(.selfSeat, fourWith2, tag: "s742s")], leftCount: 19, rightCount: 17, recognizedAt: t0.addingTimeInterval(3)),
            tracker: cleanTracker,
            sourceKind: .appIntent
        )
        // 我方打出 6666（炸弹），手牌仅剩最后 1 张 [5]
        let bomb6: [CardRank] = [.six, .six, .six, .six]
        let c1 = remove(bomb6, from: c5)
        XCTAssertEqual(c1, [.five])
        _ = cleanPipe.processReport(
            makeReport(label: "self_6666", hand: c1, tablePlays: [seatPlay(.selfSeat, bomb6, tag: "s6666")], leftCount: 19, rightCount: 17, recognizedAt: t0.addingTimeInterval(4)),
            tracker: cleanTracker,
            sourceKind: .appIntent
        )
        XCTAssertEqual(cleanTracker.knownHandTotal, 1)

        // 07:23:57：右家刚出 8888 (17 -> 13)，同时误检孤立「亮绿提示键」+ report.isFreeLeadTurn = true
        let outBomb8 = cleanPipe.processReport(
            makeReport(
                label: "07:23:57_right_8888_isolated_green",
                hand: c1,
                tablePlays: [seatPlay(.right, [.eight, .eight, .eight, .eight], tag: "fp-r8888")],
                leftCount: 19,
                rightCount: 13,
                isSelfTurn: true,
                isFreeLead: true,
                hitFeatures: ["亮绿提示键"],
                recognizedAt: t0.addingTimeInterval(6)
            ),
            tracker: cleanTracker,
            sourceKind: .appIntent
        )
        await cleanPipe.waitForPendingInferenceForTesting()

        XCTAssertEqual(outBomb8.diagnostic.isFreeLeadTurn, false, "右家出 8888 + 孤立亮绿提示键严禁判定为自由先手")
        let rec8 = try XCTUnwrap(cleanPipe.currentRecommendation)
        XCTAssertEqual(rec8.primaryLabel, "不要", "剩单5面对右家 8888 炸弹严禁推 单5 / 必胜·单5")
        XCTAssertFalse(rec8.isGuaranteedWin)
        XCTAssertTrue(rec8.recommendedCards.isEmpty)

        // 视觉识别器直接验证：仅出现孤立亮绿提示键 / 孤立亮黄橙出牌键（无闹钟、无双键），isFreeLeadTurn 必须为 false
        let root = projectRootURL()
        let bank = try TemplateBank(
            metaURL: root.appendingPathComponent("ios/DoudizhuCounter/Resources/known_layout_v1_meta.json"),
            binURL: root.appendingPathComponent("ios/DoudizhuCounter/Resources/known_layout_v1.bin")
        )
        let recognizer = KnownLayoutCardRecognizer(templateBank: bank)

        func makeTableBytes() -> [UInt8] {
            var bytes = [UInt8](repeating: 0, count: 2556 * 1179 * 3)
            for i in 0..<(2556 * 1179) {
                bytes[i * 3] = 52
                bytes[i * 3 + 1] = 104
                bytes[i * 3 + 2] = 28
            }
            return bytes
        }
        func paint(in bytes: inout [UInt8], x0: Int, y0: Int, w: Int, h: Int, bgr: (UInt8, UInt8, UInt8)) {
            for y in y0..<(y0 + h) {
                for x in x0..<(x0 + w) {
                    let p = (y * 2556 + x) * 3
                    bytes[p] = bgr.0
                    bytes[p + 1] = bgr.1
                    bytes[p + 2] = bgr.2
                }
            }
        }

        var isolatedGreenBytes = makeTableBytes()
        paint(in: &isolatedGreenBytes, x0: 1210, y0: 515, w: 310, h: 75, bgr: (95, 155, 72))
        let repGreen = try recognizer.buildReport(from: BGRImageBuffer(width: 2556, height: 1179, bytes: isolatedGreenBytes), sourceLabel: "v102_isolated_green")
        XCTAssertTrue(repGreen.selfTurnHitFeatures == ["亮绿提示键"])
        XCTAssertFalse(repGreen.isFreeLeadTurn, "孤立单一亮绿提示键不得判定 isFreeLeadTurn=true")

        var isolatedYellowBytes = makeTableBytes()
        paint(in: &isolatedYellowBytes, x0: 1610, y0: 515, w: 320, h: 75, bgr: (40, 190, 240))
        let repYellow = try recognizer.buildReport(from: BGRImageBuffer(width: 2556, height: 1179, bytes: isolatedYellowBytes), sourceLabel: "v102_isolated_yellow")
        XCTAssertTrue(repYellow.selfTurnHitFeatures == ["亮黄橙出牌键"])
        XCTAssertFalse(repYellow.isFreeLeadTurn, "孤立单一亮黄橙出牌键不得判定 isFreeLeadTurn=true")
    }
}
