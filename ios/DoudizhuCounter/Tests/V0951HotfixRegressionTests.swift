//
// V0951HotfixRegressionTests.swift
// DoudizhuCounterCoreTests (Alpha v0.9.5.1 - Phantom pause eradication, true PiP stop & audio preserve, zero-hand guard)
//
import Foundation
import XCTest
@testable import DoudizhuCounterCore

@MainActor
private final class V0951MockAudioRouteInspector: AudioRouteInspecting {
    var onRouteChanged: (([AudioOutputPortKind]) -> Void)?
    var currentOutputPorts: [AudioOutputPortKind]

    init(ports: [AudioOutputPortKind]) {
        self.currentOutputPorts = ports
    }
}

@MainActor
private final class V0951MockSpeechSynthesizer: SpeechSynthesizing {
    private(set) var isSpeaking: Bool = false
    private(set) var spokenTexts: [String] = []
    private(set) var stopCallCount: Int = 0

    func speak(text: String, rate: Float) {
        isSpeaking = true
        spokenTexts.append(text)
    }

    func stopSpeakingImmediately() {
        stopCallCount += 1
        isSpeaking = false
    }
}

@MainActor
private final class V0951MockPiPLifecycleBridge: PiPLifecycleBridge {
    var bridgeIsPictureInPictureActive: Bool = false
    var bridgeCanStartAutomaticallyFromInline: Bool = false
    private(set) var startCount: Int = 0
    private(set) var stopCount: Int = 0
    private(set) var flushCount: Int = 0
    private(set) var audioActiveCount: Int = 0
    private(set) var audioDeactivateCount: Int = 0
    private(set) var backgroundPushCount: Int = 0

    func bridgeSetAudioSessionActive(_ active: Bool) {
        if active {
            audioActiveCount += 1
        } else {
            audioDeactivateCount += 1
        }
    }

    func bridgeInvalidatePlaybackState() {}

    func bridgeStartPictureInPicture() {
        startCount += 1
        bridgeIsPictureInPictureActive = true
    }

    func bridgeStopPictureInPicture() {
        stopCount += 1
        bridgeIsPictureInPictureActive = false
    }

    func bridgeFlushAndRemoveDisplayImage() {
        flushCount += 1
    }

    func bridgeEnqueueBoardFrame() {
        backgroundPushCount += 1
    }

    func bridgeSetKeepaliveTimerActive(_ active: Bool) {}
}

final class V0951HotfixRegressionTests: XCTestCase {
    private func makeReport(
        label: String,
        hand: [CardRank?],
        tablePlays: [TableSeatPlay] = [],
        tableStatusOverride: String? = nil,
        leftCount: Int?,
        rightCount: Int?,
        isSelfTurn: Bool = false,
        isFreeLead: Bool = false,
        hitFeatures: [String] = []
    ) -> ScreenshotRecognitionReport {
        let readings = hand.enumerated().map { idx, rank in
            RecognizedCardReading(
                id: UUID(),
                rank: rank,
                count: 1,
                box: IntRect(x: 140 + idx * 75, y: 740, width: 65, height: 110),
                confidence: 0.96,
                margin: 0.28,
                gameRegion: .hand,
                sourceLabel: label,
                recognizedAt: Date(),
                status: rank == nil ? .reviewRequired : .confirmed,
                anomalyNote: nil
            )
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
            leftCountConfidence: leftCount == nil ? nil : 0.98,
            rightCountConfidence: rightCount == nil ? nil : 0.98,
            publicKittyDetected: [],
            normalized: false,
            imageWidth: 2556,
            imageHeight: 1179,
            sourceLabel: label,
            recognizedAt: Date(),
            processingTimeMs: 12.0,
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
            fingerprint: "\(seat.rawValue)-\(tag)",
            minConfidence: 0.96,
            minMargin: 0.25
        )
    }

    // T_V0951_1: 清理历史/遗留暂停脏键；计算器切后台回锁与一键回锁绝不阻塞识图记牌、斗零推理与蓝牙耳机播报
    @MainActor
    func testT_V0951_1_CalculatorLockAndLegacyPauseCleanupNeverPauseCountingDouZeroOrVoice() async throws {
        let suite = "v0951.nopause.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }

        for key in AutoFramePipeline.legacyPauseUserDefaultsKeys {
            defaults.set(true, forKey: key)
        }

        let mockRoute = V0951MockAudioRouteInspector(ports: [.bluetoothA2DP])
        let mockSynth = V0951MockSpeechSynthesizer()
        let voice = VoiceAdvisorEngine(routeInspector: mockRoute, synthesizer: mockSynth)

        let tracker = GameTrackerState(roundId: "v0951-no-pause")
        let pipeline = AutoFramePipeline(
            traceLogURL: nil,
            preferencesDefaults: defaults,
            voiceAdvisor: voice
        )
        pipeline.setDouZeroEnabled(true)
        pipeline.setAdvisorOutputMode(.earpieceOnly)

        XCTAssertFalse(pipeline.isPaused, "Pipeline must initialize unpaused even when legacy defaults are dirty")
        for key in AutoFramePipeline.legacyPauseUserDefaultsKeys {
            XCTAssertNil(defaults.object(forKey: key), "Legacy pause key \(key) must be removed on init")
        }

        let calc = CalculatorEngine(defaults: defaults)
        calc.handleAppDidEnterBackground()
        calc.lockImmediately()
        XCTAssertFalse(calc.isUnlocked)

        let hand17: [CardRank] = [
            .bigJoker, .two, .ace, .king, .queen, .queen, .jack, .ten, .nine,
            .eight, .seven, .six, .five, .four, .four, .three, .three,
        ]
        let f1 = pipeline.processReport(
            makeReport(label: "deal17", hand: hand17.map { Optional($0) }, leftCount: 20, rightCount: 17),
            tracker: tracker,
            sourceKind: .appIntent
        )
        XCTAssertNotEqual(f1.decision, .pausedSkipped)
        XCTAssertEqual(tracker.unknownOutsideHandTotal, 37)

        // Simulate background lock again between frames
        calc.handleAppDidEnterBackground()
        let f2 = pipeline.processReport(
            makeReport(
                label: "left_play_A_self_turn",
                hand: hand17.map { Optional($0) },
                tablePlays: [seatPlay(.left, [.ace], tag: "l1")],
                leftCount: 19,
                rightCount: 17,
                isSelfTurn: true,
                hitFeatures: ["白色不要", "白色提示"]
            ),
            tracker: tracker,
            sourceKind: .appIntent
        )
        await pipeline.waitForPendingInferenceForTesting()

        XCTAssertNotEqual(f2.decision, .pausedSkipped)
        XCTAssertEqual(tracker.unknownOutsideHandTotal, 36)
        XCTAssertEqual(tracker.unknownOutsideHand[.ace], 2)
        XCTAssertNotNil(pipeline.currentRecommendation)
        XCTAssertEqual(mockSynth.spokenTexts.count, 1)
    }

    // T_V0951_2: 点小白点隐藏画中画无条件调用 stopPictureInPicture() 且不刷空黑框，保留音频会话与后台纯听计数/语音
    @MainActor
    func testT_V0951_2_PiPHideTrulyStopsPiPWithoutBlackBoxFlushAndPreservesBackgroundCountingAndVoice() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("v0951-t2-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let traceURL = tempDir.appendingPathComponent("trace.jsonl")

        let bridge = V0951MockPiPLifecycleBridge()
        let lifecycle = PiPLifecycleController(bridge: bridge)
        let timer = AutoCaptureTimerManager()
        var sessionStopCallbacks = 0
        lifecycle.onSessionDidStop = {
            sessionStopCallbacks += 1
            timer.stopToIdle()
        }

        // Case A: PiP active -> silent hide must call stopPictureInPicture() with 0 black-box flushes & preserve audio session
        timer.startSession(durationSeconds: 135, now: Date(), enableTimer: false)
        lifecycle.start()
        lifecycle.handleSystemDidStartPictureInPicture()
        XCTAssertTrue(bridge.bridgeIsPictureInPictureActive)

        lifecycle.hideTemporarilyForShortcut(preserveAudioForVoice: true)
        XCTAssertEqual(bridge.stopCount, 1, "hideTemporarilyForShortcut MUST unconditionally invoke stopPictureInPicture()")
        XCTAssertEqual(bridge.flushCount, 0, "Must NEVER flush displayLayer into a blank black box on Shortcut hide")
        XCTAssertFalse(bridge.bridgeIsPictureInPictureActive)
        XCTAssertFalse(bridge.bridgeCanStartAutomaticallyFromInline)
        XCTAssertTrue(lifecycle.isHiddenByUser)
        XCTAssertTrue(lifecycle.isAudioSessionActive, "Must keep AVAudioSession active for earpiece voice")
        XCTAssertEqual(bridge.audioDeactivateCount, 0)

        // Asynchronous system didStop callback after stopPictureInPicture() must NOT kill timer or deactivate audio
        lifecycle.handleSystemDidStopPictureInPicture()
        XCTAssertEqual(sessionStopCallbacks, 0)
        XCTAssertEqual(timer.phase, .running)
        XCTAssertEqual(bridge.audioDeactivateCount, 0)

        // Case B: Transitional start before didStart sets isPictureInPictureActive=true -> hide must STILL call stopPictureInPicture()
        lifecycle.start()
        bridge.bridgeIsPictureInPictureActive = false
        lifecycle.hideTemporarilyForShortcut(preserveAudioForVoice: true)
        XCTAssertEqual(bridge.stopCount, 2, "Even in transitional states, hide MUST invoke stopPictureInPicture()")
        XCTAssertEqual(bridge.flushCount, 0)

        // Background counting + DouZero + earpiece voice + forensic trace continue seamlessly while PiP is hidden
        let mockRoute = V0951MockAudioRouteInspector(ports: [.bluetoothA2DP])
        let mockSynth = V0951MockSpeechSynthesizer()
        let voice = VoiceAdvisorEngine(routeInspector: mockRoute, synthesizer: mockSynth)
        let tracker = GameTrackerState(roundId: "v0951-hidden-listen")
        let pipeline = AutoFramePipeline(traceLogURL: traceURL, voiceAdvisor: voice)
        pipeline.setDouZeroEnabled(true)
        pipeline.setAdvisorOutputMode(.earpieceOnly)
        pipeline.pipStatusTextProvider = { "已彻底关闭(后台纯听模式运行中)" }

        let hand17: [CardRank] = [
            .two, .ace, .ace, .king, .queen, .jack, .ten, .ten, .nine,
            .eight, .seven, .six, .five, .four, .three, .three, .three,
        ]
        _ = pipeline.processReport(
            makeReport(label: "bg_open17", hand: hand17.map { Optional($0) }, leftCount: 17, rightCount: 20),
            tracker: tracker,
            sourceKind: .appIntent
        )
        let fRightQ = pipeline.processReport(
            makeReport(
                label: "bg_right_Q_self_turn",
                hand: hand17.map { Optional($0) },
                tablePlays: [seatPlay(.right, [.queen], tag: "r1")],
                leftCount: 17,
                rightCount: 19,
                isSelfTurn: true,
                hitFeatures: ["白色不要", "白色提示"]
            ),
            tracker: tracker,
            sourceKind: .appIntent
        )
        await pipeline.waitForPendingInferenceForTesting()
        pipeline.recordPiPHiddenBackgroundNotice(tracker: tracker)

        XCTAssertNotEqual(fRightQ.decision, .pausedSkipped)
        XCTAssertEqual(tracker.unknownOutsideHandTotal, 36)
        XCTAssertEqual(tracker.unknownOutsideHand[.queen], 2)
        XCTAssertNotNil(pipeline.currentRecommendation)
        XCTAssertEqual(mockSynth.spokenTexts.count, 1)

        let exported = DecisionTraceLogger.exportRecent10MinutesText(from: traceURL)
        XCTAssertTrue(exported.text.contains("输出=纯耳机"))
        XCTAssertTrue(exported.text.contains("PiP=已彻底关闭(后台纯听模式运行中)"))
    }

    // T_V0951_3: 己方手牌=0张结算帧必须强制 isSelfTurn=false、isFreeLead=false，彻底阻断斗零与语音播报
    @MainActor
    func testT_V0951_3_ZeroSelfHandSettlementFrameBlocksFreeLeadDouZeroAndVoice() async throws {
        let mockRoute = V0951MockAudioRouteInspector(ports: [.headphones])
        let mockSynth = V0951MockSpeechSynthesizer()
        let voice = VoiceAdvisorEngine(routeInspector: mockRoute, synthesizer: mockSynth)

        let tracker = GameTrackerState(roundId: "v0951-zero-hand")
        let pipeline = AutoFramePipeline(traceLogURL: nil, voiceAdvisor: voice)
        pipeline.setDouZeroEnabled(true)
        pipeline.setAdvisorOutputMode(.visualAndEarpiece)

        let hand17: [CardRank] = [
            .two, .ace, .king, .king, .queen, .jack, .ten, .nine, .eight,
            .seven, .six, .five, .four, .four, .three, .three, .three,
        ]
        _ = pipeline.processReport(
            makeReport(label: "open17", hand: hand17.map { Optional($0) }, leftCount: 20, rightCount: 17),
            tracker: tracker,
            sourceKind: .appIntent
        )
        _ = pipeline.processReport(
            makeReport(
                label: "turn1",
                hand: hand17.map { Optional($0) },
                tablePlays: [seatPlay(.left, [.ten], tag: "t1")],
                leftCount: 19,
                rightCount: 17,
                isSelfTurn: true,
                hitFeatures: ["白色不要", "白色提示"]
            ),
            tracker: tracker,
            sourceKind: .appIntent
        )
        await pipeline.waitForPendingInferenceForTesting()
        XCTAssertNotNil(pipeline.currentRecommendation)
        XCTAssertEqual(mockSynth.spokenTexts.count, 1)

        // Simulate post-game / settlement frame where 0 self cards exist, even if UI signals fake grey play button
        let outZero = pipeline.processReport(
            makeReport(
                label: "settlement_0_cards",
                hand: [],
                tablePlays: [],
                tableStatusOverride: "empty",
                leftCount: 19,
                rightCount: 17,
                isSelfTurn: true,
                isFreeLead: true,
                hitFeatures: ["灰色出牌键"]
            ),
            tracker: tracker,
            sourceKind: .appIntent
        )
        await pipeline.waitForPendingInferenceForTesting()

        XCTAssertEqual(outZero.diagnostic.isSelfActionTurn, false)
        XCTAssertEqual(outZero.diagnostic.isFreeLeadTurn, false)
        XCTAssertNil(outZero.diagnostic.turnStateHitFeatures)
        XCTAssertFalse(outZero.didTriggerVoiceEvaluation)
        XCTAssertNil(pipeline.currentRecommendation, "0-card settlement frame must clear DouZero recommendation")
        XCTAssertEqual(mockSynth.spokenTexts.count, 1, "0-card settlement frame must NEVER speak")
    }
}
