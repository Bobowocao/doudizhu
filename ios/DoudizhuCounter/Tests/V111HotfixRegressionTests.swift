//
// V111HotfixRegressionTests.swift
// DoudizhuCounterCoreTests (v1.1.1 Build 30 - 并发节流/多帧空屏防抖/17-17-17底牌防护/双角标缺失早退/多张漏牌降级opaque)
//
@testable import DoudizhuCounterCore
import Foundation
import XCTest

final class V111HotfixRegressionTests: XCTestCase {
    private func projectRootURL() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private func makeReport(
        label: String,
        hand: [CardRank?],
        tableStatus: String? = nil,
        tablePlays: [TableSeatPlay] = [],
        leftCount: Int?,
        rightCount: Int?,
        kitty: [CardRank] = [],
        isBidding: Bool = false,
        isSelfTurn: Bool = false,
        isFreeLead: Bool = false,
        hitFeatures: [String] = [],
        recognizedAt: Date = Date()
    ) -> ScreenshotRecognitionReport {
        let readings: [RecognizedCardReading] = hand.enumerated().map { idx, rank in
            RecognizedCardReading(
                id: UUID(),
                rank: rank,
                count: 1,
                box: IntRect(x: 140 + idx * 75, y: 740, width: 65, height: 110),
                confidence: rank != nil ? 0.99 : 0.40,
                margin: rank != nil ? 0.35 : 0.02,
                gameRegion: .hand,
                sourceLabel: label,
                recognizedAt: recognizedAt,
                status: rank != nil ? .confirmed : .failed,
                anomalyNote: nil
            )
        }
        let visiblePlays = tablePlays.filter { $0.status == "visible" && !$0.cards.isEmpty }
        let hasObscured = tablePlays.contains { $0.status != "visible" }
        let resolvedStatus = tableStatus ?? (hasObscured ? "obscured" : (visiblePlays.isEmpty ? "empty" : "visible"))
        let fp = visiblePlays.isEmpty ? nil : visiblePlays.map { "\($0.seat.rawValue):\($0.fingerprint ?? "")" }.joined(separator: "|")
        return ScreenshotRecognitionReport(
            engineVersion: "known-layout-v2-dual-coreml",
            readings: readings,
            handRanks: hand,
            tableStatus: resolvedStatus,
            tableCards: visiblePlays.flatMap(\.cards),
            tableBox: visiblePlays.first?.box,
            tableGuide: nil,
            tableFingerprint: fp,
            tablePlays: tablePlays,
            leftRemainingCount: leftCount,
            rightRemainingCount: rightCount,
            leftCountConfidence: leftCount != nil ? 0.99 : nil,
            rightCountConfidence: rightCount != nil ? 0.99 : nil,
            leftCountRejectionReason: nil,
            rightCountRejectionReason: nil,
            publicKittyDetected: kitty,
            publicKittySource: kitty.count == 3 ? .topCenterMini : nil,
            normalized: false,
            imageWidth: 2556,
            imageHeight: 1179,
            sourceLabel: label,
            recognizedAt: recognizedAt,
            processingTimeMs: 25.0,
            anomalyState: nil,
            landlordHatResult: nil,
            isBiddingOrDoublingStage: isBidding,
            isSelfActionTurnVisible: isSelfTurn,
            isFreeLeadTurn: isFreeLead,
            isCannotBeatVisible: false,
            selfTurnHitFeatures: hitFeatures
        )
    }

    private func seatPlay(_ seat: PlayerSeat, _ cards: [CardRank], tag: String) -> TableSeatPlay {
        let midX = seat == .left ? 650 : (seat == .right ? 1900 : 1260)
        return TableSeatPlay(
            seat: seat,
            status: "visible",
            cards: cards,
            box: IntRect(x: midX - 60, y: 260, width: 120, height: 150),
            fingerprint: "v111-\(tag)",
            minConfidence: 0.99,
            minMargin: 0.35
        )
    }

    // T_V111_1A: 局中 15/9/14 -> 0.2s 后并发撞车 0/-/- -> 4.2s 后 15/7/14，并发帧被 <1.8s 节流拦截，不重置不换局不断账
    @MainActor
    func testT_V111_1A_ConcurrentAppIntentUnder1800msThrottledAndEmptyFlashNeverResets() {
        let tracker = GameTrackerState(roundId: "v111-1a")
        let pipeline = AutoFramePipeline(
            traceLogURL: nil,
            appIntentMinIntervalSeconds: AutoFramePipeline.defaultAppIntentThrottleIntervalSeconds
        )
        let t0 = Date(timeIntervalSince1970: 1_764_900_000)
        let hand17: [CardRank] = [.two, .ace, .ace, .king, .king, .queen, .queen, .jack, .ten, .ten, .nine, .eight, .seven, .six, .five, .four, .four]
        let hand15 = Array(hand17.dropLast(2))

        _ = pipeline.processReport(
            makeReport(label: "deal", hand: hand17.map { Optional($0) }, leftCount: 17, rightCount: 20, recognizedAt: t0),
            tracker: tracker, sourceKind: .appIntent, receivedAt: t0
        )
        // 右先出至 14，左出至 9，我方出 对4 剩 15 (15/9/14)
        let outMid = pipeline.processReport(
            makeReport(
                label: "mid_15_9_14",
                hand: hand15.map { Optional($0) },
                tablePlays: [
                    seatPlay(.selfSeat, [.four, .four], tag: "s44"),
                ],
                leftCount: 9,
                rightCount: 14,
                recognizedAt: t0.addingTimeInterval(4.0)
            ),
            tracker: tracker, sourceKind: .appIntent, receivedAt: t0.addingTimeInterval(4.0)
        )
        _ = outMid
        let seqBefore = tracker.roundSequence
        let remainBefore = tracker.unknownOutsideHandTotal

        // t+4.2s（距上一帧 0.2s < 1.8s）：并发白闪空屏 0/-/-（tableStatus="settlement"）
        let outConcurrent = pipeline.processReport(
            makeReport(label: "flash_02s", hand: [], tableStatus: "settlement", leftCount: nil, rightCount: nil, recognizedAt: t0.addingTimeInterval(4.2)),
            tracker: tracker, sourceKind: .appIntent, receivedAt: t0.addingTimeInterval(4.2)
        )
        XCTAssertEqual(outConcurrent.decision, .duplicateSkipped)
        XCTAssertTrue(outConcurrent.diagnostic.dedupBlocked)
        XCTAssertEqual(outConcurrent.diagnostic.dedupStatus, "并发/高频撞车跳过")
        XCTAssertFalse(outConcurrent.diagnostic.autoResetTriggered)
        XCTAssertEqual(tracker.roundSequence, seqBefore)
        XCTAssertEqual(tracker.unknownOutsideHandTotal, remainBefore)
        let logLine = DecisionTraceLogger.formatPlainText(records: [outConcurrent.diagnostic])
        XCTAssertTrue(logLine.contains("去重拦截=是(并发/高频撞车跳过)"), logLine)

        // t+8.2s（+4.2s >= 1.8s）：恢复 15/7/14（左家出 对6）-> 正常登记且同局不断账
        let outRecover = pipeline.processReport(
            makeReport(
                label: "recover_15_7_14",
                hand: hand15.map { Optional($0) },
                tablePlays: [seatPlay(.left, [.six, .six], tag: "l66")],
                leftCount: 7,
                rightCount: 14,
                recognizedAt: t0.addingTimeInterval(8.2)
            ),
            tracker: tracker, sourceKind: .appIntent, receivedAt: t0.addingTimeInterval(8.2)
        )
        XCTAssertEqual(outRecover.decision, .acceptedAutoRegistered)
        XCTAssertFalse(outRecover.diagnostic.autoResetTriggered)
        XCTAssertEqual(tracker.roundSequence, seqBefore)
        XCTAssertEqual(tracker.playedCards[.six], 2)
    }

    // T_V111_1B: 单帧空屏防抖（3.8s 仅1帧 0/-/- 不重置 -> 下一帧 15/7/14 恢复），连续2帧 0/-/- 且间隔 >= 2.5s 正常终局重置
    @MainActor
    func testT_V111_1B_SingleEmptyFrameAfterIntervalDebouncedAndTwoFramesSpanning2500msResets() {
        let tracker = GameTrackerState(roundId: "v111-1b")
        let pipeline = AutoFramePipeline(
            traceLogURL: nil,
            appIntentMinIntervalSeconds: AutoFramePipeline.defaultAppIntentThrottleIntervalSeconds
        )
        let t0 = Date(timeIntervalSince1970: 1_764_901_000)
        let hand17: [CardRank] = [.two, .ace, .ace, .king, .king, .queen, .queen, .jack, .ten, .ten, .nine, .eight, .seven, .six, .five, .four, .four]
        let hand15 = Array(hand17.dropLast(2))

        _ = pipeline.processReport(
            makeReport(label: "deal", hand: hand17.map { Optional($0) }, leftCount: 17, rightCount: 20, recognizedAt: t0),
            tracker: tracker, sourceKind: .appIntent, receivedAt: t0
        )
        _ = pipeline.processReport(
            makeReport(label: "self_44", hand: hand15.map { Optional($0) }, tablePlays: [seatPlay(.selfSeat, [.four, .four], tag: "s44")], leftCount: 9, rightCount: 14, recognizedAt: t0.addingTimeInterval(3.0)),
            tracker: tracker, sourceKind: .appIntent, receivedAt: t0.addingTimeInterval(3.0)
        )
        XCTAssertEqual(tracker.roundSequence, 1)
        XCTAssertEqual(tracker.phase, .playing)

        // +3.8s（> 1.8s 节流窗）：单帧 0/-/- 结算/空屏（横幅/白闪）-> 严禁单帧重置！
        let singleEmpty = pipeline.processReport(
            makeReport(label: "single_empty_38s", hand: [], tableStatus: "settlement", leftCount: nil, rightCount: nil, recognizedAt: t0.addingTimeInterval(6.8)),
            tracker: tracker, sourceKind: .appIntent, receivedAt: t0.addingTimeInterval(6.8)
        )
        XCTAssertEqual(singleEmpty.decision, .duplicateSkipped)
        XCTAssertFalse(singleEmpty.diagnostic.autoResetTriggered)
        XCTAssertEqual(tracker.roundSequence, 1)
        XCTAssertEqual(tracker.phase, .playing, "单帧空屏严禁篡改 phase=.settlement 引发下帧误重置")

        // 下一帧恢复 15/7/14 -> 正常续记第 1 局
        let recovered = pipeline.processReport(
            makeReport(label: "recover_15_7_14", hand: hand15.map { Optional($0) }, tablePlays: [seatPlay(.left, [.five, .five], tag: "l55")], leftCount: 7, rightCount: 14, recognizedAt: t0.addingTimeInterval(10.6)),
            tracker: tracker, sourceKind: .appIntent, receivedAt: t0.addingTimeInterval(10.6)
        )
        XCTAssertEqual(recovered.decision, .acceptedAutoRegistered)
        XCTAssertFalse(recovered.diagnostic.autoResetTriggered)
        XCTAssertEqual(tracker.roundSequence, 1)
        XCTAssertEqual(tracker.playedCards[.five], 2)

        // 真实局末连续 2 帧 0/-/-，间隔 3.0s >= 2.5s -> 正常终局自动重置
        let e1 = pipeline.processReport(
            makeReport(label: "real_end_1", hand: [], tableStatus: "settlement", leftCount: nil, rightCount: nil, recognizedAt: t0.addingTimeInterval(14.0)),
            tracker: tracker, sourceKind: .appIntent, receivedAt: t0.addingTimeInterval(14.0)
        )
        XCTAssertFalse(e1.diagnostic.autoResetTriggered)
        XCTAssertEqual(tracker.roundSequence, 1)

        let e2 = pipeline.processReport(
            makeReport(label: "real_end_2", hand: [], tableStatus: "settlement", leftCount: nil, rightCount: nil, recognizedAt: t0.addingTimeInterval(17.0)),
            tracker: tracker, sourceKind: .appIntent, receivedAt: t0.addingTimeInterval(17.0)
        )
        XCTAssertEqual(e2.decision, .acceptedAutoRegistered)
        XCTAssertTrue(e2.diagnostic.autoResetTriggered)
        XCTAssertEqual(e2.diagnostic.dedupStatus, "终局自动重置")
        XCTAssertEqual(tracker.roundSequence, 2)
        XCTAssertEqual(tracker.unknownOutsideHandTotal, 54)
        XCTAssertEqual(tracker.playedCardsTotal, 0)
    }

    // T_V111_2: 19:33:36 (17/17/17 无 A 手牌 + 残影 己:A) -> 19:33:40 (17/17/20) -> 19:33:47 (右:7 7 7 8, 右:16)
    @MainActor
    func testT_V111_2_ThreeSeventeenOpeningBlocksGhostSelfAceAllowsRight17To20AndCommits7778() async throws {
        let tracker = GameTrackerState(roundId: "v111-2-193336")
        let pipeline = AutoFramePipeline(
            traceLogURL: nil,
            appIntentMinIntervalSeconds: AutoFramePipeline.defaultAppIntentThrottleIntervalSeconds
        )
        pipeline.setDouZeroEnabled(true)

        let t0 = Date(timeIntervalSince1970: 1_764_848_016)
        // 无 A 的 17 张起手手牌
        let noAce17: [CardRank] = [
            .bigJoker, .two, .king, .king, .queen, .queen, .jack, .ten, .ten,
            .nine, .nine, .eight, .seven, .six, .five, .four, .three,
        ]
        XCTAssertFalse(noAce17.contains(.ace))

        // 帧 1 (19:33:36)：17/17/17 + 桌面翻底牌残影 己:A（即使未命中 doubling 标志也必须拦截！）
        let f1 = pipeline.processReport(
            makeReport(
                label: "19:33:36_17_17_17_ghost_self_A",
                hand: noAce17.map { Optional($0) },
                tablePlays: [seatPlay(.selfSeat, [.ace], tag: "ghost-sA")],
                leftCount: 17,
                rightCount: 17,
                isBidding: false,
                recognizedAt: t0
            ),
            tracker: tracker, sourceKind: .appIntent, receivedAt: t0
        )
        XCTAssertEqual(tracker.knownHandTotal, 17)
        XCTAssertEqual(tracker.playedCardsTotal, 0, "17/17/17 阶段严禁扣任何桌面牌")
        XCTAssertEqual(tracker.playedCards[.ace], 0, "残影 己:A 严禁被扣除")
        XCTAssertEqual(tracker.unknownOutsideHandTotal, 37)
        XCTAssertFalse(pipeline.reconciliationSummary.isFormalPlayStage, "17/17/17 未落位阶段严禁进入正式对账")
        XCTAssertEqual(f1.diagnostic.isFormalStageLatched, false)

        // 帧 2 (19:33:40)：17/17/20，右家正式收底牌 17->20 -> 必须合法放行并锁右地主，严禁报「右家张数异常跳升」
        let f2 = pipeline.processReport(
            makeReport(
                label: "19:33:40_17_17_20",
                hand: noAce17.map { Optional($0) },
                tablePlays: [],
                leftCount: 17,
                rightCount: 20,
                recognizedAt: t0.addingTimeInterval(4.0)
            ),
            tracker: tracker, sourceKind: .appIntent, receivedAt: t0.addingTimeInterval(4.0)
        )
        XCTAssertEqual(pipeline.landlordSeat, .rightOpponent)
        XCTAssertEqual(pipeline.exclusionEngine.lastValidRightCount, 20, "17->20 收底牌必须合法放行")
        XCTAssertEqual(pipeline.reconciliationSummary.delta, 0)
        XCTAssertEqual(tracker.unknownOutsideHandTotal, 37)
        XCTAssertFalse(f2.summary.contains("跳升"))

        // 帧 3 (19:33:47)：右家领出 三带一 7 7 7 8（右角标 20->16），再紧接着左家要不起 / 轮到我方应触发斗零推荐
        let f3 = pipeline.processReport(
            makeReport(
                label: "19:33:47_right_7778",
                hand: noAce17.map { Optional($0) },
                tablePlays: [seatPlay(.right, [.seven, .seven, .seven, .eight], tag: "r7778")],
                leftCount: 17,
                rightCount: 16,
                recognizedAt: t0.addingTimeInterval(11.0)
            ),
            tracker: tracker, sourceKind: .appIntent, receivedAt: t0.addingTimeInterval(11.0)
        )
        XCTAssertEqual(f3.decision, .acceptedAutoRegistered)
        XCTAssertEqual(tracker.playedCards[.seven], 3)
        XCTAssertEqual(tracker.playedCards[.eight], 1)
        XCTAssertEqual(tracker.unknownOutsideHandTotal, 33)
        XCTAssertEqual(pipeline.reconciliationSummary.delta, 0)
        XCTAssertEqual(pipeline.reconciliationSummary.alertLevel, .normal)

        // 左家跟不出、轮到我方时，斗零正常响应给出推荐
        _ = pipeline.processReport(
            makeReport(
                label: "self_turn_after_r7778",
                hand: noAce17.map { Optional($0) },
                tablePlays: [seatPlay(.right, [.seven, .seven, .seven, .eight], tag: "r7778")],
                leftCount: 17,
                rightCount: 16,
                isSelfTurn: true,
                hitFeatures: ["亮绿提示键", "灰色出牌键"],
                recognizedAt: t0.addingTimeInterval(14.0)
            ),
            tracker: tracker, sourceKind: .appIntent, receivedAt: t0.addingTimeInterval(14.0)
        )
        await pipeline.waitForPendingInferenceForTesting()
        XCTAssertNotNil(pipeline.currentRecommendation)
    }

    // T_V111_3: 双角标缺失早退（0ms 跳过 CoreML）与含角标空扫耗时显式透出
    func testT_V111_3_BothBadgesNilSkipsCoreMLAndEmptyScanTagExposed() throws {
        #if canImport(ImageIO) && canImport(CoreGraphics) && canImport(CoreML)
        let root = projectRootURL()
        let bank = try TemplateBank(
            metaURL: root.appendingPathComponent("ios/DoudizhuCounter/Resources/known_layout_v1_meta.json"),
            binURL: root.appendingPathComponent("ios/DoudizhuCounter/Resources/known_layout_v1.bin")
        )
        let dualEngine = KnownLayoutCardRecognizer(templateBank: bank, coreMLEngine: .shared)

        let f01URL = root.appendingPathComponent("dataset/real_game_v073_20261130/f01_0253_open_r20_e635c578.jpg")
        let rawF01 = try XCTUnwrap(BGRImageBuffer.load(fileURL: f01URL))
        let f01 = rawF01.resized(toWidth: BGRImageBuffer.calibratedWidth, height: BGRImageBuffer.calibratedHeight)

        // 1) 在保留有效角标的图上注入纯爆炸全遮挡块（CoreML 扫描左区但全判背景）-> 显式透出 CoreML 空扫耗时
        var blastBytes = f01.bytes
        for y in 245..<410 {
            let row = y * f01.width
            for x in 430..<950 {
                let p = (row + x) * 3
                let wv = 0.5 + 0.5 * sin(Double(x) * 0.08 + Double(y) * 0.06)
                blastBytes[p] = UInt8(45 + Int(wv * 170))
                blastBytes[p + 1] = UInt8(155 + Int(wv * 90))
                blastBytes[p + 2] = 250
            }
        }
        let blastBuf = BGRImageBuffer(width: f01.width, height: f01.height, bytes: blastBytes)
        let repEmptyScan = try dualEngine.buildReport(from: blastBuf, sourceLabel: "v111_empty_scan", skipCoreMLWhenBothBadgesMissing: true)
        XCTAssertTrue(repEmptyScan.visionSourceTag.contains("[Vision:Template(CoreML空扫="), "tag=\(repEmptyScan.visionSourceTag)")
        XCTAssertTrue(repEmptyScan.visionSourceTag.contains("区,耗时="), "tag=\(repEmptyScan.visionSourceTag)")

        // 2) 抹去左右角标（模拟终局/弹窗画面 leftCount=nil && rightCount=nil）-> 早退跳过 CoreML，仅输出 [Vision:Template]
        var noBadgeBytes = blastBytes
        for y in 240..<360 {
            let row = y * f01.width
            for x in 240..<420 {
                let p = (row + x) * 3
                noBadgeBytes[p] = 52; noBadgeBytes[p + 1] = 104; noBadgeBytes[p + 2] = 28
            }
            for x in 2130..<2330 {
                let p = (row + x) * 3
                noBadgeBytes[p] = 52; noBadgeBytes[p + 1] = 104; noBadgeBytes[p + 2] = 28
            }
        }
        let noBadgeBuf = BGRImageBuffer(width: f01.width, height: f01.height, bytes: noBadgeBytes)
        let repEarlyExit = try dualEngine.buildReport(from: noBadgeBuf, sourceLabel: "v111_both_nil_skip", skipCoreMLWhenBothBadgesMissing: true)
        XCTAssertNil(repEarlyExit.leftRemainingCount)
        XCTAssertNil(repEarlyExit.rightRemainingCount)
        XCTAssertEqual(repEarlyExit.visionSourceTag, "[Vision:Template]", "双角标均 nil 时必须早退跳过 CoreML 滑窗")
        #else
        throw XCTSkip("ImageIO/CoreGraphics/CoreML required")
        #endif
    }

    // T_V111_4: 3 张漏牌在规则 5 明底牌农民池剪枝归零后安全降级为 opaque，严禁触发 .conflictAlert 熔断
    @MainActor
    func testT_V111_4_MultiCardMissingPrunedToZeroByRule5DowngradesToOpaqueWithoutConflictFuse() {
        let tracker = GameTrackerState(roundId: "v111-4-rule5-opaque")
        let pipeline = AutoFramePipeline(traceLogURL: nil)
        let t0 = Date(timeIntervalSince1970: 1_764_902_000)

        // 己方含 K:3 A:1 2:1，保留外边 A:3 与 2:3；其余低牌每点外边至多 2 张（使 > KKK 的 3 张合法牌仅 AAA 与 222）
        let self17: [CardRank] = [
            .bigJoker, .smallJoker, .two, .ace, .king, .king, .king,
            .queen, .queen, .jack, .jack, .ten, .ten, .nine, .nine, .eight, .eight,
        ]
        let self14 = self17.filter { $0 != .king }

        // 开局右地主 20，公底牌 [A, 2, 7]
        _ = pipeline.processReport(
            makeReport(label: "deal_kitty", hand: self17.map { Optional($0) }, leftCount: 17, rightCount: 20, kitty: [.ace, .two, .seven], recognizedAt: t0),
            tracker: tracker, sourceKind: .appIntent, receivedAt: t0
        )
        // 右地主先出 单4（20->19，底牌 A/2/7 仍全在地主手里未出）
        _ = pipeline.processReport(
            makeReport(label: "r_4", hand: self17.map { Optional($0) }, tablePlays: [seatPlay(.right, [.four], tag: "r4")], leftCount: 17, rightCount: 19, kitty: [.ace, .two, .seven], recognizedAt: t0.addingTimeInterval(2)),
            tracker: tracker, sourceKind: .appIntent, receivedAt: t0.addingTimeInterval(2)
        )
        // 己方出 K K K (17->14)
        _ = pipeline.processReport(
            makeReport(label: "s_KKK", hand: self14.map { Optional($0) }, tablePlays: [seatPlay(.selfSeat, [.king, .king, .king], tag: "skkk")], leftCount: 17, rightCount: 19, kitty: [.ace, .two, .seven], recognizedAt: t0.addingTimeInterval(4)),
            tracker: tracker, sourceKind: .appIntent, receivedAt: t0.addingTimeInterval(4)
        )
        // 左家快出/漏拍 3 张（17->14）：初始单手合法候选={AAA, 222}（2解），随后规则5扣除右地主未出底牌 [A,2,7] 农民池剪枝 2->0！
        let fMiss3 = pipeline.processReport(
            makeReport(label: "left_miss3_rule5_zero", hand: self14.map { Optional($0) }, tablePlays: [], leftCount: 14, rightCount: 19, kitty: [.ace, .two, .seven], recognizedAt: t0.addingTimeInterval(7)),
            tracker: tracker, sourceKind: .appIntent, receivedAt: t0.addingTimeInterval(7)
        )
        XCTAssertEqual(pipeline.reconciliationSummary.delta, 3)
        XCTAssertEqual(pipeline.reconciliationSummary.alertLevel, .missingWarning, "多张漏牌0解必须降级预警而非矛盾熔断")
        XCTAssertNil(pipeline.reconciliationSummary.conflictReason)
        XCTAssertFalse(pipeline.isHardLedgerFuseForAI, "降级 opaque 不得拉闸锁死斗零")
        XCTAssertEqual(pipeline.exclusionEngine.activeMysteries.first?.status, .opaque)
        XCTAssertTrue(fMiss3.diagnostic.exclusionRuleHits.contains("安全降级(opaque): 多张漏牌0解不熔断"), "\(fMiss3.diagnostic.exclusionRuleHits)")
    }
}
