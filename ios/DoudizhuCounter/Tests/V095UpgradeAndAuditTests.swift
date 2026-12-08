//
// V095UpgradeAndAuditTests.swift
// DoudizhuCounterCoreTests (Alpha v0.9.5 - Endgame short-circuit, Python parity, CCW turn queue, PiP force refresh, tentative-heal rollback, earpiece hard-lock & calculator disguise)
//
import Foundation
import XCTest
@testable import DoudizhuCounterCore

private struct V095EndgameGoldenFile: Decodable {
    struct RankedItem: Decodable {
        let index: Int
        let label: String
        let cards: [Int]
        let raw_score: Double
        let win_percent: Int
    }

    struct CaseEntry: Decodable {
        let case_id: String
        let title: String
        let family: String
        let role: String
        let my_hand: [Int]
        let other_hand: [Int]
        let played_by_seat: [String: [Int]]
        let last_move_global: [Int]
        let last_move_by_seat: [String: [Int]]
        let cards_left_by_seat: [String: Int]
        let bomb_num: Int
        let history_moves: [[Int]]
        let legal_actions: [[Int]]
        let action_labels: [String]
        let z_5x162: [[Float]]
        let x_batch: [[Float]]
        let ref_values: [Float]
        let top3: [RankedItem]
    }

    let cases: [CaseEntry]
}

@MainActor
private final class MockAudioRouteInspector: AudioRouteInspecting {
    var onRouteChanged: (([AudioOutputPortKind]) -> Void)?
    var currentOutputPorts: [AudioOutputPortKind]

    init(ports: [AudioOutputPortKind]) {
        self.currentOutputPorts = ports
    }

    func simulateRouteChange(to ports: [AudioOutputPortKind]) {
        self.currentOutputPorts = ports
        onRouteChanged?(ports)
    }
}

@MainActor
private final class MockSpeechSynthesizer: SpeechSynthesizing {
    private(set) var isSpeaking: Bool = false
    private(set) var spokenTexts: [String] = []
    private(set) var spokenRates: [Float] = []
    private(set) var stopCallCount: Int = 0

    func speak(text: String, rate: Float) {
        isSpeaking = true
        spokenTexts.append(text)
        spokenRates.append(rate)
    }

    func stopSpeakingImmediately() {
        stopCallCount += 1
        isSpeaking = false
    }
}

final class V095UpgradeAndAuditTests: XCTestCase {
    private func locateV095GoldenURL() throws -> URL {
        #if SWIFT_PACKAGE
        if let url = Bundle.module.url(forResource: "v095_endgame_audit_golden", withExtension: "json", subdirectory: "Fixtures")
            ?? Bundle.module.url(forResource: "v095_endgame_audit_golden", withExtension: "json") {
            return url
        }
        #endif
        let fallback = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures")
            .appendingPathComponent("v095_endgame_audit_golden.json")
        if FileManager.default.isReadableFile(atPath: fallback.path) {
            return fallback
        }
        throw NSError(domain: "V095UpgradeAndAuditTests", code: 1, userInfo: [
            NSLocalizedDescriptionKey: "Missing v095_endgame_audit_golden.json fixture",
        ])
    }

    private func rankFromEnvCode(_ code: Int) -> CardRank? {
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
        case 30: return .bigJoker
        default: return nil
        }
    }

    private func makeReport(
        label: String,
        hand: [CardRank],
        tablePlays: [TableSeatPlay] = [],
        leftCount: Int? = nil,
        rightCount: Int? = nil,
        isSelfTurn: Bool = false,
        isFreeLead: Bool = false,
        receivedAt: Date = Date()
    ) -> ScreenshotRecognitionReport {
        let readings = hand.enumerated().map { idx, rank in
            RecognizedCardReading(
                id: UUID(),
                rank: rank,
                count: 1,
                box: IntRect(x: 120 + idx * 80, y: 700, width: 60, height: 90),
                confidence: 0.97,
                margin: 0.30,
                gameRegion: .hand,
                sourceLabel: label,
                recognizedAt: receivedAt,
                status: .confirmed,
                anomalyNote: nil
            )
        }
        let mergedTable = tablePlays.flatMap(\.cards)
        return ScreenshotRecognitionReport(
            engineVersion: "v095-test",
            readings: readings,
            handRanks: hand.map { Optional($0) },
            tableStatus: tablePlays.isEmpty ? "empty" : "visible",
            tableCards: mergedTable,
            tableBox: tablePlays.first?.box,
            tableGuide: nil,
            tableFingerprint: tablePlays.first?.fingerprint,
            tablePlays: tablePlays,
            leftRemainingCount: leftCount,
            rightRemainingCount: rightCount,
            leftCountConfidence: leftCount != nil ? 0.97 : nil,
            rightCountConfidence: rightCount != nil ? 0.97 : nil,
            normalized: false,
            imageWidth: 2556,
            imageHeight: 1179,
            sourceLabel: label,
            recognizedAt: receivedAt,
            processingTimeMs: 12.0,
            anomalyState: nil,
            isBiddingOrDoublingStage: false,
            isSelfActionTurnVisible: isSelfTurn,
            isFreeLeadTurn: isFreeLead,
            selfTurnHitFeatures: isSelfTurn ? ["黄色出牌键"] : []
        )
    }

    private func seatPlay(_ seat: PlayerSeat, _ cards: [CardRank], tag: String) -> TableSeatPlay {
        let x: Int = {
            switch seat {
            case .left: return 360
            case .selfSeat, .top: return 1180
            case .right: return 1900
            }
        }()
        return TableSeatPlay(
            seat: seat,
            status: "visible",
            cards: cards,
            box: IntRect(x: x, y: 280, width: 160, height: 120),
            fingerprint: "\(seat.rawValue)-\(tag)",
            minConfidence: 0.97,
            minMargin: 0.30
        )
    }

    // T_V095_1: 「一手清手必胜」硬规则短路 + 官方 Python DouZero 局3(08:19:26)与局4(08:20:23)逐位对拍
    func testT_V095_1_OneHandGuaranteedWinShortCircuitAndPythonParity() throws {
        let repo = DouZeroWeightRepository.shared
        let provider = DouZeroRealNeuralPolicyProvider(repository: repo)
        let engine = DouZeroDecisionEngine(provider: provider)

        // 1. 现场1（局4 08:20:23）：农民自由先手 [10 10 3 3 3]，无论 WP 还是 ADP 都必须短路返回 三3带对10 (必胜 100%)，严禁推荐 单3
        let hand5: [CardRank] = [.ten, .ten, .three, .three, .three]
        let outside13: [CardRank] = [.bigJoker, .two, .two, .ace, .king, .queen, .jack, .nine, .eight, .seven, .six, .five, .four]
        let snap1 = DouZeroStateSnapshot(
            roundSequence: 4,
            roundId: "v095-scene1",
            selfHand: LegalMoveGenerator.countMap(from: hand5),
            selfHandCards: hand5,
            landlordSeat: .leftOpponent,
            selfRole: .landlordDownriver,
            publicKittyCards: [],
            landlordGuaranteedKitty: [],
            unknownOutsideHand: LegalMoveGenerator.countMap(from: outside13),
            leftRemainingCount: 8,
            rightRemainingCount: 5,
            playHistory: [DouZeroPlayRecord(seq: 1, seat: .left, cards: [.ace, .ace], timestamp: Date())],
            lastValidPlay: nil,
            isLedgerClean: true,
            isFreeLead: true
        )
        for style in DouZeroPlayStyle.userSelectableStyles {
            let rec = try XCTUnwrap(engine.recommendPlay(snapshot: snap1, targetToBeat: nil, style: style))
            XCTAssertEqual(rec.kind, .playMove)
            XCTAssertTrue(rec.isGuaranteedWin)
            XCTAssertEqual(rec.winPercentInt, 100)
            XCTAssertEqual(rec.primaryLabel, "三3带对10")
            XCTAssertEqual(Set(rec.recommendedCards), Set(hand5))
            XCTAssertEqual(rec.recommendedCards.count, 5)
            XCTAssertNotEqual(rec.primaryLabel, "单3")
            XCTAssertTrue(rec.pipCompactText.contains("必胜"))
            XCTAssertEqual(rec.decisionAudit?.chosenLabel, "必胜·三3带对10")
        }

        // 2. 跟牌场景同样支持一手清手必胜（如 [10 10 6 6 6] 接三带对 [4 4 4 5 5]）
        let followWinHand: [CardRank] = [.ten, .ten, .six, .six, .six]
        let targetTriplePair = try XCTUnwrap(DoudizhuRules.classify([.four, .four, .four, .five, .five]))
        let followSnap = DouZeroStateSnapshot(
            roundSequence: 4,
            roundId: "v095-scene1-follow",
            selfHand: LegalMoveGenerator.countMap(from: followWinHand),
            selfHandCards: followWinHand,
            landlordSeat: .leftOpponent,
            selfRole: .landlordDownriver,
            publicKittyCards: [],
            landlordGuaranteedKitty: [],
            unknownOutsideHand: LegalMoveGenerator.countMap(from: [.two, .ace]),
            leftRemainingCount: 2,
            rightRemainingCount: 1,
            playHistory: [DouZeroPlayRecord(seq: 1, seat: .left, cards: [.four, .four, .four, .five, .five], timestamp: Date())],
            lastValidPlay: DouZeroPlayRecord(seq: 1, seat: .left, cards: [.four, .four, .four, .five, .five], timestamp: Date()),
            isLedgerClean: true,
            isFreeLead: false
        )
        let followRec = try XCTUnwrap(engine.recommendPlay(snapshot: followSnap, targetToBeat: targetTriplePair, style: .aggressive))
        XCTAssertTrue(followRec.isGuaranteedWin)
        XCTAssertEqual(followRec.winPercentInt, 100)
        XCTAssertEqual(followRec.primaryLabel, "三6带对10")

        // 3. 官方 Python 逐位对拍校验（z_5x162, x_batch, Forward raw values & Top-1）
        let golden = try JSONDecoder().decode(V095EndgameGoldenFile.self, from: Data(contentsOf: locateV095GoldenURL()))
        XCTAssertGreaterThanOrEqual(golden.cases.count, 5)
        var maxAbsDiff: Float = 0

        for c in golden.cases {
            let family: DouZeroModelFamily = (c.family == "adp") ? .adp : .wp
            let role: DouZeroModelRole = {
                switch c.role {
                case "landlord": return .landlord
                case "landlord_up": return .landlordUp
                default: return .landlordDown
                }
            }()
            let model = try repo.model(family: family, role: role)
            let zFlat = c.z_5x162.flatMap { $0 }
            let xFlat = c.x_batch.flatMap { $0 }
            let swiftVals = model.evaluateBatch(z5x162: zFlat, xBatch: xFlat, candidateCount: c.legal_actions.count)
            XCTAssertEqual(swiftVals.count, c.ref_values.count)
            for (sv, pv) in zip(swiftVals, c.ref_values) {
                maxAbsDiff = max(maxAbsDiff, abs(sv - pv))
            }
            let swiftTopIdx = swiftVals.enumerated().max(by: { $0.element < $1.element })?.offset ?? -1
            XCTAssertEqual(swiftTopIdx, c.top3.first?.index, "Top-1 parity mismatch for \(c.case_id)")

            if c.case_id.hasPrefix("scene2_landlord_left2") {
                // Verify Scene 2 (地主[大 2 AAAA Q J]面对左家剩2张出JJJ3) ranks 炸弹A #1 cleanly in Swift
                let llHand = c.my_hand.compactMap(rankFromEnvCode)
                let otherHand = c.other_hand.compactMap(rankFromEnvCode)
                let upPlayed = (c.played_by_seat["landlord_up"] ?? []).compactMap(rankFromEnvCode)
                let dnPlayed = (c.played_by_seat["landlord_down"] ?? []).compactMap(rankFromEnvCode)
                let historyRecords: [DouZeroPlayRecord] = [
                    DouZeroPlayRecord(seq: 1, seat: .selfSeat, cards: [.six, .five, .five, .five], timestamp: Date()),
                    DouZeroPlayRecord(seq: 2, seat: .selfSeat, cards: [.king, .king], timestamp: Date()),
                    DouZeroPlayRecord(seq: 3, seat: .left, cards: [.jack, .jack, .jack, .three], timestamp: Date()),
                ]
                _ = upPlayed
                _ = dnPlayed
                let sc2Snap = DouZeroStateSnapshot(
                    roundSequence: 3,
                    roundId: "v095-sc2",
                    selfHand: LegalMoveGenerator.countMap(from: llHand),
                    selfHandCards: llHand,
                    landlordSeat: .selfPlayer,
                    selfRole: .landlord,
                    publicKittyCards: [],
                    landlordGuaranteedKitty: [],
                    unknownOutsideHand: LegalMoveGenerator.countMap(from: otherHand),
                    leftRemainingCount: 2,
                    rightRemainingCount: 8,
                    playHistory: historyRecords,
                    lastValidPlay: historyRecords.last,
                    isLedgerClean: true,
                    isFreeLead: false
                )
                let built = DouZeroOfficialFeatureBuilder.buildBatchInputs(
                    snapshot: sc2Snap,
                    candidates: c.legal_actions.map { actCodes in
                        let r = actCodes.compactMap(rankFromEnvCode)
                        return DouZeroCandidateMove(cards: r, handPlay: r.isEmpty ? nil : DoudizhuRules.classify(r))
                    }
                )
                XCTAssertEqual(built.z5x162, zFlat, "z_5x162 must match Python env.py bit-for-bit on Scene 2")
            }
        }
        XCTAssertLessThan(maxAbsDiff, 0.01)
    }

    // T_V095_2: z_batch 3人逆时针轮转状态机（同帧不倒序、零双倍PASS、右出末尾必补左PASS）
    @MainActor
    func testT_V095_2_CounterClockwiseTurnQueueNoInversionNoDoublePassAndTrailingLeftPass() {
        // 1. Consecutive leads by same seat -> strictly TWO passes (never 4x PASS!)
        let consecutiveSelf = [
            DouZeroPlayRecord(seq: 1, seat: .selfSeat, cards: [.seven], timestamp: Date()),
            DouZeroPlayRecord(seq: 2, seat: .selfSeat, cards: [.nine], timestamp: Date()),
        ]
        let normConsecutive = DouZeroOfficialFeatureBuilder.normalizedTurnSequence(from: consecutiveSelf, isFreeLead: false, isSelfTurn: false)
        XCTAssertEqual(normConsecutive.map(\.seat), [.selfSeat, .right, .left, .selfSeat])
        XCTAssertEqual(normConsecutive.map(\.cards), [[.seven], [], [], [.nine]])

        // 2. Right teammate plays K K, left passes, now self turn (isFreeLead = false) -> MUST append trailing left:PASS!
        let rightPlayRecords = [
            DouZeroPlayRecord(seq: 1, seat: .selfSeat, cards: [.seven], timestamp: Date()),
            DouZeroPlayRecord(seq: 2, seat: .right, cards: [.king, .king], timestamp: Date()),
        ]
        let normTrailing = DouZeroOfficialFeatureBuilder.normalizedTurnSequence(from: rightPlayRecords, isFreeLead: false, isSelfTurn: true)
        XCTAssertEqual(normTrailing.map(\.seat), [.selfSeat, .right, .left])
        XCTAssertEqual(normTrailing.map(\.cards), [[.seven], [.king, .king], []])
        // Verify no consecutive identical seats anywhere
        for i in 1..<normTrailing.count {
            XCTAssertNotEqual(normTrailing[i].seat, normTrailing[i - 1].seat)
        }

        // 3. Simultaneous same-frame ordering even if right (.jack) enters before self (.seven)
        let ordered = DouZeroOfficialFeatureBuilder.orderSimultaneousFramePlays(
            [(seat: .right, cards: [.jack]), (seat: .selfSeat, cards: [.seven])],
            previousActor: .left,
            landlordSeat: .leftOpponent
        )
        XCTAssertEqual(ordered.map(\.seat), [.selfSeat, .right])

        // 4. End-to-end AutoFramePipeline simultaneous self 7 + right J with AtomicCardLedger active
        let tracker = GameTrackerState(roundId: "v095-ccw")
        let pipeline = AutoFramePipeline(traceLogURL: nil)
        let fullHand: [CardRank] = [
            .bigJoker, .two, .two, .ace, .king, .queen, .jack, .ten, .nine,
            .eight, .seven, .six, .five, .four, .four, .three, .three,
        ]
        _ = pipeline.processReport(
            makeReport(label: "open", hand: fullHand, leftCount: 20, rightCount: 17),
            tracker: tracker,
            sourceKind: .appIntent
        )
        _ = pipeline.processReport(
            makeReport(label: "left_lead_4", hand: fullHand, tablePlays: [seatPlay(.left, [.four], tag: "l4")], leftCount: 19, rightCount: 17),
            tracker: tracker,
            sourceKind: .appIntent
        )
        let afterSelf7 = Array(fullHand.filter { $0 != .seven })
        XCTAssertEqual(afterSelf7.count, 16)
        _ = pipeline.processReport(
            makeReport(
                label: "simul_self7_rightJ",
                hand: afterSelf7,
                tablePlays: [seatPlay(.selfSeat, [.seven], tag: "s7"), seatPlay(.right, [.jack], tag: "rJ")],
                leftCount: 19,
                rightCount: 16,
                isSelfTurn: false
            ),
            tracker: tracker,
            sourceKind: .appIntent
        )
        XCTAssertEqual(tracker.playHistory.map(\.seat), [.left, .selfSeat, .right])
        XCTAssertEqual(tracker.playHistory.map(\.cards), [[.four], [.seven], [.jack]])
    }

    // T_V095_3: 牌数未变时切入我方出牌/自由先手，强制刷新 PiP 并触发语音判定
    @MainActor
    func testT_V095_3_FreeLeadTurnTransitionForcesPiPRefreshAndVoiceTrigger() async {
        let tracker = GameTrackerState(roundId: "v095-pip-refresh")
        let mockRoute = MockAudioRouteInspector(ports: [.bluetoothA2DP])
        let mockSynth = MockSpeechSynthesizer()
        let voice = VoiceAdvisorEngine(routeInspector: mockRoute, synthesizer: mockSynth)
        let defaultsSuite = "v095.t3.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: defaultsSuite)!
        defer { UserDefaults.standard.removePersistentDomain(forName: defaultsSuite) }

        let pipeline = AutoFramePipeline(traceLogURL: nil, preferencesDefaults: defaults, voiceAdvisor: voice)
        pipeline.setDouZeroEnabled(true)
        pipeline.setAdvisorOutputMode(.visualAndEarpiece)

        let hand17: [CardRank] = [
            .bigJoker, .two, .ace, .king, .queen, .jack, .ten, .nine, .eight,
            .seven, .six, .five, .four, .four, .three, .three, .queen,
        ]
        var pipRefreshCalls = 0

        // Frame 1: Left landlord leads 3 (20 -> 19), then self beats with 4 (17 -> 16); afterwards wait on right peasant
        _ = pipeline.processReport(
            makeReport(label: "open_deal", hand: hand17, leftCount: 20, rightCount: 17, isSelfTurn: false, isFreeLead: false),
            tracker: tracker,
            sourceKind: .appIntent
        )
        _ = pipeline.processReport(
            makeReport(label: "left_lead_3", hand: hand17, tablePlays: [seatPlay(.left, [.three], tag: "l3")], leftCount: 19, rightCount: 17, isSelfTurn: true, isFreeLead: false),
            tracker: tracker,
            sourceKind: .appIntent
        )
        var hand16 = hand17
        if let idx = hand16.firstIndex(of: .four) { hand16.remove(at: idx) }
        let out1 = pipeline.processReport(
            makeReport(label: "wait_opp", hand: hand16, tablePlays: [seatPlay(.selfSeat, [.four], tag: "s4")], leftCount: 19, rightCount: 17, isSelfTurn: false, isFreeLead: false),
            tracker: tracker,
            sourceKind: .appIntent
        ) {
            pipRefreshCalls += 1
            return (true, 2.0)
        }
        await pipeline.waitForPendingInferenceForTesting()
        XCTAssertEqual(out1.decision, .acceptedAutoRegistered)
        let callsAfterOpen = pipRefreshCalls

        // Frame 2: All counts IDENTICAL (16/19/17, empty table), ONLY turn transitions to self free lead!
        let out2 = pipeline.processReport(
            makeReport(label: "enter_free_lead", hand: hand16, leftCount: 19, rightCount: 17, isSelfTurn: true, isFreeLead: true),
            tracker: tracker,
            sourceKind: .appIntent
        ) {
            pipRefreshCalls += 1
            return (true, 2.0)
        }
        await pipeline.waitForPendingInferenceForTesting()

        XCTAssertTrue(out2.shouldRefreshPiP, "Transition to free lead MUST force PiP refresh even when counts didn't change")
        XCTAssertTrue(out2.didTriggerVoiceEvaluation)
        XCTAssertTrue(out2.diagnostic.pipRefreshed)
        XCTAssertGreaterThan(pipRefreshCalls, callsAfterOpen)
        XCTAssertEqual(mockSynth.spokenTexts.count, 1)
    }

    // T_V095_4: 短暂遮挡误触发 syncSelfHandReduction 后恢复，自动回滚误扣且零硬锁
    @MainActor
    func testT_V095_4_TransientHandOcclusionPendingHealAutoRollbackZeroHardLock() {
        let tracker = GameTrackerState(roundId: "v095-heal-rollback")
        let pipeline = AutoFramePipeline(traceLogURL: nil)

        // Open with 17 cards containing 4 Queens, then play 9 cards cleanly? Simpler: play 9 cards cleanly with visible table plays
        let open17: [CardRank] = [
            .king, .queen, .queen, .queen, .queen, .jack, .ten, .nine, .eight,
            .seven, .six, .five, .four, .four, .four, .three, .three,
        ]
        _ = pipeline.processReport(
            makeReport(label: "open17", hand: open17, leftCount: 20, rightCount: 17),
            tracker: tracker,
            sourceKind: .appIntent
        )
        // Left landlord opens with single 2 (20 -> 19) before peasants act
        _ = pipeline.processReport(
            makeReport(label: "left_lead_2", hand: open17, tablePlays: [seatPlay(.left, [.two], tag: "l2")], leftCount: 19, rightCount: 17),
            tracker: tracker,
            sourceKind: .appIntent
        )
        // Self plays straight 5-J + 3 3 (leaves [K Q Q Q Q 4 4 4] = 8 cards)
        let straight7: [CardRank] = [.five, .six, .seven, .eight, .nine, .ten, .jack]
        let afterS = open17.filter { !straight7.contains($0) }
        _ = pipeline.processReport(
            makeReport(label: "self_str", hand: afterS, tablePlays: [seatPlay(.selfSeat, straight7, tag: "s")], leftCount: 19, rightCount: 17),
            tracker: tracker,
            sourceKind: .appIntent
        )
        let hand8: [CardRank] = [.king, .queen, .queen, .queen, .queen, .four, .four, .four]
        _ = pipeline.processReport(
            makeReport(label: "self_33", hand: hand8, tablePlays: [seatPlay(.selfSeat, [.three, .three], tag: "33")], leftCount: 19, rightCount: 17),
            tracker: tracker,
            sourceKind: .appIntent
        )
        // Left & right also progress into mid-game (10 cards each)
        _ = pipeline.processReport(
            makeReport(label: "left_opp_play", hand: hand8, tablePlays: [seatPlay(.left, [.ace], tag: "la")], leftCount: 10, rightCount: 10),
            tracker: tracker,
            sourceKind: .appIntent
        )
        XCTAssertEqual(tracker.knownHandTotal, 8)
        XCTAssertEqual(tracker.knownHand[.queen], 4)

        // 08:15:51: Hand temporarily drops 2 Queens due to brief finger/effect occlusion; table empty & opponent counts unchanged!
        let occluded6: [CardRank] = [.king, .queen, .queen, .four, .four, .four]
        let outOccluded = pipeline.processReport(
            makeReport(label: "08:15:51_occluded", hand: occluded6, tablePlays: [], leftCount: 10, rightCount: 10),
            tracker: tracker,
            sourceKind: .appIntent
        )
        XCTAssertEqual(outOccluded.decision, .acceptedAutoRegistered)
        XCTAssertEqual(tracker.knownHandTotal, 6)

        // 08:15:56: Hand recovers all 4 Queens AND right opponent plays 8 8 8 6 (10 -> 6)!
        let outRecovered = pipeline.processReport(
            makeReport(
                label: "08:15:56_recovered",
                hand: hand8,
                tablePlays: [seatPlay(.right, [.eight, .eight, .eight, .six], tag: "r8886")],
                leftCount: 10,
                rightCount: 6
            ),
            tracker: tracker,
            sourceKind: .appIntent
        )
        XCTAssertNotEqual(outRecovered.decision, .anomalyRejected, "Must NOT hard-lock with Q conflict!")
        XCTAssertNil(outRecovered.diagnostic.conflictReason)
        XCTAssertEqual(tracker.knownHandTotal, 8)
        XCTAssertEqual(tracker.knownHand[.queen], 4)
        XCTAssertEqual(tracker.playedCards[.queen], 0)
        XCTAssertEqual(tracker.playedCards[.eight], 4) // 1 from earlier 5-J straight + 3 from right 8886
        XCTAssertEqual(tracker.playedCards[.six], 2)   // 1 from earlier 5-J straight + 1 from right 8886
        XCTAssertTrue(tracker.verifyFiveViewConservation())
        XCTAssertTrue(outRecovered.diagnostic.deductionActionsSummary?.contains("回滚短暂遮挡误扣") == true)
    }

    // T_V095_5: 三模输出切换、耳机独占防外放硬锁、拔耳机立刻中断与同回合防复读
    @MainActor
    func testT_V095_5_TriModeOutputEarpieceHardLockAndSameTurnDedup() {
        let mockRoute = MockAudioRouteInspector(ports: [.builtInSpeaker])
        let mockSynth = MockSpeechSynthesizer()
        let voice = VoiceAdvisorEngine(routeInspector: mockRoute, synthesizer: mockSynth)

        let recWin = DouZeroRecommendation(
            kind: .playMove,
            primaryLabel: "三3带对10",
            winProbability: 1.0,
            style: .balanced,
            engineBadge: "GuaranteedWinShortCircuit",
            candidateMovesCount: 7,
            recommendedCards: [.three, .three, .three, .ten, .ten],
            alternativeLabel: nil,
            isGuaranteedWin: true
        )
        XCTAssertEqual(VoiceAdvisorEngine.formatSpokenText(for: recWin), "必胜，三个三带对十")

        // 1. 纯视觉 mode: silent even with Bluetooth
        mockRoute.simulateRouteChange(to: [.bluetoothA2DP])
        XCTAssertEqual(voice.handleRecommendation(recWin, turnToken: "r1:t1", mode: .visualOnly), .skippedVisualOnly)
        XCTAssertEqual(mockSynth.spokenTexts.count, 0)

        // 2. Built-in speaker / receiver: strictly BLOCKED in 纯耳机 & 视觉+耳机
        mockRoute.simulateRouteChange(to: [.builtInSpeaker])
        XCTAssertEqual(voice.handleRecommendation(recWin, turnToken: "r1:t1", mode: .earpieceOnly), .blockedNoEarpiece(.builtInSpeaker))
        XCTAssertEqual(mockSynth.spokenTexts.count, 0)
        mockRoute.simulateRouteChange(to: [.builtInReceiver])
        XCTAssertEqual(voice.handleRecommendation(recWin, turnToken: "r1:t1", mode: .visualAndEarpiece), .blockedNoEarpiece(.builtInReceiver))
        XCTAssertEqual(mockSynth.spokenTexts.count, 0)

        // 3. Bluetooth headphones connected -> speaks once per turn
        mockRoute.simulateRouteChange(to: [.bluetoothA2DP])
        XCTAssertEqual(voice.handleRecommendation(recWin, turnToken: "r1:t1", mode: .earpieceOnly), .spoken("必胜，三个三带对十"))
        XCTAssertEqual(mockSynth.spokenTexts, ["必胜，三个三带对十"])
        XCTAssertTrue(mockSynth.isSpeaking)

        // 4. Same turn duplicate frame -> suppressed!
        XCTAssertEqual(voice.handleRecommendation(recWin, turnToken: "r1:t1", mode: .earpieceOnly), .skippedDuplicateSameTurn)
        XCTAssertEqual(mockSynth.spokenTexts.count, 1)

        // 5. Mid-speech unplug / Bluetooth disconnect -> immediate stopSpeakingImmediately()
        mockRoute.simulateRouteChange(to: [.builtInSpeaker])
        XCTAssertFalse(mockSynth.isSpeaking)
        XCTAssertGreaterThanOrEqual(mockSynth.stopCallCount, 1)

        // 6. New turn + wired headphones -> speaks again
        mockRoute.simulateRouteChange(to: [.headphones])
        let recStraight = DouZeroRecommendation(
            kind: .playMove,
            primaryLabel: "4-10顺",
            winProbability: 0.78,
            style: .balanced,
            engineBadge: "kwai/douzero_WP-landlord",
            candidateMovesCount: 5,
            recommendedCards: [.four, .five, .six, .seven, .eight, .nine, .ten],
            alternativeLabel: nil
        )
        XCTAssertEqual(voice.handleRecommendation(recStraight, turnToken: "r1:t2", mode: .visualAndEarpiece), .spoken("顺子，四到十"))
        XCTAssertEqual(mockSynth.spokenTexts.last, "顺子，四到十")

        // 7. Plain-text diagnostic log includes 输出= and 播报=
        let sampleRec = FrameDiagnosticRecord(
            id: UUID(),
            receivedAt: Date(),
            roundSequence: 1,
            roundId: "r-log",
            sourceLabel: "s",
            sourceKind: .appIntent,
            sourceCode: "app_intent",
            imageSize: "2556x1179",
            recognizedHandSummary: "5张",
            recognizedTableSummary: "空",
            minConfidence: 0.97,
            minMargin: 0.30,
            beforeFiveViews: "b",
            afterFiveViews: "a",
            dedupStatus: "未重复",
            dedupBlocked: false,
            autoResetTriggered: false,
            autoResetRule: nil,
            remainingTotalAfter: 10,
            decision: .acceptedAutoRegistered,
            failureOrRejectionReason: nil,
            pipRefreshed: true,
            pipModeLabel: "未知",
            pipError: nil,
            opponentCountsSummary: nil,
            reconciliationDelta: 0,
            activeMysteriesCount: 0,
            exclusionRuleHits: [],
            autoDeducedPlay: nil,
            conflictReason: nil,
            decodeMs: 1,
            recognizeMs: 10,
            stateUpdateMs: 2,
            pipRefreshMs: 2,
            totalMs: 15,
            outputModeLabel: AdvisorOutputMode.earpieceOnly.rawValue,
            voiceStatusSummary: VoiceSpeechOutcome.spoken("必胜，三个三带对十").logSummary
        )
        let logText = DecisionTraceLogger.formatPlainText(records: [sampleRec])
        XCTAssertTrue(logText.contains("输出=纯耳机"))
        XCTAssertTrue(logText.contains("播报=已读(耳机:必胜，三个三带对十)"))
    }

    // T_V095_6: 计算器四则运算、错误暗码拦截、默认8888=与自定义改密解锁、后台/一键回锁零清盘
    @MainActor
    func testT_V095_6_CalculatorDisguiseArithmeticPasscodeAndZeroDeckMutation() {
        let suite = "v095.calc.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }

        let tracker = GameTrackerState(roundId: "v095-calc-session")
        let full17: [CardRank] = [
            .two, .ace, .ace, .king, .king, .queen, .queen, .jack, .ten,
            .nine, .eight, .seven, .six, .five, .four, .three, .three,
        ]
        XCTAssertTrue(tracker.setSelfHand(full17))
        XCTAssertEqual(tracker.unknownOutsideHandTotal, 37)

        let calc = CalculatorEngine(defaults: defaults)
        XCTAssertFalse(calc.isUnlocked)
        XCTAssertTrue(calc.autoLockOnBackground)

        // 1. Real arithmetic: 12 + 34 = 46; 9 / 2 = 4.5; 5 / 0 = 错误
        calc.inputDigit(1); calc.inputDigit(2)
        calc.selectOperator(.add)
        calc.inputDigit(3); calc.inputDigit(4)
        XCTAssertFalse(calc.pressEquals())
        XCTAssertEqual(calc.displayText, "46")
        XCTAssertFalse(calc.isUnlocked)

        calc.clearAll()
        calc.inputDigit(9)
        calc.selectOperator(.divide)
        calc.inputDigit(2)
        XCTAssertFalse(calc.pressEquals())
        XCTAssertEqual(calc.displayText, "4.5")

        calc.clearAll()
        calc.inputDigit(5)
        calc.selectOperator(.divide)
        calc.inputDigit(0)
        XCTAssertFalse(calc.pressEquals())
        XCTAssertEqual(calc.displayText, "错误")

        // 2. Wrong passcode -> must NOT unlock
        calc.clearAll()
        calc.inputDigit(1); calc.inputDigit(2); calc.inputDigit(3); calc.inputDigit(4)
        XCTAssertFalse(calc.pressEquals())
        XCTAssertFalse(calc.isUnlocked)

        // 3. Default passcode 8888 + = -> unlocks silently and resets screen to 0
        calc.clearAll()
        for _ in 0..<4 { calc.inputDigit(8) }
        XCTAssertTrue(calc.pressEquals())
        XCTAssertTrue(calc.isUnlocked)
        XCTAssertEqual(calc.displayText, "0")

        // 4. Custom passcode update (invalid rejected, valid 2580 saved)
        XCTAssertFalse(calc.updatePasscode("123"))   // too short
        XCTAssertFalse(calc.updatePasscode("12a4"))  // non-digit
        XCTAssertTrue(calc.updatePasscode("2580"))

        // 5. Re-lock & background auto-lock: clears screen to 0, NEVER resets active tracker deck!
        calc.lockImmediately()
        XCTAssertFalse(calc.isUnlocked)
        XCTAssertEqual(tracker.knownHandTotal, 17)
        XCTAssertEqual(tracker.unknownOutsideHandTotal, 37)

        // Old 8888 no longer unlocks
        for _ in 0..<4 { calc.inputDigit(8) }
        XCTAssertFalse(calc.pressEquals())
        XCTAssertFalse(calc.isUnlocked)

        // New passcode 2580 unlocks cleanly
        calc.clearAll()
        calc.inputDigit(2); calc.inputDigit(5); calc.inputDigit(8); calc.inputDigit(0)
        XCTAssertTrue(calc.pressEquals())
        XCTAssertTrue(calc.isUnlocked)

        // Background auto-lock works when enabled, preserves tracker state
        calc.handleAppDidEnterBackground()
        XCTAssertFalse(calc.isUnlocked)
        XCTAssertEqual(tracker.knownHandTotal, 17)
        XCTAssertEqual(tracker.unknownOutsideHandTotal, 37)

        // Disabled auto-lock keeps unlocked across background transition
        calc.inputDigit(2); calc.inputDigit(5); calc.inputDigit(8); calc.inputDigit(0)
        XCTAssertTrue(calc.pressEquals())
        calc.setAutoLockOnBackground(false)
        calc.handleAppDidEnterBackground()
        XCTAssertTrue(calc.isUnlocked)
    }
}
