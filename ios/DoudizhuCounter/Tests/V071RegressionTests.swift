//
// V071RegressionTests.swift
// DoudizhuCounterCoreTests (Alpha v0.7.1 - P0 defect R1-R4 regressions + 5 real device screenshots)
//
import Foundation
import XCTest
@testable import DoudizhuCounterCore

final class V071RegressionTests: XCTestCase {
    private func projectRootURL() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // DoudizhuCounter
            .deletingLastPathComponent() // ios
            .deletingLastPathComponent() // project
    }

    private func makeReading(
        rank: CardRank?,
        box: IntRect,
        region: GameVisualRegion,
        label: String,
        conf: Double = 0.92,
        margin: Double = 0.25,
        status: RecognitionOutcomeStatus = .confirmed
    ) -> RecognizedCardReading {
        RecognizedCardReading(
            id: UUID(),
            rank: rank,
            count: 1,
            box: box,
            confidence: conf,
            margin: margin,
            gameRegion: region,
            sourceLabel: label,
            recognizedAt: Date(),
            status: status,
            anomalyNote: nil
        )
    }

    private func seatPlay(_ seat: PlayerSeat, _ cards: [CardRank], tag: String, minMargin: Double = 0.25) -> TableSeatPlay {
        let midX: Int
        switch seat {
        case .left: midX = 520
        case .right: midX = 1980
        case .selfSeat, .top: midX = 1280
        }
        return TableSeatPlay(
            seat: seat,
            status: "visible",
            cards: cards,
            box: IntRect(x: midX - 60, y: 260, width: 120, height: 120),
            fingerprint: "v071-\(seat.rawValue)-\(tag)-\(cards.map(\.rawValue).joined(separator: "-"))",
            minConfidence: 0.92,
            minMargin: minMargin
        )
    }

    private func makeFrameReport(
        label: String,
        hand: [CardRank?],
        tablePlays: [TableSeatPlay] = [],
        tableStatusOverride: String? = nil,
        leftCount: Int?,
        rightCount: Int?,
        publicKitty: [CardRank] = []
    ) -> ScreenshotRecognitionReport {
        var readings: [RecognizedCardReading] = []
        for (i, r) in hand.enumerated() {
            readings.append(makeReading(
                rank: r,
                box: IntRect(x: 120 + i * 75, y: 740, width: 65, height: 110),
                region: .hand,
                label: label,
                status: r == nil ? .reviewRequired : .confirmed
            ))
        }
        let visiblePlays = tablePlays.filter { $0.status == "visible" && !$0.cards.isEmpty }
        let tableStatus = tableStatusOverride ?? (tablePlays.isEmpty ? "empty" : (visiblePlays.isEmpty ? "obscured" : "visible"))
        let flatTable = visiblePlays.flatMap(\.cards)
        let fpSeed = visiblePlays.map { "\($0.seat.rawValue):\($0.fingerprint ?? "")" }.joined(separator: "|")

        return ScreenshotRecognitionReport(
            engineVersion: "known-layout-v1-swift",
            readings: readings,
            handRanks: hand,
            tableStatus: tableStatus,
            tableCards: flatTable,
            tableBox: visiblePlays.first?.box,
            tableGuide: nil,
            tableFingerprint: fpSeed.isEmpty ? nil : fpSeed,
            tablePlays: tablePlays,
            leftRemainingCount: leftCount,
            rightRemainingCount: rightCount,
            leftCountConfidence: leftCount == nil ? 0 : 0.98,
            rightCountConfidence: rightCount == nil ? 0 : 0.98,
            leftCountRejectionReason: leftCount == nil ? "角标缺失" : nil,
            rightCountRejectionReason: rightCount == nil ? "角标缺失" : nil,
            publicKittyDetected: publicKitty,
            normalized: false,
            imageWidth: 2556,
            imageHeight: 1179,
            sourceLabel: label,
            recognizedAt: Date(),
            processingTimeMs: 25.0,
            anomalyState: nil
        )
    }

    // R1: 己方手牌减少时原子转入 played_cards，未知牌严格守恒绝不上涨（复现图1场景）
    @MainActor
    func testR1_SelfHandReductionTransfersToPlayedAndKeepsUnknownConstant() {
        let tracker = GameTrackerState(roundId: "r1-fig1")
        let pipeline = AutoFramePipeline(traceLogURL: nil)

        let self20: [CardRank] = [
            .bigJoker, .smallJoker,
            .ace, .ace, .ace, .ace,
            .king, .king, .king,
            .nine, .nine, .nine, .nine,
            .eight, .eight, .eight, .eight,
            .five, .three, .three,
        ]
        let f1 = pipeline.processReport(
            makeFrameReport(label: "fig1_open20", hand: self20.map { Optional($0) }, leftCount: 17, rightCount: 17),
            tracker: tracker,
            sourceKind: .appIntent
        )
        XCTAssertEqual(f1.decision, .acceptedAutoRegistered)
        XCTAssertEqual(tracker.knownHandTotal, 20)
        XCTAssertEqual(tracker.unknownOutsideHandTotal, 34)
        XCTAssertEqual(tracker.unknownOutsideHandCeiling, 34)

        // 地主打出 KKK + 33 未截图，下一帧手牌缩减至图1所示 15 张
        let self15: [CardRank] = [
            .bigJoker, .smallJoker,
            .ace, .ace, .ace, .ace,
            .nine, .nine, .nine, .nine,
            .eight, .eight, .eight, .eight,
            .five,
        ]
        let f2 = pipeline.processReport(
            makeFrameReport(label: "fig1_drop15", hand: self15.map { Optional($0) }, leftCount: 17, rightCount: 17),
            tracker: tracker,
            sourceKind: .appIntent
        )
        XCTAssertEqual(f2.decision, .acceptedAutoRegistered)
        XCTAssertEqual(tracker.roundSequence, 1)
        XCTAssertEqual(tracker.knownHandTotal, 15)
        XCTAssertEqual(tracker.playedCardsTotal, 5)
        XCTAssertEqual(tracker.playedCards[.king], 3)
        XCTAssertEqual(tracker.playedCards[.three], 2)
        XCTAssertEqual(tracker.unknownOutsideHandTotal, 34)
        XCTAssertEqual(pipeline.reconciliationSummary.delta, 0)
        XCTAssertEqual(pipeline.reconciliationSummary.alertLevel, .normal)
        XCTAssertNil(pipeline.reconciliationSummary.pipAlertText)
        XCTAssertTrue(tracker.verifyFiveViewConservation())

        // 直接测试 GameTrackerState.setSelfHand 同局子集缩减与未知牌单调不增护栏
        let directTracker = GameTrackerState(roundId: "direct-r1")
        XCTAssertTrue(directTracker.setSelfHand(self20))
        XCTAssertEqual(directTracker.unknownOutsideHandTotal, 34)
        XCTAssertTrue(directTracker.setSelfHand(self15))
        XCTAssertEqual(directTracker.knownHandTotal, 15)
        XCTAssertEqual(directTracker.playedCardsTotal, 5)
        XCTAssertEqual(directTracker.unknownOutsideHandTotal, 34)
        XCTAssertFalse(directTracker.setSelfHand(self15 + [.queen]))
        XCTAssertEqual(directTracker.unknownOutsideHandTotal, 34)
    }

    // R2: 局中严禁误触发 NewRoundDetector 自动重置（复现图3→图5第11局场景）
    @MainActor
    func testR2_MidGameConflictHardLockForbidsFalseAutoReset() {
        let tracker = GameTrackerState(roundId: "r2-fig3-fig5")
        let pipeline = AutoFramePipeline(traceLogURL: nil)

        // 先构造第11局中残局状态：己方最终剩 4444 3333（8张），已出 18 张（含 4 张 K、4 张 2、3 张 J、4 张 10、1 大王、2 个 Q），未知 28 张 = 左15 + 右13
        let init17: [CardRank] = [
            .four, .four, .four, .four,
            .three, .three, .three, .three,
            .seven, .seven, .six, .six, .five, .five, .nine, .nine, .eight,
        ]
        _ = pipeline.processReport(
            makeFrameReport(label: "r2_open", hand: init17.map { Optional($0) }, leftCount: 17, rightCount: 20),
            tracker: tracker,
            sourceKind: .appIntent
        )
        let mid8: [CardRank] = [.four, .four, .four, .four, .three, .three, .three, .three]
        // 先经连续 2 帧干净帧将己方多手跳过手牌稳定同步至 8 张，再验证右家炸弹 KKKK / BJ / 左家 2222 与防误重置硬锁
        _ = pipeline.processReport(
            makeFrameReport(label: "r2_self_drop_confirm_1", hand: mid8.map { Optional($0) }, leftCount: 17, rightCount: 20),
            tracker: tracker,
            sourceKind: .appIntent
        )
        _ = pipeline.processReport(
            makeFrameReport(label: "r2_self_drop_confirm_2", hand: mid8.map { Optional($0) }, leftCount: 17, rightCount: 20),
            tracker: tracker,
            sourceKind: .appIntent
        )
        // 右家出 KKKK (20->16) + 右家出 BJ (16->15) + 左家出 2222 (17->13) -> 物理严格守恒 13+15=28
        _ = pipeline.processReport(
            makeFrameReport(
                label: "r2_opps_a",
                hand: mid8.map { Optional($0) },
                tablePlays: [seatPlay(.right, [.king, .king, .king, .king], tag: "k4")],
                leftCount: 17,
                rightCount: 16
            ),
            tracker: tracker,
            sourceKind: .appIntent
        )
        _ = pipeline.processReport(
            makeFrameReport(
                label: "r2_opps_b",
                hand: mid8.map { Optional($0) },
                tablePlays: [seatPlay(.right, [.bigJoker], tag: "bj"), seatPlay(.left, [.two, .two, .two, .two], tag: "2222")],
                leftCount: 13,
                rightCount: 15
            ),
            tracker: tracker,
            sourceKind: .appIntent
        )

        let savedSeq = tracker.roundSequence
        let savedPlayedTotal = tracker.playedCardsTotal
        let savedUnknownTotal = tracker.unknownOutsideHandTotal
        XCTAssertEqual(tracker.playedCards[.king], 4)
        XCTAssertEqual(tracker.playedCards[.two], 4)
        XCTAssertEqual(tracker.playedCards[.bigJoker], 1)

        // 注入含物理牌库冲突的局部误读帧（己方手牌仍 8 张，左 14、右 7，绝不可能是新局！）
        let corruptedMid8: [CardRank] = [.four, .four, .four, .three, .three, .three, .three, .king]
        let conflictOut = pipeline.processReport(
            makeFrameReport(label: "r2_corrupted_conflict", hand: corruptedMid8.map { Optional($0) }, leftCount: 14, rightCount: 7),
            tracker: tracker,
            sourceKind: .appIntent
        )
        XCTAssertEqual(conflictOut.decision, .anomalyRejected)
        XCTAssertFalse(conflictOut.diagnostic.autoResetTriggered)
        XCTAssertEqual(tracker.roundSequence, savedSeq)
        XCTAssertEqual(tracker.playedCardsTotal, savedPlayedTotal)
        XCTAssertEqual(tracker.unknownOutsideHandTotal, savedUnknownTotal)
        XCTAssertEqual(tracker.playedCards[.king], 4)
        XCTAssertEqual(tracker.knownHandTotal, 8)
        XCTAssertTrue(tracker.verifyFiveViewConservation())
    }

    // R3: 己方手牌减少构成合法牌型（未截图）作为下界，触发唯一解自动补扣并消警
    @MainActor
    func testR3_UnscreenshottedSelfPlayActsAsLowerBoundToAutoDeduceUniqueMissingPlay() {
        let tracker = GameTrackerState(roundId: "r3-self-lb")
        let pipeline = AutoFramePipeline(traceLogURL: nil)

        // 己方持有 4张2、4张A、2张Q、一对10（余量中 >=10 且 <K 的对子只有 J 对与 Q 对，共 2 个候选）
        let self17: [CardRank] = [
            .two, .two, .two, .two,
            .ace, .ace, .ace, .ace,
            .queen, .queen,
            .ten, .ten,
            .nine, .eight, .seven, .six, .five,
        ]
        _ = pipeline.processReport(
            makeFrameReport(label: "r3_open", hand: self17.map { Optional($0) }, leftCount: 17, rightCount: 20),
            tracker: tracker,
            sourceKind: .appIntent
        )
        // 右家(下家)用 4 个 3 炸掉开局 -> L:17, R:16
        _ = pipeline.processReport(
            makeFrameReport(
                label: "r3_r_3333",
                hand: self17.map { Optional($0) },
                tablePlays: [seatPlay(.right, [.three, .three, .three, .three], tag: "3333")],
                leftCount: 17,
                rightCount: 16
            ),
            tracker: tracker,
            sourceKind: .appIntent
        )

        // 己方未截图打出 对10（手牌减至15），同时下家漏截 2 张（16->14），上家压 对K（17->15）截图
        let self15 = self17.filter { $0 != .ten }
        let midFrame = pipeline.processReport(
            makeFrameReport(
                label: "r3_self1010_r_miss2_l_kk",
                hand: self15.map { Optional($0) },
                tablePlays: [seatPlay(.left, [.king, .king], tag: "kk")],
                leftCount: 15,
                rightCount: 14
            ),
            tracker: tracker,
            sourceKind: .appIntent
        )
        XCTAssertEqual(midFrame.decision, .acceptedAutoRegistered)
        XCTAssertEqual(tracker.playedCards[.ten], 2)
        // 尚存在 [J,J] 与 [Q,Q] 两个候选：严禁瞎猜，维持黄灯预警
        XCTAssertEqual(pipeline.reconciliationSummary.alertLevel, .missingWarning)
        XCTAssertEqual(tracker.playedCards[.jack], 0)

        // 后续帧右家自己打出最后剩下的 1 对 Q 炸走/出牌（耗尽 Q 对余量 -> 对10..对K 夹逼区间仅剩唯一解 [J, J]）
        let solveFrame = pipeline.processReport(
            makeFrameReport(
                label: "r3_exhaust_q",
                hand: self15.map { Optional($0) },
                tablePlays: [seatPlay(.right, [.queen, .queen], tag: "qq")],
                leftCount: 15,
                rightCount: 12
            ),
            tracker: tracker,
            sourceKind: .appIntent
        )
        XCTAssertEqual(solveFrame.decision, .autoDeductionApplied)
        XCTAssertEqual(tracker.playedCards[.jack], 2)
        XCTAssertEqual(pipeline.reconciliationSummary.delta, 0)
        XCTAssertEqual(pipeline.reconciliationSummary.alertLevel, .normal)
        XCTAssertNil(pipeline.reconciliationSummary.pipAlertText)
        XCTAssertTrue(tracker.verifyFiveViewConservation())
    }

    // R4: 残局 8 张后真正重开新局（17/20 张 + 对手回满），仍正常触发自动重置并递增局号
    @MainActor
    func testR4_LegitimateNewRoundStillAutoResetsNormally() {
        let tracker = GameTrackerState(roundId: "r4-normal-reset")
        let pipeline = AutoFramePipeline(traceLogURL: nil)

        let init17: [CardRank] = [
            .four, .four, .four, .four,
            .three, .three, .three, .three,
            .seven, .six, .five, .nine, .eight, .ten, .jack, .queen, .king,
        ]
        _ = pipeline.processReport(
            makeFrameReport(label: "r4_r1_open", hand: init17.map { Optional($0) }, leftCount: 17, rightCount: 17),
            tracker: tracker,
            sourceKind: .appIntent
        )
        let mid8: [CardRank] = [.four, .four, .four, .four, .three, .three, .three, .three]
        _ = pipeline.processReport(
            makeFrameReport(
                label: "r4_r1_endgame",
                hand: mid8.map { Optional($0) },
                tablePlays: [seatPlay(.left, [.two, .two], tag: "22")],
                leftCount: 10,
                rightCount: 6
            ),
            tracker: tracker,
            sourceKind: .appIntent
        )
        XCTAssertEqual(tracker.roundSequence, 1)

        // 下一帧真正开第2局（17张手牌 + 对手17/20张）
        let round2Open17: [CardRank] = [
            .bigJoker, .smallJoker, .two, .ace, .king, .queen, .jack, .ten,
            .nine, .eight, .seven, .six, .five, .four, .three, .three, .three,
        ]
        let resetOut = pipeline.processReport(
            makeFrameReport(label: "r4_r2_open", hand: round2Open17.map { Optional($0) }, leftCount: 20, rightCount: 17),
            tracker: tracker,
            sourceKind: .appIntent
        )
        XCTAssertEqual(resetOut.decision, .acceptedAutoRegistered)
        XCTAssertTrue(resetOut.diagnostic.autoResetTriggered)
        XCTAssertEqual(tracker.roundSequence, 2)
        XCTAssertEqual(tracker.roundHistory.count, 1)
        XCTAssertEqual(tracker.playedCardsTotal, 0)
        XCTAssertEqual(tracker.knownHandTotal, 17)
        XCTAssertEqual(tracker.unknownOutsideHandTotal, 37)
        XCTAssertTrue(tracker.verifyFiveViewConservation())
    }

    // 5 张真机归档截图离线回归测试（含图2蓝底1张确认、图5右家红包遮挡识别、图3->图5零误重置）
    @MainActor
    func testArchived5RealV070RegressionScreenshots() throws {
        #if canImport(ImageIO) && canImport(CoreGraphics)
        let root = projectRootURL()
        let dir = root.appendingPathComponent("dataset/real_regression_v070_20261130")
        let metaURL = root.appendingPathComponent("ios/DoudizhuCounter/Resources/known_layout_v1_meta.json")
        let binURL = root.appendingPathComponent("ios/DoudizhuCounter/Resources/known_layout_v1.bin")
        let bank = try TemplateBank(metaURL: metaURL, binURL: binURL)
        let recognizer = KnownLayoutCardRecognizer(templateBank: bank, coreMLEngine: nil)

        let expected: [(file: String, handCount: Int, leftCount: Int?, rightCount: Int?, tableStatus: String)] = [
            ("fig1_0831_self_drop_15_30bcda66.jpg", 15, 13, 12, "visible"),
            ("fig2_0835_right_1_blue_88887777_2c55a9be.jpg", 17, 4, 1, "visible"),
            ("fig3_0843_r11_midgame_44443333_d4239e60.jpg", 8, 15, 13, "visible"),
            ("fig4_0847_r13_open_19_self7_d3a2e0d9.jpg", 19, 17, 17, "visible"),
            ("fig5_0844_r11_midgame_aa_redenv_6b222a7f.jpg", 8, 14, 7, "obscured"),
        ]

        for item in expected {
            let buf = try XCTUnwrap(BGRImageBuffer.load(fileURL: dir.appendingPathComponent(item.file)), item.file)
            let rep = try recognizer.buildReport(from: buf, sourceLabel: item.file)
            XCTAssertEqual(rep.confirmedHandCards.count, item.handCount, item.file)
            XCTAssertEqual(rep.leftRemainingCount, item.leftCount, item.file)
            XCTAssertEqual(rep.rightRemainingCount, item.rightCount, item.file)
            XCTAssertEqual(rep.tableStatus, item.tableStatus, item.file)
            XCTAssertLessThan(rep.processingTimeMs, 1200.0, item.file)
            print("[V071Real5] \(item.file) -> hand=\(rep.confirmedHandCards.count) table=\(rep.tableStatus)(\(rep.tableCards.map(\.displayTitle).joined(separator: " "))) L=\(rep.leftRemainingCount.map(String.init) ?? "nil") R=\(rep.rightRemainingCount.map(String.init) ?? "nil") \(String(format: "%.1f", rep.processingTimeMs))ms")
        }

        // 连续验证图3(08:43) -> 图5(08:44)：绝不允许误触发新局重置
        let tracker = GameTrackerState(roundId: "real-fig3-fig5")
        let pipeline = AutoFramePipeline(traceLogURL: nil)
        let buf3 = try XCTUnwrap(BGRImageBuffer.load(fileURL: dir.appendingPathComponent("fig3_0843_r11_midgame_44443333_d4239e60.jpg")))
        let out3 = try pipeline.processRawBuffer(buf3, sourceLabel: "fig3", recognizer: recognizer, tracker: tracker, sourceKind: .appIntent)
        XCTAssertEqual(out3.decision, .acceptedAutoRegistered)
        XCTAssertEqual(tracker.roundSequence, 1)
        let twosAfterFig3 = tracker.playedCards[.two] ?? 0
        XCTAssertGreaterThanOrEqual(twosAfterFig3, 3)

        let buf5 = try XCTUnwrap(BGRImageBuffer.load(fileURL: dir.appendingPathComponent("fig5_0844_r11_midgame_aa_redenv_6b222a7f.jpg")))
        let out5 = try pipeline.processRawBuffer(buf5, sourceLabel: "fig5", recognizer: recognizer, tracker: tracker, sourceKind: .appIntent)
        XCTAssertEqual(out5.decision, .anomalyRejected)
        XCTAssertFalse(out5.diagnostic.autoResetTriggered)
        XCTAssertEqual(tracker.roundSequence, 1)
        XCTAssertEqual(tracker.playedCards[.two], twosAfterFig3)
        XCTAssertTrue(out5.diagnostic.failureOrRejectionReason?.contains("右侧") ?? false)
        XCTAssertTrue(tracker.verifyFiveViewConservation())

        // v1.1.0 真机红包遮挡救场固化验证：同一张 fig5 红包图在双引擎模式下应精确救回右家 对A
        let dualRecognizer = KnownLayoutCardRecognizer(templateBank: bank, coreMLEngine: .shared)
        let dualRep5 = try dualRecognizer.buildReport(from: buf5, sourceLabel: "fig5_dual_rescue")
        XCTAssertEqual(dualRep5.tableStatus, "visible")
        XCTAssertEqual(dualRep5.rightPlayed, [.ace, .ace])
        XCTAssertTrue(dualRep5.visionSourceTag.contains("[Vision:CoreML-Rescue,"))
        #else
        throw XCTSkip("ImageIO/CoreGraphics required")
        #endif
    }
}
