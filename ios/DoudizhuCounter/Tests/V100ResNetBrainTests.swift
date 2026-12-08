//
// V100ResNetBrainTests.swift
// DoudizhuCounterCoreTests (v1.0.0 / Build 26 - DouZero ResNet CoreML fp16 逐位对拍、25组MC校准叫牌与翻底牌防误扣)
//
import Foundation
import XCTest
@testable import DoudizhuCounterCore

private struct V100ResNetGolden: Decodable {
    struct Move: Decodable {
        let seat: String
        let cards: [Int]
    }

    struct Case: Decodable {
        let scene_id: String
        let title: String
        let role: String
        let seat_to_pos: [String: String]
        let self_hand: [Int]
        let other_hand: [Int]
        let public_kitty: [Int]
        let unplayed_public_kitty: [Int]
        let left_count: Int
        let right_count: Int
        let moves: [Move]
        let last_move: [Int]
        let legal_actions: [[Int]]
        let x_row: [Float]
        let z_base: [Int]
        let z_action0: [Int]
        let xz_hash: String
        let torch_values: [Float]
        let top1_index: Int
    }

    let version: Int
    let source_commit: String
    let cases: [Case]
}

private struct V100BiddingMCGolden: Decodable {
    struct Case: Decodable {
        let case_id: String
        let title: String
        let hand17: [Int]
        let fingerprint: String
        let seed_hex: String
        let kitties: [[Int]]
        let sample_raw_q: [Double]
        let sample_win_prob: [Double]
        let p_hat: Double
        let tier: String
    }

    let version: Int
    let samples: Int
    let cases: [Case]
}

@MainActor
private final class V100MockRoute: AudioRouteInspecting {
    var onRouteChanged: (([AudioOutputPortKind]) -> Void)?
    var currentOutputPorts: [AudioOutputPortKind] = [.bluetoothA2DP]
}

@MainActor
private final class V100MockSynth: SpeechSynthesizing {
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

final class V100ResNetBrainTests: XCTestCase {
    private func locateFixtureURL(_ name: String) throws -> URL {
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
        if FileManager.default.isReadableFile(atPath: fallback.path) {
            return fallback
        }
        throw NSError(domain: "V100ResNetBrainTests", code: 1, userInfo: [
            NSLocalizedDescriptionKey: "Missing fixture \(name).json",
        ])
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

    private func envCode(_ r: CardRank) -> Int {
        switch r {
        case .three: return 3
        case .four: return 4
        case .five: return 5
        case .six: return 6
        case .seven: return 7
        case .eight: return 8
        case .nine: return 9
        case .ten: return 10
        case .jack: return 11
        case .queen: return 12
        case .king: return 13
        case .ace: return 14
        case .two: return 17
        case .smallJoker: return 20
        case .bigJoker: return 30
        }
    }

    private func key(_ codes: [Int]) -> String {
        codes.isEmpty ? "PASS" : codes.sorted().map(String.init).joined(separator: ",")
    }

    private func key(_ move: DouZeroCandidateMove) -> String {
        key(move.cards.map(envCode))
    }

    private func label(_ codes: [Int]) -> String {
        guard !codes.isEmpty else { return "不要" }
        let cards = codes.map(rank)
        return DouZeroCandidateMove(cards: cards, handPlay: DoudizhuRules.classify(cards)).compactLabel
    }

    private func seat(_ s: String) -> PlayerSeat {
        switch s {
        case "self": return .selfSeat
        case "left": return .left
        default: return .right
        }
    }

    private func modelRole(_ s: String) -> DouZeroModelRole {
        switch s {
        case "landlord": return .landlord
        case "landlord_up": return .landlordUp
        default: return .landlordDown
        }
    }

    private func makeSnapshot(_ c: V100ResNetGolden.Case) -> DouZeroStateSnapshot {
        let selfCards = c.self_hand.map(rank)
        let landlordSeatKey = c.seat_to_pos.first(where: { $0.value == "landlord" })?.key ?? "self"
        let landlordSeat: LandlordSeat = {
            switch landlordSeatKey {
            case "self": return .selfPlayer
            case "left": return .leftOpponent
            default: return .rightOpponent
            }
        }()
        var history: [DouZeroPlayRecord] = []
        for (idx, mv) in c.moves.enumerated() where !mv.cards.isEmpty {
            history.append(DouZeroPlayRecord(seq: idx + 1, seat: seat(mv.seat), cards: mv.cards.map(rank), timestamp: Date()))
        }
        let isFreeLead = c.last_move.isEmpty
        return DouZeroStateSnapshot(
            roundSequence: 1,
            roundId: "v100-resnet-\(c.scene_id)",
            selfHand: LegalMoveGenerator.countMap(from: selfCards),
            selfHandCards: selfCards,
            landlordSeat: landlordSeat,
            selfRole: SelfPlayerRole.derived(from: landlordSeat),
            publicKittyCards: c.public_kitty.map(rank),
            landlordGuaranteedKitty: [],
            unknownOutsideHand: LegalMoveGenerator.countMap(from: c.other_hand.map(rank)),
            leftRemainingCount: c.left_count,
            rightRemainingCount: c.right_count,
            playHistory: history,
            lastValidPlay: isFreeLead ? nil : history.last,
            isLedgerClean: true,
            isFreeLead: isFreeLead
        )
    }

    // T_V100_1: 5 个代表性现场 ResNet CoreML fp16 vs PyTorch fp32 特征零差错 + max|diff| < 0.005 + Top-1 100% 一致
    func testT_V100_1_ResNet5SceneBitExactParityAndCoreMLAccuracy() throws {
        let golden = try JSONDecoder().decode(V100ResNetGolden.self, from: Data(contentsOf: locateFixtureURL("v100_resnet_parity_golden")))
        XCTAssertEqual(golden.cases.count, 5)

        let repo = DouZeroResNetRepository.shared
        let avail = repo.verifyAllThreeModelsAvailable()
        XCTAssertEqual(avail.loadedCount, 3, "3 角色 DouZeroResNet CoreML 模型必须全部可用: \(avail.errorMessage ?? "")")

        let provider = DouZeroResNetPolicyProvider(repository: repo)
        var lines: [String] = ["", "===== [V100 DouZeroResNet CoreML fp16 vs PyTorch 对拍报告] ====="]
        var latenciesMs: [Double] = []

        for c in golden.cases {
            let role = modelRole(c.role)
            let snap = makeSnapshot(c)
            XCTAssertEqual(DouZeroModelRole.from(selfRole: snap.selfRole), role)

            let target: HandPlay? = c.last_move.isEmpty ? nil : DoudizhuRules.classify(c.last_move.map(rank))
            let iosCandidates = LegalMoveGenerator.generate(handCounts: snap.selfHand, targetToBeat: target).filter {
                LegalMoveGenerator.isStrictlyLegal(move: $0, handCounts: snap.selfHand, targetToBeat: target)
            }
            let iosKeys = Set(iosCandidates.map(key))
            let pyKeys = Set(c.legal_actions.map(key))
            XCTAssertEqual(iosKeys, pyKeys, "\(c.scene_id): 合法动作集合与官方不一致")

            let pyCandidates = c.legal_actions.map { codes -> DouZeroCandidateMove in
                let cards = codes.map(rank)
                return DouZeroCandidateMove(cards: cards, handPlay: cards.isEmpty ? nil : DoudizhuRules.classify(cards))
            }

            let stateBase = DouZeroResNetFeatureBuilder.buildStateBase(snapshot: snap)
            XCTAssertEqual(stateBase.role, role)
            XCTAssertEqual(stateBase.zBase39x54.count, c.z_base.count)
            XCTAssertEqual(stateBase.xRow15.count, c.x_row.count)

            let zBaseDiffs = zip(stateBase.zBase39x54, c.z_base.map(Float.init)).filter { $0.0 != $0.1 }.count
            let xRowDiffs = zip(stateBase.xRow15, c.x_row).filter { abs($0.0 - $0.1) > 1e-6 }.count
            XCTAssertEqual(zBaseDiffs, 0, "\(c.scene_id): z_base 存在 \(zBaseDiffs) 处特征差异")
            XCTAssertEqual(xRowDiffs, 0, "\(c.scene_id): x_row 存在 \(xRowDiffs) 处特征差异")

            let built = DouZeroResNetFeatureBuilder.buildBatchInputs(snapshot: snap, candidates: pyCandidates)
            let zAct0Diffs = zip(built.zBatch.prefix(54), c.z_action0.map(Float.init)).filter { $0.0 != $0.1 }.count
            XCTAssertEqual(zAct0Diffs, 0, "\(c.scene_id): z_action0 存在 \(zAct0Diffs) 处差异")

            let xzHash = DouZeroResNetFeatureBuilder.xzHash(zBatch: built.zBatch, xBatch: built.xBatch, candidateCount: pyCandidates.count)
            XCTAssertEqual(xzHash, c.xz_hash, "\(c.scene_id): xz_hash 不一致")

            let model = try repo.model(role: role)
            // Warm up once, then measure inference latency
            _ = try model.evaluateBatch(zBatch: built.zBatch, xBatch: built.xBatch, candidateCount: pyCandidates.count)
            let t0 = CFAbsoluteTimeGetCurrent()
            let coremlValues = try model.evaluateBatch(zBatch: built.zBatch, xBatch: built.xBatch, candidateCount: pyCandidates.count)
            let elapsedMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
            latenciesMs.append(elapsedMs)

            XCTAssertEqual(coremlValues.count, c.torch_values.count)
            let maxDiff = zip(coremlValues, c.torch_values).map { abs($0.0 - $0.1) }.max() ?? .infinity
            XCTAssertLessThan(maxDiff, 0.005, "\(c.scene_id): CoreML fp16 误差超标 \(maxDiff)")

            let coremlTop1Idx = coremlValues.indices.max(by: { coremlValues[$0] < coremlValues[$1] }) ?? -1
            XCTAssertEqual(coremlTop1Idx, c.top1_index, "\(c.scene_id): Top-1 动作与 PyTorch 不一致")

            let e2eScored = provider.evaluateCandidates(iosCandidates, snapshot: snap, targetToBeat: target, style: .balanced)
                .sorted { $0.rankScore > $1.rankScore }
            let e2eTop1 = try XCTUnwrap(e2eScored.first)
            XCTAssertFalse(e2eTop1.usedFallbackBaseline)
            XCTAssertEqual(key(e2eTop1.move), key(c.legal_actions[c.top1_index]))

            let topLabel = label(c.legal_actions[c.top1_index])
            lines.append(String(
                format: "[%@] %@ | legal=%d | z/x_diff=0 | xz_hash=%@ | max|diff|=%.6f | Top1=%@ | CoreML=%.2fms | 校准=%.1f%%",
                c.scene_id,
                c.role,
                pyCandidates.count,
                xzHash,
                maxDiff,
                topLabel,
                elapsedMs,
                e2eTop1.displayWinProbability * 100.0
            ))
        }

        let avgMs = latenciesMs.reduce(0, +) / Double(max(1, latenciesMs.count))
        lines.append(String(format: "ResNet CoreML 5 现场 Top-1 命中率=5/5 (100%%), 平均单步推理耗时=%.2f ms", avgMs))
        print(lines.joined(separator: "\n"))
    }

    // T_V100_2: 7 副真机/基线手牌 25 组 ResNet MC 校准叫牌逐项对拍与缓存验证
    func testT_V100_2_ResNet25SampleMonteCarloBiddingParityAndCache() throws {
        let golden = try JSONDecoder().decode(V100BiddingMCGolden.self, from: Data(contentsOf: locateFixtureURL("v100_resnet_bidding_mc_golden")))
        XCTAssertEqual(golden.samples, 25)
        XCTAssertEqual(golden.cases.count, 7)

        let evaluator = DouZeroResNetBiddingMonteCarloEvaluator(repository: .shared)
        evaluator.clearCache()
        _ = try DouZeroResNetRepository.shared.model(role: .landlord)

        var lines: [String] = ["", "===== [V100 DouZeroResNet 25组蒙特卡洛校准叫牌报告] ====="]
        for c in golden.cases {
            let handMap = LegalMoveGenerator.countMap(from: c.hand17.map(rank))
            let first = try evaluator.evaluate(hand17: handMap)
            XCTAssertEqual(first.fingerprint, c.fingerprint)
            XCTAssertEqual(String(format: "%016llx", first.seed), c.seed_hex)
            XCTAssertEqual(first.kitties.count, c.kitties.count)
            for (kIdx, kitty) in first.kitties.enumerated() {
                XCTAssertEqual(kitty.map(envCode), c.kitties[kIdx], "\(c.case_id) kitty[\(kIdx)] 不一致")
            }
            XCTAssertLessThan(abs(first.meanWinProbability - c.p_hat), 0.01, "\(c.case_id): p_hat 偏差过大")
            XCTAssertEqual(first.tier, DouZeroBiddingTier.from(winProbability: c.p_hat), "\(c.case_id): 档位与校准胜率门槛不一致")
            XCTAssertFalse(first.fromCache)

            let second = try evaluator.evaluate(hand17: handMap)
            XCTAssertTrue(second.fromCache)
            XCTAssertLessThan(second.elapsedMs, 5.0)
            XCTAssertEqual(second.meanWinProbability, first.meanWinProbability, accuracy: 1e-12)

            lines.append(String(
                format: "[%@] %@ | p_hat=%.2f%% (ref=%.2f%%) | 档位=%@ | 首算=%.2fms | 缓存=%.3fms",
                c.case_id,
                c.title,
                first.meanWinProbability * 100.0,
                c.p_hat * 100.0,
                first.tier.rawValue,
                first.elapsedMs,
                second.elapsedMs
            ))
        }
        print(lines.joined(separator: "\n"))
    }

    // T_V100_3: 21:30:09 翻底牌动画帧拦截（17/17/17 + .kittyPending 时桌面空中翻牌严禁误扣外边余牌）
    @MainActor
    func testT_V100_3_KittyPendingFlyingKittyAnimationNeverMisdeducted() async throws {
        let tracker = GameTrackerState(roundId: "v100-kitty-flip-213009")
        let pipeline = AutoFramePipeline(traceLogURL: nil)
        pipeline.setDouZeroEnabled(true)

        let hand17: [CardRank] = [
            .two, .ace, .king, .queen, .jack, .ten, .nine, .nine, .eight,
            .seven, .six, .five, .five, .five, .four, .three, .three,
        ]
        let t0 = Date(timeIntervalSince1970: 1_764_855_000)

        let dealReadings = hand17.enumerated().map { idx, r in
            RecognizedCardReading(
                id: UUID(),
                rank: r,
                count: 1,
                box: IntRect(x: 120 + idx * 75, y: 740, width: 65, height: 110),
                confidence: 0.96,
                margin: 0.28,
                gameRegion: .hand,
                sourceLabel: "deal_17",
                recognizedAt: t0,
                status: .confirmed,
                anomalyNote: nil
            )
        }
        let dealReport = ScreenshotRecognitionReport(
            engineVersion: "known-layout-v1-swift",
            readings: dealReadings,
            handRanks: hand17.map { Optional($0) },
            tableStatus: "empty",
            tableCards: [],
            tableBox: nil,
            tableGuide: nil,
            tableFingerprint: nil,
            tablePlays: [],
            leftRemainingCount: 17,
            rightRemainingCount: 17,
            leftCountConfidence: 0.98,
            rightCountConfidence: 0.98,
            publicKittyDetected: [],
            normalized: false,
            imageWidth: 2556,
            imageHeight: 1179,
            sourceLabel: "deal_17",
            recognizedAt: t0,
            processingTimeMs: 10.0,
            anomalyState: nil,
            isBiddingOrDoublingStage: false,
            isSelfActionTurnVisible: false,
            isFreeLeadTurn: false,
            isCannotBeatVisible: false,
            selfTurnHitFeatures: []
        )
        _ = pipeline.processReport(dealReport, tracker: tracker, sourceKind: .appIntent)
        XCTAssertEqual(tracker.phase, .kittyPending)
        XCTAssertEqual(tracker.playedCardsTotal, 0)
        XCTAssertEqual(tracker.unknownOutsideHandTotal, 37)

        // 21:30:09：三家仍为 17/17/17，空中出现翻底牌动画令牌 [A K 2]
        let flyingPlay = TableSeatPlay(
            seat: .left,
            status: "visible",
            cards: [.ace, .king, .two],
            box: IntRect(x: 540, y: 300, width: 220, height: 110),
            fingerprint: "flying-kitty-ak2",
            minConfidence: 0.91,
            minMargin: 0.22
        )
        let flipReport = ScreenshotRecognitionReport(
            engineVersion: "known-layout-v1-swift",
            readings: dealReadings,
            handRanks: hand17.map { Optional($0) },
            tableStatus: "visible",
            tableCards: [.ace, .king, .two],
            tableBox: flyingPlay.box,
            tableGuide: nil,
            tableFingerprint: "left:flying-kitty-ak2",
            tablePlays: [flyingPlay],
            leftRemainingCount: 17,
            rightRemainingCount: 17,
            leftCountConfidence: 0.98,
            rightCountConfidence: 0.98,
            publicKittyDetected: [],
            normalized: false,
            imageWidth: 2556,
            imageHeight: 1179,
            sourceLabel: "21:30:09_kitty_flip",
            recognizedAt: t0.addingTimeInterval(9),
            processingTimeMs: 11.0,
            anomalyState: nil,
            isBiddingOrDoublingStage: true,
            isSelfActionTurnVisible: false,
            isFreeLeadTurn: false,
            isCannotBeatVisible: false,
            selfTurnHitFeatures: []
        )
        let out = pipeline.processReport(flipReport, tracker: tracker, sourceKind: .appIntent)
        XCTAssertEqual(tracker.playedCardsTotal, 0, "17/17/17 翻底牌阶段严禁误扣桌面出牌")
        XCTAssertEqual(tracker.unknownOutsideHandTotal, 37, "外边余牌必须保持 37 张")
        XCTAssertEqual(tracker.phase, .kittyPending)
        XCTAssertEqual(pipeline.reconciliationSummary.delta, 0)
        XCTAssertTrue(tracker.verifyFiveViewConservation())
        XCTAssertTrue(
            out.diagnostic.dedupStatus.contains("17/17/17翻底牌动画跳过") || out.summary.contains("翻底牌"),
            "应在诊断日志中记录 17/17/17 翻底牌动画跳过"
        )
        await pipeline.waitForPendingInferenceForTesting()
    }

    // T_V100_4: 默认 DouZeroDecisionEngine 在「稳健控倍(ADP)」走 ResNet CoreML 大脑，保留 xz_hash 与一手清手 100% 硬规则短路
    func testT_V100_4_ResNetDefaultBrainAuditAndFinishingShortCircuit() throws {
        let engine = DouZeroDecisionEngine(endgameSolver: nil)
        XCTAssertTrue(engine.isUsingRealWeights)
        XCTAssertTrue(engine.provider.providerName.contains("ResNet"))

        let golden = try JSONDecoder().decode(V100ResNetGolden.self, from: Data(contentsOf: locateFixtureURL("v100_resnet_parity_golden")))
        let sceneA = try XCTUnwrap(golden.cases.first(where: { $0.scene_id == "A" }))
        let snapA = makeSnapshot(sceneA)
        let recA = try XCTUnwrap(engine.recommendPlay(snapshot: snapA, targetToBeat: nil, style: .aggressive))
        XCTAssertFalse(recA.usedFallbackBaseline)
        XCTAssertTrue(recA.engineBadge.hasPrefix("DouZero-ResNet(v5.7)"))
        XCTAssertEqual(recA.decisionAudit?.modeLabel, "ResNet-ADP(v5.7)/稳健控倍")
        XCTAssertEqual(recA.decisionAudit?.xzHash, "89032241")

        // 一手清手必胜短路校验（10 10 3 3 3）
        let fiveCards: [CardRank] = [.ten, .ten, .three, .three, .three]
        let snapFinish = DouZeroStateSnapshot(
            roundSequence: 9,
            roundId: "v100-finish",
            selfHand: LegalMoveGenerator.countMap(from: fiveCards),
            selfHandCards: fiveCards,
            landlordSeat: .leftOpponent,
            selfRole: .landlordDownriver,
            publicKittyCards: [],
            landlordGuaranteedKitty: [],
            unknownOutsideHand: [.ace: 1, .king: 1],
            leftRemainingCount: 2,
            rightRemainingCount: 3,
            playHistory: [],
            lastValidPlay: nil,
            isLedgerClean: true,
            isFreeLead: true
        )
        let recFinish = try XCTUnwrap(engine.recommendPlay(snapshot: snapFinish, targetToBeat: nil, style: .balanced))
        XCTAssertTrue(recFinish.isGuaranteedWin)
        XCTAssertEqual(recFinish.winPercentInt, 100)
        XCTAssertEqual(recFinish.recommendedCards.count, 5)
    }

    // MARK: - Helpers for Pipeline Precompute & Clear Tests

    private func makePipelineReport(
        label: String,
        hand: [CardRank],
        tablePlays: [TableSeatPlay] = [],
        leftCount: Int?,
        rightCount: Int?,
        isBiddingOrDoublingStage: Bool = false,
        isSelfTurn: Bool = false,
        isFreeLead: Bool = false,
        recognizedAt: Date
    ) -> ScreenshotRecognitionReport {
        let readings = hand.enumerated().map { idx, r in
            RecognizedCardReading(
                id: UUID(),
                rank: r,
                count: 1,
                box: IntRect(x: 120 + idx * 75, y: 740, width: 65, height: 110),
                confidence: 0.96,
                margin: 0.28,
                gameRegion: .hand,
                sourceLabel: label,
                recognizedAt: recognizedAt,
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
            recognizedAt: recognizedAt,
            processingTimeMs: 10.0,
            anomalyState: nil,
            isBiddingOrDoublingStage: isBiddingOrDoublingStage,
            isSelfActionTurnVisible: isSelfTurn,
            isFreeLeadTurn: isFreeLead,
            isCannotBeatVisible: false,
            selfTurnHitFeatures: isSelfTurn ? ["出牌键"] : []
        )
    }

    private func makeSeatPlay(_ seat: PlayerSeat, _ cards: [CardRank], tag: String) -> TableSeatPlay {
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

    // T_V100_5: 我方地主 20/17/17 历史为空且桌面全空时，不等加倍结束/按钮亮起立即抢算首出；后续同指纹仅命中缓存绝不复读
    @MainActor
    func testT_V100_5_LandlordOpening20PrecomputeCachesAndNeverDoubleSpeaks() async throws {
        let synth = V100MockSynth()
        let pipeline = AutoFramePipeline(
            traceLogURL: nil,
            voiceAdvisor: VoiceAdvisorEngine(routeInspector: V100MockRoute(), synthesizer: synth)
        )
        pipeline.setDouZeroEnabled(true)
        pipeline.setDouZeroPlayStyle(.aggressive)
        pipeline.setAdvisorOutputMode(.visualAndEarpiece)

        let tracker = GameTrackerState(roundId: "v100-open20-precompute")
        let t0 = Date(timeIntervalSince1970: 1_764_860_000)
        // 现场 A 我方地主 20 张
        let hand20: [CardRank] = [
            .smallJoker, .two, .ace, .ace, .king, .king, .queen, .jack, .ten, .nine,
            .nine, .nine, .eight, .eight, .seven, .six, .five, .five, .five, .four,
        ]

        // 帧1：加倍倒计时中（isBiddingOrDoublingStage=true, isSelfTurn=false），但已是 20/17/17 且空桌 -> 必须零等待秒出首出推荐
        let out1 = pipeline.processReport(
            makePipelineReport(
                label: "open20_doubling_wait",
                hand: hand20,
                leftCount: 17,
                rightCount: 17,
                isBiddingOrDoublingStage: true,
                isSelfTurn: false,
                isFreeLead: false,
                recognizedAt: t0
            ),
            tracker: tracker,
            sourceKind: .appIntent
        )
        XCTAssertEqual(pipeline.landlordSeat, .selfPlayer)
        XCTAssertTrue(out1.didTriggerVoiceEvaluation, "地主20张空桌必须跳过加倍等待立即抢算首出")
        await pipeline.waitForPendingInferenceForTesting()

        let rec1 = try XCTUnwrap(pipeline.currentRecommendation)
        XCTAssertEqual(rec1.kind, .playMove)
        XCTAssertTrue(rec1.engineBadge.hasPrefix("DouZero-ResNet(v5.7)"))
        XCTAssertEqual(rec1.primaryLabel, "对5")
        XCTAssertEqual(synth.spokenTexts.count, 1)

        // 帧2：仍在加倍倒计时（同手 20 张） -> 命中缓存，不重算、不复读
        let out2 = pipeline.processReport(
            makePipelineReport(
                label: "open20_doubling_still",
                hand: hand20,
                leftCount: 17,
                rightCount: 17,
                isBiddingOrDoublingStage: true,
                isSelfTurn: false,
                isFreeLead: false,
                recognizedAt: t0.addingTimeInterval(2)
            ),
            tracker: tracker,
            sourceKind: .appIntent
        )
        await pipeline.waitForPendingInferenceForTesting()
        XCTAssertFalse(out2.didTriggerVoiceEvaluation)
        XCTAssertEqual(pipeline.currentRecommendation, rec1)
        XCTAssertEqual(synth.spokenTexts.count, 1, "同指纹缓存命中不得重复播报")

        // 帧3：出牌按钮亮起（isSelfTurn=true, isFreeLead=true） -> 仍命中 20 张缓存，不复读
        let out3 = pipeline.processReport(
            makePipelineReport(
                label: "open20_buttons_lit",
                hand: hand20,
                leftCount: 17,
                rightCount: 17,
                isBiddingOrDoublingStage: false,
                isSelfTurn: true,
                isFreeLead: true,
                recognizedAt: t0.addingTimeInterval(4)
            ),
            tracker: tracker,
            sourceKind: .appIntent
        )
        await pipeline.waitForPendingInferenceForTesting()
        XCTAssertFalse(out3.didTriggerVoiceEvaluation)
        XCTAssertEqual(pipeline.currentRecommendation, rec1)
        XCTAssertEqual(synth.spokenTexts.count, 1, "按钮正式亮起时同一手20张起手严禁二次播报")
    }

    // T_V100_6: 右家出牌（左家未表态）即时清屏严禁抢算；左家（上家）落牌立即抢算，亮按钮后不复读
    @MainActor
    func testT_V100_6_LeftOpponentLeadPrecomputesWhileRightOpponentClearsWithoutPrecompute() async throws {
        let synth = V100MockSynth()
        let pipeline = AutoFramePipeline(
            traceLogURL: nil,
            voiceAdvisor: VoiceAdvisorEngine(routeInspector: V100MockRoute(), synthesizer: synth)
        )
        pipeline.setDouZeroEnabled(true)
        pipeline.setDouZeroPlayStyle(.aggressive)
        pipeline.setAdvisorOutputMode(.visualAndEarpiece)

        let tracker = GameTrackerState(roundId: "v100-left-precompute")
        let t0 = Date(timeIntervalSince1970: 1_764_861_000)
        // 强起手 17 张（会产出「必抢」叫牌建议），便于验证状态切换后叫牌旧推荐即时清屏
        let hand17: [CardRank] = [
            .bigJoker, .smallJoker, .two, .two, .ace, .ace, .king, .queen, .jack,
            .ten, .ten, .ten, .ten, .nine, .eight, .seven, .six,
        ]

        // 帧0：叫牌阶段产出一个待清屏的「必抢」推荐
        _ = pipeline.processReport(
            makePipelineReport(
                label: "bidding_17",
                hand: hand17,
                leftCount: 17,
                rightCount: 17,
                isBiddingOrDoublingStage: true,
                recognizedAt: t0
            ),
            tracker: tracker,
            sourceKind: .appIntent
        )
        await pipeline.waitForPendingInferenceForTesting()
        XCTAssertEqual(pipeline.currentRecommendation?.kind, .bidding)
        let speechCountAfterBid = synth.spokenTexts.count

        // 帧1：右家当选地主加倍中（20张） -> 立即清掉「必抢」残余
        _ = pipeline.processReport(
            makePipelineReport(
                label: "right_ll_doubling",
                hand: hand17,
                leftCount: 17,
                rightCount: 20,
                isBiddingOrDoublingStage: true,
                recognizedAt: t0.addingTimeInterval(3)
            ),
            tracker: tracker,
            sourceKind: .appIntent
        )
        await pipeline.waitForPendingInferenceForTesting()
        XCTAssertEqual(pipeline.landlordSeat, .rightOpponent)
        XCTAssertNil(pipeline.currentRecommendation, "进入右家地主加倍后必须清屏过时叫牌推荐")

        // 帧2：右家出牌 [3] (left=17, right=19, isSelfTurn=false) -> 左家尚未表态，严禁抢算！
        let outRight = pipeline.processReport(
            makePipelineReport(
                label: "right_plays_3",
                hand: hand17,
                tablePlays: [makeSeatPlay(.right, [.three], tag: "r3")],
                leftCount: 17,
                rightCount: 19,
                isBiddingOrDoublingStage: false,
                isSelfTurn: false,
                recognizedAt: t0.addingTimeInterval(6)
            ),
            tracker: tracker,
            sourceKind: .appIntent
        )
        await pipeline.waitForPendingInferenceForTesting()
        XCTAssertFalse(outRight.didTriggerVoiceEvaluation, "右家出牌但左家未表态时严禁抢算")
        XCTAssertNil(pipeline.currentRecommendation)
        XCTAssertEqual(synth.spokenTexts.count, speechCountAfterBid)

        // 帧3：左家（上家）跟出 [8] (left=16, right=19, isSelfTurn=false，按钮未亮) -> 必须立即抢算并刷新画中画！
        let outLeft = pipeline.processReport(
            makePipelineReport(
                label: "left_plays_8",
                hand: hand17,
                tablePlays: [makeSeatPlay(.left, [.eight], tag: "l8")],
                leftCount: 16,
                rightCount: 19,
                isBiddingOrDoublingStage: false,
                isSelfTurn: false,
                recognizedAt: t0.addingTimeInterval(8)
            ),
            tracker: tracker,
            sourceKind: .appIntent
        )
        XCTAssertTrue(outLeft.didTriggerVoiceEvaluation, "左家刚落合法牌且牌局未结束必须立即抢算")
        await pipeline.waitForPendingInferenceForTesting()
        let leftRec = try XCTUnwrap(pipeline.currentRecommendation)
        XCTAssertEqual(synth.spokenTexts.count, speechCountAfterBid + 1)

        // 帧3b：左家 [8] 仍在桌面滞留、按钮暂未亮起 -> 必须保留刚抢算好的画中画建议
        _ = pipeline.processReport(
            makePipelineReport(
                label: "left_plays_8_hold",
                hand: hand17,
                tablePlays: [makeSeatPlay(.left, [.eight], tag: "l8")],
                leftCount: 16,
                rightCount: 19,
                isBiddingOrDoublingStage: false,
                isSelfTurn: false,
                recognizedAt: t0.addingTimeInterval(9)
            ),
            tracker: tracker,
            sourceKind: .appIntent
        )
        XCTAssertEqual(pipeline.currentRecommendation, leftRec)

        // 帧4：我方按钮亮起 (isSelfTurn=true) 应对同一手左家 [8] -> 共享 turnToken，严禁重复播报
        _ = pipeline.processReport(
            makePipelineReport(
                label: "left_8_self_turn_lit",
                hand: hand17,
                tablePlays: [makeSeatPlay(.left, [.eight], tag: "l8")],
                leftCount: 16,
                rightCount: 19,
                isBiddingOrDoublingStage: false,
                isSelfTurn: true,
                recognizedAt: t0.addingTimeInterval(10)
            ),
            tracker: tracker,
            sourceKind: .appIntent
        )
        await pipeline.waitForPendingInferenceForTesting()
        XCTAssertNotNil(pipeline.currentRecommendation)
        XCTAssertEqual(synth.spokenTexts.count, speechCountAfterBid + 1, "左家抢算播报后按钮亮起不得重复播报")
    }

    // T_V100_7: 刚出完牌/等待左家时过时推荐即时清屏，且左家剩1张出完终局时严禁抢算或必胜短路
    @MainActor
    func testT_V100_7_StaleRecommendationClearsImmediatelyAndEndgameStillBlocked() async throws {
        // A. 我方刚出完一手牌切换至等待态 -> 必须立刻清屏
        let synth = V100MockSynth()
        let pipeline = AutoFramePipeline(
            traceLogURL: nil,
            voiceAdvisor: VoiceAdvisorEngine(routeInspector: V100MockRoute(), synthesizer: synth)
        )
        pipeline.setDouZeroEnabled(true)
        pipeline.setDouZeroPlayStyle(.aggressive)
        pipeline.setAdvisorOutputMode(.visualAndEarpiece)

        let tracker = GameTrackerState(roundId: "v100-clear-and-endgame")
        let t0 = Date(timeIntervalSince1970: 1_764_862_000)
        let hand17: [CardRank] = [
            .two, .ace, .king, .king, .queen, .jack, .ten, .ten, .nine,
            .nine, .eight, .seven, .six, .five, .four, .three, .three,
        ]
        _ = pipeline.processReport(
            makePipelineReport(label: "deal", hand: hand17, leftCount: 20, rightCount: 17, recognizedAt: t0),
            tracker: tracker,
            sourceKind: .appIntent
        )
        // 左家出 [4] -> 抢算产生建议
        _ = pipeline.processReport(
            makePipelineReport(
                label: "left_4",
                hand: hand17,
                tablePlays: [makeSeatPlay(.left, [.four], tag: "l4")],
                leftCount: 19,
                rightCount: 17,
                isSelfTurn: false,
                recognizedAt: t0.addingTimeInterval(2)
            ),
            tracker: tracker,
            sourceKind: .appIntent
        )
        await pipeline.waitForPendingInferenceForTesting()
        XCTAssertNotNil(pipeline.currentRecommendation)

        // 我方打出 [3, 3]? 先假设我方出单 [5] 压过（手牌少 5）-> 立即清屏为 nil
        var hand16 = hand17
        if let idx = hand16.firstIndex(of: .five) { hand16.remove(at: idx) }
        _ = pipeline.processReport(
            makePipelineReport(
                label: "self_played_5",
                hand: hand16,
                tablePlays: [makeSeatPlay(.selfSeat, [.five], tag: "s5")],
                leftCount: 19,
                rightCount: 17,
                isSelfTurn: false,
                recognizedAt: t0.addingTimeInterval(4)
            ),
            tracker: tracker,
            sourceKind: .appIntent
        )
        await pipeline.waitForPendingInferenceForTesting()
        XCTAssertNil(pipeline.currentRecommendation, "刚出完牌不再停留在过时推荐，必须即时清屏")

        // B. 终局拦截不误伤：左家地主仅剩 1 张打出最后一张 [Q] (leftCount=1 -> 0) -> 严禁因「左家落牌」触发抢算或必胜短路
        let endSynth = V100MockSynth()
        let endPipeline = AutoFramePipeline(
            traceLogURL: nil,
            voiceAdvisor: VoiceAdvisorEngine(routeInspector: V100MockRoute(), synthesizer: endSynth)
        )
        endPipeline.setDouZeroEnabled(true)
        endPipeline.setAdvisorOutputMode(.visualAndEarpiece)
        let endRoundId = "v100-left-endgame"
        let endSelfHand: [CardRank] = [.king]
        let endLeftHand: [CardRank] = [.queen]
        let endRightHand: [CardRank] = [.two, .two, .ace, .ten, .nine]
        var endPlayed = CardRank.initialCountMap()
        for c in endSelfHand + endLeftHand + endRightHand { endPlayed[c, default: 0] -= 1 }
        let endSnap = GameTrackerSnapshot(
            formatVersion: SessionPersistence.formatVersion,
            appVersion: SessionPersistence.currentAppVersion,
            appBuild: SessionPersistence.currentAppBuild,
            savedAt: t0.addingTimeInterval(8),
            roundSequence: 3,
            roundId: endRoundId,
            phaseRaw: GamePhase.playing.rawValue,
            landlordRaw: PlayerSeat.left.rawValue,
            hasSelfHand: true,
            kittyMerged: false,
            knownHand: ["K": 1],
            publicKitty: [],
            playedCards: Dictionary(uniqueKeysWithValues: endPlayed.map { ($0.key.rawValue, $0.value) }),
            confirmedEventIds: [],
            consecutivePasses: 0,
            viewModeRaw: CountingViewMode.unknownOutsideHand.rawValue,
            playHistory: [DouZeroPlayRecord(seq: 1, seat: .right, cards: [.four], timestamp: t0)],
            pipelineState: PipelineRuntimeSnapshot(
                liveSelfHand: ["K": 1],
                landlordSeat: .leftOpponent,
                landlordLockSource: .math20,
                exclusionLastValidLeft: 1,
                exclusionLastValidRight: 5,
                exclusionMinLeft: 1,
                exclusionMinRight: 5,
                exclusionFormalLatched: true
            )
        )
        let endTracker = GameTrackerState(roundId: endRoundId)
        XCTAssertTrue(endTracker.restore(from: endSnap))
        endPipeline.restorePipelineRuntimeState(from: endSnap.pipelineState, tracker: endTracker)

        let outEnd = endPipeline.processReport(
            makePipelineReport(
                label: "left_last_Q",
                hand: [.king],
                tablePlays: [makeSeatPlay(.left, [.queen], tag: "lQ_last")],
                leftCount: 0,
                rightCount: 5,
                isSelfTurn: false,
                recognizedAt: t0.addingTimeInterval(10)
            ),
            tracker: endTracker,
            sourceKind: .appIntent
        )
        await endPipeline.waitForPendingInferenceForTesting()
        XCTAssertFalse(outEnd.didTriggerVoiceEvaluation, "左家出完最后一张终局时严禁触发左家抢算")
        XCTAssertNil(endPipeline.currentRecommendation)
        XCTAssertTrue(endSynth.spokenTexts.isEmpty)
    }
}
