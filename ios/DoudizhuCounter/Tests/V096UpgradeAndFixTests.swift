//
// V096UpgradeAndFixTests.swift
// DoudizhuCounterCoreTests (v0.9.6 - 真 WP 蒙特卡洛叫牌 / 补扣时序前插 / 非我方回合与终局拦截 / 串行防撞锁与悬案同牌滞留 / xz_hash)
//
import Foundation
import XCTest
@testable import DoudizhuCounterCore

private struct V096BiddingGolden: Decodable {
    struct Case: Decodable {
        let case_id: String
        let title: String
        let hand17: [Int]
        let fingerprint: String
        let seed_hex: String
        let kitties: [[Int]]
        let sample_win_ref: [Double]
        let sample_win_bin: [Double]
        let p_hat_ref: Double
        let p_hat_bin: Double
        let tier: String
    }

    let samples: Int
    let ref_engine: String
    let cases: [Case]
}

private struct V096SceneHashGolden: Decodable {
    struct Move: Decodable {
        let seat: String
        let cards: [Int]
    }

    struct Case: Decodable {
        let scene_id: String
        let seat_to_pos: [String: String]
        let self_hand: [Int]
        let other_hand: [Int]
        let left_count: Int
        let right_count: Int
        let moves: [Move]
        let last_move: [Int]
        let xz_hash: String
    }

    let cases: [Case]
}

@MainActor
private final class V096MockRoute: AudioRouteInspecting {
    var onRouteChanged: (([AudioOutputPortKind]) -> Void)?
    var currentOutputPorts: [AudioOutputPortKind] = [.bluetoothA2DP]
}

@MainActor
private final class V096MockSynth: SpeechSynthesizing {
    private(set) var isSpeaking = false
    private(set) var spokenTexts: [String] = []

    func speak(text: String, rate: Float) {
        isSpeaking = true
        spokenTexts.append(text)
    }

    func stopSpeakingImmediately() {
        isSpeaking = false
    }
}

@MainActor
private final class V096GateProbe {
    var processed: [Int] = []
    var inFlight = 0
    var maxInFlight = 0

    func run(_ frame: Int) async {
        inFlight += 1
        maxInFlight = max(maxInFlight, inFlight)
        try? await Task.sleep(nanoseconds: 40_000_000)
        processed.append(frame)
        inFlight -= 1
    }
}

final class V096UpgradeAndFixTests: XCTestCase {
    // MARK: - Helpers

    private func fixtureURL(_ name: String) throws -> URL {
        #if SWIFT_PACKAGE
        if let url = Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures")
            ?? Bundle.module.url(forResource: name, withExtension: "json") {
            return url
        }
        #endif
        let fallback = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures")
            .appendingPathComponent("\(name).json")
        guard FileManager.default.isReadableFile(atPath: fallback.path) else {
            throw NSError(domain: "V096UpgradeAndFixTests", code: 1, userInfo: [NSLocalizedDescriptionKey: "Missing \(name).json"])
        }
        return fallback
    }

    private func rank(_ code: Int) -> CardRank {
        switch code {
        case 3: return .three
        case 4: return .four
        case 5: return .five
        case 6: return .six
        case 7: return .seven
        case 8: return .eight
        case 9: return .nine
        case 10: return .ten
        case 11: return .jack
        case 12: return .queen
        case 13: return .king
        case 14: return .ace
        case 17: return .two
        case 20: return .smallJoker
        default: return .bigJoker
        }
    }

    private func makeReport(
        label: String,
        hand: [CardRank],
        tablePlays: [TableSeatPlay] = [],
        leftCount: Int?,
        rightCount: Int?,
        isSelfTurn: Bool = false,
        isFreeLead: Bool = false
    ) -> ScreenshotRecognitionReport {
        let readings = hand.enumerated().map { idx, r in
            RecognizedCardReading(
                id: UUID(),
                rank: r,
                count: 1,
                box: IntRect(x: 140 + idx * 75, y: 740, width: 65, height: 110),
                confidence: 0.96,
                margin: 0.28,
                gameRegion: .hand,
                sourceLabel: label,
                recognizedAt: Date(),
                status: .confirmed,
                anomalyNote: nil
            )
        }
        let visible = tablePlays.filter { $0.status == "visible" && !$0.cards.isEmpty }
        let fp = visible.isEmpty ? nil : visible.map { "\($0.seat.rawValue):\($0.fingerprint ?? "")" }.joined(separator: "|")
        return ScreenshotRecognitionReport(
            engineVersion: "known-layout-v1-swift",
            readings: readings,
            handRanks: hand.map { Optional($0) },
            tableStatus: tablePlays.isEmpty ? "empty" : (visible.isEmpty ? "obscured" : "visible"),
            tableCards: visible.flatMap(\.cards),
            tableBox: visible.first?.box,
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
            selfTurnHitFeatures: isSelfTurn ? ["灰色出牌键"] : []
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

    private func remove(_ cards: [CardRank], from hand: [CardRank]) -> [CardRank] {
        var rest = hand
        for c in cards {
            if let i = rest.firstIndex(of: c) { rest.remove(at: i) }
        }
        return rest
    }

    /// 残局存档：己方(地主下家) 1 张 K；左家地主余 5；右家余 rightHand.count。
    @MainActor
    private func makeEndgame(rightHand: [CardRank], roundId: String) -> (GameTrackerState, AutoFramePipeline, V096MockSynth) {
        let selfHand: [CardRank] = [.king]
        let leftHand: [CardRank] = [.two, .two, .ace, .ten, .nine]
        var played = CardRank.initialCountMap()
        for c in selfHand + leftHand + rightHand { played[c, default: 0] -= 1 }
        let snapshot = GameTrackerSnapshot(
            formatVersion: SessionPersistence.formatVersion,
            appVersion: SessionPersistence.currentAppVersion,
            appBuild: SessionPersistence.currentAppBuild,
            savedAt: Date(),
            roundSequence: 3,
            roundId: roundId,
            phaseRaw: GamePhase.playing.rawValue,
            landlordRaw: PlayerSeat.left.rawValue,
            hasSelfHand: true,
            kittyMerged: false,
            knownHand: ["K": 1],
            publicKitty: [],
            playedCards: Dictionary(uniqueKeysWithValues: played.map { ($0.key.rawValue, $0.value) }),
            confirmedEventIds: [],
            consecutivePasses: 0,
            viewModeRaw: CountingViewMode.unknownOutsideHand.rawValue,
            playHistory: [DouZeroPlayRecord(seq: 1, seat: .left, cards: [.four, .four], timestamp: Date())],
            pipelineState: PipelineRuntimeSnapshot(
                liveSelfHand: ["K": 1],
                landlordSeat: .leftOpponent,
                landlordLockSource: .math20,
                exclusionLastValidLeft: 5,
                exclusionLastValidRight: rightHand.count,
                exclusionMinLeft: 5,
                exclusionMinRight: rightHand.count,
                exclusionFormalLatched: true
            )
        )
        let tracker = GameTrackerState(roundId: roundId)
        XCTAssertTrue(tracker.restore(from: snapshot))
        let synth = V096MockSynth()
        let voice = VoiceAdvisorEngine(routeInspector: V096MockRoute(), synthesizer: synth)
        let pipeline = AutoFramePipeline(traceLogURL: nil, voiceAdvisor: voice)
        pipeline.setDouZeroEnabled(true)
        pipeline.setAdvisorOutputMode(.earpieceOnly)
        pipeline.restorePipelineRuntimeState(from: snapshot.pipelineState, tracker: tracker)
        XCTAssertEqual(tracker.knownHandTotal, 1)
        XCTAssertEqual(tracker.unknownOutsideHandTotal, 5 + rightHand.count)
        return (tracker, pipeline, synth)
    }

    // MARK: - T_V096_1 真 WP 蒙特卡洛叫地主

    @MainActor
    func testT_V096_1_RealWPMonteCarloBiddingMatchesOfficialAndIsDeterministicAndCached() throws {
        let golden = try JSONDecoder().decode(V096BiddingGolden.self, from: Data(contentsOf: fixtureURL("v096_bidding_mc_golden")))
        XCTAssertEqual(golden.samples, DouZeroBiddingMonteCarloEvaluator.sampleCount)
        XCTAssertEqual(DouZeroPreferencesStore.defaultStyle, .balanced, "默认打牌模式必须是 WP(胜率优先)")
        XCTAssertEqual(DouZeroPreferencesStore.defaultStyle.targetModelFamily, "wp_resnet_fusion")

        let evaluator = DouZeroBiddingMonteCarloEvaluator(repository: .shared)
        var report: [String] = ["", "===== [V096 真WP蒙特卡洛叫牌] iOS vs 官方 \(golden.ref_engine) ====="]
        var p: [String: Double] = [:]
        var tiers: [String: DouZeroBiddingTier] = [:]

        for c in golden.cases {
            let hand = LegalMoveGenerator.countMap(from: c.hand17.map(rank))
            XCTAssertEqual(DouZeroBiddingMonteCarloEvaluator.fingerprint(hand17: hand), c.fingerprint)
            let first = try evaluator.evaluate(hand17: hand)
            XCTAssertFalse(first.fromCache)
            XCTAssertEqual(String(format: "%016llx", first.seed), c.seed_hex, "\(c.case_id) 种子必须与官方 Python 一致")
            XCTAssertEqual(first.kitties.map { $0.map(DouZeroBiddingMonteCarloEvaluator.envCode) }, c.kitties, "\(c.case_id) 25 组模拟底牌必须与官方 Python 逐组一致")
            XCTAssertEqual(first.sampleWinProbabilities.count, golden.samples)
            let diffVsRef = abs(first.meanWinProbability - c.p_hat_ref)
            XCTAssertLessThan(diffVsRef, 0.01, "\(c.case_id) iOS 期望胜率与官方偏差过大")
            let expectedTier = DouZeroBiddingTier.from(winProbability: c.p_hat_ref)
            XCTAssertEqual(first.tier, expectedTier, "\(c.case_id) 档位与 Python p_hat_ref 门槛不一致")

            let second = try evaluator.evaluate(hand17: hand)
            XCTAssertTrue(second.fromCache, "同一副起手牌第二次必须命中缓存")
            XCTAssertEqual(second.meanWinProbability, first.meanWinProbability, "同一副手牌重复评估必须 100% 确定一致")
            XCTAssertEqual(second.sampleWinProbabilities, first.sampleWinProbabilities)
            XCTAssertLessThan(second.elapsedMs, 5.0, "缓存命中耗时应接近 0ms")

            p[c.case_id] = first.meanWinProbability
            tiers[c.case_id] = first.tier
            report.append(String(format: "[%@] %@ iOS p_hat=%.2f%% 官方=%.2f%% |diff|=%.4f 档位=%@ 首次=%.1fms 缓存=%.3fms 样本[min=%.1f%% max=%.1f%%]",
                                 c.case_id, c.title, first.meanWinProbability * 100, c.p_hat_ref * 100, diffVsRef,
                                 first.tier.rawValue, first.elapsedMs, second.elapsedMs,
                                 first.minWinProbability * 100, first.maxWinProbability * 100))
        }
        print(report.joined(separator: "\n"))

        // 真实日志三副起手牌：局2 / 局3 不得再被误判为高胜率必抢；局5 含炸弹7+小王+2 为必抢。
        XCTAssertNotEqual(tiers["round2"], .mustGrab)
        XCTAssertNotEqual(tiers["round3"], .mustGrab)
        XCTAssertLessThan(p["round2"] ?? 1, DouZeroBiddingTier.grabThreshold)
        XCTAssertLessThan(p["round3"] ?? 1, DouZeroBiddingTier.callThreshold)
        XCTAssertEqual(tiers["round5"], .mustGrab)

        // 三档阈值边界（v2.0.1: >=0.68 抢地主; 0.50..<0.68 可叫(不抢); <0.50 不叫）
        XCTAssertEqual(DouZeroBiddingTier.from(winProbability: 0.4999), .pass)
        XCTAssertEqual(DouZeroBiddingTier.from(winProbability: 0.50), .callNoGrab)
        XCTAssertEqual(DouZeroBiddingTier.from(winProbability: 0.6799), .callNoGrab)
        XCTAssertEqual(DouZeroBiddingTier.from(winProbability: 0.68), .mustGrab)

        // 决策引擎：与风格无关一律 WP 蒙特卡洛；审计、PiP 文案与语音文案三档区分
        let engine = DouZeroDecisionEngine(provider: DouZeroRealNeuralPolicyProvider.shared)
        let round5 = try XCTUnwrap(golden.cases.first { $0.case_id == "round5" })
        let hand5 = LegalMoveGenerator.countMap(from: round5.hand17.map(rank))
        let recWP = try XCTUnwrap(engine.recommendBidding(selfHand: hand5, style: .balanced))
        let recADP = try XCTUnwrap(engine.recommendBidding(selfHand: hand5, style: .aggressive))
        XCTAssertEqual(recWP.primaryLabel, "抢地主")
        XCTAssertEqual(recADP.primaryLabel, recWP.primaryLabel)
        XCTAssertEqual(recADP.winProbability, recWP.winProbability, accuracy: 1e-12)
        XCTAssertEqual(recWP.biddingSummary?.samples, 25)
        XCTAssertTrue(recWP.decisionAudit?.modeLabel.contains("真WP蒙特卡洛") == true)
        XCTAssertEqual(VoiceAdvisorEngine.formatSpokenText(for: recWP), "抢地主")
        let callRec = DouZeroRecommendation(kind: .bidding, primaryLabel: "可叫(不抢)", winProbability: 0.6, style: .balanced,
                                            engineBadge: "t", candidateMovesCount: 25, recommendedCards: [], alternativeLabel: nil)
        XCTAssertEqual(VoiceAdvisorEngine.formatSpokenText(for: callRec), "可叫，不抢")
        XCTAssertEqual(DouZeroRightPanelFormatter.format(recommendation: callRec, style: .balanced, alertBanner: nil, isHardFuse: false).line1, "可叫")
    }

    // MARK: - T_V096_2 排除法补扣时间线前插

    @MainActor
    func testT_V096_2_ExclusionDeducedPriorPlayIsInsertedBeforeCurrentFramePlay() async throws {
        let tracker = GameTrackerState(roundId: "v096-r1-150835")
        let pipeline = AutoFramePipeline(traceLogURL: nil)
        pipeline.setDouZeroEnabled(true)

        // 局1：左家地主，我方 landlord_down。
        let hand17: [CardRank] = [.two, .ace, .king, .king, .king, .jack, .jack, .nine, .nine, .eight, .seven, .seven, .five, .five, .three, .three, .three]
        _ = pipeline.processReport(makeReport(label: "deal", hand: hand17, leftCount: 20, rightCount: 17), tracker: tracker, sourceKind: .appIntent)
        XCTAssertEqual(pipeline.landlordSeat, .leftOpponent)
        _ = pipeline.processReport(
            makeReport(label: "left_3", hand: hand17, tablePlays: [seatPlay(.left, [.three], tag: "l3")], leftCount: 19, rightCount: 17),
            tracker: tracker, sourceKind: .appIntent
        )
        let hand16 = remove([.eight], from: hand17)
        _ = pipeline.processReport(
            makeReport(label: "self_8", hand: hand16, tablePlays: [seatPlay(.selfSeat, [.eight], tag: "s8")], leftCount: 19, rightCount: 17),
            tracker: tracker, sourceKind: .appIntent
        )
        _ = pipeline.processReport(
            makeReport(label: "right_9", hand: hand16, tablePlays: [seatPlay(.right, [.nine], tag: "r9")], leftCount: 19, rightCount: 16),
            tracker: tracker, sourceKind: .appIntent
        )
        XCTAssertEqual(tracker.playHistory.map(\.seat), [.left, .selfSeat, .right])

        // 15:08:35：右家领出 4 4 5 5 6 6（漏拍），左家 8 8 7 7 6 6 管上，桌面只剩左家牌，轮到我方。
        let out = pipeline.processReport(
            makeReport(label: "left_887766", hand: hand16,
                       tablePlays: [seatPlay(.left, [.eight, .eight, .seven, .seven, .six, .six], tag: "l887766")],
                       leftCount: 13, rightCount: 10, isSelfTurn: true),
            tracker: tracker, sourceKind: .appIntent
        )
        await pipeline.waitForPendingInferenceForTesting()

        XCTAssertNotNil(out.diagnostic.autoDeducedPlay, "前置条件：排除法必须唯一解补扣右家漏拍")
        XCTAssertTrue(out.diagnostic.deductionActionsSummary?.contains("时序前插") == true)
        let tail = tracker.playHistory.suffix(2)
        XCTAssertEqual(tail.first?.seat, .right)
        XCTAssertEqual(tail.first?.cards, [.six, .six, .five, .five, .four, .four])
        XCTAssertEqual(tail.last?.seat, .left)
        XCTAssertEqual(tail.last?.cards, [.eight, .eight, .seven, .seven, .six, .six])
        XCTAssertEqual(tracker.playHistory.map(\.seq), Array(1...tracker.playHistory.count))
        XCTAssertEqual(tracker.lastValidPlay?.seat, .left)
        XCTAssertEqual(tracker.lastValidPlay?.cards, [.eight, .eight, .seven, .seven, .six, .six])

        let seq = DouZeroOfficialFeatureBuilder.normalizedTurnSequence(from: tracker.playHistory, isFreeLead: false)
        let labels = seq.map { step -> String in
            let s = step.seat == .left ? "左" : (step.seat == .right ? "右" : "己")
            return step.cards.isEmpty ? "\(s):PASS" : "\(s):\(step.cards.map(\.displayTitle).joined(separator: " "))"
        }
        let iRight = try XCTUnwrap(labels.firstIndex(of: "右:6 6 5 5 4 4"))
        let iLeft = try XCTUnwrap(labels.firstIndex(of: "左:8 8 7 7 6 6"))
        XCTAssertLessThan(iRight, iLeft, "补扣的右家前序出牌必须排在左家当前出牌之前")
        XCTAssertEqual(labels.last, "左:8 8 7 7 6 6")
        print("[V096 补扣时序] z_batch6=\(labels.suffix(6))")

        if let audit = pipeline.currentRecommendation?.decisionAudit {
            XCTAssertTrue(audit.lastMoveDescription.contains("8 8 7 7 6 6"))
            if let ia = audit.zBatchRecent6.firstIndex(of: "右:6 6 5 5 4 4"), let ib = audit.zBatchRecent6.firstIndex(of: "左:8 8 7 7 6 6") {
                XCTAssertLessThan(ia, ib)
            }
        }
    }

    // MARK: - T_V096_3 非我方回合与终局拦截

    @MainActor
    func testT_V096_3_NonSelfTurnAndGameOverNeverTriggerDouZeroShortCircuitOrVoice() async throws {
        // 对照组：右家余 2 出 J、真正轮到我方（isSelfTurn=true），己方单 K 一手出完 -> 必胜短路照常触发并播报。
        let (ctlTracker, ctlPipe, ctlSynth) = makeEndgame(rightHand: [.queen, .jack], roundId: "v096-ctl")
        let ctlOut = ctlPipe.processReport(
            makeReport(label: "ctl_right_J", hand: [.king], tablePlays: [seatPlay(.right, [.jack], tag: "rJ")], leftCount: 5, rightCount: 1, isSelfTurn: true),
            tracker: ctlTracker, sourceKind: .appIntent
        )
        await ctlPipe.waitForPendingInferenceForTesting()
        XCTAssertTrue(ctlOut.didTriggerVoiceEvaluation)
        let ctlRec = try XCTUnwrap(ctlPipe.currentRecommendation)
        XCTAssertTrue(ctlRec.isGuaranteedWin)
        XCTAssertEqual(ctlRec.primaryLabel, "单K")
        XCTAssertEqual(ctlSynth.spokenTexts.count, 1)

        // 局3 15:12:45：右家余 1 打出最后一张 Q 已赢，isSelfTurn=false -> 严禁斗零 / 必胜短路 / 播报。
        let (t1, p1, s1) = makeEndgame(rightHand: [.queen], roundId: "v096-r3-a")
        let out1 = p1.processReport(
            makeReport(label: "right_last_Q", hand: [.king], tablePlays: [seatPlay(.right, [.queen], tag: "rQ")], leftCount: 5, rightCount: nil, isSelfTurn: false),
            tracker: t1, sourceKind: .appIntent
        )
        await p1.waitForPendingInferenceForTesting()
        XCTAssertFalse(out1.didTriggerVoiceEvaluation)
        XCTAssertNil(out1.diagnostic.douZeroAudit)
        XCTAssertNil(p1.currentRecommendation)
        XCTAssertTrue(s1.spokenTexts.isEmpty)
        XCTAssertTrue(DecisionTraceLogger.formatPlainText(records: [out1.diagnostic]).contains("斗零=未触发"))

        // 同一终局帧即使按钮误识别为 isSelfTurn=true，也必须因「对手已出完最后一张」被拦截。
        let (t2, p2, s2) = makeEndgame(rightHand: [.queen], roundId: "v096-r3-b")
        let out2 = p2.processReport(
            makeReport(label: "right_last_Q_fake_turn", hand: [.king], tablePlays: [seatPlay(.right, [.queen], tag: "rQ")], leftCount: 5, rightCount: nil, isSelfTurn: true),
            tracker: t2, sourceKind: .appIntent
        )
        await p2.waitForPendingInferenceForTesting()
        XCTAssertFalse(out2.didTriggerVoiceEvaluation)
        XCTAssertNil(p2.currentRecommendation)
        XCTAssertTrue(s2.spokenTexts.isEmpty)

        // 右家出牌（左家尚未表态，isSelfTurn=false）：严禁抢算或播报。
        let synth = V096MockSynth()
        let tracker = GameTrackerState(roundId: "v096-nonself")
        let pipe = AutoFramePipeline(traceLogURL: nil, voiceAdvisor: VoiceAdvisorEngine(routeInspector: V096MockRoute(), synthesizer: synth))
        pipe.setDouZeroEnabled(true)
        pipe.setAdvisorOutputMode(.visualAndEarpiece)
        let hand17: [CardRank] = [.two, .ace, .king, .king, .king, .jack, .jack, .nine, .nine, .eight, .seven, .seven, .five, .five, .three, .three, .three]
        _ = pipe.processReport(makeReport(label: "deal", hand: hand17, leftCount: 20, rightCount: 17), tracker: tracker, sourceKind: .appIntent)
        _ = pipe.processReport(
            makeReport(label: "left_open_3", hand: hand17, tablePlays: [seatPlay(.left, [.three], tag: "l3")], leftCount: 19, rightCount: 17, isSelfTurn: false),
            tracker: tracker, sourceKind: .appIntent
        )
        let opp = pipe.processReport(
            makeReport(label: "right_4_not_self", hand: hand17, tablePlays: [seatPlay(.right, [.four], tag: "r4")], leftCount: 19, rightCount: 16, isSelfTurn: false),
            tracker: tracker, sourceKind: .appIntent
        )
        await pipe.waitForPendingInferenceForTesting()
        XCTAssertFalse(opp.didTriggerVoiceEvaluation)
        XCTAssertNil(pipe.currentRecommendation)
        XCTAssertTrue(synth.spokenTexts.isEmpty)
    }

    // MARK: - T_V096_4 串行防撞锁 & 悬案同牌滞留不罢工

    @MainActor
    func testT_V096_4_SerialIngestGateAndMysteryStallSameCardDedupStillRecommends() async throws {
        // 1. 串行防撞锁：处理中途到达 3 帧 -> 只保留最新一帧，任何时刻只有 1 帧在处理。
        let gate = SerialLatestFrameGate<Int>()
        let probe = V096GateProbe()
        let t1 = Task { @MainActor in await gate.submit(1) { await probe.run($0) } }
        await Task.yield()
        let t2 = Task { @MainActor in await gate.submit(2) { await probe.run($0) } }
        let t3 = Task { @MainActor in await gate.submit(3) { await probe.run($0) } }
        let t4 = Task { @MainActor in await gate.submit(4) { await probe.run($0) } }
        _ = await (t1.value, t2.value, t3.value, t4.value)
        XCTAssertEqual(probe.maxInFlight, 1, "账本写入必须严格串行")
        XCTAssertEqual(gate.maxConcurrentObserved, 1)
        XCTAssertEqual(probe.processed.first, 1)
        XCTAssertEqual(probe.processed.last, 4, "积压时必须保留最新一帧")
        XCTAssertEqual(probe.processed.count + gate.droppedStaleCount, 4)
        XCTAssertEqual(gate.droppedStaleCount, 2)
        XCTAssertFalse(gate.isProcessing)

        // 2. 并发投递真实截图报告：账本守恒零数据竞争。
        let raceTracker = GameTrackerState(roundId: "v096-race")
        let racePipe = AutoFramePipeline(traceLogURL: nil)
        let hand17: [CardRank] = [.two, .ace, .king, .king, .king, .jack, .jack, .nine, .nine, .eight, .seven, .seven, .five, .five, .three, .three, .three]
        let frames: [ScreenshotRecognitionReport] = [
            makeReport(label: "deal", hand: hand17, leftCount: 20, rightCount: 17),
            makeReport(label: "l3", hand: hand17, tablePlays: [seatPlay(.left, [.three], tag: "l3")], leftCount: 19, rightCount: 17),
            makeReport(label: "r4", hand: hand17, tablePlays: [seatPlay(.right, [.four], tag: "r4")], leftCount: 19, rightCount: 16),
            makeReport(label: "l6", hand: hand17, tablePlays: [seatPlay(.left, [.six], tag: "l6")], leftCount: 18, rightCount: 16),
        ]
        let frameGate = SerialLatestFrameGate<Int>()
        let raceProbe = V096GateProbe()
        await withTaskGroup(of: Void.self) { group in
            for idx in frames.indices {
                group.addTask { @MainActor in
                    await frameGate.submit(idx) { i in
                        raceProbe.inFlight += 1
                        raceProbe.maxInFlight = max(raceProbe.maxInFlight, raceProbe.inFlight)
                        await Task.yield()
                        _ = racePipe.processReport(frames[i], tracker: raceTracker, sourceKind: .appIntent)
                        await Task.yield()
                        raceProbe.processed.append(i)
                        raceProbe.inFlight -= 1
                    }
                }
            }
        }
        XCTAssertEqual(raceProbe.maxInFlight, 1)
        XCTAssertTrue(raceTracker.verifyFiveViewConservation())
        XCTAssertEqual(frameGate.processedCount + frameGate.droppedStaleCount, frames.count)
        XCTAssertEqual(raceProbe.processed.count, frameGate.processedCount)

        // 3. 局1 15:08:44~49：存在漏牌悬案(差额>0)且左家单 8 跨两帧滞留在桌上 -> 同事务去重 + 斗零照常推荐(参·漏N)。
        let tracker = GameTrackerState(roundId: "v096-r1-150844")
        let pipeline = AutoFramePipeline(traceLogURL: nil)
        pipeline.setDouZeroEnabled(true)
        _ = pipeline.processReport(makeReport(label: "deal", hand: hand17, leftCount: 20, rightCount: 17), tracker: tracker, sourceKind: .appIntent)
        _ = pipeline.processReport(
            makeReport(label: "l3", hand: hand17, tablePlays: [seatPlay(.left, [.three], tag: "l3")], leftCount: 19, rightCount: 17),
            tracker: tracker, sourceKind: .appIntent
        )
        _ = pipeline.processReport(makeReport(label: "left_missed_6", hand: hand17, leftCount: 13, rightCount: 17), tracker: tracker, sourceKind: .appIntent)
        let eightsBefore = tracker.playedCards[.eight] ?? 0
        // 首帧：左家单 8 落桌（角标 13->11 与桌面张数不符，账本事务保持待定），我方回合指示尚未亮起。
        let f4 = pipeline.processReport(
            makeReport(label: "left_8_first", hand: hand17, tablePlays: [seatPlay(.left, [.eight], tag: "l8")], leftCount: 11, rightCount: 17, isSelfTurn: false),
            tracker: tracker, sourceKind: .appIntent
        )
        await pipeline.waitForPendingInferenceForTesting()
        XCTAssertEqual(tracker.playedCards[.eight] ?? 0, eightsBefore + 1, "前置条件：左家单 8 首帧必须登记")
        XCTAssertGreaterThan(pipeline.reconciliationSummary.delta, 0, "前置条件：账本存在漏牌悬案")
        _ = f4

        // 次帧：同一张 8 仍停在桌上、角标未降，轮到我方（isSelfTurn=true）。
        let f5 = pipeline.processReport(
            makeReport(label: "left_8_stall", hand: hand17, tablePlays: [seatPlay(.left, [.eight], tag: "l8")], leftCount: 11, rightCount: 17, isSelfTurn: true),
            tracker: tracker, sourceKind: .appIntent
        )
        await pipeline.waitForPendingInferenceForTesting()
        XCTAssertNotEqual(f5.decision, .manualReviewRequired, "同牌滞留严禁走成需人工确认座位")
        XCTAssertFalse((f5.diagnostic.failureOrRejectionReason ?? "").contains("不匹配"))
        XCTAssertTrue(f5.diagnostic.dedupStatus.contains("同事务去重"))
        XCTAssertEqual(tracker.playedCards[.eight] ?? 0, eightsBefore + 1, "同牌滞留绝不重复扣牌")
        XCTAssertTrue(f5.didTriggerVoiceEvaluation)
        let rec = try XCTUnwrap(pipeline.currentRecommendation, "isSelfTurn=true 时悬案状态下必须照常给出推荐")
        XCTAssertGreaterThan(rec.missingCardWarningCount, 0, "推荐必须带「漏X张」参考提示")
        XCTAssertEqual(rec.decisionAudit?.xzHash?.count, 8)
        XCTAssertTrue(rec.decisionAudit?.ledgerCounts?.hasPrefix("[17/11/17/") == true)
    }

    // MARK: - T_V096_5 xz_hash 与官方 Python 一致 + 日志字段

    func testT_V096_5_XZHashMatchesOfficialPythonAndAppearsInForensicLog() throws {
        XCTAssertEqual(DouZeroSHA256.hexDigest(Array("abc".utf8)), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        XCTAssertEqual(DouZeroSHA256.hexDigest([]), "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")

        let golden = try JSONDecoder().decode(V096SceneHashGolden.self, from: Data(contentsOf: fixtureURL("v096_wp_three_scene_golden")))
        XCTAssertEqual(golden.cases.count, 3)
        for c in golden.cases {
            let landlordKey = c.seat_to_pos.first { $0.value == "landlord" }?.key ?? "self"
            let landlordSeat: LandlordSeat = landlordKey == "self" ? .selfPlayer : (landlordKey == "left" ? .leftOpponent : .rightOpponent)
            var history: [DouZeroPlayRecord] = []
            for (i, mv) in c.moves.enumerated() where !mv.cards.isEmpty {
                let seat: PlayerSeat = mv.seat == "self" ? .selfSeat : (mv.seat == "left" ? .left : .right)
                history.append(DouZeroPlayRecord(seq: i + 1, seat: seat, cards: mv.cards.map(rank), timestamp: Date()))
            }
            let selfCards = c.self_hand.map(rank)
            let snap = DouZeroStateSnapshot(
                roundSequence: 1, roundId: "hash-\(c.scene_id)",
                selfHand: LegalMoveGenerator.countMap(from: selfCards), selfHandCards: selfCards,
                landlordSeat: landlordSeat, selfRole: SelfPlayerRole.derived(from: landlordSeat),
                publicKittyCards: [], landlordGuaranteedKitty: [],
                unknownOutsideHand: LegalMoveGenerator.countMap(from: c.other_hand.map(rank)),
                leftRemainingCount: c.left_count, rightRemainingCount: c.right_count,
                playHistory: history, lastValidPlay: c.last_move.isEmpty ? nil : history.last,
                isLedgerClean: true, isFreeLead: c.last_move.isEmpty
            )
            let target: HandPlay? = c.last_move.isEmpty ? nil : DoudizhuRules.classify(c.last_move.map(rank))
            let candidates = LegalMoveGenerator.generate(handCounts: snap.selfHand, targetToBeat: target).filter {
                LegalMoveGenerator.isStrictlyLegal(move: $0, handCounts: snap.selfHand, targetToBeat: target)
            }
            let built = DouZeroOfficialFeatureBuilder.buildBatchInputs(snapshot: snap, candidates: candidates)
            let iosHash = DouZeroXZHasher.hash(xBatch: built.xBatch, z5x162: built.z5x162, xDim: built.role.expectedXDim)
            XCTAssertEqual(iosHash, c.xz_hash, "\(c.scene_id) iOS xz_hash 必须与官方 Python get_obs 一致（行顺序无关）")

            // 端到端审计字段
            let engine = DouZeroDecisionEngine(provider: DouZeroRealNeuralPolicyProvider.shared)
            let rec = try XCTUnwrap(engine.recommendPlay(snapshot: snap, targetToBeat: target, style: .balanced))
            XCTAssertEqual(rec.decisionAudit?.xzHash, c.xz_hash)
            let selfCount = selfCards.count
            XCTAssertEqual(rec.decisionAudit?.ledgerCounts, "[\(selfCount)/\(c.left_count)/\(c.right_count)/\(c.other_hand.count)]")
            print("[V096 xz_hash] \(c.scene_id) iOS=\(iosHash) 官方=\(c.xz_hash) ledger_counts=\(rec.decisionAudit?.ledgerCounts ?? "-")")
        }

        var audit = DouZeroDecisionAudit(
            modeLabel: "WP(胜率优先)", landlordSeatLabel: "我地", modelRoleName: "landlord",
            lastMoveDescription: "开局先手(last_move=空)", zBatchRecent6: [],
            topCandidates: [DouZeroCandidateAudit(label: "对9", rawScore: -0.333, winPercent: 33, isPass: false)],
            chosenLabel: "对9"
        )
        audit.xzHash = "a4949e58"
        audit.ledgerCounts = "[20/17/17/34]"
        var rec = FrameDiagnosticRecord(
            id: UUID(), receivedAt: Date(), roundSequence: 2, roundId: "r-log", sourceLabel: "s",
            sourceKind: .appIntent, sourceCode: "app_intent", imageSize: "2556x1179",
            recognizedHandSummary: "20张", recognizedTableSummary: "空", minConfidence: 0.97, minMargin: 0.3,
            beforeFiveViews: "b", afterFiveViews: "a", dedupStatus: "未重复", dedupBlocked: false,
            autoResetTriggered: false, autoResetRule: nil, remainingTotalAfter: 34, decision: .acceptedAutoRegistered,
            failureOrRejectionReason: nil, pipRefreshed: true, pipModeLabel: "外", pipError: nil,
            opponentCountsSummary: nil, reconciliationDelta: 0, activeMysteriesCount: 0, exclusionRuleHits: [],
            autoDeducedPlay: nil, conflictReason: nil, decodeMs: 1, recognizeMs: 10, stateUpdateMs: 2,
            pipRefreshMs: 2, totalMs: 15
        )
        rec.douZeroAudit = audit
        let text = DecisionTraceLogger.formatPlainText(records: [rec])
        XCTAssertTrue(text.contains("xz_hash=a4949e58"))
        XCTAssertTrue(text.contains("ledger_counts=[20/17/17/34]"))
    }
}
