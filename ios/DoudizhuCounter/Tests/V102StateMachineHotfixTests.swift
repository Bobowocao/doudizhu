//
// V102StateMachineHotfixTests.swift
// DoudizhuCounterCoreTests (v1.0.2 Build 28 - 滞留事务去重/孤立绿键与残影拦截/0ms要不起短路与已记牌回显)
//
@testable import DoudizhuCounterCore
import Foundation
import XCTest

@MainActor
private final class V102MockAudioRouteInspector: AudioRouteInspecting {
    var onRouteChanged: (([AudioOutputPortKind]) -> Void)?
    var currentOutputPorts: [AudioOutputPortKind]

    init(ports: [AudioOutputPortKind]) {
        self.currentOutputPorts = ports
    }

    func simulateRouteChange(to ports: [AudioOutputPortKind]) {
        currentOutputPorts = ports
        onRouteChanged?(ports)
    }
}

@MainActor
private final class V102MockSpeechSynthesizer: SpeechSynthesizing {
    private(set) var isSpeaking: Bool = false
    private(set) var spokenTexts: [String] = []
    private(set) var stopCallCount: Int = 0

    func speak(text: String, rate: Float) {
        _ = rate
        isSpeaking = true
        spokenTexts.append(text)
    }

    func stopSpeakingImmediately() {
        stopCallCount += 1
        isSpeaking = false
    }
}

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
        isCannotBeat: Bool = false,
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
            isCannotBeatVisible: isCannotBeat,
            selfTurnHitFeatures: hitFeatures
        )
    }

    private func seatPlay(_ seat: PlayerSeat, _ cards: [CardRank], tag: String?) -> TableSeatPlay {
        let x: Int
        switch seat {
        case .left: x = 420
        case .right: x = 1850
        case .selfSeat, .top: x = 1120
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

    // T_V102_1A (路径A): 局7(17:05:39 -> 17:05:43) 左:QQ(左16) 扣完后，次帧本方出 KK 致整桌指纹变化、左仍滞留 QQ 且角标未降 -> 严禁二次扣 QQ，后续 右:AKQJ10 正常入账
    @MainActor
    func testT_V102_1A_PathA_LeftQQStaleLingerWithSelfKKDoesNotDoubleDeductOrBreakSubsequentStraight() throws {
        let tracker = GameTrackerState(roundId: "v102-1a-left-qq")
        let pipeline = AutoFramePipeline(traceLogURL: nil)
        pipeline.setDouZeroEnabled(true)

        let t0 = Date(timeIntervalSince1970: 1_764_840_330)
        // 手牌含 2 张 K，不含 Q（保证后续右家 A K Q J 10 外边余牌充足）
        let hand17: [CardRank] = [
            .bigJoker, .two, .ace, .king, .king, .jack, .ten, .nine, .nine,
            .eight, .eight, .seven, .six, .five, .five, .four, .three,
        ]
        _ = pipeline.processReport(
            makeReport(label: "deal", hand: hand17, leftCount: 20, rightCount: 17, recognizedAt: t0),
            tracker: tracker,
            sourceKind: .appIntent
        )
        // 左地主先出 44 (20 -> 18)，右家出 77 (17 -> 15)，切入左家出 QQ (18 -> 16)
        _ = pipeline.processReport(
            makeReport(label: "left_44", hand: hand17, tablePlays: [seatPlay(.left, [.four, .four], tag: "fp-l44")], leftCount: 18, rightCount: 17, recognizedAt: t0.addingTimeInterval(2)),
            tracker: tracker,
            sourceKind: .appIntent
        )
        _ = pipeline.processReport(
            makeReport(label: "right_77", hand: hand17, tablePlays: [seatPlay(.right, [.seven, .seven], tag: "fp-r77")], leftCount: 18, rightCount: 15, recognizedAt: t0.addingTimeInterval(4)),
            tracker: tracker,
            sourceKind: .appIntent
        )
        // 17:05:39：左家出 QQ（左:16）
        _ = pipeline.processReport(
            makeReport(
                label: "17:05:39_left_QQ",
                hand: hand17,
                tablePlays: [seatPlay(.left, [.queen, .queen], tag: "fp-lQQ-1")],
                leftCount: 16,
                rightCount: 15,
                isSelfTurn: true,
                hitFeatures: ["亮绿提示键", "灰色出牌键"],
                recognizedAt: t0.addingTimeInterval(9)
            ),
            tracker: tracker,
            sourceKind: .appIntent
        )
        XCTAssertEqual(tracker.playedCards[.queen], 2)
        XCTAssertEqual(pipeline.reconciliationSummary.delta, 0)

        // 17:05:43：本方出 KK 致整桌指纹变化，但左家桌面仍滞留同一手 QQ（即使指纹抖动变了），左角标仍为 16
        let hand15 = remove([.king, .king], from: hand17)
        let outSelfKK = pipeline.processReport(
            makeReport(
                label: "17:05:43_self_KK_left_QQ_linger",
                hand: hand15,
                tablePlays: [
                    seatPlay(.selfSeat, [.king, .king], tag: "fp-sKK"),
                    seatPlay(.left, [.queen, .queen], tag: "fp-lQQ-jittered"),
                ],
                leftCount: 16,
                rightCount: 15,
                isSelfTurn: false,
                recognizedAt: t0.addingTimeInterval(13)
            ),
            tracker: tracker,
            sourceKind: .appIntent
        )
        XCTAssertEqual(outSelfKK.decision, .acceptedAutoRegistered)
        XCTAssertEqual(tracker.playedCards[.queen], 2, "左:QQ 滞留严禁二次扣牌")
        XCTAssertEqual(tracker.playedCards[.king], 2, "本方 KK 应正常入账")
        XCTAssertEqual(pipeline.reconciliationSummary.delta, 0, "差额必须保持 0，不得出现多扣-2")
        XCTAssertEqual(pipeline.activeLedger?.audit().missingDelta, 0)
        XCTAssertFalse(pipeline.isHardLedgerFuseForAI)

        // 后续帧：右家打出 A K Q J 10 顺子 (15 -> 10)，Q 余量充足不会被守恒误杀！
        let outRightStr = pipeline.processReport(
            makeReport(
                label: "right_AKQJ10",
                hand: hand15,
                tablePlays: [seatPlay(.right, [.ace, .king, .queen, .jack, .ten], tag: "fp-r-straight")],
                leftCount: 16,
                rightCount: 10,
                isSelfTurn: false,
                recognizedAt: t0.addingTimeInterval(17)
            ),
            tracker: tracker,
            sourceKind: .appIntent
        )
        XCTAssertEqual(outRightStr.decision, .acceptedAutoRegistered, "右:AKQJ10 不得被误杀")
        XCTAssertEqual(tracker.playedCards[.queen], 3)
        XCTAssertEqual(pipeline.reconciliationSummary.delta, 0)
        XCTAssertTrue(tracker.verifyFiveViewConservation())
    }

    // T_V102_1B (路径B): 局4(09:25:57 -> 09:26:00) 右家角标 nil 期间常规扣 2（35->34），次帧右家角标恢复 18 且桌面仍滞留 2 时严禁重复扣牌
    @MainActor
    func testT_V102_1B_PathB_RightNilBadgeExternalPlayThenBadgeRecoveryDoesNotDoubleDeduct() async throws {
        let tracker = GameTrackerState(roundId: "v102-1b-nil-recover")
        let pipeline = AutoFramePipeline(traceLogURL: nil)
        pipeline.setDouZeroEnabled(true)

        let t0 = Date(timeIntervalSince1970: 1_764_811_550)
        let hand17: [CardRank] = [
            .bigJoker, .ace, .king, .king, .queen, .queen, .jack, .jack, .ten,
            .ten, .nine, .eight, .seven, .six, .five, .four, .four,
        ]
        _ = pipeline.processReport(
            makeReport(label: "deal_17", hand: hand17, leftCount: 17, rightCount: 20, recognizedAt: t0),
            tracker: tracker,
            sourceKind: .appIntent
        )
        _ = pipeline.processReport(
            makeReport(label: "right_3", hand: hand17, tablePlays: [seatPlay(.right, [.three], tag: "r3")], leftCount: 17, rightCount: 19, recognizedAt: t0.addingTimeInterval(2)),
            tracker: tracker,
            sourceKind: .appIntent
        )
        _ = pipeline.processReport(
            makeReport(label: "left_9", hand: hand17, tablePlays: [seatPlay(.left, [.nine], tag: "l9")], leftCount: 16, rightCount: 19, recognizedAt: t0.addingTimeInterval(4)),
            tracker: tracker,
            sourceKind: .appIntent
        )
        XCTAssertEqual(tracker.unknownOutsideHandTotal, 35)
        XCTAssertEqual(pipeline.activeLedger?.rightCount, 19)

        // 帧 1：右家出 2，右角标 nil -> 常规桌面扣牌扣 1 张（外边余牌 35 -> 34）
        let outNil = pipeline.processReport(
            makeReport(label: "09:25:57_right_2_nil_badge", hand: hand17, tablePlays: [seatPlay(.right, [.two], tag: "fp-r2-1")], leftCount: 16, rightCount: nil, recognizedAt: t0.addingTimeInterval(7)),
            tracker: tracker,
            sourceKind: .appIntent
        )
        XCTAssertEqual(outNil.decision, .acceptedAutoRegistered)
        XCTAssertEqual(tracker.unknownOutsideHandTotal, 34)
        XCTAssertEqual(tracker.playedCards[.two], 1)
        XCTAssertEqual(pipeline.activeLedger?.rightCount, 18)

        // 帧 2：桌面仍滞留同一张 右:2（指纹抖动），右角标恢复为 18 -> 必须去重跳过
        let outRecover = pipeline.processReport(
            makeReport(label: "09:26:00_right_2_badge_18", hand: hand17, tablePlays: [seatPlay(.right, [.two], tag: "fp-r2-jitter")], leftCount: 16, rightCount: 18, recognizedAt: t0.addingTimeInterval(10)),
            tracker: tracker,
            sourceKind: .appIntent
        )
        XCTAssertEqual(outRecover.decision, .duplicateSkipped)
        XCTAssertEqual(tracker.unknownOutsideHandTotal, 34)
        XCTAssertEqual(tracker.playedCards[.two], 1)
        XCTAssertEqual(pipeline.reconciliationSummary.delta, 0)
        XCTAssertEqual(pipeline.activeLedger?.audit().missingDelta, 0)

        // 帧 3：左家接 A（16 -> 15），轮到我方跟牌，确认后续回合斗零照常触发
        _ = pipeline.processReport(
            makeReport(label: "follow_left_A_self_turn", hand: hand17, tablePlays: [seatPlay(.left, [.ace], tag: "fp-lA")], leftCount: 15, rightCount: 18, isSelfTurn: true, isFreeLead: false, hitFeatures: ["亮绿提示键", "灰色出牌键"], recognizedAt: t0.addingTimeInterval(13)),
            tracker: tracker,
            sourceKind: .appIntent
        )
        await pipeline.waitForPendingInferenceForTesting()
        XCTAssertNotNil(pipeline.currentRecommendation)
    }

    // T_V102_2A: 局11(17:11:41) 剩单 Q + 左角标 nil + 孤立「亮绿提示键」严禁判定 isSelfTurn=true / isFreeLead=true 或报假「必胜·单Q」
    @MainActor
    func testT_V102_2A_IsolatedGreenHintSingleQueenBlocksSelfTurnAndFakeGuaranteedWin() async throws {
        let t0 = Date(timeIntervalSince1970: 1_764_840_700)
        let t2 = GameTrackerState(roundId: "v102-2a-clean")
        let p2 = AutoFramePipeline(traceLogURL: nil)
        p2.setDouZeroEnabled(true)
        let handForQ: [CardRank] = [
            .three, .four, .five, .six, .seven, .eight,
            .nine, .nine, .nine, .nine, .ten, .ten,
            .jack, .jack, .jack, .jack,
            .queen,
        ]
        _ = p2.processReport(makeReport(label: "deal", hand: handForQ, leftCount: 20, rightCount: 17, recognizedAt: t0), tracker: t2, sourceKind: .appIntent)
        _ = p2.processReport(makeReport(label: "left_2", hand: handForQ, tablePlays: [seatPlay(.left, [.two], tag: "l2")], leftCount: 19, rightCount: 17, recognizedAt: t0.addingTimeInterval(1)), tracker: t2, sourceKind: .appIntent)
        let seq6: [CardRank] = [.three, .four, .five, .six, .seven, .eight]
        let q11 = remove(seq6, from: handForQ)
        _ = p2.processReport(makeReport(label: "s_seq6", hand: q11, tablePlays: [seatPlay(.selfSeat, seq6, tag: "sq6")], leftCount: 19, rightCount: 17, recognizedAt: t0.addingTimeInterval(2)), tracker: t2, sourceKind: .appIntent)
        let f9: [CardRank] = [.nine, .nine, .nine, .nine, .ten, .ten]
        let q5 = remove(f9, from: q11)
        _ = p2.processReport(makeReport(label: "s_f9", hand: q5, tablePlays: [seatPlay(.selfSeat, f9, tag: "sf9")], leftCount: 19, rightCount: 17, recognizedAt: t0.addingTimeInterval(3)), tracker: t2, sourceKind: .appIntent)
        let bJ: [CardRank] = [.jack, .jack, .jack, .jack]
        let q1 = remove(bJ, from: q5)
        XCTAssertEqual(q1, [.queen])
        _ = p2.processReport(makeReport(label: "s_bJ", hand: q1, tablePlays: [seatPlay(.selfSeat, bJ, tag: "sbj")], leftCount: 19, rightCount: 17, recognizedAt: t0.addingTimeInterval(4)), tracker: t2, sourceKind: .appIntent)

        // 17:11:41：左角标 nil，桌面空，仅检出孤立「亮绿提示键」（even if upstream passes isSelfTurn=true, isFreeLead=true）
        let outQ = p2.processReport(
            makeReport(
                label: "17:11:41_isolated_green_single_Q",
                hand: q1,
                tablePlays: [],
                leftCount: nil,
                rightCount: 15,
                isSelfTurn: true,
                isFreeLead: true,
                hitFeatures: ["亮绿提示键"],
                recognizedAt: t0.addingTimeInterval(6)
            ),
            tracker: t2,
            sourceKind: .appIntent
        )
        await p2.waitForPendingInferenceForTesting()
        XCTAssertEqual(outQ.diagnostic.isSelfActionTurn, false, "孤立亮绿提示键严禁触发 isSelfActionTurn")
        XCTAssertEqual(outQ.diagnostic.isFreeLeadTurn, false, "孤立亮绿提示键严禁触发 isFreeLeadTurn")
        XCTAssertNil(p2.currentRecommendation, "严禁播报假「必胜·单Q」")

        // 视觉识别器直接验证孤立亮绿提示键同时返回 isSelfActionTurnVisible == false 与 isFreeLeadTurn == false
        let root = projectRootURL()
        let bank = try TemplateBank(
            metaURL: root.appendingPathComponent("ios/DoudizhuCounter/Resources/known_layout_v1_meta.json"),
            binURL: root.appendingPathComponent("ios/DoudizhuCounter/Resources/known_layout_v1.bin")
        )
        let recognizer = KnownLayoutCardRecognizer(templateBank: bank)
        var bytes = [UInt8](repeating: 0, count: 2556 * 1179 * 3)
        for i in 0..<(2556 * 1179) {
            bytes[i * 3] = 52; bytes[i * 3 + 1] = 104; bytes[i * 3 + 2] = 28
        }
        for y in 515..<590 {
            for x in 1210..<1520 {
                let p = (y * 2556 + x) * 3
                bytes[p] = 95; bytes[p + 1] = 155; bytes[p + 2] = 72
            }
        }
        let repGreen = try recognizer.buildReport(from: BGRImageBuffer(width: 2556, height: 1179, bytes: bytes), sourceLabel: "v102_2a_green")
        XCTAssertEqual(repGreen.selfTurnHitFeatures, ["亮绿提示键"])
        XCTAssertFalse(repGreen.isSelfActionTurnVisible, "孤立亮绿提示键不得判定 isSelfActionTurnVisible=true")
        XCTAssertFalse(repGreen.isFreeLeadTurn)
    }

    // T_V102_2B: 局3(09:24:18) 左家刚出 3333 + 炸弹/特效遮挡保护 + 孤立「亮黄橙出牌键」误判自由先手时硬拦截，严禁推 单6
    @MainActor
    func testT_V102_2B_LeftBomb3333WithEffectGuardAndIsolatedYellowButtonForbidsFreeLead() async throws {
        let tracker = GameTrackerState(roundId: "v102-2b-left-bomb-3333")
        let pipeline = AutoFramePipeline(traceLogURL: nil)
        pipeline.setDouZeroEnabled(true)

        let t0 = Date(timeIntervalSince1970: 1_764_811_700)
        let hand17: [CardRank] = [
            .two, .ace, .king, .queen, .jack, .ten, .nine, .eight,
            .seven, .six, .five, .four, .four, .nine, .eight, .seven, .five,
        ]
        _ = pipeline.processReport(makeReport(label: "deal", hand: hand17, leftCount: 17, rightCount: 20, recognizedAt: t0), tracker: tracker, sourceKind: .appIntent)
        _ = pipeline.processReport(makeReport(label: "right_lead_5", hand: hand17, tablePlays: [seatPlay(.right, [.five], tag: "r5")], leftCount: 17, rightCount: 19, recognizedAt: t0.addingTimeInterval(2)), tracker: tracker, sourceKind: .appIntent)

        // 爆炸特效帧：手牌瞬间少 2 张非合法散牌 [6, 9]，左出 3333 + 孤立「亮黄橙出牌键」+ isFreeLead=true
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

        XCTAssertTrue(outBomb.summary.contains("炸弹/特效遮挡保护"))
        XCTAssertEqual(tracker.knownHandTotal, 17)
        XCTAssertEqual(outBomb.diagnostic.isFreeLeadTurn, false)

        let rec = try XCTUnwrap(pipeline.currentRecommendation)
        XCTAssertTrue(rec.recommendedCards.isEmpty)
        XCTAssertEqual(rec.primaryLabel, "要不起·已记炸弹3", "无更大炸弹面对 3333 炸弹应 0ms 短路输出要不起回显")
        XCTAssertTrue(rec.isCannotBeatShortCircuit)
        XCTAssertNotEqual(rec.recommendedCards, [.six])
    }

    // T_V102_2C: 局6(07:23:57) 剩单 5 + 右家刚出 8888 + 孤立「亮绿提示键」严禁 isSelfTurn / isFreeLead / 假「必胜·单5」，仅确认已记右炸弹8且 0 语音
    @MainActor
    func testT_V102_2C_RightBomb8888WithIsolatedGreenButtonForbidsSelfTurnFreeLeadAndFakeWin() async throws {
        let synth = V102MockSpeechSynthesizer()
        let route = V102MockAudioRouteInspector(ports: [.bluetoothA2DP])
        let voice = VoiceAdvisorEngine(routeInspector: route, synthesizer: synth)

        let t0 = Date(timeIntervalSince1970: 1_764_811_800)
        let tracker = GameTrackerState(roundId: "v102-2c-right-8888")
        let pipeline = AutoFramePipeline(traceLogURL: nil, voiceAdvisor: voice)
        pipeline.setDouZeroEnabled(true)
        pipeline.setAdvisorOutputMode(.visualAndEarpiece)

        let clean17: [CardRank] = [
            .nine, .ten, .jack, .queen, .king, .ace,
            .seven, .seven, .seven, .seven, .three, .three,
            .six, .six, .six, .six,
            .five,
        ]
        _ = pipeline.processReport(makeReport(label: "clean_deal", hand: clean17, leftCount: 20, rightCount: 17, recognizedAt: t0), tracker: tracker, sourceKind: .appIntent)
        _ = pipeline.processReport(makeReport(label: "clean_left_2", hand: clean17, tablePlays: [seatPlay(.left, [.two], tag: "cl2")], leftCount: 19, rightCount: 17, recognizedAt: t0.addingTimeInterval(1)), tracker: tracker, sourceKind: .appIntent)
        let run6: [CardRank] = [.nine, .ten, .jack, .queen, .king, .ace]
        let c11 = remove(run6, from: clean17)
        _ = pipeline.processReport(makeReport(label: "self_run6", hand: c11, tablePlays: [seatPlay(.selfSeat, run6, tag: "srun6")], leftCount: 19, rightCount: 17, recognizedAt: t0.addingTimeInterval(2)), tracker: tracker, sourceKind: .appIntent)
        let fourWith2: [CardRank] = [.seven, .seven, .seven, .seven, .three, .three]
        let c5 = remove(fourWith2, from: c11)
        _ = pipeline.processReport(makeReport(label: "self_742s", hand: c5, tablePlays: [seatPlay(.selfSeat, fourWith2, tag: "s742s")], leftCount: 19, rightCount: 17, recognizedAt: t0.addingTimeInterval(3)), tracker: tracker, sourceKind: .appIntent)
        let bomb6: [CardRank] = [.six, .six, .six, .six]
        let c1 = remove(bomb6, from: c5)
        _ = pipeline.processReport(makeReport(label: "self_6666", hand: c1, tablePlays: [seatPlay(.selfSeat, bomb6, tag: "s6666")], leftCount: 19, rightCount: 17, recognizedAt: t0.addingTimeInterval(4)), tracker: tracker, sourceKind: .appIntent)

        synth.stopSpeakingImmediately()
        let spokenCountBefore = synth.spokenTexts.count

        let outBomb8 = pipeline.processReport(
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
            tracker: tracker,
            sourceKind: .appIntent
        )
        await pipeline.waitForPendingInferenceForTesting()

        XCTAssertEqual(outBomb8.diagnostic.isSelfActionTurn, false)
        XCTAssertEqual(outBomb8.diagnostic.isFreeLeadTurn, false)
        XCTAssertNil(pipeline.currentRecommendation, "右家出 8888 + 孤立亮绿键未轮到我方且左未表态，严禁推假必胜·单5")
        XCTAssertEqual(pipeline.pipRightPlayConfirmationText, "已记右炸弹8")
        XCTAssertEqual(synth.spokenTexts.count, spokenCountBefore, "右家出牌未轮到我方不提前播报语音")
    }

    // T_V102_3: 局3/局5/局12 地主握 20 张未首出时，严禁加倍按钮误检推理与翻底牌残影(己:Q)扣牌
    @MainActor
    func testT_V102_3_PeasantLandlord20BlocksDoublingFalseTurnAndKittyGhostSelfPlay() async {
        let hand17: [CardRank] = [
            .smallJoker, .two, .ace, .king, .queen, .jack, .ten, .nine,
            .eight, .seven, .six, .five, .four, .four, .three, .three, .nine,
        ]
        let t0 = Date(timeIntervalSince1970: 1_764_811_600)

        // 1. 局3 09:24:07：右地主 20 张 + 加倍亮黄橙出牌键误检
        let trackerR = GameTrackerState(roundId: "v102-3-right20")
        let pipeR = AutoFramePipeline(traceLogURL: nil)
        pipeR.setDouZeroEnabled(true)
        let outR = pipeR.processReport(
            makeReport(label: "right_20_doubling", hand: hand17, leftCount: 17, rightCount: 20, isSelfTurn: true, isFreeLead: true, hitFeatures: ["亮黄橙出牌键"], recognizedAt: t0),
            tracker: trackerR,
            sourceKind: .appIntent
        )
        await pipeR.waitForPendingInferenceForTesting()
        XCTAssertEqual(outR.diagnostic.isSelfActionTurn, false)
        XCTAssertEqual(outR.diagnostic.isFreeLeadTurn, false)
        XCTAssertNil(pipeR.currentRecommendation)

        // 2. 局5 09:27:18 + 局12 17:12:03：左地主 20 张 + 先叫牌后入加倍 + 桌面出现翻底牌残影 己:Q 与暗橙出牌键
        let trackerL = GameTrackerState(roundId: "v102-3-left20-ghost-q")
        let pipeL = AutoFramePipeline(traceLogURL: nil)
        pipeL.setDouZeroEnabled(true)
        let strong17: [CardRank] = [
            .bigJoker, .smallJoker, .two, .two, .ace, .ace, .king, .queen,
            .jack, .ten, .ten, .ten, .ten, .nine, .eight, .seven, .six,
        ]
        _ = pipeL.processReport(makeReport(label: "bid_17", hand: strong17, leftCount: 17, rightCount: 17, isBidding: true, recognizedAt: t0), tracker: trackerL, sourceKind: .appIntent)
        await pipeL.waitForPendingInferenceForTesting()
        XCTAssertEqual(pipeL.currentRecommendation?.kind, .bidding)

        let outL = pipeL.processReport(
            makeReport(
                label: "17:12:03_left20_ghost_self_Q",
                hand: strong17,
                tablePlays: [seatPlay(.selfSeat, [.queen], tag: "fp-ghost-q")],
                leftCount: 20,
                rightCount: 17,
                isSelfTurn: true,
                isFreeLead: true,
                hitFeatures: ["暗橙出牌键"],
                recognizedAt: t0.addingTimeInterval(3)
            ),
            tracker: trackerL,
            sourceKind: .appIntent
        )
        await pipeL.waitForPendingInferenceForTesting()
        XCTAssertEqual(trackerL.knownHandTotal, 17, "地主20张未首出前严禁误扣己方手牌 Q")
        XCTAssertEqual(trackerL.playedCards[.queen], 0)
        XCTAssertTrue(trackerL.playHistory.isEmpty)
        XCTAssertEqual(outL.diagnostic.isSelfActionTurn, false)
        XCTAssertEqual(outL.diagnostic.isFreeLeadTurn, false)
        XCTAssertNil(pipeL.currentRecommendation)
    }

    // T_V102_4: 0ms 要不起即时短路、按新落牌事务解锁防复读、耳机锁保护与右家新落牌「已记右对K」视觉确认
    @MainActor
    func testT_V102_4_ZeroMsCannotBeatShortCircuitDedupUnlockAndRightPlayConfirm() async throws {
        let route = V102MockAudioRouteInspector(ports: [.builtInSpeaker])
        let synth = V102MockSpeechSynthesizer()
        let voice = VoiceAdvisorEngine(routeInspector: route, synthesizer: synth)

        let tracker = GameTrackerState(roundId: "v102-4-cannotbeat")
        let pipeline = AutoFramePipeline(traceLogURL: nil, voiceAdvisor: voice)
        pipeline.setDouZeroEnabled(true)
        pipeline.setAdvisorOutputMode(.visualAndEarpiece)

        let t0 = Date(timeIntervalSince1970: 1_764_850_000)
        // 无 K / 无 A / 无 2 / 无炸弹 / 无王的弱 17 张（最大单张 Q、最大对子 J，确保管不起 A/AA/2/22）
        let weak17: [CardRank] = [
            .queen, .jack, .jack, .ten, .ten, .nine, .nine, .eight, .eight,
            .seven, .seven, .six, .six, .five, .five, .four, .three,
        ]
        _ = pipeline.processReport(makeReport(label: "deal", hand: weak17, leftCount: 20, rightCount: 17, recognizedAt: t0), tracker: tracker, sourceKind: .appIntent)

        // 场景 0：未连耳机（扬声器）下左家出单 A（我方最大 Q 管不起）-> 0ms 要不起但耳机硬锁严禁发声
        let outSpk = pipeline.processReport(
            makeReport(label: "left_A_speaker", hand: weak17, tablePlays: [seatPlay(.left, [.ace], tag: "fp-la")], leftCount: 19, rightCount: 17, recognizedAt: t0.addingTimeInterval(2)),
            tracker: tracker,
            sourceKind: .appIntent
        )
        XCTAssertEqual(pipeline.currentRecommendation?.primaryLabel, "要不起·已记单A")
        XCTAssertEqual(outSpk.diagnostic.douZeroAudit?.modeLabel, "0ms要不起短路")
        XCTAssertEqual(synth.spokenTexts, [], "未连耳机严禁外放播报要不起")

        // 场景 1：蓝牙耳机已连接，左家再出 对A（isSelfTurn=false）-> 0ms 触发 要不起·已记对A 并播报 "要不起"
        route.simulateRouteChange(to: [.bluetoothA2DP])
        let outPairA = pipeline.processReport(
            makeReport(label: "11:26:13_left_AA", hand: weak17, tablePlays: [seatPlay(.left, [.ace, .ace], tag: "fp-lAA")], leftCount: 17, rightCount: 17, isSelfTurn: false, recognizedAt: t0.addingTimeInterval(5)),
            tracker: tracker,
            sourceKind: .appIntent
        )
        XCTAssertEqual(pipeline.currentRecommendation?.primaryLabel, "要不起·已记对A")
        XCTAssertEqual(pipeline.currentRecommendation?.pipCompactText, "要不起·已记对A")
        XCTAssertTrue(pipeline.currentRecommendation?.isCannotBeatShortCircuit == true)
        XCTAssertEqual(outPairA.diagnostic.douZeroAudit?.elapsedMs, 0.0)
        XCTAssertEqual(synth.spokenTexts, ["要不起"])

        // 场景 2：紧接着左家再出 单2（isSelfTurn=false）-> 按新落牌事务 seq 解锁，立即刷新 要不起·已记单2 并再次播报 "要不起"
        _ = pipeline.processReport(
            makeReport(label: "17:13:17_left_2", hand: weak17, tablePlays: [seatPlay(.left, [.two], tag: "fp-l2")], leftCount: 16, rightCount: 17, isSelfTurn: false, recognizedAt: t0.addingTimeInterval(8)),
            tracker: tracker,
            sourceKind: .appIntent
        )
        XCTAssertEqual(pipeline.currentRecommendation?.primaryLabel, "要不起·已记单2")
        XCTAssertEqual(synth.spokenTexts, ["要不起", "要不起"], "对手连续拍出多手管不起的新牌时必须逐手解锁播报")

        // 场景 3：同一手 单2 滞留下一帧（即便出现灰色出牌键或亮要不起）-> 防复读不重复播报
        _ = pipeline.processReport(
            makeReport(label: "17:13:20_left_2_hold", hand: weak17, tablePlays: [seatPlay(.left, [.two], tag: "fp-l2")], leftCount: 16, rightCount: 17, isSelfTurn: true, isCannotBeat: true, hitFeatures: ["灰色出牌键"], recognizedAt: t0.addingTimeInterval(11)),
            tracker: tracker,
            sourceKind: .appIntent
        )
        XCTAssertEqual(pipeline.currentRecommendation?.primaryLabel, "要不起·已记单2")
        XCTAssertEqual(synth.spokenTexts, ["要不起", "要不起"], "同一手滞留牌必须继续防复读")

        // 场景 4：右家新扣 对K（尚未轮到我方）-> 画中画状态位刷新「已记右对K」，不触发语音
        let outRightKK = pipeline.processReport(
            makeReport(label: "right_KK", hand: weak17, tablePlays: [seatPlay(.right, [.king, .king], tag: "fp-rKK")], leftCount: 16, rightCount: 15, isSelfTurn: false, recognizedAt: t0.addingTimeInterval(14)),
            tracker: tracker,
            sourceKind: .appIntent
        )
        XCTAssertNil(pipeline.currentRecommendation)
        XCTAssertEqual(pipeline.pipRightPlayConfirmationText, "已记右对K")
        XCTAssertTrue(outRightKK.shouldRefreshPiP)
        XCTAssertEqual(synth.spokenTexts, ["要不起", "要不起"], "右家落牌尚未轮到我方时不播报语音")

        let rightConfirmPanel = DouZeroRightPanelFormatter.format(
            recommendation: pipeline.currentRecommendation,
            style: .balanced,
            alertBanner: nil,
            isHardFuse: false,
            rightPlayConfirmationText: pipeline.pipRightPlayConfirmationText
        )
        XCTAssertEqual(rightConfirmPanel.line1, "已记右对K")
        XCTAssertFalse(rightConfirmPanel.isStandby)

        // 场景 5（时机 B）：右家出 对2 (15 -> 13)，随后左家过（左空）且我方出现倒计时闹钟/要不起 -> 0ms 要不起·已记对2 并播报 "要不起"
        _ = pipeline.processReport(
            makeReport(label: "right_22", hand: weak17, tablePlays: [seatPlay(.right, [.two, .two], tag: "fp-r22")], leftCount: 16, rightCount: 13, isSelfTurn: false, recognizedAt: t0.addingTimeInterval(17)),
            tracker: tracker,
            sourceKind: .appIntent
        )
        XCTAssertEqual(pipeline.pipRightPlayConfirmationText, "已记右对2")

        _ = pipeline.processReport(
            makeReport(label: "right_22_self_cannot_beat", hand: weak17, tablePlays: [seatPlay(.right, [.two, .two], tag: "fp-r22")], leftCount: 16, rightCount: 13, isSelfTurn: false, isCannotBeat: true, recognizedAt: t0.addingTimeInterval(19)),
            tracker: tracker,
            sourceKind: .appIntent
        )
        XCTAssertEqual(pipeline.currentRecommendation?.primaryLabel, "要不起·已记对2")
        XCTAssertNil(pipeline.pipRightPlayConfirmationText)
        XCTAssertEqual(synth.spokenTexts, ["要不起", "要不起", "要不起"])

        let panelSpec = DouZeroRightPanelFormatter.format(
            recommendation: pipeline.currentRecommendation,
            style: .balanced,
            alertBanner: nil,
            isHardFuse: false,
            rightPlayConfirmationText: nil
        )
        XCTAssertEqual(panelSpec.microTag, "要不起·0ms")
        XCTAssertEqual(panelSpec.line1, "要不起")
        XCTAssertEqual(panelSpec.line2, "已记对2")

        _ = outPairA
    }
}
