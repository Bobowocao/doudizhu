//
// V084ReleaseTests.swift
// DoudizhuCounterCoreTests (Alpha v0.8.4 - Bidding 17/17/17 kittyPending guard, AutoCaptureTimer watchdog & Minimalist interaction)
//
import Foundation
import XCTest
@testable import DoudizhuCounterCore
#if canImport(CoreGraphics) && canImport(CoreVideo) && canImport(CoreMedia) && canImport(CoreText)
import CoreGraphics
import CoreMedia
import CoreText
import CoreVideo
#endif

final class V084ReleaseTests: XCTestCase {
    private func makeReport(
        hand: [CardRank],
        leftCount: Int?,
        rightCount: Int?,
        tablePlays: [TableSeatPlay] = [],
        tableStatus: String = "empty",
        isBiddingOrDoublingStage: Bool = false,
        sourceLabel: String = "v084-synth"
    ) -> ScreenshotRecognitionReport {
        let readings = hand.enumerated().map { idx, rank in
            RecognizedCardReading(
                id: UUID(),
                rank: rank,
                count: 1,
                box: IntRect(x: 100 + idx * 90, y: 700, width: 60, height: 90),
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
            engineVersion: "v084-test",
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
            leftCountConfidence: leftCount == nil ? nil : 0.97,
            rightCountConfidence: rightCount == nil ? nil : 0.97,
            normalized: false,
            imageWidth: 2556,
            imageHeight: 1179,
            sourceLabel: sourceLabel,
            recognizedAt: Date(),
            processingTimeMs: 12.0,
            anomalyState: nil,
            isBiddingOrDoublingStage: isBiddingOrDoublingStage
        )
    }

    // T_V084_1: 残局高余牌（16张）无条件换局 + 叫地主/三家17张严禁误报「漏3张」+ 底牌落位无缝解锁守恒
    @MainActor
    func testT_V084_1_HighRemainderEndgameResetAndThreeSeventeenKittyPendingNoFalseLeak3() {
        let round1Hand: [CardRank] = [
            .two, .two, .ace, .ace, .king, .king, .queen, .queen,
            .jack, .jack, .ten, .ten, .nine, .nine, .eight, .seven, .six,
        ]
        let round2Hand17: [CardRank] = [
            .bigJoker, .smallJoker, .two, .ace, .king, .queen, .jack, .ten,
            .nine, .eight, .seven, .six, .five, .four, .four, .three, .three,
        ]
        let round2Hand20: [CardRank] = round2Hand17 + [.five, .five, .six]

        let tracker = GameTrackerState(roundId: "v084-r1")
        let pipeline = AutoFramePipeline(traceLogURL: nil)

        // 1. 第 1 局正常推进到残局：左家剩 5 张，右家仍剩 16 张（已打出多手牌）
        _ = pipeline.processReport(
            makeReport(hand: round1Hand, leftCount: 20, rightCount: 17, sourceLabel: "r1-open"),
            tracker: tracker,
            sourceKind: .appIntent
        )
        XCTAssertEqual(tracker.roundSequence, 1)

        let leftDump = TableSeatPlay(
            seat: .left,
            status: "visible",
            cards: [.five, .five, .five, .five],
            box: IntRect(x: 500, y: 300, width: 220, height: 180),
            fingerprint: "r1-l-5555",
            minConfidence: 0.96,
            minMargin: 0.25
        )
        _ = pipeline.processReport(
            makeReport(hand: round1Hand, leftCount: 16, rightCount: 17, tablePlays: [leftDump], tableStatus: "visible", sourceLabel: "r1-p1"),
            tracker: tracker,
            sourceKind: .appIntent
        )
        let leftStraight = TableSeatPlay(
            seat: .left,
            status: "visible",
            cards: [.three, .three, .three, .four, .four, .four, .seven, .eight],
            box: IntRect(x: 500, y: 300, width: 320, height: 180),
            fingerprint: "r1-l-mid",
            minConfidence: 0.96,
            minMargin: 0.25
        )
        // 右家仅剩 16 张（与新局 17 张只差 1 张，小于旧规则的 4 张跳变阈值）
        _ = pipeline.processReport(
            makeReport(hand: round1Hand, leftCount: 5, rightCount: 16, tablePlays: [leftStraight], tableStatus: "visible", sourceLabel: "r1-end"),
            tracker: tracker,
            sourceKind: .appIntent
        )
        XCTAssertGreaterThan(tracker.playedCardsTotal, 0)

        // 2. 喂入第 2 局叫地主帧：三家 17 张（己 17 / 左 17 / 右 17）且桌面无出牌
        let biddingFrame = pipeline.processReport(
            makeReport(
                hand: round2Hand17,
                leftCount: 17,
                rightCount: 17,
                isBiddingOrDoublingStage: true,
                sourceLabel: "r2-bidding-17-17-17"
            ),
            tracker: tracker,
            sourceKind: .appIntent
        )
        XCTAssertTrue(biddingFrame.diagnostic.autoResetTriggered)
        XCTAssertEqual(tracker.roundSequence, 2)
        XCTAssertEqual(tracker.knownHandTotal, 17)
        XCTAssertEqual(tracker.unknownOutsideHandTotal, 37)
        XCTAssertEqual(tracker.phase, .kittyPending)
        XCTAssertTrue(pipeline.isKittyPending)
        XCTAssertEqual(pipeline.reconciliationSummary.alertLevel, .normal)
        XCTAssertNil(pipeline.reconciliationSummary.pipAlertText)
        XCTAssertEqual(pipeline.exclusionEngine.activeMysteries.count, 0)

        // 3a. 底牌落位给左家（左 20 / 右 17）：无缝退出 .kittyPending 并锁死账本
        _ = pipeline.processReport(
            makeReport(hand: round2Hand17, leftCount: 20, rightCount: 17, sourceLabel: "r2-kitty-left20"),
            tracker: tracker,
            sourceKind: .appIntent
        )
        XCTAssertFalse(pipeline.isKittyPending)
        XCTAssertNotNil(pipeline.activeLedger)
        XCTAssertEqual(tracker.unknownOutsideHandTotal, 37)
        XCTAssertEqual(pipeline.reconciliationSummary.alertLevel, .normal)
        XCTAssertNil(pipeline.reconciliationSummary.pipAlertText)
        XCTAssertTrue(tracker.verifyFiveViewConservation())

        // 3b. 开第 3 局叫地主三家 17 张 -> 底牌并入己方变 20 张（左右 17），同样零误报、余 34 守恒
        let round3Hand17: [CardRank] = [
            .two, .two, .ace, .ace, .king, .king, .queen, .queen,
            .jack, .ten, .nine, .eight, .seven, .six, .five, .four, .three,
        ]
        let round3Hand20 = round3Hand17 + [.jack, .ten, .nine]
        _ = pipeline.processReport(
            makeReport(hand: round3Hand17, leftCount: 17, rightCount: 17, isBiddingOrDoublingStage: true, sourceLabel: "r3-bidding"),
            tracker: tracker,
            sourceKind: .appIntent
        )
        XCTAssertEqual(tracker.roundSequence, 3)
        XCTAssertEqual(tracker.phase, .kittyPending)
        XCTAssertNil(pipeline.reconciliationSummary.pipAlertText)

        _ = pipeline.processReport(
            makeReport(hand: round3Hand20, leftCount: 17, rightCount: 17, sourceLabel: "r3-kitty-self20"),
            tracker: tracker,
            sourceKind: .appIntent
        )
        XCTAssertFalse(pipeline.isKittyPending)
        XCTAssertEqual(tracker.knownHandTotal, 20)
        XCTAssertEqual(tracker.unknownOutsideHandTotal, 34)
        XCTAssertEqual(pipeline.reconciliationSummary.alertLevel, .normal)
        XCTAssertNil(pipeline.reconciliationSummary.pipAlertText)
        XCTAssertNotNil(pipeline.activeLedger)
        XCTAssertTrue(tracker.verifyFiveViewConservation())
    }

    // T_V084_2: 自动截屏 135s 倒计时状态机 + 8 秒心跳超时强制断线报警 + 画中画三态像素核验与 PTS 严格递增
    @MainActor
    func testT_V084_2_AutoCaptureTimerCountdownHeartbeatWatchdogAndPiPRendering() throws {
        let timerManager = AutoCaptureTimerManager()
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)

        var recordedBanners: [AutoCaptureTimerBanner] = []
        timerManager.onBannerChanged = { banner in
            recordedBanners.append(banner)
        }

        // 1. 启动 135s 倒计时：初始为 .running ("2:15")
        timerManager.startSession(durationSeconds: 135, now: t0, enableTimer: false)
        XCTAssertEqual(timerManager.phase, .running)
        XCTAssertEqual(timerManager.currentBanner.text, "2:15")

        // 保持截图心跳推进至剩余 12s -> 切换为 .expiringSoon ("⏱ 12s")
        timerManager.recordScreenshotHeartbeat(now: t0.addingTimeInterval(118))
        XCTAssertEqual(timerManager.phase, .running)
        timerManager.evaluate(now: t0.addingTimeInterval(123))
        XCTAssertEqual(timerManager.phase, .expiringSoon)
        XCTAssertEqual(timerManager.currentBanner.text, "⏱ 12s")

        // 推进至归零 -> 切换为 .stopped ("已停·点续")
        timerManager.recordScreenshotHeartbeat(now: t0.addingTimeInterval(130))
        timerManager.evaluate(now: t0.addingTimeInterval(135))
        XCTAssertEqual(timerManager.phase, .stopped)
        XCTAssertEqual(timerManager.currentBanner.text, "已停·点续")
        XCTAssertFalse(timerManager.isHeartbeatTimeout)

        // 2. 单独用例：剩余 90s 时模拟连续 9s 未收到 ImportScreenshotIntent 心跳 -> 看门狗强制切至 .stopped 红标
        let watchdog = AutoCaptureTimerManager()
        let t1 = Date(timeIntervalSince1970: 1_700_010_000)
        watchdog.startSession(durationSeconds: 135, now: t1, enableTimer: false)
        watchdog.recordScreenshotHeartbeat(now: t1.addingTimeInterval(45)) // 剩 90s 时记录最后心跳
        XCTAssertEqual(watchdog.phase, .running)

        watchdog.evaluate(now: t1.addingTimeInterval(51)) // +6s 仍安全
        XCTAssertEqual(watchdog.phase, .running)

        watchdog.evaluate(now: t1.addingTimeInterval(54.1)) // +9.1s (>8s) 心跳超时强停
        XCTAssertEqual(watchdog.phase, .stopped)
        XCTAssertTrue(watchdog.isHeartbeatTimeout)
        XCTAssertEqual(watchdog.currentBanner.text, "已停·点续")

        // 手动关闭归位 .idle
        watchdog.stopToIdle()
        XCTAssertEqual(watchdog.phase, .idle)
        XCTAssertEqual(watchdog.currentBanner, .idle)

        #if canImport(CoreGraphics) && canImport(CoreVideo) && canImport(CoreMedia) && canImport(CoreText)
        // 3. 核验画中画顶栏三态渲染像素与严格递增单调 PTS
        var ptsGen = PiPMonotonicPTSGenerator()
        let ptsRun = ptsGen.nextPTS()
        let ptsWarn = ptsGen.nextPTS()
        let ptsStop = ptsGen.nextPTS()
        XCTAssertGreaterThan(CMTimeCompare(ptsWarn, ptsRun), 0)
        XCTAssertGreaterThan(CMTimeCompare(ptsStop, ptsWarn), 0)

        let counts = CardRank.initialCountMap()
        let runBuf = try XCTUnwrap(
            PiPCoreGraphicsBackdropRenderer.renderSingleRowBoardBuffer(
                counts: counts,
                hasSelfHand: false,
                timerBanner: AutoCaptureTimerBanner.make(phase: .running, remainingSeconds: 105, isHeartbeatTimeout: false)
            )
        )
        let warnBuf = try XCTUnwrap(
            PiPCoreGraphicsBackdropRenderer.renderSingleRowBoardBuffer(
                counts: counts,
                hasSelfHand: false,
                timerBanner: AutoCaptureTimerBanner.make(phase: .expiringSoon, remainingSeconds: 12, isHeartbeatTimeout: false)
            )
        )
        let stopBuf = try XCTUnwrap(
            PiPCoreGraphicsBackdropRenderer.renderSingleRowBoardBuffer(
                counts: counts,
                hasSelfHand: false,
                timerBanner: AutoCaptureTimerBanner.make(phase: .stopped, remainingSeconds: 0, isHeartbeatTimeout: true)
            )
        )

        func countTopRightColorPixels(
            in buffer: CVPixelBuffer,
            predicate: (_ r: Int, _ g: Int, _ b: Int) -> Bool
        ) -> Int {
            var hits = 0
            for y in 2...23 {
                for x in 1445...1592 {
                    guard let px = PiPCoreGraphicsBackdropRenderer.samplePixelBGRA(in: buffer, x: x, y: y) else { continue }
                    if predicate(Int(px.r), Int(px.g), Int(px.b)) {
                        hits += 1
                    }
                }
            }
            return hits
        }

        let greenHits = countTopRightColorPixels(in: runBuf) { r, g, b in g >= 180 && r <= 90 && b <= 130 }
        let yellowHits = countTopRightColorPixels(in: warnBuf) { r, g, b in r >= 220 && g >= 190 && b <= 60 }
        let redHits = countTopRightColorPixels(in: stopBuf) { r, g, b in r >= 210 && g <= 90 && b <= 85 }

        XCTAssertGreaterThanOrEqual(greenHits, 15)
        XCTAssertGreaterThanOrEqual(yellowHits, 100)
        XCTAssertGreaterThanOrEqual(redHits, 100)
        #endif
    }

    // T_V084_3: 极简交互与固定口径校验（永久排除己方 + 一键启停同步 + 免解锁直接点按 -1/+1/撤销 严格守恒）
    @MainActor
    func testT_V084_3_MinimalInteractionFixedViewModeDirectTapAndUndoConservation() {
        let tracker = GameTrackerState(roundId: "v084-minimal")
        let pipeline = AutoFramePipeline(traceLogURL: nil)

        // 1. 统计口径永久锁定为排除己方（即使从旧 unplayedTotal 快照恢复也强制回 locked unknownOutsideHand）
        XCTAssertEqual(tracker.viewMode, .unknownOutsideHand)
        let poisonedSnap = GameTrackerSnapshot(
            formatVersion: SessionPersistence.formatVersion,
            appVersion: "0.8.4",
            appBuild: "16",
            savedAt: Date(),
            roundSequence: 1,
            roundId: "v084-poisoned",
            phaseRaw: GamePhase.playing.rawValue,
            landlordRaw: nil,
            hasSelfHand: true,
            kittyMerged: false,
            knownHand: [CardRank.ace.rawValue: 2],
            publicKitty: [],
            playedCards: [:],
            confirmedEventIds: [],
            consecutivePasses: 0,
            viewModeRaw: CountingViewMode.unplayedTotal.rawValue,
            playHistory: []
        )
        XCTAssertTrue(tracker.restore(from: poisonedSnap))
        XCTAssertEqual(tracker.viewMode, .unknownOutsideHand)

        // 2. 验证一键启停同步状态模型
        var oneTap = OneTapSessionState()
        XCTAssertFalse(oneTap.isRunning)
        oneTap.activateOneTap()
        XCTAssertTrue(oneTap.isRunning)
        XCTAssertTrue(oneTap.isMonitoring)
        XCTAssertTrue(oneTap.isPiPActive)
        oneTap.deactivateOneTap()
        XCTAssertFalse(oneTap.isRunning)
        XCTAssertFalse(oneTap.isMonitoring)
        XCTAssertFalse(oneTap.isPiPActive)

        // 3. 验证免解锁直接手动 -1、+1 与「撤销」，且计数严格守恒不越界（0~4 / 王 0~1）
        tracker.reset(newRoundId: "v084-tap")
        XCTAssertTrue(tracker.setSelfHand([.ace, .ace, .bigJoker]))
        XCTAssertEqual(tracker.unknownOutsideHand[.ace], 2)
        XCTAssertEqual(tracker.unknownOutsideHand[.bigJoker], 0)

        // 尝试对大王点 -1（自己持有唯一大王，未知余 0）：必须被守恒安全拦截，不越界
        pipeline.applyManualQuickDecrement(rank: .bigJoker, tracker: tracker)
        XCTAssertEqual(tracker.unknownOutsideHand[.bigJoker], 0)
        XCTAssertTrue(tracker.verifyFiveViewConservation())

        // 对 A 点 -1 三次：前两次合法减至 0，第三次越界被安全拦截
        pipeline.applyManualQuickDecrement(rank: .ace, tracker: tracker)
        XCTAssertEqual(tracker.unknownOutsideHand[.ace], 1)
        pipeline.applyManualQuickDecrement(rank: .ace, tracker: tracker)
        XCTAssertEqual(tracker.unknownOutsideHand[.ace], 0)
        pipeline.applyManualQuickDecrement(rank: .ace, tracker: tracker)
        XCTAssertEqual(tracker.unknownOutsideHand[.ace], 0)
        XCTAssertTrue(tracker.verifyFiveViewConservation())

        // 长按 +1 补回一次 -> 回到 1，再撤销一次 -> 回到 0，再继续撤销回到 2
        pipeline.applyManualQuickIncrement(rank: .ace, tracker: tracker)
        XCTAssertEqual(tracker.unknownOutsideHand[.ace], 1)
        XCTAssertTrue(pipeline.undoLastAction(tracker: tracker))
        XCTAssertEqual(tracker.unknownOutsideHand[.ace], 0)
        XCTAssertTrue(pipeline.undoLastAction(tracker: tracker))
        XCTAssertEqual(tracker.unknownOutsideHand[.ace], 1)
        XCTAssertTrue(pipeline.undoLastAction(tracker: tracker))
        XCTAssertEqual(tracker.unknownOutsideHand[.ace], 2)

        // 当 played == 0 时再点 +1 必须守恒不越界（保持 2，不超上限）
        pipeline.applyManualQuickIncrement(rank: .ace, tracker: tracker)
        XCTAssertEqual(tracker.unknownOutsideHand[.ace], 2)
        XCTAssertTrue(tracker.verifyFiveViewConservation())
    }
}
