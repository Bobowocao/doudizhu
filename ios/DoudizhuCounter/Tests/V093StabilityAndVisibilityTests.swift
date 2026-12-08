//
// V093StabilityAndVisibilityTests.swift
// DoudizhuCounterCoreTests (Alpha v0.9.3 - Resume persistence, skipped-settlement rebound, occlusion guard, multi-feature turn & PiP hide/restore)
//
import Foundation
import XCTest
@testable import DoudizhuCounterCore

private final class V093MockPiPBridge: PiPLifecycleBridge {
    var bridgeIsPictureInPictureActive: Bool = false
    var bridgeCanStartAutomaticallyFromInline: Bool = false
    var backgroundPushCount: Int = 0

    func bridgeSetAudioSessionActive(_ active: Bool) {}
    func bridgeInvalidatePlaybackState() {}
    func bridgeStartPictureInPicture() { bridgeIsPictureInPictureActive = true }
    func bridgeStopPictureInPicture() { bridgeIsPictureInPictureActive = false }
    func bridgeFlushAndRemoveDisplayImage() {}
    func bridgeEnqueueBoardFrame() { backgroundPushCount += 1 }
    func bridgeSetKeepaliveTimerActive(_ active: Bool) {}
}

final class V093StabilityAndVisibilityTests: XCTestCase {
    private func projectRootURL() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // DoudizhuCounter
            .deletingLastPathComponent() // ios
            .deletingLastPathComponent() // project
    }

    private func makeReport(
        label: String,
        hand: [CardRank?],
        tablePlays: [TableSeatPlay] = [],
        tableStatusOverride: String? = nil,
        leftCount: Int?,
        rightCount: Int?,
        leftConf: Double? = nil,
        rightConf: Double? = nil,
        isBidding: Bool = false,
        isSelfTurn: Bool = false,
        isFreeLead: Bool = false,
        isCannotBeat: Bool = false,
        hitFeatures: [String] = []
    ) -> ScreenshotRecognitionReport {
        var readings: [RecognizedCardReading] = []
        for (i, r) in hand.enumerated() {
            readings.append(RecognizedCardReading(
                id: UUID(),
                rank: r,
                count: 1,
                box: IntRect(x: 140 + i * 75, y: 740, width: 65, height: 110),
                confidence: 0.94,
                margin: 0.25,
                gameRegion: .hand,
                sourceLabel: label,
                recognizedAt: Date(),
                status: r == nil ? .reviewRequired : .confirmed,
                anomalyNote: nil
            ))
        }
        let visiblePlays = tablePlays.filter { $0.status == "visible" && !$0.cards.isEmpty }
        let tStatus = tableStatusOverride ?? (tablePlays.isEmpty ? "empty" : (visiblePlays.isEmpty ? "obscured" : "visible"))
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
            leftCountConfidence: leftCount == nil ? nil : (leftConf ?? 0.98),
            rightCountConfidence: rightCount == nil ? nil : (rightConf ?? 0.98),
            publicKittyDetected: [],
            normalized: false,
            imageWidth: 2556,
            imageHeight: 1179,
            sourceLabel: label,
            recognizedAt: Date(),
            processingTimeMs: 18.0,
            anomalyState: nil,
            isBiddingOrDoublingStage: isBidding,
            isSelfActionTurnVisible: isSelfTurn,
            isFreeLeadTurn: isFreeLead,
            isCannotBeatVisible: isCannotBeat,
            selfTurnHitFeatures: hitFeatures
        )
    }

    private func seatPlay(_ seat: PlayerSeat, _ cards: [CardRank], tag: String) -> TableSeatPlay {
        let midX: Int = {
            switch seat {
            case .left: return 520
            case .right: return 1980
            case .selfSeat, .top: return 1280
            }
        }()
        return TableSeatPlay(
            seat: seat,
            status: "visible",
            cards: cards,
            box: IntRect(x: midX - 60, y: 260, width: 120, height: 120),
            fingerprint: "v093-\(seat.rawValue)-\(tag)-\(cards.map(\.rawValue).joined(separator: "-"))",
            minConfidence: 0.94,
            minMargin: 0.25
        )
    }

    private func makeGreenTableBuffer(fillBGR: (UInt8, UInt8, UInt8) = (55, 120, 35)) -> [UInt8] {
        let count = BGRImageBuffer.calibratedWidth * BGRImageBuffer.calibratedHeight
        var bytes = [UInt8](repeating: 0, count: count * 3)
        for i in 0..<count {
            let p = i * 3
            bytes[p] = fillBGR.0
            bytes[p + 1] = fillBGR.1
            bytes[p + 2] = fillBGR.2
        }
        return bytes
    }

    private func paintRect(
        in bytes: inout [UInt8],
        x0: Int,
        y0: Int,
        w: Int,
        h: Int,
        bgr: (UInt8, UInt8, UInt8)
    ) {
        let imgW = BGRImageBuffer.calibratedWidth
        let imgH = BGRImageBuffer.calibratedHeight
        let maxX = min(imgW, x0 + w)
        let maxY = min(imgH, y0 + h)
        for y in max(0, y0)..<maxY {
            let row = y * imgW
            for x in max(0, x0)..<maxX {
                let p = (row + x) * 3
                bytes[p] = bgr.0
                bytes[p + 1] = bgr.1
                bytes[p + 2] = bgr.2
            }
        }
    }

    // T_V093_1: 65 轮续跑瞬间重启定时 + 5 秒后冷启动恢复残局帧绝不重置回 54 张 + 中局误报加倍绝不误清盘
    @MainActor
    func testT_V093_1_AutoCaptureResumeNeverResetsMidGameAndRestoresFullState() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("v093-t1-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let sessionURL = tempDir.appendingPathComponent("active_session.json")

        let tracker = GameTrackerState(roundId: "v093-resume")
        let pipeline = AutoFramePipeline(traceLogURL: nil)
        pipeline.setDouZeroEnabled(true)

        let init17: [CardRank] = [
            .two, .ace, .ace, .king, .king, .queen, .jack, .ten, .nine,
            .eight, .seven, .six, .five, .four, .four, .three, .three,
        ]
        _ = pipeline.processReport(
            makeReport(label: "open_17", hand: init17.map { Optional($0) }, leftCount: 20, rightCount: 17),
            tracker: tracker,
            sourceKind: .appIntent
        )
        XCTAssertEqual(tracker.unknownOutsideHandTotal, 37)

        // Advance cleanly to mid/endgame with 18 outside cards remaining (left 10, right 8 -> played 19 legal opponent cards).
        let midSteps: [(label: String, seat: PlayerSeat, cards: [CardRank], left: Int, right: Int)] = [
            ("mid_step1_l_str5", .left, [.seven, .eight, .nine, .ten, .jack], 15, 17),
            ("mid_step2_r_str5", .right, [.nine, .ten, .jack, .queen, .king], 15, 12),
            ("mid_step3_l_32", .left, [.six, .six, .six, .five, .five], 10, 12),
            ("mid_step4_r_31", .right, [.two, .two, .two, .five], 10, 8),
        ]
        var lastMidOutcome: AutoFrameOutcome? = nil
        for step in midSteps {
            lastMidOutcome = pipeline.processReport(
                makeReport(
                    label: step.label,
                    hand: init17.map { Optional($0) },
                    tablePlays: [seatPlay(step.seat, step.cards, tag: step.label)],
                    leftCount: step.left,
                    rightCount: step.right
                ),
                tracker: tracker,
                sourceKind: .appIntent
            )
            XCTAssertEqual(lastMidOutcome?.decision, .acceptedAutoRegistered, step.label)
        }
        XCTAssertEqual(tracker.unknownOutsideHandTotal, 18)

        let savedSnap = pipeline.makeCombinedSnapshot(tracker: tracker)
        try SessionPersistence.save(savedSnap, to: sessionURL)

        // User restarts 65-shot loop via StartAutoCaptureTimerIntent -> countdown restarts, ledger MUST NOT reset!
        let timer = AutoCaptureTimerManager()
        let tStart = Date()
        timer.startSession(durationSeconds: 135, now: tStart, enableTimer: false)
        XCTAssertEqual(timer.phase, .running)

        // 5 seconds later (short handover gap between 65-shot cycles), restore into cold instances from disk.
        let resumeTime = tStart.addingTimeInterval(5.0)
        let loaded = try XCTUnwrap(
            SessionPersistence.load(from: sessionURL, maxIdleAgeSeconds: SessionPersistence.defaultMaxIdleAgeSeconds, now: resumeTime)
        )
        let coldTracker = GameTrackerState()
        XCTAssertTrue(coldTracker.restore(from: loaded))
        let coldPipeline = AutoFramePipeline(traceLogURL: nil)
        coldPipeline.restorePipelineRuntimeState(from: loaded.pipelineState, tracker: coldTracker)
        XCTAssertEqual(coldTracker.unknownOutsideHandTotal, 18)
        XCTAssertEqual(coldPipeline.exclusionEngine.lastValidLeftCount, 10)
        XCTAssertEqual(coldPipeline.exclusionEngine.lastValidRightCount, 8)
        XCTAssertEqual(coldPipeline.roundBaseline.validSelfCount, 17)

        // Spurious mid-game bidding/doubling misread when opponents have 10/8 cards must NOT wipe back to 54.
        let spuriousBid = coldPipeline.processReport(
            makeReport(
                label: "mid_spurious_bidding",
                hand: init17.map { Optional($0) },
                leftCount: 10,
                rightCount: 8,
                isBidding: true
            ),
            tracker: coldTracker,
            sourceKind: .appIntent
        )
        XCTAssertFalse(spuriousBid.diagnostic.autoResetTriggered)
        XCTAssertEqual(coldTracker.unknownOutsideHandTotal, 18)

        // First real frame of next 65-shot cycle deducts Left pair 8 (10 -> 8) -> continuous ledger reaches 16!
        let fResume = coldPipeline.processReport(
            makeReport(
                label: "resume_next_pair8",
                hand: init17.map { Optional($0) },
                tablePlays: [seatPlay(.left, [.eight, .eight], tag: "l88")],
                leftCount: 8,
                rightCount: 8,
                isSelfTurn: true,
                hitFeatures: ["亮黄橙出牌键"]
            ),
            tracker: coldTracker,
            sourceKind: .appIntent
        )
        XCTAssertFalse(fResume.diagnostic.autoResetTriggered)
        XCTAssertEqual(fResume.decision, .acceptedAutoRegistered)
        XCTAssertEqual(coldTracker.unknownOutsideHandTotal, 16)

        // 10-minute pause still retains snapshot, > 15-minute idle cleans it.
        XCTAssertNotNil(
            SessionPersistence.load(from: sessionURL, maxIdleAgeSeconds: SessionPersistence.defaultMaxIdleAgeSeconds, now: savedSnap.savedAt.addingTimeInterval(10 * 60))
        )
        XCTAssertNil(
            SessionPersistence.load(from: sessionURL, maxIdleAgeSeconds: SessionPersistence.defaultMaxIdleAgeSeconds, now: savedSnap.savedAt.addingTimeInterval(16 * 60))
        )
    }

    // T_V093_2: 跳过结算直接换局（5/4/6 -> 17/17/17 与 20/17/17 + 同张数>=4张新牌）当帧清零并立刻扣新局手牌至 37 / 34
    @MainActor
    func testT_V093_2_SkippedSettlementThreeSeatReboundAndSubsetFourNewCards() {
        let tracker = GameTrackerState(roundId: "v093-r1")
        let pipeline = AutoFramePipeline(traceLogURL: nil)

        let r1Hand17: [CardRank] = [
            .two, .ace, .king, .queen, .jack, .ten, .nine, .eight, .seven,
            .six, .five, .four, .three, .three, .four, .five, .six,
        ]
        _ = pipeline.processReport(
            makeReport(label: "r1_open", hand: r1Hand17.map { Optional($0) }, leftCount: 20, rightCount: 17),
            tracker: tracker,
            sourceKind: .appIntent
        )
        // Endgame: self 5 cards, left 4 cards, right 6 cards (no settlement screenshot at all!).
        let r1End5: [CardRank] = [.two, .ace, .king, .queen, .jack]
        _ = pipeline.processReport(
            makeReport(
                label: "r1_endgame_5_4_6",
                hand: r1End5.map { Optional($0) },
                tablePlays: [
                    seatPlay(.left, [.ten, .ten, .nine, .eight, .seven, .six], tag: "endL"),
                    seatPlay(.right, [.five, .four, .three, .three, .six, .five], tag: "endR"),
                ],
                leftCount: 4,
                rightCount: 6
            ),
            tracker: tracker,
            sourceKind: .appIntent
        )
        _ = pipeline.processReport(
            makeReport(
                label: "r1_endgame_5_4_6_confirm2",
                hand: r1End5.map { Optional($0) },
                tablePlays: [],
                leftCount: 4,
                rightCount: 6
            ),
            tracker: tracker,
            sourceKind: .appIntent
        )
        XCTAssertEqual(tracker.knownHandTotal, 5)
        XCTAssertEqual(pipeline.roundBaseline.validSelfCount, 5)

        // Immediately jump to Round 2 opening 17/17/17 without settlement banner -> same frame must reset & deduct 17 -> 37!
        let r2Hand17: [CardRank] = [
            .bigJoker, .smallJoker, .two, .two, .ace, .ace, .king, .queen, .jack,
            .ten, .nine, .eight, .seven, .six, .five, .four, .three,
        ]
        let fR2 = pipeline.processReport(
            makeReport(label: "r2_skip_settlement_17", hand: r2Hand17.map { Optional($0) }, leftCount: 17, rightCount: 17),
            tracker: tracker,
            sourceKind: .appIntent
        )
        XCTAssertTrue(fR2.diagnostic.autoResetTriggered)
        XCTAssertEqual(fR2.decision, .acceptedAutoRegistered)
        XCTAssertEqual(tracker.roundSequence, 2)
        XCTAssertEqual(tracker.knownHandTotal, 17)
        XCTAssertEqual(tracker.unknownOutsideHandTotal, 37)
        XCTAssertTrue(tracker.verifyFiveViewConservation())

        // Simulate endgame 12 cards followed immediately by a completely new 12-card hand (>= 4 new cards absent from baseline).
        let r2Mid12 = Array(r2Hand17.dropFirst(5))
        _ = pipeline.processReport(
            makeReport(label: "r2_mid_12_frame1", hand: r2Mid12.map { Optional($0) }, leftCount: 12, rightCount: 12),
            tracker: tracker,
            sourceKind: .appIntent
        )
        _ = pipeline.processReport(
            makeReport(label: "r2_mid_12", hand: r2Mid12.map { Optional($0) }, leftCount: 12, rightCount: 12),
            tracker: tracker,
            sourceKind: .appIntent
        )
        XCTAssertEqual(tracker.knownHandTotal, 12)

        let r3SameCountDifferent12: [CardRank] = [
            .two, .two, .ace, .ace, .king, .king, .queen, .queen, .jack, .jack, .ten, .ten,
        ]
        let fR3SameCount = pipeline.processReport(
            makeReport(label: "r3_same_count_12_brand_new", hand: r3SameCountDifferent12.map { Optional($0) }, leftCount: nil, rightCount: nil),
            tracker: tracker,
            sourceKind: .appIntent
        )
        XCTAssertTrue(fR3SameCount.diagnostic.autoResetTriggered)
        XCTAssertEqual(tracker.roundSequence, 3)
        XCTAssertEqual(tracker.knownHandTotal, 12)

        // Jump from round 3 endgame directly to Landlord 20-card opening (20/17/17) -> immediate outside unknown == 34!
        let r4Landlord20: [CardRank] = [
            .bigJoker, .two, .two, .ace, .ace, .king, .king, .queen, .queen, .jack,
            .ten, .ten, .nine, .nine, .eight, .seven, .six, .five, .four, .three,
        ]
        let fR4 = pipeline.processReport(
            makeReport(label: "r4_landlord_20", hand: r4Landlord20.map { Optional($0) }, leftCount: 17, rightCount: 17),
            tracker: tracker,
            sourceKind: .appIntent
        )
        XCTAssertTrue(fR4.diagnostic.autoResetTriggered)
        XCTAssertEqual(tracker.roundSequence, 4)
        XCTAssertEqual(tracker.knownHandTotal, 20)
        XCTAssertEqual(tracker.unknownOutsideHandTotal, 34)
    }

    // T_V093_3: 抢地主 17->20 合法放行 + 特效遮挡手牌骤降 >8 不误重置 + 本地日志自动滚动仅保留最近 3 局
    @MainActor
    func testT_V093_3_KittyPickupGuardSteepDropOcclusionGuardAnd3RoundTraceRetention() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("v093-t3-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let traceURL = tempDir.appendingPathComponent("decision_trace.jsonl")

        let tracker = GameTrackerState(roundId: "v093-kitty-r1")
        let pipeline = AutoFramePipeline(traceLogURL: traceURL)

        let init17: [CardRank] = [
            .two, .ace, .king, .queen, .jack, .ten, .ten, .nine, .eight,
            .seven, .six, .five, .four, .four, .three, .three, .smallJoker,
        ]
        _ = pipeline.processReport(
            makeReport(label: "open_17", hand: init17.map { Optional($0) }, leftCount: 17, rightCount: 17),
            tracker: tracker,
            sourceKind: .appIntent
        )
        XCTAssertEqual(tracker.unknownOutsideHandTotal, 37)

        // Legitimate landlord 17 -> 20 (+3 kitty) MUST NOT trigger new round reset!
        let hand20 = init17 + [.bigJoker, .king, .eight]
        let fKitty = pipeline.processReport(
            makeReport(label: "kitty_17_to_20", hand: hand20.map { Optional($0) }, leftCount: 17, rightCount: 17),
            tracker: tracker,
            sourceKind: .appIntent
        )
        XCTAssertFalse(fKitty.diagnostic.autoResetTriggered)
        XCTAssertEqual(tracker.roundSequence, 1)
        XCTAssertEqual(tracker.knownHandTotal, 20)
        XCTAssertEqual(tracker.unknownOutsideHandTotal, 34)

        // Advance hand cleanly down to 14 cards (valid subset drop of 6 cards across 2 clean frames).
        let mid14 = Array(hand20.dropLast(6))
        _ = pipeline.processReport(
            makeReport(label: "mid_14_frame1", hand: mid14.map { Optional($0) }, leftCount: 15, rightCount: 14),
            tracker: tracker,
            sourceKind: .appIntent
        )
        _ = pipeline.processReport(
            makeReport(label: "mid_14", hand: mid14.map { Optional($0) }, leftCount: 15, rightCount: 14),
            tracker: tracker,
            sourceKind: .appIntent
        )
        XCTAssertEqual(tracker.knownHandTotal, 14)
        XCTAssertEqual(pipeline.roundBaseline.validSelfCount, 14)

        // Single-frame bomb animation occludes hand glyphs so only 4 cards are read (drop = 10 > 8, no matching self table play).
        // Must preserve baseline = 14, preserve knownHandTotal = 14, and NEVER reset!
        let occluded4 = Array(mid14.prefix(4))
        let fOccluded = pipeline.processReport(
            makeReport(label: "bomb_occluded_4", hand: occluded4.map { Optional($0) }, leftCount: 15, rightCount: 14),
            tracker: tracker,
            sourceKind: .appIntent
        )
        XCTAssertEqual(fOccluded.decision, .anomalyRejected)
        XCTAssertFalse(fOccluded.diagnostic.autoResetTriggered)
        XCTAssertEqual(tracker.knownHandTotal, 14)
        XCTAssertEqual(pipeline.roundBaseline.validSelfCount, 14)

        // Next clean frame restores all 14 cards with zero loss.
        let fRecovered = pipeline.processReport(
            makeReport(
                label: "recovered_14",
                hand: mid14.map { Optional($0) },
                leftCount: 15,
                rightCount: 14,
                isSelfTurn: true,
                hitFeatures: ["亮绿提示键"]
            ),
            tracker: tracker,
            sourceKind: .appIntent
        )
        XCTAssertFalse(fRecovered.diagnostic.autoResetTriggered)
        XCTAssertEqual(tracker.knownHandTotal, 14)

        // Write 4 additional rounds so logger receives 5 distinct rounds total -> rolling cap keeps ONLY last 3 rounds!
        for roundIdx in 2...5 {
            tracker.startNewRound(archiveReason: "roll-test-\(roundIdx)", newRoundId: "v093-roll-\(roundIdx)")
            pipeline.resetPipelineHistory()
            let rHand = [CardRank.two, .ace, .king, .queen, .jack, .ten, .nine, .eight, .seven, .six, .five, .four, .three, .three, .four, .five, .six]
            _ = pipeline.processReport(
                makeReport(
                    label: "roll_\(roundIdx)",
                    hand: rHand.map { Optional($0) },
                    leftCount: 17,
                    rightCount: 17,
                    isSelfTurn: true,
                    isFreeLead: true,
                    hitFeatures: ["居中双键自由先手"]
                ),
                tracker: tracker,
                sourceKind: .appIntent
            )
        }

        // All 5 recent rounds fall inside the 10-minute rolling window and remain intact.
        let persisted = DecisionTraceLogger.loadAll(from: traceURL)
        let retainedRounds = Set(persisted.map(\.roundSequence))
        XCTAssertEqual(retainedRounds, Set([1, 2, 3, 4, 5]))
        let plain = DecisionTraceLogger.formatPlainText(records: persisted)
        XCTAssertTrue(plain.contains("三家[己/左/右]="))
        XCTAssertTrue(plain.contains("自由先手[居中双键自由先手]"))
    }

    // T_V093_4: 多特征并行兜底（未选牌灰键 / 选牌亮黄键 / 2键居中自由先手 / 仅己方倒计时闹钟）100% 触发斗零推理
    @MainActor
    func testT_V093_4_MultiFeatureSelfTurnDetectionAcrossFourLayouts() async throws {
        let root = projectRootURL()
        let metaURL = root.appendingPathComponent("ios/DoudizhuCounter/Resources/known_layout_v1_meta.json")
        let binURL = root.appendingPathComponent("ios/DoudizhuCounter/Resources/known_layout_v1.bin")
        let bank = try TemplateBank(metaURL: metaURL, binURL: binURL)
        let recognizer = KnownLayoutCardRecognizer(templateBank: bank)

        // Scenario A: Standard 3-button layout with unselected GRAY "出牌" button (plus left "不出" & hint)
        var bytesGray = makeGreenTableBuffer()
        paintRect(in: &bytesGray, x0: 610, y0: 515, w: 320, h: 75, bgr: (165, 118, 98))   // dim blue 不出
        paintRect(in: &bytesGray, x0: 1210, y0: 515, w: 310, h: 75, bgr: (100, 148, 78))  // green 提示
        paintRect(in: &bytesGray, x0: 1610, y0: 515, w: 320, h: 75, bgr: (140, 140, 140)) // GRAY 未选牌出牌
        let repGray = try recognizer.buildReport(
            from: BGRImageBuffer(width: 2556, height: 1179, bytes: bytesGray),
            sourceLabel: "synth_gray_play"
        )
        XCTAssertTrue(repGray.isSelfActionTurnVisible, "Gray unselected play button must trigger self turn")
        XCTAssertTrue(repGray.selfTurnHitFeatures.contains("灰色出牌键"))

        // Scenario B: Standard follow layout with raised cards & bright YELLOW "出牌" button
        var bytesYellow = makeGreenTableBuffer()
        paintRect(in: &bytesYellow, x0: 610, y0: 515, w: 320, h: 75, bgr: (220, 140, 70))  // bright blue 不出
        paintRect(in: &bytesYellow, x0: 1210, y0: 515, w: 310, h: 75, bgr: (95, 155, 72))  // green 提示
        paintRect(in: &bytesYellow, x0: 1610, y0: 515, w: 320, h: 75, bgr: (40, 190, 240)) // YELLOW 已选牌出牌
        let repYellow = try recognizer.buildReport(
            from: BGRImageBuffer(width: 2556, height: 1179, bytes: bytesYellow),
            sourceLabel: "synth_yellow_play"
        )
        XCTAssertTrue(repYellow.isSelfActionTurnVisible, "Yellow selected play button must trigger self turn")
        XCTAssertTrue(repYellow.selfTurnHitFeatures.contains("亮黄橙出牌键"))

        // Scenario C: 2-button shifted centered free-lead layout (NO left 不出; centered BLUE hint + yellow/gray play)
        var bytesCentered = makeGreenTableBuffer()
        paintRect(in: &bytesCentered, x0: 840, y0: 515, w: 320, h: 75, bgr: (215, 155, 70)) // centered BLUE 提示
        paintRect(in: &bytesCentered, x0: 1380, y0: 515, w: 320, h: 75, bgr: (142, 142, 142)) // centered GRAY 出牌
        let repCentered = try recognizer.buildReport(
            from: BGRImageBuffer(width: 2556, height: 1179, bytes: bytesCentered),
            sourceLabel: "synth_centered_2btn"
        )
        XCTAssertTrue(repCentered.isSelfActionTurnVisible, "2-button centered layout must trigger self turn")
        XCTAssertTrue(repCentered.isFreeLeadTurn, "2-button layout with no 不出 must set isFreeLeadTurn=true")
        XCTAssertTrue(repCentered.selfTurnHitFeatures.contains("居中双键自由先手"))

        // Scenario D: Only self countdown digits / gold alarm clock icon exposed (buttons occluded)
        var bytesClock = makeGreenTableBuffer()
        paintRect(in: &bytesClock, x0: 1210, y0: 505, w: 80, h: 70, bgr: (50, 185, 225))  // gold alarm ring
        paintRect(in: &bytesClock, x0: 1235, y0: 525, w: 28, h: 32, bgr: (242, 242, 242)) // crisp white digits
        let repClock = try recognizer.buildReport(
            from: BGRImageBuffer(width: 2556, height: 1179, bytes: bytesClock),
            sourceLabel: "synth_clock_only"
        )
        XCTAssertTrue(repClock.isSelfActionTurnVisible, "Self alarm clock fallback must trigger self turn")
        XCTAssertTrue(repClock.selfTurnHitFeatures.contains("己方倒计时闹钟"))

        // Feed all 4 recognized turn states into AutoFramePipeline and verify DouZero computes a valid move every time!
        let landlordOpening20: [CardRank] = [
            .bigJoker, .two, .ace, .ace, .king, .queen, .jack, .ten, .nine, .eight,
            .seven, .six, .five, .four, .three, .three, .king, .queen, .five, .four,
        ]
        for (idx, recogn) in [repGray, repYellow, repCentered, repClock].enumerated() {
            let tracker = GameTrackerState(roundId: "v093-turn-\(idx)")
            let pipe = AutoFramePipeline(traceLogURL: nil)
            pipe.setDouZeroEnabled(true)
            let synth = makeReport(
                label: "e2e_turn_\(idx)",
                hand: landlordOpening20.map { Optional($0) },
                leftCount: 17,
                rightCount: 17,
                isBidding: recogn.isBiddingOrDoublingStage,
                isSelfTurn: recogn.isSelfActionTurnVisible,
                isFreeLead: recogn.isFreeLeadTurn,
                isCannotBeat: recogn.isCannotBeatVisible,
                hitFeatures: recogn.selfTurnHitFeatures
            )
            _ = pipe.processReport(synth, tracker: tracker, sourceKind: .appIntent)
            await pipe.waitForPendingInferenceForTesting()
            let rec = try XCTUnwrap(pipe.currentRecommendation, "Scenario \(idx) failed to trigger DouZero recommendation")
            XCTAssertFalse(rec.primaryLabel.isEmpty)
        }
    }

    // T_V093_5: 对局中隐藏画中画 -> 后台继续走 3 轮截屏并落盘 -> 恢复画中画余牌严格对齐、零重置、零漏扣
    @MainActor
    func testT_V093_5_PiPSilentHideBackgroundCountingAndRestoreAlignment() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("v093-t5-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let sessionURL = tempDir.appendingPathComponent("active_session.json")

        let bridge = V093MockPiPBridge()
        let lifecycle = PiPLifecycleController(bridge: bridge)
        let timer = AutoCaptureTimerManager()
        var stopNotificationCount = 0
        lifecycle.onSessionDidStop = {
            stopNotificationCount += 1
            timer.stopToIdle()
        }

        let tracker = GameTrackerState(roundId: "v093-hide-restore")
        let pipeline = AutoFramePipeline(traceLogURL: nil)
        pipeline.setDouZeroEnabled(true)

        let open20: [CardRank] = [
            .bigJoker, .two, .two, .ace, .ace, .king, .king, .queen, .queen, .jack,
            .ten, .ten, .nine, .eight, .seven, .six, .five, .four, .three, .three,
        ]
        _ = pipeline.processReport(
            makeReport(label: "open_20", hand: open20.map { Optional($0) }, leftCount: 17, rightCount: 17, isSelfTurn: true, isFreeLead: true),
            tracker: tracker,
            sourceKind: .appIntent
        )
        XCTAssertEqual(tracker.unknownOutsideHandTotal, 34)

        // Start PiP & 135s capture countdown
        timer.startSession(durationSeconds: 135, now: Date(), enableTimer: false)
        lifecycle.start()
        lifecycle.handleSystemDidStartPictureInPicture()
        XCTAssertTrue(lifecycle.isActive)
        XCTAssertTrue(lifecycle.isUserArmed)

        // User single-taps AssistiveTouch -> "隐藏画中画" (silent background hide preserving session)
        lifecycle.hideTemporarilyForShortcut()
        XCTAssertFalse(lifecycle.isActive)
        XCTAssertFalse(lifecycle.isUserArmed)
        XCTAssertTrue(lifecycle.isHiddenByUser)
        XCTAssertFalse(bridge.bridgeCanStartAutomaticallyFromInline)
        XCTAssertEqual(stopNotificationCount, 0, "Silent hide MUST NOT kill timer or monitoring session")
        XCTAssertEqual(timer.phase, .running)

        // Verify background notifications during hidden phase NEVER push frames or resurrect PiP
        let bgBefore = bridge.backgroundPushCount
        lifecycle.handleAppDidEnterBackground()
        XCTAssertEqual(bridge.backgroundPushCount, bgBefore)

        // While hidden, run 3 rounds of screenshot captures & persist continuously
        let afterSelf33 = Array(open20.dropLast(2)) // self plays 3,3
        _ = pipeline.processReport(
            makeReport(
                label: "hidden_round1_self33",
                hand: afterSelf33.map { Optional($0) },
                tablePlays: [seatPlay(.selfSeat, [.three, .three], tag: "h1")],
                leftCount: 17,
                rightCount: 17
            ),
            tracker: tracker,
            sourceKind: .appIntent
        )
        try SessionPersistence.save(pipeline.makeCombinedSnapshot(tracker: tracker), to: sessionURL)

        _ = pipeline.processReport(
            makeReport(
                label: "hidden_round2_right77",
                hand: afterSelf33.map { Optional($0) },
                tablePlays: [seatPlay(.right, [.seven, .seven], tag: "h2")],
                leftCount: 17,
                rightCount: 15
            ),
            tracker: tracker,
            sourceKind: .appIntent
        )
        try SessionPersistence.save(pipeline.makeCombinedSnapshot(tracker: tracker), to: sessionURL)

        let fHidden3 = pipeline.processReport(
            makeReport(
                label: "hidden_round3_leftJJ",
                hand: afterSelf33.map { Optional($0) },
                tablePlays: [seatPlay(.left, [.jack, .jack], tag: "h3")],
                leftCount: 15,
                rightCount: 15,
                isSelfTurn: true,
                hitFeatures: ["灰色出牌键"]
            ),
            tracker: tracker,
            sourceKind: .appIntent
        )
        await pipeline.waitForPendingInferenceForTesting()
        try SessionPersistence.save(pipeline.makeCombinedSnapshot(tracker: tracker), to: sessionURL)

        XCTAssertFalse(fHidden3.diagnostic.autoResetTriggered)
        XCTAssertEqual(tracker.unknownOutsideHandTotal, 30, "Hidden phase must strictly count right(2)+left(2): 34 -> 30")
        XCTAssertEqual(tracker.unknownOutsideHand[.seven], 1)
        XCTAssertEqual(tracker.unknownOutsideHand[.jack], 1)

        // User single-taps AssistiveTouch again -> "启动画中画": restore snapshot & re-arm PiP
        let snapAfterHide = try XCTUnwrap(SessionPersistence.load(from: sessionURL))
        let restoredTracker = GameTrackerState()
        XCTAssertTrue(restoredTracker.restore(from: snapAfterHide))
        let restoredPipeline = AutoFramePipeline(traceLogURL: nil)
        restoredPipeline.restorePipelineRuntimeState(from: snapAfterHide.pipelineState, tracker: restoredTracker)

        lifecycle.start()
        lifecycle.handleSystemDidStartPictureInPicture()
        XCTAssertTrue(lifecycle.isActive)
        XCTAssertEqual(restoredTracker.unknownOutsideHandTotal, 30)
        XCTAssertEqual(restoredTracker.unknownOutsideHand[.seven], 1)
        XCTAssertEqual(restoredTracker.unknownOutsideHand[.jack], 1)
        XCTAssertNotNil(restoredPipeline.currentRecommendation)
    }
}
