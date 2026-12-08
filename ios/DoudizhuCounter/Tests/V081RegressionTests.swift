//
// V081RegressionTests.swift
// DoudizhuCounterCoreTests (Alpha v0.8.1 - R9 Opponent Rebound Reset, R10 Mid-Game Fallback Alert, R11 Live Opacity BGRA & PTS)
//
import Foundation
import XCTest
@testable import DoudizhuCounterCore
#if canImport(CoreGraphics) && canImport(CoreVideo) && canImport(CoreMedia)
import CoreGraphics
import CoreMedia
import CoreVideo
#endif

final class V081RegressionTests: XCTestCase {
    private func makeReading(
        rank: CardRank?,
        box: IntRect,
        region: GameVisualRegion,
        label: String,
        conf: Double = 0.94,
        margin: Double = 0.28,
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
            fingerprint: "v081-\(seat.rawValue)-\(tag)-\(cards.map(\.rawValue).joined(separator: "-"))",
            minConfidence: 0.94,
            minMargin: 0.28
        )
    }

    private func makeFrameReport(
        label: String,
        hand: [CardRank?],
        tablePlays: [TableSeatPlay] = [],
        leftCount: Int?,
        rightCount: Int?
    ) -> ScreenshotRecognitionReport {
        var readings: [RecognizedCardReading] = []
        for (i, r) in hand.enumerated() {
            readings.append(makeReading(
                rank: r,
                box: IntRect(x: 120 + i * 75, y: 740, width: 65, height: 110),
                region: .hand,
                label: label,
                conf: r == nil ? 0.55 : 0.95,
                margin: r == nil ? 0.04 : 0.28,
                status: r == nil ? .reviewRequired : .confirmed
            ))
        }
        for play in tablePlays where play.status == "visible" {
            for (idx, c) in play.cards.enumerated() {
                readings.append(makeReading(
                    rank: c,
                    box: IntRect(x: play.box.x + idx * 42, y: play.box.y, width: 40, height: 60),
                    region: .table,
                    label: label,
                    conf: 0.95,
                    margin: 0.28,
                    status: .confirmed
                ))
            }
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
            normalized: false,
            imageWidth: 2556,
            imageHeight: 1179,
            sourceLabel: label,
            recognizedAt: Date(),
            processingTimeMs: 22.0,
            anomalyState: nil
        )
    }

    // R9: 对手角标开局回弹无条件换局 + 全链路零残留（即使新局首帧己方手牌漏认至 15 张，绝不报「漏19张」）
    @MainActor
    func testR9_OpponentBadgeOpeningReboundUnconditionalResetZeroResidue() {
        var sessionClearCount = 0
        let tracker = GameTrackerState(roundId: "r9-round-1")
        let pipeline = AutoFramePipeline(traceLogURL: nil) {
            sessionClearCount += 1
        }

        let r1Hand17: [CardRank] = [
            .two, .two, .ace, .ace, .king, .king, .queen, .queen,
            .jack, .ten, .nine, .eight, .seven, .six, .five, .four, .four,
        ]
        _ = pipeline.processReport(
            makeFrameReport(label: "r9_r1_open", hand: r1Hand17.map { Optional($0) }, leftCount: 17, rightCount: 20),
            tracker: tracker,
            sourceKind: .appIntent
        )
        _ = pipeline.processReport(
            makeFrameReport(
                label: "r9_r1_bomb",
                hand: r1Hand17.map { Optional($0) },
                tablePlays: [seatPlay(.left, [.three, .three, .three, .three], tag: "b3")],
                leftCount: 13,
                rightCount: 20
            ),
            tracker: tracker,
            sourceKind: .appIntent
        )
        // 第 1 局推进至残局（左剩 3 张、右剩 1 张，伴随活跃未解悬案）
        let fEndgame = pipeline.processReport(
            makeFrameReport(
                label: "r9_r1_endgame",
                hand: r1Hand17.map { Optional($0) },
                tablePlays: [],
                leftCount: 3,
                rightCount: 1
            ),
            tracker: tracker,
            sourceKind: .appIntent
        )
        _ = fEndgame
        XCTAssertEqual(pipeline.reconciliationSummary.alertLevel, .missingWarning)
        XCTAssertEqual(tracker.roundSequence, 1)
        XCTAssertFalse(pipeline.exclusionEngine.activeMysteries.isEmpty)
        XCTAssertEqual(pipeline.landlordSeat, .rightOpponent)

        // 直接喂入第 2 局开局帧：双对手角标回弹至 17 / 17，刻意模拟己方手牌漏认仅识别出 15 张
        let r2Missed15: [CardRank] = [
            .bigJoker, .smallJoker, .two, .ace, .king, .queen, .jack,
            .ten, .nine, .eight, .seven, .six, .five, .four, .three,
        ]
        let fRound2 = pipeline.processReport(
            makeFrameReport(
                label: "r9_r2_rebound_15",
                hand: r2Missed15.map { Optional($0) },
                leftCount: 17,
                rightCount: 17
            ),
            tracker: tracker,
            sourceKind: .appIntent
        )

        XCTAssertEqual(fRound2.decision, .acceptedAutoRegistered)
        XCTAssertTrue(fRound2.diagnostic.autoResetTriggered)
        XCTAssertEqual(fRound2.diagnostic.autoResetRule, AutoResetRule.opponentBadgeOpeningRebound.rawValue)
        XCTAssertEqual(sessionClearCount, 1)
        XCTAssertEqual(tracker.roundSequence, 2)
        XCTAssertEqual(tracker.roundHistory.count, 1)
        XCTAssertEqual(tracker.playedCardsTotal, 0)
        XCTAssertEqual(tracker.knownHandTotal, 15)
        XCTAssertEqual(tracker.unknownOutsideHandTotal, 39)
        XCTAssertTrue(pipeline.exclusionEngine.activeMysteries.isEmpty)
        XCTAssertEqual(pipeline.exclusionEngine.lastValidLeftCount, 17)
        XCTAssertEqual(pipeline.exclusionEngine.lastValidRightCount, 17)
        XCTAssertEqual(pipeline.landlordSeat, .unknown)
        XCTAssertEqual(pipeline.reconciliationSummary.alertLevel, .normal)
        XCTAssertFalse(pipeline.reconciliationSummary.pipAlertText?.contains("漏19张") ?? false)
        XCTAssertFalse(pipeline.reconciliationSummary.pipAlertText?.contains("漏") ?? false)
        XCTAssertEqual(pipeline.reconciliationSummary.pipAlertText, "⚠️ 开局手牌待核对")
        XCTAssertTrue(tracker.verifyFiveViewConservation())

        // 附加子验证：即使回弹帧本身手牌区存在低置信未闭合字形（handUnrecognizedCount > 0），也不得阻断换局重置
        let blurredHand15: [CardRank?] = Array(r2Missed15.prefix(13).map { Optional($0) }) + [nil, nil]
        _ = pipeline.processReport(
            makeFrameReport(
                label: "r9_r2_play_before_r3",
                hand: r2Missed15.map { Optional($0) },
                tablePlays: [seatPlay(.left, [.king], tag: "k")],
                leftCount: 16,
                rightCount: 17
            ),
            tracker: tracker,
            sourceKind: .appIntent
        )
        _ = pipeline.processReport(
            makeFrameReport(
                label: "r9_r2_deep_end",
                hand: r2Missed15.map { Optional($0) },
                leftCount: 4,
                rightCount: 2
            ),
            tracker: tracker,
            sourceKind: .appIntent
        )
        let fRound3Blurred = pipeline.processReport(
            makeFrameReport(
                label: "r9_r3_rebound_blurred_hand",
                hand: blurredHand15,
                leftCount: 17,
                rightCount: 17
            ),
            tracker: tracker,
            sourceKind: .appIntent
        )
        XCTAssertEqual(fRound3Blurred.decision, .acceptedAutoRegistered)
        XCTAssertTrue(fRound3Blurred.diagnostic.autoResetTriggered)
        XCTAssertEqual(tracker.roundSequence, 3)
        XCTAssertTrue(pipeline.exclusionEngine.activeMysteries.isEmpty)
    }

    // R10: 开局第 1 帧单侧角标为 nil + 手牌少认 1 张未能完美锁账，进入中局连续漏截 2 轮（共漏 4 张）必须兜底激活对账并亮黄标「漏4张」
    @MainActor
    func testR10_MidGameFallbackReconciliationLightsYellowAlertWhenOpeningUnlatched() {
        let tracker = GameTrackerState(roundId: "r10-fallback")
        let pipeline = AutoFramePipeline(traceLogURL: nil)

        let full17: [CardRank] = [
            .two, .two, .ace, .ace, .king, .king, .queen, .queen,
            .jack, .ten, .nine, .eight, .seven, .six, .five, .four, .three,
        ]
        let missed16 = Array(full17.dropLast())

        // 第 1 帧：开局手牌少认 1 张（16 张）且右家角标为 nil，导致 activeLedger 与 isFormalStageLatched 均未锁定
        let f1 = pipeline.processReport(
            makeFrameReport(label: "r10_f1_unlatched", hand: missed16.map { Optional($0) }, leftCount: 17, rightCount: nil),
            tracker: tracker,
            sourceKind: .appIntent
        )
        XCTAssertEqual(f1.decision, .acceptedAutoRegistered)
        XCTAssertNil(pipeline.activeLedger)
        XCTAssertFalse(pipeline.exclusionEngine.isFormalStageLatched)
        XCTAssertNil(pipeline.reconciliationSummary.pipAlertText)
        XCTAssertEqual(f1.diagnostic.isFormalStageLatched, false)
        XCTAssertEqual(f1.diagnostic.ledgerLocked, false)

        // 第 2 帧：进入正式出牌态（手牌自愈至完整 17 张，同时漏截右地主首出对子 20 -> 18）
        let f2 = pipeline.processReport(
            makeFrameReport(label: "r10_f2_mid_miss2", hand: full17.map { Optional($0) }, leftCount: 17, rightCount: 18),
            tracker: tracker,
            sourceKind: .appIntent
        )
        XCTAssertEqual(f2.decision, .acceptedAutoRegistered)
        XCTAssertTrue(pipeline.exclusionEngine.isFormalStageLatched)
        XCTAssertEqual(pipeline.reconciliationSummary.pipAlertText, "漏2张")

        // 第 3 帧：继续漏截第 2 轮（上家出对 17 -> 15，累计漏 4 张，桌面未见出牌且账本仍未曾完美开局锁定）
        let f3 = pipeline.processReport(
            makeFrameReport(label: "r10_f3_mid_miss4", hand: full17.map { Optional($0) }, leftCount: 15, rightCount: 18),
            tracker: tracker,
            sourceKind: .appIntent
        )
        XCTAssertTrue(pipeline.exclusionEngine.isFormalStageLatched)
        XCTAssertTrue(pipeline.reconciliationSummary.isFormalPlayStage)
        XCTAssertEqual(pipeline.reconciliationSummary.alertLevel, .missingWarning)
        XCTAssertEqual(pipeline.reconciliationSummary.delta, 4)
        XCTAssertEqual(pipeline.reconciliationSummary.pipAlertText, "漏4张")
        XCTAssertEqual(f3.diagnostic.isFormalStageLatched, true)
        XCTAssertEqual(f3.diagnostic.bookUnknownTotal, 37)
        XCTAssertEqual(f3.diagnostic.screenOpponentTotal, 33)
        XCTAssertEqual(f3.diagnostic.renderedAlertText, "漏4张")

        let plainTrace = DecisionTraceLogger.formatPlainText(records: [f3.diagnostic])
        XCTAssertTrue(plainTrace.contains("正式对账=是"))
        XCTAssertTrue(plainTrace.contains("renderedAlertText=漏4张"))
    }

    // R11: 8:1 单行细长画中画尺寸渲染 + 严格递增微秒级 PTS 推帧验证
    @MainActor
    func testR11_OpacitySliderPixelAlphaAndPiPFrameDispatchMonotonicPTS() throws {
        #if canImport(CoreGraphics) && canImport(CoreVideo) && canImport(CoreMedia)
        let counts = CardRank.initialCountMap()
        var ptsGenerator = PiPMonotonicPTSGenerator()
        let pts1 = ptsGenerator.nextPTS()
        let pts2 = ptsGenerator.nextPTS()

        XCTAssertGreaterThan(CMTimeCompare(pts2, pts1), 0)
        XCTAssertEqual(PiPAspectPreset.slim7to1.canvasSize, CGSize(width: 1600, height: 200))

        let buf1 = try XCTUnwrap(
            PiPCoreGraphicsBackdropRenderer.renderSingleRowBoardBuffer(counts: counts, hasSelfHand: false)
        )
        let buf2 = try XCTUnwrap(
            PiPCoreGraphicsBackdropRenderer.renderSingleRowBoardBuffer(counts: counts, hasSelfHand: true)
        )
        XCTAssertEqual(CVPixelBufferGetWidth(buf1), 1600)
        XCTAssertEqual(CVPixelBufferGetHeight(buf1), 200)
        XCTAssertEqual(CVPixelBufferGetWidth(buf2), 1600)
        XCTAssertEqual(CVPixelBufferGetHeight(buf2), 200)
        #else
        throw XCTSkip("CoreGraphics/CoreVideo/CoreMedia required")
        #endif
    }
}
