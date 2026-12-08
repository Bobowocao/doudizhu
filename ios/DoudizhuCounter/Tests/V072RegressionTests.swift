//
// V072RegressionTests.swift
// DoudizhuCounterCoreTests (Alpha v0.7.2 - Round-switch deadlock, doubling kitty isolation, 34/37 lock, opening zero-blame)
//
import Foundation
import XCTest
@testable import DoudizhuCounterCore

final class V072RegressionTests: XCTestCase {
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

    private func seatPlay(_ seat: PlayerSeat, _ cards: [CardRank], tag: String) -> TableSeatPlay {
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
            fingerprint: "v072-\(seat.rawValue)-\(tag)-\(cards.map(\.rawValue).joined(separator: "-"))",
            minConfidence: 0.92,
            minMargin: 0.25
        )
    }

    private func makeFrameReport(
        label: String,
        hand: [CardRank?],
        tablePlays: [TableSeatPlay] = [],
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
        let tableStatus = tablePlays.isEmpty ? "empty" : (visiblePlays.isEmpty ? "obscured" : "visible")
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

    // R5: 终结第7局(余27张+排除矛盾)卡死不重置：直接喂入 10:00 真实加倍截图，必须立刻切入新局且不把中间3张底牌误判为出牌
    @MainActor
    func testR5_Real1000DoublingScreenshotBreaksRound7ConflictDeadlock() throws {
        #if canImport(ImageIO) && canImport(CoreGraphics)
        let root = projectRootURL()
        let dir = root.appendingPathComponent("dataset/real_regression_v071_20261130")
        let metaURL = root.appendingPathComponent("ios/DoudizhuCounter/Resources/known_layout_v1_meta.json")
        let binURL = root.appendingPathComponent("ios/DoudizhuCounter/Resources/known_layout_v1.bin")
        let bank = try TemplateBank(metaURL: metaURL, binURL: binURL)
        let recognizer = KnownLayoutCardRecognizer(templateBank: bank)

        let tracker = GameTrackerState(roundId: "r5-stuck-round")
        let pipeline = AutoFramePipeline(traceLogURL: nil)

        // 先构造与用户现场一致的卡死残局：己方剩 15 张、外边余 27 张、且挂着 .conflictAlert
        let prev17: [CardRank] = [
            .queen, .queen, .ten, .ten, .five, .five, .four, .four,
            .four, .four, .three, .three, .three, .two, .two, .ace, .king,
        ]
        _ = pipeline.processReport(
            makeFrameReport(label: "r5_open", hand: prev17.map { Optional($0) }, leftCount: 17, rightCount: 20),
            tracker: tracker,
            sourceKind: .appIntent
        )
        _ = pipeline.processReport(
            makeFrameReport(
                label: "r5_bombs",
                hand: prev17.map { Optional($0) },
                tablePlays: [
                    seatPlay(.left, [.eight, .eight, .eight, .eight], tag: "8888"),
                    seatPlay(.right, [.nine, .nine, .nine, .nine], tag: "9999"),
                ],
                leftCount: 13,
                rightCount: 16
            ),
            tracker: tracker,
            sourceKind: .appIntent
        )
        let afterQQ = Array(prev17.dropFirst(2)) // 15 cards left
        _ = pipeline.processReport(
            makeFrameReport(
                label: "r5_self_qq",
                hand: afterQQ.map { Optional($0) },
                tablePlays: [seatPlay(.selfSeat, [.queen, .queen], tag: "qq")],
                leftCount: 13,
                rightCount: 16
            ),
            tracker: tracker,
            sourceKind: .appIntent
        )
        _ = pipeline.processReport(
            makeFrameReport(
                label: "r5_trigger_conflict",
                hand: afterQQ.map { Optional($0) },
                tablePlays: [seatPlay(.left, [.jack, .jack], tag: "jj")],
                leftCount: 11,
                rightCount: 14
            ),
            tracker: tracker,
            sourceKind: .appIntent
        )
        XCTAssertEqual(tracker.roundSequence, 1)
        XCTAssertEqual(tracker.knownHandTotal, 15)
        XCTAssertEqual(tracker.unknownOutsideHandTotal, 27)
        XCTAssertEqual(pipeline.reconciliationSummary.alertLevel, .missingWarning)
        XCTAssertEqual(pipeline.reconciliationSummary.pipAlertText, "漏2张")

        // 直接喂入 10:00 真实加倍截图（底部17张新牌 + 桌正中放大 K/Q/10 底牌 + 左右17/17）
        let buf1000 = try XCTUnwrap(BGRImageBuffer.load(fileURL: dir.appendingPathComponent("fig_1000_double_kitty_05165448.jpg")))
        let out = try pipeline.processRawBuffer(buf1000, sourceLabel: "fig_1000_double_kitty", recognizer: recognizer, tracker: tracker, sourceKind: .appIntent)

        XCTAssertEqual(out.decision, .acceptedAutoRegistered)
        XCTAssertTrue(out.diagnostic.autoResetTriggered)
        XCTAssertEqual(tracker.roundSequence, 2)
        XCTAssertEqual(tracker.roundHistory.count, 1)
        XCTAssertEqual(tracker.knownHandTotal, 17)
        XCTAssertEqual(tracker.playedCardsTotal, 0)
        XCTAssertEqual(tracker.unknownOutsideHandTotal, 37)
        XCTAssertEqual(out.report.publicKittyDetected, [.king, .queen, .ten])
        XCTAssertTrue(out.report.tablePlays.isEmpty)
        XCTAssertEqual(pipeline.reconciliationSummary.alertLevel, .normal)
        XCTAssertNil(pipeline.reconciliationSummary.pipAlertText)
        XCTAssertNil(pipeline.reconciliationSummary.conflictReason)
        XCTAssertLessThan(out.diagnostic.recognizeMs, 500.0)
        XCTAssertTrue(tracker.verifyFiveViewConservation())
        #else
        throw XCTSkip("ImageIO/CoreGraphics required")
        #endif
    }

    // R6: 加倍阶段17张(外边37) -> 底牌落入手牌变为20张(外边34)平滑过渡，绝不二次重置、绝不拒收、零报警
    @MainActor
    func testR6_DoublingStage17To20LandlordKittySmoothTransition() throws {
        #if canImport(ImageIO) && canImport(CoreGraphics)
        let root = projectRootURL()
        let dir = root.appendingPathComponent("dataset/real_regression_v071_20261130")
        let metaURL = root.appendingPathComponent("ios/DoudizhuCounter/Resources/known_layout_v1_meta.json")
        let binURL = root.appendingPathComponent("ios/DoudizhuCounter/Resources/known_layout_v1.bin")
        let bank = try TemplateBank(metaURL: metaURL, binURL: binURL)
        let recognizer = KnownLayoutCardRecognizer(templateBank: bank)

        let tracker = GameTrackerState(roundId: "r6-kitty-smooth")
        let pipeline = AutoFramePipeline(traceLogURL: nil)

        let buf1000 = try XCTUnwrap(BGRImageBuffer.load(fileURL: dir.appendingPathComponent("fig_1000_double_kitty_05165448.jpg")))
        let f1 = try pipeline.processRawBuffer(buf1000, sourceLabel: "r6_double_17", recognizer: recognizer, tracker: tracker, sourceKind: .appIntent)
        XCTAssertEqual(f1.decision, .acceptedAutoRegistered)
        XCTAssertEqual(tracker.knownHandTotal, 17)
        XCTAssertEqual(tracker.unknownOutsideHandTotal, 37)
        XCTAssertEqual(pipeline.reconciliationSummary.alertLevel, .normal)
        XCTAssertNil(pipeline.reconciliationSummary.pipAlertText)

        // 底牌 [K, Q, 10] 并入底部手牌，共 20 张
        let merged20 = f1.report.confirmedHandCards + [.king, .queen, .ten]
        let f2 = pipeline.processReport(
            makeFrameReport(label: "r6_merged_20", hand: merged20.map { Optional($0) }, leftCount: 17, rightCount: 17),
            tracker: tracker,
            sourceKind: .appIntent
        )
        XCTAssertEqual(f2.decision, .acceptedAutoRegistered)
        XCTAssertFalse(f2.diagnostic.autoResetTriggered)
        XCTAssertEqual(tracker.roundSequence, 1)
        XCTAssertEqual(tracker.knownHandTotal, 20)
        XCTAssertEqual(tracker.playedCardsTotal, 0)
        XCTAssertEqual(tracker.unknownOutsideHandTotal, 34)
        XCTAssertEqual(tracker.landlord, .selfSeat)
        XCTAssertEqual(pipeline.reconciliationSummary.alertLevel, .normal)
        XCTAssertNil(pipeline.reconciliationSummary.pipAlertText)
        XCTAssertTrue(tracker.verifyFiveViewConservation())
        #else
        throw XCTSkip("ImageIO/CoreGraphics required")
        #endif
    }

    // R7: 34/37 极简口径守恒 + 己方连打3手未截图绝不动外边库 + 农民17张开局绝不扣重成20张
    @MainActor
    func testR7_Clean34And37ModelSelfPlayNeverTouchesOutsidePoolAndNoDoubleDeduct() {
        // 1) 地主20张开局 -> 连续打3手共9张未截图，外边未知牌每一点数与总数(34)纹丝不动
        let landlordTracker = GameTrackerState(roundId: "r7-landlord")
        let pipeline = AutoFramePipeline(traceLogURL: nil)

        let landlord20: [CardRank] = [
            .bigJoker, .smallJoker, .two, .two, .ace, .ace,
            .king, .king, .queen, .queen, .jack, .ten, .nine,
            .eight, .seven, .six, .five, .four, .three, .three,
        ]
        _ = pipeline.processReport(
            makeFrameReport(label: "r7_ll_open20", hand: landlord20.map { Optional($0) }, leftCount: 17, rightCount: 17),
            tracker: landlordTracker,
            sourceKind: .appIntent
        )
        XCTAssertEqual(landlordTracker.unknownOutsideHandTotal, 34)
        let lockedUnknownMap = landlordTracker.unknownOutsideHand

        // 第1手不截图打 3 3 -> 剩18张
        let hand18 = Array(landlord20.dropLast(2))
        _ = pipeline.processReport(
            makeFrameReport(label: "r7_ll_play1", hand: hand18.map { Optional($0) }, leftCount: 17, rightCount: 17),
            tracker: landlordTracker,
            sourceKind: .appIntent
        )
        XCTAssertEqual(landlordTracker.unknownOutsideHandTotal, 34)
        XCTAssertEqual(landlordTracker.unknownOutsideHand, lockedUnknownMap)

        // 第2手不截图打 4 5 6 7 8 (5张) -> 剩13张
        let hand13 = hand18.filter { $0 != .four && $0 != .five && $0 != .six && $0 != .seven && $0 != .eight }
        _ = pipeline.processReport(
            makeFrameReport(label: "r7_ll_play2", hand: hand13.map { Optional($0) }, leftCount: 17, rightCount: 17),
            tracker: landlordTracker,
            sourceKind: .appIntent
        )
        XCTAssertEqual(landlordTracker.unknownOutsideHandTotal, 34)
        XCTAssertEqual(landlordTracker.unknownOutsideHand, lockedUnknownMap)

        // 第3手不截图打 A A (2张) -> 剩11张，共出9张
        let hand11 = hand13.filter { $0 != .ace }
        _ = pipeline.processReport(
            makeFrameReport(label: "r7_ll_play3", hand: hand11.map { Optional($0) }, leftCount: 17, rightCount: 17),
            tracker: landlordTracker,
            sourceKind: .appIntent
        )
        XCTAssertEqual(landlordTracker.knownHandTotal, 11)
        XCTAssertEqual(landlordTracker.playedCardsTotal, 9)
        XCTAssertEqual(landlordTracker.unknownOutsideHandTotal, 34)
        XCTAssertEqual(landlordTracker.unknownOutsideHand, lockedUnknownMap)
        XCTAssertTrue(landlordTracker.verifyFiveViewConservation())

        // 2) 农民17张开局（桌面无己方牌与有己方错位重检防护）必须严格等于 37 张，绝不扣重成 20 张
        let farmerTracker = GameTrackerState(roundId: "r7-farmer")
        let farmerPipeline = AutoFramePipeline(traceLogURL: nil)
        let farmer17 = Array(landlord20.prefix(17))
        let fFarmer = farmerPipeline.processReport(
            makeFrameReport(label: "r7_farmer17", hand: farmer17.map { Optional($0) }, leftCount: 20, rightCount: 17),
            tracker: farmerTracker,
            sourceKind: .appIntent
        )
        XCTAssertEqual(fFarmer.decision, .acceptedAutoRegistered)
        XCTAssertEqual(farmerTracker.knownHandTotal, 17)
        XCTAssertEqual(farmerTracker.playedCardsTotal, 0)
        XCTAssertEqual(farmerTracker.unknownOutsideHandTotal, 37)
        XCTAssertNotEqual(farmerTracker.unknownOutsideHandTotal, 20)
        XCTAssertTrue(farmerTracker.verifyFiveViewConservation())
    }

    // R8: 开局 20 张漏认 2 张零甩锅铁律（绝不报上家/下家漏2张、绝不建悬案、绝不弹排除矛盾，且下一帧自愈到34）
    @MainActor
    func testR8_Opening20CardsMissed2ZeroBlameAndSelfHeals() {
        let tracker = GameTrackerState(roundId: "r8-zero-blame")
        let pipeline = AutoFramePipeline(traceLogURL: nil)

        let full20: [CardRank] = [
            .bigJoker, .smallJoker, .two, .two, .ace, .ace,
            .king, .king, .queen, .queen, .jack, .ten, .nine,
            .eight, .seven, .six, .five, .four, .three, .three,
        ]
        let missed18 = Array(full20.prefix(18))

        // 首帧开局左右均 17 张，己方仅识别出 18 张（book=36 vs screen=34）
        let f1 = pipeline.processReport(
            makeFrameReport(label: "r8_open_missed2", hand: missed18.map { Optional($0) }, leftCount: 17, rightCount: 17),
            tracker: tracker,
            sourceKind: .appIntent
        )
        XCTAssertEqual(f1.decision, .acceptedAutoRegistered)
        XCTAssertEqual(tracker.unknownOutsideHandTotal, 36)
        XCTAssertEqual(pipeline.reconciliationSummary.alertLevel, .normal)
        XCTAssertEqual(pipeline.reconciliationSummary.activeMysteriesCount, 0)
        XCTAssertTrue(pipeline.exclusionEngine.activeMysteries.isEmpty)
        XCTAssertNil(pipeline.reconciliationSummary.conflictReason)
        XCTAssertEqual(pipeline.reconciliationSummary.pipAlertText, "⚠️ 开局手牌待核对")
        XCTAssertFalse(pipeline.reconciliationSummary.pipAlertText?.contains("上家") ?? false)
        XCTAssertFalse(pipeline.reconciliationSummary.pipAlertText?.contains("下家") ?? false)

        // 下一帧补全识别到 20 张 -> 平滑补齐并收敛至 34 张消警
        let f2 = pipeline.processReport(
            makeFrameReport(label: "r8_open_full20", hand: full20.map { Optional($0) }, leftCount: 17, rightCount: 17),
            tracker: tracker,
            sourceKind: .appIntent
        )
        XCTAssertEqual(f2.decision, .acceptedAutoRegistered)
        XCTAssertFalse(f2.diagnostic.autoResetTriggered)
        XCTAssertEqual(tracker.knownHandTotal, 20)
        XCTAssertEqual(tracker.unknownOutsideHandTotal, 34)
        XCTAssertEqual(pipeline.reconciliationSummary.alertLevel, .normal)
        XCTAssertNil(pipeline.reconciliationSummary.pipAlertText)
        XCTAssertTrue(tracker.verifyFiveViewConservation())
    }

    // 验证 10:01 抬牌真机截图识别准确性（抬起双Q 18/18 + 左JJ(14) + 右55(2)蓝底）
    @MainActor
    func testArchived1001RaisedQQScreenshot() throws {
        #if canImport(ImageIO) && canImport(CoreGraphics)
        let root = projectRootURL()
        let dir = root.appendingPathComponent("dataset/real_regression_v071_20261130")
        let metaURL = root.appendingPathComponent("ios/DoudizhuCounter/Resources/known_layout_v1_meta.json")
        let binURL = root.appendingPathComponent("ios/DoudizhuCounter/Resources/known_layout_v1.bin")
        let bank = try TemplateBank(metaURL: metaURL, binURL: binURL)
        let recognizer = KnownLayoutCardRecognizer(templateBank: bank)

        let buf = try XCTUnwrap(BGRImageBuffer.load(fileURL: dir.appendingPathComponent("fig_1001_raised_qq_e7c970af.jpg")))
        let rep = try recognizer.buildReport(from: buf, sourceLabel: "fig_1001_raised_qq")
        XCTAssertEqual(rep.confirmedHandCards.count, 18)
        XCTAssertEqual(rep.leftRemainingCount, 14)
        XCTAssertEqual(rep.rightRemainingCount, 2)
        XCTAssertEqual(rep.tableStatus, "visible")
        XCTAssertEqual(rep.tablePlays.count, 2)
        XCTAssertEqual(rep.tablePlays.first(where: { $0.seat == .left })?.cards, [.jack, .jack])
        XCTAssertEqual(rep.tablePlays.first(where: { $0.seat == .right })?.cards, [.five, .five])
        XCTAssertLessThan(rep.processingTimeMs, 500.0)
        print("[V072Real1001] hand=\(rep.confirmedHandCards.count) L=\(rep.leftRemainingCount ?? -1) R=\(rep.rightRemainingCount ?? -1) \(String(format: "%.1f", rep.processingTimeMs))ms")
        #else
        throw XCTSkip("ImageIO/CoreGraphics required")
        #endif
    }
}
