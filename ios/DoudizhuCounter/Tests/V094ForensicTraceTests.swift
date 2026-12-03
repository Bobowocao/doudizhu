//
// V094ForensicTraceTests.swift
// DoudizhuCounterCoreTests (Alpha v0.9.4 - 10-minute rolling retention, video-aligned DouZero forensic fields & non-mutating export)
//
import Foundation
import XCTest
@testable import DoudizhuCounterCore

final class V094ForensicTraceTests: XCTestCase {
    private func makeReport(
        label: String,
        hand: [CardRank?],
        tablePlays: [TableSeatPlay] = [],
        leftCount: Int?,
        rightCount: Int?,
        isSelfTurn: Bool = false,
        isFreeLead: Bool = false,
        hitFeatures: [String] = []
    ) -> ScreenshotRecognitionReport {
        var readings: [RecognizedCardReading] = []
        for (i, r) in hand.enumerated() {
            readings.append(RecognizedCardReading(
                id: UUID(),
                rank: r,
                count: 1,
                box: IntRect(x: 140 + i * 75, y: 740, width: 65, height: 110),
                confidence: 0.95,
                margin: 0.25,
                gameRegion: .hand,
                sourceLabel: label,
                recognizedAt: Date(),
                status: r == nil ? .reviewRequired : .confirmed,
                anomalyNote: nil
            ))
        }
        let visiblePlays = tablePlays.filter { $0.status == "visible" && !$0.cards.isEmpty }
        let tStatus = tablePlays.isEmpty ? "empty" : (visiblePlays.isEmpty ? "obscured" : "visible")
        let flatCards = visiblePlays.flatMap(\.cards)
        let fp = visiblePlays.isEmpty ? nil : visiblePlays.map { "\($0.seat.rawValue):\($0.fingerprint ?? "")" }.joined(separator: "|")

        return ScreenshotRecognitionReport(
            engineVersion: "known-layout-v1-swift",
            readings: readings,
            handRanks: hand,
            tableStatus: tStatus,
            tableCards: flatCards,
            tableBox: visiblePlays.first?.box,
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
            recognizedAt: Date(),
            processingTimeMs: 16.0,
            anomalyState: nil,
            isBiddingOrDoublingStage: false,
            isSelfActionTurnVisible: isSelfTurn,
            isFreeLeadTurn: isFreeLead,
            isCannotBeatVisible: false,
            selfTurnHitFeatures: hitFeatures
        )
    }

    private func seatPlay(_ seat: PlayerSeat, _ cards: [CardRank], tag: String) -> TableSeatPlay {
        let midX: Int = {
            switch seat {
            case .left: return 520
            case .right: return 1980
            case .selfSeat: return 1280
            }
        }()
        return TableSeatPlay(
            seat: seat,
            status: "visible",
            cards: cards,
            box: IntRect(x: midX - 60, y: 260, width: 120, height: 120),
            fingerprint: "v094-\(seat.rawValue)-\(tag)-\(cards.map(\.rawValue).joined(separator: "-"))",
            minConfidence: 0.95,
            minMargin: 0.25
        )
    }

    private func makeSyntheticDiagnostic(
        roundSequence: Int,
        label: String,
        receivedAt: Date
    ) -> FrameDiagnosticRecord {
        FrameDiagnosticRecord(
            id: UUID(),
            receivedAt: receivedAt,
            roundSequence: roundSequence,
            roundId: "v094-r\(roundSequence)",
            sourceLabel: label,
            sourceKind: .appIntent,
            sourceCode: "app_intent",
            imageSize: "2556×1179",
            recognizedHandSummary: "17张[大 2 2 A]",
            recognizedTableSummary: "空",
            minConfidence: 0.96,
            minMargin: 0.28,
            beforeFiveViews: "己17|出0|外37",
            afterFiveViews: "己17|出0|外37",
            dedupStatus: "未重复",
            dedupBlocked: false,
            autoResetTriggered: false,
            autoResetRule: nil,
            remainingTotalAfter: 37,
            decision: .acceptedAutoRegistered,
            failureOrRejectionReason: nil,
            pipRefreshed: true,
            pipModeLabel: "外边余牌",
            pipError: nil,
            opponentCountsSummary: "左:20(0.98) | 右:17(0.98)",
            reconciliationDelta: 0,
            activeMysteriesCount: 0,
            exclusionRuleHits: [],
            autoDeducedPlay: nil,
            conflictReason: nil,
            decodeMs: 2.0,
            recognizeMs: 12.0,
            stateUpdateMs: 1.5,
            pipRefreshMs: 2.0,
            totalMs: 17.5
        )
    }

    // T_V094_1: 严格 10 分钟（600 秒）滚动淘汰：写入跨越 12 分钟的日志，清理后只留存最近 10 分钟内记录
    func testT_V094_1_StrictTenMinuteRollingWindowEviction() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("v094-t1-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let traceURL = tempDir.appendingPathComponent("decision_trace.jsonl")

        let baseNow = Date(timeIntervalSince1970: 1_750_000_000)
        // Span 12 minutes: -12m, -10m10s (expired) vs -9m50s, -5m, -30s (within 10m window)
        let rExpired12m = makeSyntheticDiagnostic(roundSequence: 1, label: "expired_12m", receivedAt: baseNow.addingTimeInterval(-12 * 60))
        let rExpired10m10s = makeSyntheticDiagnostic(roundSequence: 1, label: "expired_10m10s", receivedAt: baseNow.addingTimeInterval(-(10 * 60 + 10)))
        let rValid9m50s = makeSyntheticDiagnostic(roundSequence: 2, label: "valid_9m50s", receivedAt: baseNow.addingTimeInterval(-(9 * 60 + 50)))
        let rValid5m = makeSyntheticDiagnostic(roundSequence: 2, label: "valid_5m", receivedAt: baseNow.addingTimeInterval(-5 * 60))
        let rValid30s = makeSyntheticDiagnostic(roundSequence: 3, label: "valid_30s", receivedAt: baseNow.addingTimeInterval(-30))

        DecisionTraceLogger.append(rExpired12m, to: traceURL, now: rExpired12m.receivedAt)
        DecisionTraceLogger.append(rExpired10m10s, to: traceURL, now: rExpired10m10s.receivedAt)
        DecisionTraceLogger.append(rValid9m50s, to: traceURL, now: rValid9m50s.receivedAt)
        DecisionTraceLogger.append(rValid5m, to: traceURL, now: rValid5m.receivedAt)
        // Append at baseNow -> must evict both >10m records and keep only 3 records inside [baseNow-600s, baseNow]
        DecisionTraceLogger.append(rValid30s, to: traceURL, now: baseNow)

        let recent = DecisionTraceLogger.pruneAndLoadRecent(from: traceURL, now: baseNow, chronological: true)
        XCTAssertEqual(recent.count, 3)
        XCTAssertEqual(recent.map(\.sourceLabel), ["valid_9m50s", "valid_5m", "valid_30s"])

        // Export again 2 minutes later (baseNow + 120s): valid_9m50s is now 11m50s old -> pruned automatically before export!
        let exported = DecisionTraceLogger.exportRecent10MinutesText(from: traceURL, now: baseNow.addingTimeInterval(120))
        XCTAssertEqual(exported.count, 2)
        XCTAssertTrue(exported.text.contains("局=2("))
        XCTAssertTrue(exported.text.contains("局=3("))
        let persistedAfterPrune = DecisionTraceLogger.pruneAndLoadRecent(from: traceURL, now: baseNow.addingTimeInterval(120), chronological: true)
        XCTAssertEqual(persistedAfterPrune.map(\.sourceLabel), ["valid_5m", "valid_30s"])
    }

    // T_V094_2: 视频对照级日志字段完整性（HH:mm:ss.S、扣牌明细、左地->landlord_down、last_move、z_batch含PASS、Top3候选分值）
    @MainActor
    func testT_V094_2_ForensicLogFieldCompletenessAndDouZeroAudit() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("v094-t2-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let traceURL = tempDir.appendingPathComponent("decision_trace.jsonl")

        let tracker = GameTrackerState(roundId: "v094-forensic")
        let pipeline = AutoFramePipeline(traceLogURL: traceURL)
        pipeline.setDouZeroEnabled(true)
        pipeline.setDouZeroPlayStyle(.balanced)

        // Frame 1: Left opponent is landlord (20 cards), self holds big control + low cards (17 cards)
        let self17: [CardRank] = [
            .bigJoker, .two, .two, .ace, .king, .jack, .ten, .nine, .eight,
            .seven, .six, .five, .four, .four, .three, .three, .queen,
        ]
        _ = pipeline.processReport(
            makeReport(label: "open_left_ll", hand: self17.map { Optional($0) }, leftCount: 20, rightCount: 17),
            tracker: tracker,
            sourceKind: .appIntent
        )
        XCTAssertEqual(pipeline.landlordSeat, .leftOpponent)
        XCTAssertEqual(tracker.unknownOutsideHandTotal, 37)

        // Frame 2: Left landlord leads single .eight (20 -> 19)
        _ = pipeline.processReport(
            makeReport(
                label: "left_single_8",
                hand: self17.map { Optional($0) },
                tablePlays: [seatPlay(.left, [.eight], tag: "l8")],
                leftCount: 19,
                rightCount: 17
            ),
            tracker: tracker,
            sourceKind: .appIntent
        )

        // Frame 3: Right teammate plays single .queen (17 -> 16), and it's self action turn -> triggers DouZero + attaches Top-3 audit
        _ = pipeline.processReport(
            makeReport(
                label: "right_teammate_Q_self_turn",
                hand: self17.map { Optional($0) },
                tablePlays: [seatPlay(.right, [.queen], tag: "rQ")],
                leftCount: 19,
                rightCount: 16,
                isSelfTurn: true,
                isFreeLead: false,
                hitFeatures: ["灰色出牌键", "亮绿提示键"]
            ),
            tracker: tracker,
            sourceKind: .appIntent
        )
        await pipeline.waitForPendingInferenceForTesting()

        let rec = try XCTUnwrap(pipeline.currentRecommendation)
        let audit = try XCTUnwrap(rec.decisionAudit)
        XCTAssertEqual(audit.modelRoleName, "landlord_down")
        XCTAssertGreaterThanOrEqual(audit.topCandidates.count, 3)

        let exported = DecisionTraceLogger.exportRecent10MinutesText(from: traceURL)
        XCTAssertEqual(exported.count, 3)
        let text = exported.text

        // Validate HH:mm:ss.S timestamp
        let regex = try NSRegularExpression(pattern: #"\[\d{2}:\d{2}:\d{2}\.\d\]"#)
        let range = NSRange(location: 0, length: text.utf16.count)
        XCTAssertNotNil(regex.firstMatch(in: text, range: range), "Must contain HH:mm:ss.S timestamp")

        // Validate all forensic sections are present in exported plain text
        XCTAssertTrue(text.contains("己方手牌=17张["))
        XCTAssertTrue(text.contains("桌面三家=左:PASS/空 | 右:Q | 己:PASS/空"))
        XCTAssertTrue(text.contains("本帧扣牌="))
        XCTAssertTrue(text.contains("外边总余牌=35张(对账=正常"))
        XCTAssertTrue(text.contains("阵营=左家(地主)->模型landlord_down"))
        XCTAssertTrue(text.contains("模式=ResNet-ADP(v5.7)/校准胜率,地主=左地->landlord_down"))
        XCTAssertTrue(text.contains("last_move=右(队友):Q"))
        XCTAssertTrue(text.contains("己:PASS"))
        XCTAssertTrue(text.contains("z_batch6=["))
        XCTAssertTrue(text.contains("Top3=[#1:"))
        XCTAssertTrue(text.contains("#2:"))
        XCTAssertTrue(text.contains("#3:"))
        XCTAssertTrue(text.contains("最终推荐="))
    }

    // T_V094_3: 「获取最近10分钟诊断日志」导出动作（含空日志提示）绝不改动或重置当前牌局账本
    @MainActor
    func testT_V094_3_ExportIntentPipelineNeverMutatesOrResetsActiveLedger() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("v094-t3-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let emptyTraceURL = tempDir.appendingPathComponent("empty_trace.jsonl")

        let emptyExport = DecisionTraceLogger.exportRecent10MinutesText(from: emptyTraceURL)
        XCTAssertEqual(emptyExport.count, 0)
        XCTAssertTrue(emptyExport.text.contains("暂无诊断日志"))

        let activeTraceURL = tempDir.appendingPathComponent("active_trace.jsonl")
        let tracker = GameTrackerState(roundId: "v094-non-mutating")
        let pipeline = AutoFramePipeline(traceLogURL: activeTraceURL)
        let hand17: [CardRank] = [
            .two, .ace, .king, .queen, .jack, .ten, .nine, .eight, .seven,
            .six, .five, .four, .three, .three, .four, .five, .six,
        ]
        _ = pipeline.processReport(
            makeReport(label: "open", hand: hand17.map { Optional($0) }, leftCount: 20, rightCount: 17),
            tracker: tracker,
            sourceKind: .appIntent
        )
        _ = pipeline.processReport(
            makeReport(label: "left_77", hand: hand17.map { Optional($0) }, tablePlays: [seatPlay(.left, [.seven, .seven], tag: "l77")], leftCount: 18, rightCount: 17),
            tracker: tracker,
            sourceKind: .appIntent
        )

        let beforeUnknown = tracker.unknownOutsideHandTotal
        let beforeHandTotal = tracker.knownHandTotal
        let beforeRoundSeq = tracker.roundSequence
        let beforeUnknownMap = tracker.unknownOutsideHand

        let exported1 = DecisionTraceLogger.exportRecent10MinutesText(from: activeTraceURL)
        let exported2 = DecisionTraceLogger.exportRecent10MinutesText(from: activeTraceURL)
        XCTAssertEqual(exported1.count, 2)
        XCTAssertEqual(exported2.count, 2)
        XCTAssertEqual(tracker.unknownOutsideHandTotal, beforeUnknown)
        XCTAssertEqual(tracker.knownHandTotal, beforeHandTotal)
        XCTAssertEqual(tracker.roundSequence, beforeRoundSeq)
        XCTAssertEqual(tracker.unknownOutsideHand, beforeUnknownMap)
        XCTAssertEqual(pipeline.activeLedger?.leftCount, 18)
        XCTAssertEqual(pipeline.activeLedger?.rightCount, 17)
    }
}
