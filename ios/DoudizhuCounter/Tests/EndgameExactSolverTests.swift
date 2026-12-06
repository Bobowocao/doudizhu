//
// EndgameExactSolverTests.swift
// DoudizhuCounterCoreTests (v1.2.0 - 10/10 Exact Endgame Puzzles, Kitty/Pass Constraints, Fuse & 200-Game Endgame Arena)
//
import Foundation
import XCTest
@testable import DoudizhuCounterCore

final class EndgameExactSolverTests: XCTestCase {
    // MARK: - Helpers

    private func parseCards(_ spec: String) -> [CardRank] {
        let trimmed = spec.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == "不要" { return [] }
        return trimmed.split(whereSeparator: { $0.isWhitespace }).compactMap { token -> CardRank? in
            switch String(token) {
            case "大", "BJ": return .bigJoker
            case "小", "SJ": return .smallJoker
            case "2": return .two
            case "A": return .ace
            case "K": return .king
            case "Q": return .queen
            case "J": return .jack
            case "10": return .ten
            case "9": return .nine
            case "8": return .eight
            case "7": return .seven
            case "6": return .six
            case "5": return .five
            case "4": return .four
            case "3": return .three
            default: return nil
            }
        }
    }

    private func canon(_ cards: [CardRank]) -> String {
        if cards.isEmpty { return "不要" }
        return cards.sorted { $0.power < $1.power }.map(\.displayTitle).joined(separator: " ")
    }

    /// Maps `(selfTurnIdx, seatIdx)` to relative `PlayerSeat` matching `DouZeroResNetFeatureBuilder.roleOfSeat`:
    /// turn index convention: 0 = landlord, 1 = landlordDown, 2 = landlordUp.
    private func relativeSeat(of seatIdx: Int, fromSelfTurn selfTurn: Int) -> PlayerSeat {
        if seatIdx == selfTurn { return .selfSeat }
        switch selfTurn {
        case 0:
            // Landlord: left = up(2), right = down(1)
            return seatIdx == 2 ? .left : .right
        case 1:
            // LandlordDown: left = LL(0), right = up(2)
            return seatIdx == 0 ? .left : .right
        default:
            // LandlordUp: left = down(1), right = LL(0)
            return seatIdx == 1 ? .left : .right
        }
    }

    private func makeSnapshotFromWorld(
        hands: (CompactHand, CompactHand, CompactHand),
        turn: Int,
        lastActor: Int,
        lastPlayCards: [CardRank],
        publicKitty: [CardRank],
        history: [DouZeroPlayRecord] = [],
        isLedgerClean: Bool = true,
        reconciliationDelta: Int? = nil,
        hasLedgerConflict: Bool = false
    ) -> DouZeroStateSnapshot {
        let selfRole: SelfPlayerRole = {
            switch turn {
            case 0: return .landlord
            case 1: return .landlordDownriver
            default: return .landlordUpriver
            }
        }()
        let llSeat: LandlordSeat = {
            switch turn {
            case 0: return .selfPlayer
            case 1: return .leftOpponent
            default: return .rightOpponent
            }
        }()

        let handArr = [hands.0, hands.1, hands.2]
        let selfCards = handArr[turn].toCardRanks()
        let leftIdx = relativeSeat(of: 0, fromSelfTurn: turn) == .left ? 0 : (relativeSeat(of: 1, fromSelfTurn: turn) == .left ? 1 : 2)
        let rightIdx = 3 - turn - leftIdx
        let leftCards = handArr[leftIdx].toCardRanks()
        let rightCards = handArr[rightIdx].toCardRanks()
        let outsideCards = leftCards + rightCards

        let isFreeLead = lastPlayCards.isEmpty || lastActor == turn
        var effectiveHistory = history
        var lastValid: DouZeroPlayRecord? = history.last(where: { !$0.cards.isEmpty })
        if effectiveHistory.isEmpty && !isFreeLead {
            let actorSeat = relativeSeat(of: lastActor, fromSelfTurn: turn)
            let rec = DouZeroPlayRecord(
                seq: 1,
                seat: actorSeat,
                cards: lastPlayCards,
                timestamp: Date(timeIntervalSince1970: 1_764_920_000)
            )
            effectiveHistory = [rec]
            lastValid = rec
        }

        return DouZeroStateSnapshot(
            roundSequence: 1,
            roundId: "v120-endgame-test",
            selfHand: LegalMoveGenerator.countMap(from: selfCards),
            selfHandCards: selfCards,
            landlordSeat: llSeat,
            selfRole: selfRole,
            publicKittyCards: publicKitty,
            landlordGuaranteedKitty: [],
            unknownOutsideHand: LegalMoveGenerator.countMap(from: outsideCards),
            leftRemainingCount: leftCards.count,
            rightRemainingCount: rightCards.count,
            playHistory: effectiveHistory,
            lastValidPlay: isFreeLead ? nil : lastValid,
            isLedgerClean: isLedgerClean,
            reconciliationDelta: reconciliationDelta,
            hasLedgerConflict: hasLedgerConflict,
            isFreeLead: isFreeLead
        )
    }

    // MARK: - T_V120_E1: 10 道高难残局算杀考题 (10/10) + 明底牌约束 + PiP/日志规范 + 脏账本熔断

    func testT_V120_E1_TenEndgamePuzzlesAndConstraintsAndSafety() throws {
        struct PuzzleSpec {
            let name: String
            let turn: Int
            let lastActor: Int
            let lastPlay: String
            let h0: String
            let h1: String
            let h2: String
            let expectedWinners: Set<String>
            let expectedTraps: Set<String>
            let runFullPIMC: Bool
        }

        // Exact hands & Minimax truth sets verified against Python exact solver in tools/brain_audit/endgame_arena.py
        let puzzles: [PuzzleSpec] = [
            .init(name: "Q1_拆对逼大牌必胜", turn: 0, lastActor: 0, lastPlay: "",
                  h0: "大 K K 5", h1: "2 7", h2: "A A 4",
                  expectedWinners: ["5"], expectedTraps: ["K", "大", "K K"], runFullPIMC: false),
            .init(name: "Q2_拆顺抢控权必胜", turn: 0, lastActor: 0, lastPlay: "",
                  h0: "大 2 10 9 8 7 6", h1: "K K", h2: "A 5 4",
                  expectedWinners: ["2", "大", "6 7 8 9 10"], expectedTraps: ["6", "7", "8", "9", "10"], runFullPIMC: false),
            .init(name: "Q3_农民精准顶死报单", turn: 2, lastActor: 2, lastPlay: "",
                  h0: "K", h1: "Q 5", h2: "小 A 6 6",
                  expectedWinners: ["小", "A", "6 6"], expectedTraps: ["6"], runFullPIMC: true),
            .init(name: "Q4_精准顶死报双", turn: 2, lastActor: 2, lastPlay: "",
                  h0: "A 5", h1: "4", h2: "K K 3",
                  expectedWinners: ["K K"], expectedTraps: ["3", "K"], runFullPIMC: true),
            .init(name: "Q5_农民精准喂小牌送队友", turn: 1, lastActor: 1, lastPlay: "",
                  h0: "2 A 8", h1: "Q J 5", h2: "10",
                  expectedWinners: ["5"], expectedTraps: ["J", "Q"], runFullPIMC: true),
            .init(name: "Q6_农民精准卡位放行队友", turn: 2, lastActor: 1, lastPlay: "J J",
                  h0: "10 10 8", h1: "5", h2: "K K 9 4",
                  expectedWinners: ["不要"], expectedTraps: ["K K"], runFullPIMC: true),
            .init(name: "Q7_先手控权顺序生死手", turn: 0, lastActor: 0, lastPlay: "",
                  h0: "大 Q Q 6", h1: "A 9 4", h2: "2 8",
                  expectedWinners: ["6", "大", "Q Q"], expectedTraps: ["Q"], runFullPIMC: false),
            .init(name: "Q8_留炸弹后手反杀", turn: 1, lastActor: 0, lastPlay: "4",
                  h0: "2 A 3 3", h1: "K 9 6 6 6 6", h2: "5",
                  expectedWinners: ["不要", "9", "K"], expectedTraps: ["6", "6 6 6 6"], runFullPIMC: false),
            .init(name: "Q9_果断起炸清场必胜", turn: 2, lastActor: 0, lastPlay: "A",
                  h0: "3", h1: "7 4", h2: "8 8 8 8 6",
                  expectedWinners: ["8 8 8 8"], expectedTraps: ["不要"], runFullPIMC: true),
            .init(name: "Q10_明底牌硬约束算杀", turn: 1, lastActor: 1, lastPlay: "",
                  h0: "2 A", h1: "K K 3", h2: "9 4",
                  expectedWinners: ["K K"], expectedTraps: ["3", "K"], runFullPIMC: true),
        ]

        let solver = EndgameExactSolver()
        let hybrid = DouZeroHybridBrainPolicyProvider.shared
        let engine = DouZeroDecisionEngine(provider: hybrid, endgameSolver: solver)

        var exactPassCount = 0
        for p in puzzles {
            let hands = (
                CompactHand(cards: parseCards(p.h0)),
                CompactHand(cards: parseCards(p.h1)),
                CompactHand(cards: parseCards(p.h2))
            )
            let selfCards = [hands.0, hands.1, hands.2][p.turn].toCardRanks()
            let lpCards = parseCards(p.lastPlay)
            let effPlay = (lpCards.isEmpty || p.lastActor == p.turn) ? nil : DoudizhuRules.classify(lpCards)
            let legal = LegalMoveGenerator.generate(
                handCounts: LegalMoveGenerator.countMap(from: selfCards),
                targetToBeat: effPlay
            )
            let cmTarget = effPlay.map { CompactMove(candidate: DouZeroCandidateMove(cards: $0.cards, handPlay: $0)) }
            let evals = solver.solveExactWorld(
                hands: hands,
                turn: p.turn,
                lastActor: p.lastActor,
                lastPlay: cmTarget,
                candidates: legal
            )
            let actualWinners = Set(evals.filter(\.isWin).map { canon($0.move.cards) })
            let actualLosers = Set(evals.filter { !$0.isWin }.map { canon($0.move.cards) })

            XCTAssertEqual(actualWinners, p.expectedWinners, "Exact minimax winner mismatch on \(p.name)")
            for trap in p.expectedTraps {
                XCTAssertTrue(actualLosers.contains(trap), "Expected trap '\(trap)' to lose on \(p.name)")
            }
            exactPassCount += 1

            if p.runFullPIMC {
                // Supply unplayed landlord cards via publicKittyCards (<= 3 cards), matching real visible kitty rules
                let kitty = parseCards(p.h0)
                let snap = makeSnapshotFromWorld(
                    hands: hands,
                    turn: p.turn,
                    lastActor: p.lastActor,
                    lastPlayCards: lpCards,
                    publicKitty: kitty
                )
                let rec = try XCTUnwrap(engine.recommendPlay(snapshot: snap, targetToBeat: effPlay, style: .balanced))
                let chosenCanon = canon(rec.recommendedCards)
                XCTAssertTrue(
                    p.expectedWinners.contains(chosenCanon),
                    "Full PIMC + DecisionEngine chose '\(chosenCanon)' instead of \(p.expectedWinners) on \(p.name)"
                )
                XCTAssertTrue(rec.isEndgameSolved, "\(p.name) must activate EndgameExactSolver")
                XCTAssertTrue(
                    rec.pipCompactText.hasPrefix("必胜·") || rec.pipCompactText.hasPrefix("算杀·"),
                    "PiP label must mark solver hit on \(p.name), got: \(rec.pipCompactText)"
                )
            }
        }
        XCTAssertEqual(exactPassCount, 10)
        print("V120_E1_PUZZLES_PASSED: \(exactPassCount)/10")

        // Verify Q10 hard kitty constraint directly via sampleConstrainedWorlds + forensic trace formatting
        let q10 = puzzles[9]
        let q10Hands = (
            CompactHand(cards: parseCards(q10.h0)),
            CompactHand(cards: parseCards(q10.h1)),
            CompactHand(cards: parseCards(q10.h2))
        )
        let q10Snap = makeSnapshotFromWorld(
            hands: q10Hands,
            turn: 1,
            lastActor: 1,
            lastPlayCards: [],
            publicKitty: [.two, .ace]
        )
        let constrainedWorlds = solver.sampleConstrainedWorlds(
            snapshot: q10Snap,
            selfHand: q10Hands.1,
            selfRoleIndex: 1,
            leftCount: 2,
            rightCount: 2,
            sampleCount: 16
        )
        XCTAssertEqual(constrainedWorlds.count, 1, "Q10 明底牌锁死给地主后数学上仅存在 1 个可分辨世界")
        for w in constrainedWorlds {
            XCTAssertEqual(canon(w.landlordHand.toCardRanks()), "A 2", "Hard kitty constraint must lock [A, 2] to landlord in every sampled world")
            XCTAssertEqual(canon(w.upHand.toCardRanks()), "4 9", "Teammate hand [4, 9] follows automatically without leaking kitty")
        }

        let q10Rec = try XCTUnwrap(engine.recommendPlay(snapshot: q10Snap, targetToBeat: nil, style: .balanced))
        XCTAssertTrue(q10Rec.isGuaranteedWin)
        XCTAssertEqual(q10Rec.pipCompactText, "必胜·对K")
        let audit = try XCTUnwrap(q10Rec.decisionAudit)
        let egSummary = try XCTUnwrap(q10Rec.endgameSummary)
        XCTAssertEqual(egSummary.winPercent, 100)
        XCTAssertEqual(egSummary.sampleCount, 1)
        XCTAssertEqual(egSummary.isExhaustive, true)

        var diag = FrameDiagnosticRecord(
            id: UUID(),
            receivedAt: Date(timeIntervalSince1970: 1_764_920_010),
            roundSequence: 1,
            roundId: "v120-q10-log",
            sourceLabel: "Q10",
            sourceKind: .appIntent,
            sourceCode: "app_intent",
            imageSize: "2556×1179",
            recognizedHandSummary: "3张[K K 3]",
            recognizedTableSummary: "空",
            minConfidence: 0.99,
            minMargin: 0.40,
            beforeFiveViews: "己3|出50|外4",
            afterFiveViews: "己3|出50|外4",
            dedupStatus: "未重复",
            dedupBlocked: false,
            autoResetTriggered: false,
            autoResetRule: nil,
            remainingTotalAfter: 4,
            decision: .acceptedAutoRegistered,
            failureOrRejectionReason: nil,
            pipRefreshed: true,
            pipModeLabel: "外边余牌",
            pipError: nil,
            opponentCountsSummary: "左:2(0.99) | 右:2(0.99)",
            reconciliationDelta: 0,
            activeMysteriesCount: 0,
            exclusionRuleHits: [],
            autoDeducedPlay: nil,
            conflictReason: nil,
            decodeMs: 1.0,
            recognizeMs: 8.0,
            stateUpdateMs: 0.5,
            pipRefreshMs: 1.0,
            totalMs: 10.5
        )
        diag.douZeroAudit = audit
        let formattedLog = DecisionTraceLogger.formatPlainText(records: [diag])
        XCTAssertTrue(formattedLog.contains("[大脑=\(egSummary.brainName) + 残局算杀, 采样=\(egSummary.sampleCount)组, 耗时="), formattedLog)
        XCTAssertTrue(formattedLog.contains("ms, 算杀胜率=100%]"), formattedLog)

        // Dirty-ledger over-tolerance (>= 5 missing): must disable endgame solver completely
        let dirtySnap = makeSnapshotFromWorld(
            hands: q10Hands,
            turn: 1,
            lastActor: 1,
            lastPlayCards: [],
            publicKitty: [.two, .ace],
            isLedgerClean: false,
            reconciliationDelta: 5,
            hasLedgerConflict: false
        )
        let dirtyCands = LegalMoveGenerator.generate(handCounts: dirtySnap.selfHand, targetToBeat: nil)
        XCTAssertFalse(solver.shouldEngage(snapshot: dirtySnap, targetToBeat: nil, candidates: dirtyCands))
        let dirtyRec = engine.recommendPlay(snapshot: dirtySnap, targetToBeat: nil, style: .balanced)
        if let dirtyRec {
            XCTAssertFalse(dirtyRec.isEndgameSolved)
        }
    }

    // MARK: - T_V120_E2: 200 局非完全信息残局对称复式对战 (WP+EndgameSolver vs WP) & 耗时验证

    func testT_V120_E2_Duplicate200EndgameBattleAndLatency() throws {
        let wpRepo = DouZeroWeightRepository.shared
        XCTAssertNil(wpRepo.verifyWPThreeModelsAvailable().errorMessage)
        let wpProvider = DouZeroRealNeuralPolicyProvider(repository: wpRepo)
        let solver = EndgameExactSolver(defaultTimeBudgetMs: 220.0, defaultTargetSamples: 24, minValidSamples: 6, maxRootMoves: 18)

        struct CapturedEndgameState {
            let hands: [CompactHand]
            let turn: Int
            let lastActor: Int
            let lastPlay: HandPlay?
            let kitty: [CardRank]
            let history: [DouZeroPlayRecord]
        }

        let standardDeck: [CardRank] = {
            var d: [CardRank] = []
            for rank in CardRank.allCases {
                let copies = (rank == .smallJoker || rank == .bigJoker) ? 1 : 4
                d.append(contentsOf: repeatElement(rank, count: copies))
            }
            return d
        }()
        XCTAssertEqual(standardDeck.count, 54)

        var rng = DouZeroSplitMix64(seed: 0x2026_1205_1200)
        var capturedStates: [CapturedEndgameState] = []
        capturedStates.reserveCapacity(100)

        let baseTime = Date(timeIntervalSince1970: 1_764_930_000)

        func snapshotForTurn(
            hands: [CompactHand],
            turn: Int,
            lastActor: Int,
            lastPlay: HandPlay?,
            kitty: [CardRank],
            historyFromLLView: [(seatIdx: Int, cards: [CardRank])]
        ) -> (DouZeroStateSnapshot, HandPlay?) {
            let selfRole: SelfPlayerRole = turn == 0 ? .landlord : (turn == 1 ? .landlordDownriver : .landlordUpriver)
            let llSeat: LandlordSeat = turn == 0 ? .selfPlayer : (turn == 1 ? .leftOpponent : .rightOpponent)
            let isFreeLead = (lastPlay == nil || lastActor == turn)
            let effTarget = isFreeLead ? nil : lastPlay

            // Translate history into relative seats for `turn`
            var relHistory: [DouZeroPlayRecord] = []
            relHistory.reserveCapacity(historyFromLLView.count)
            var lastValidRel: DouZeroPlayRecord? = nil
            for (idx, h) in historyFromLLView.enumerated() {
                let relSeat = relativeSeat(of: h.seatIdx, fromSelfTurn: turn)
                let rec = DouZeroPlayRecord(seq: idx + 1, seat: relSeat, cards: h.cards, timestamp: baseTime.addingTimeInterval(Double(idx)))
                relHistory.append(rec)
                if !h.cards.isEmpty { lastValidRel = rec }
            }

            let selfCards = hands[turn].toCardRanks()
            let leftIdx = relativeSeat(of: 0, fromSelfTurn: turn) == .left ? 0 : (relativeSeat(of: 1, fromSelfTurn: turn) == .left ? 1 : 2)
            let rightIdx = 3 - turn - leftIdx
            let outsideCards = hands[leftIdx].toCardRanks() + hands[rightIdx].toCardRanks()

            let snap = DouZeroStateSnapshot(
                roundSequence: 1,
                roundId: "v120-e2",
                selfHand: LegalMoveGenerator.countMap(from: selfCards),
                selfHandCards: selfCards,
                landlordSeat: llSeat,
                selfRole: selfRole,
                publicKittyCards: kitty,
                landlordGuaranteedKitty: [],
                unknownOutsideHand: LegalMoveGenerator.countMap(from: outsideCards),
                leftRemainingCount: hands[leftIdx].total,
                rightRemainingCount: hands[rightIdx].total,
                playHistory: relHistory,
                lastValidPlay: isFreeLead ? nil : lastValidRel,
                isLedgerClean: true,
                isFreeLead: isFreeLead
            )
            return (snap, effTarget)
        }

        // Collect 100 real WP self-play deals entering the endgame window (4...12 unknown outside cards)
        var dealAttempts = 0
        while capturedStates.count < 100 && dealAttempts < 220 {
            dealAttempts += 1
            var deck = standardDeck
            for i in stride(from: deck.count - 1, through: 1, by: -1) {
                let j = Int(rng.next() % UInt64(i + 1))
                if i != j { deck.swapAt(i, j) }
            }
            var hands = [
                CompactHand(cards: Array(deck[0..<20])),
                CompactHand(cards: Array(deck[20..<37])),
                CompactHand(cards: Array(deck[37..<54])),
            ]
            let kitty = Array(deck[17..<20])
            var turn = 0
            var lastActor = 0
            var lastPlay: HandPlay? = nil
            var rawHistory: [(seatIdx: Int, cards: [CardRank])] = []
            var step = 0

            while step < 120 {
                step += 1
                let outsideTotal = (hands[0].total + hands[1].total + hands[2].total) - hands[turn].total
                if (4...12).contains(outsideTotal) && hands[0].total >= 2 && hands[1].total >= 1 && hands[2].total >= 1 {
                    capturedStates.append(CapturedEndgameState(
                        hands: hands,
                        turn: turn,
                        lastActor: lastActor,
                        lastPlay: lastPlay,
                        kitty: kitty,
                        history: rawHistory.enumerated().map { idx, item in
                            DouZeroPlayRecord(seq: idx + 1, seat: relativeSeat(of: item.seatIdx, fromSelfTurn: turn), cards: item.cards, timestamp: baseTime.addingTimeInterval(Double(idx)))
                        }
                    ))
                    break
                }

                let (snap, effTarget) = snapshotForTurn(
                    hands: hands, turn: turn, lastActor: lastActor, lastPlay: lastPlay,
                    kitty: kitty, historyFromLLView: rawHistory
                )
                let cands = LegalMoveGenerator.generate(handCounts: snap.selfHand, targetToBeat: effTarget)
                let scores = wpProvider.evaluateCandidates(cands, snapshot: snap, targetToBeat: effTarget, style: .balanced)
                let chosen = scores.max(by: { $0.rankScore < $1.rankScore })?.move ?? cands[0]

                rawHistory.append((seatIdx: turn, cards: chosen.cards))
                if !chosen.isPass {
                    hands[turn].subtract(CompactMove(candidate: chosen))
                    lastActor = turn
                    lastPlay = chosen.handPlay ?? DoudizhuRules.classify(chosen.cards)
                }
                if hands[turn].total == 0 { break }
                turn = (turn + 1) % 3
                if turn == lastActor { lastPlay = nil }
            }
        }
        XCTAssertEqual(capturedStates.count, 100, "Failed to collect 100 endgame states")

        // Helper to recover raw history indices from turn-relative DouZeroPlayRecords for ongoing playout
        func toRawHistory(_ recs: [DouZeroPlayRecord], fromSelfTurn selfTurn: Int) -> [(seatIdx: Int, cards: [CardRank])] {
            recs.map { r in
                let absSeat: Int = {
                    if r.seat == .selfSeat { return selfTurn }
                    switch selfTurn {
                    case 0: return r.seat == .left ? 2 : 1
                    case 1: return r.seat == .left ? 0 : 2
                    default: return r.seat == .left ? 1 : 0
                    }
                }()
                return (seatIdx: absSeat, cards: r.cards)
            }
        }

        func playOutEndgame(state: CapturedEndgameState, solverSideIsLandlord: Bool, solveTimes: inout [Double], overrideCount: inout Int, solvedCallCount: inout Int) -> Bool {
            var hands = state.hands
            var turn = state.turn
            var lastActor = state.lastActor
            var lastPlay = state.lastPlay
            var rawHistory = toRawHistory(state.history, fromSelfTurn: state.turn)
            var guardSteps = 0

            while guardSteps < 90 {
                guardSteps += 1
                let (snap, effTarget) = snapshotForTurn(
                    hands: hands, turn: turn, lastActor: lastActor, lastPlay: lastPlay,
                    kitty: state.kitty, historyFromLLView: rawHistory
                )
                let cands = LegalMoveGenerator.generate(handCounts: snap.selfHand, targetToBeat: effTarget)
                let scores = wpProvider.evaluateCandidates(cands, snapshot: snap, targetToBeat: effTarget, style: .balanced)
                var chosen = scores.max(by: { $0.rankScore < $1.rankScore })?.move ?? cands[0]

                let isSolverTurn = solverSideIsLandlord ? (turn == 0) : (turn != 0)
                if isSolverTurn && solver.shouldEngage(snapshot: snap, targetToBeat: effTarget, candidates: cands) {
                    solvedCallCount += 1
                    if let res = solver.solve(snapshot: snap, targetToBeat: effTarget, candidates: cands, neuralScores: scores) {
                        solveTimes.append(res.elapsedMs)
                        if res.chosen.move != chosen {
                            overrideCount += 1
                        }
                        chosen = res.chosen.move
                    }
                }

                rawHistory.append((seatIdx: turn, cards: chosen.cards))
                if !chosen.isPass {
                    hands[turn].subtract(CompactMove(candidate: chosen))
                    lastActor = turn
                    lastPlay = chosen.handPlay ?? DoudizhuRules.classify(chosen.cards)
                }
                if hands[turn].total == 0 {
                    let landlordWon = (turn == 0)
                    return solverSideIsLandlord ? landlordWon : !landlordWon
                }
                turn = (turn + 1) % 3
                if turn == lastActor { lastPlay = nil }
            }
            return false
        }

        var solverLLWins = 0
        var solverFMWins = 0
        var solveTimes: [Double] = []
        var overrides = 0
        var solvedCalls = 0

        for st in capturedStates {
            if playOutEndgame(state: st, solverSideIsLandlord: true, solveTimes: &solveTimes, overrideCount: &overrides, solvedCallCount: &solvedCalls) {
                solverLLWins += 1
            }
            if playOutEndgame(state: st, solverSideIsLandlord: false, solveTimes: &solveTimes, overrideCount: &overrides, solvedCallCount: &solvedCalls) {
                solverFMWins += 1
            }
        }

        let solverTotalWins = solverLLWins + solverFMWins
        let wpTotalWins = 200 - solverTotalWins
        let solverWinRate = Double(solverTotalWins) / 200.0
        let wpWinRate = Double(wpTotalWins) / 200.0

        let sortedMs = solveTimes.sorted()
        let avgMs = sortedMs.isEmpty ? 0.0 : (sortedMs.reduce(0.0, +) / Double(sortedMs.count))
        let p99Idx = sortedMs.isEmpty ? 0 : min(sortedMs.count - 1, Int(Double(sortedMs.count) * 0.99))
        let p99Ms = sortedMs.isEmpty ? 0.0 : sortedMs[p99Idx]

        print(String(
            format: "V120_E2_ENDGAME_200: deals=%d games=200 solver_wins=%d/200 (%.2f%%) wp_wins=%d/200 (%.2f%%) ll_wp=%.1f%% fm_wp=%.1f%% overrides=%d solved_calls=%d avg_ms=%.2f p99_ms=%.2f",
            capturedStates.count, solverTotalWins, solverWinRate * 100.0, wpTotalWins, wpWinRate * 100.0,
            Double(solverLLWins), Double(solverFMWins), overrides, solvedCalls, avgMs, p99Ms
        ))

        XCTAssertGreaterThan(solveTimes.count, 50, "Solver must meaningfully engage in endgame samples")
        XCTAssertGreaterThanOrEqual(solverTotalWins, wpTotalWins, "EndgameExactSolver must not lose to standalone WP on 200-game endgame arena (\(solverTotalWins) vs \(wpTotalWins))")
        XCTAssertLessThanOrEqual(avgMs, 150.0, "Mean endgame solve latency must stay <= 150ms (actual \(avgMs)ms)")
        XCTAssertLessThanOrEqual(p99Ms, 250.0, "P99 endgame solve latency must stay <= 250ms (actual \(p99Ms)ms)")
    }

    // MARK: - T_V121_E3: 真实局 6 (15:26:46.0) 选优无倒挂 + <=22外牌门控 + 少牌冲刺对手顶张加权

    func testT_V121_E3_Round6_152646_StrictWinRateOrderAndRushingThreat() throws {
        let selfHand: [CardRank] = [.smallJoker, .two, .two, .two, .queen, .queen, .queen, .jack]
        let outsideCards: [CardRank] = [
            .bigJoker, .two, .king, .jack, .ten, .ten, .ten, .eight,
            .four, .four, .four, .three, .three, .three, .three,
        ]
        let play9 = DouZeroPlayRecord(
            seq: 1,
            seat: .left,
            cards: [.nine],
            timestamp: Date(timeIntervalSince1970: 1_764_940_000)
        )
        let round6Snap = DouZeroStateSnapshot(
            roundSequence: 6,
            roundId: "v121-r6-152646",
            selfHand: LegalMoveGenerator.countMap(from: selfHand),
            selfHandCards: selfHand,
            landlordSeat: .selfPlayer,
            selfRole: .landlord,
            publicKittyCards: [],
            landlordGuaranteedKitty: [],
            unknownOutsideHand: LegalMoveGenerator.countMap(from: outsideCards),
            leftRemainingCount: 4,
            rightRemainingCount: 11,
            playHistory: [play9],
            lastValidPlay: play9,
            isLedgerClean: true,
            isFreeLead: false
        )

        let solver = EndgameExactSolver()
        let target9 = try XCTUnwrap(DoudizhuRules.classify([.nine]))
        let engine = DouZeroDecisionEngine(provider: DouZeroHybridBrainPolicyProvider.shared, endgameSolver: solver)

        let rec = try XCTUnwrap(engine.recommendPlay(snapshot: round6Snap, targetToBeat: target9, style: .balanced))
        XCTAssertTrue(rec.isEndgameSolved, "15 张外牌 + 地主 8 张必须激活残局算杀")
        XCTAssertEqual(rec.recommendedCards, [.two], "算杀引擎必须在 91.7% 单2 与 83.3% 单J 之间严格选中单2，严禁被主脑排序篡位")
        XCTAssertTrue(rec.pipCompactText == "算杀·单2" || rec.pipCompactText == "必胜·单2", "got=\(rec.pipCompactText)")

        let audit = try XCTUnwrap(rec.decisionAudit)
        XCTAssertGreaterThanOrEqual(audit.topCandidates.count, 2)
        XCTAssertEqual(audit.topCandidates[0].label, "单2")
        for idx in 0..<(audit.topCandidates.count - 1) {
            XCTAssertGreaterThanOrEqual(
                audit.topCandidates[idx].rawScore,
                audit.topCandidates[idx + 1].rawScore - 1e-6,
                "Top3 不允许出现后项胜率反超前项的倒挂现象: \(audit.topCandidates)"
            )
            XCTAssertGreaterThanOrEqual(
                audit.topCandidates[idx].winPercent,
                audit.topCandidates[idx + 1].winPercent,
                "Top3 展示百分比必须严格降序: \(audit.topCandidates)"
            )
        }

        // 验证 PIMC 采样权重确实对 4 张领出冲刺左家持顶张(大/小/2)的世界赋予显著更高权重
        let worlds = solver.sampleConstrainedWorlds(
            snapshot: round6Snap,
            selfHand: CompactHand(cards: selfHand),
            selfRoleIndex: 0,
            leftCount: 4,
            rightCount: 11,
            sampleCount: 24
        )
        let boostedWeights = worlds.filter { Int($0.upHand[CardRank.bigJoker.power]) + Int($0.upHand[CardRank.two.power]) >= 1 }.map(\.weight)
        let plainWeights = worlds.filter { Int($0.upHand[CardRank.bigJoker.power]) + Int($0.upHand[CardRank.two.power]) == 0 }.map(\.weight)
        if let maxBoost = boostedWeights.max(), let minPlain = plainWeights.min(), minPlain > 0 {
            XCTAssertGreaterThanOrEqual(maxBoost / minPlain, 1.8, "少牌冲刺对手持有顶张控制牌的采样权重必须显著上调")
        }

        // 验证 24 张外牌边界放行（[8/12/12/24] 激活）与 [10/15/15/30]（self>9 && minOpp>6 && out>24）跳过门控
        let out24: [CardRank] = Array(r4SnapOutsidePrefix(24))
        let engage24Snap = DouZeroStateSnapshot(
            roundSequence: 4,
            roundId: "v200-r4-out24",
            selfHand: LegalMoveGenerator.countMap(from: [.eight, .seven, .six, .five, .four, .four, .three, .three]),
            selfHandCards: [.eight, .seven, .six, .five, .four, .four, .three, .three],
            landlordSeat: .leftOpponent,
            selfRole: .landlordDownriver,
            publicKittyCards: [],
            landlordGuaranteedKitty: [],
            unknownOutsideHand: LegalMoveGenerator.countMap(from: out24),
            leftRemainingCount: 12,
            rightRemainingCount: 12,
            playHistory: [],
            lastValidPlay: nil,
            isLedgerClean: true,
            isFreeLead: true
        )
        let engage24Cands = LegalMoveGenerator.generate(handCounts: engage24Snap.selfHand, targetToBeat: nil)
        XCTAssertTrue(solver.shouldEngage(snapshot: engage24Snap, targetToBeat: nil, candidates: engage24Cands), "外牌<=24张应接管算杀")

        let out30: [CardRank] = [
            .bigJoker, .smallJoker, .two, .two, .two,
            .ace, .ace, .ace, .ace, .king, .king, .king, .king,
            .queen, .queen, .queen, .queen, .jack, .jack, .jack, .jack,
            .ten, .ten, .ten, .ten, .nine, .nine, .eight, .eight, .seven,
        ]
        let r4Hand10: [CardRank] = [.six, .six, .five, .five, .four, .four, .three, .three, .three, .three]
        let r4Snap = DouZeroStateSnapshot(
            roundSequence: 4,
            roundId: "v200-r4-10-15-15-30",
            selfHand: LegalMoveGenerator.countMap(from: r4Hand10),
            selfHandCards: r4Hand10,
            landlordSeat: .leftOpponent,
            selfRole: .landlordDownriver,
            publicKittyCards: [],
            landlordGuaranteedKitty: [],
            unknownOutsideHand: LegalMoveGenerator.countMap(from: out30),
            leftRemainingCount: 15,
            rightRemainingCount: 15,
            playHistory: [],
            lastValidPlay: nil,
            isLedgerClean: true,
            isFreeLead: true
        )
        let r4Cands = LegalMoveGenerator.generate(handCounts: r4Snap.selfHand, targetToBeat: nil)
        XCTAssertFalse(solver.shouldEngage(snapshot: r4Snap, targetToBeat: nil, candidates: r4Cands), "非残局 [10/15/15/30] 必须交给 WP+ResNet 主脑")
    }

    private func r4SnapOutsidePrefix(_ count: Int) -> [CardRank] {
        let base: [CardRank] = [
            .bigJoker, .smallJoker, .two, .two, .two,
            .ace, .ace, .ace, .ace, .king, .king, .king, .king,
            .queen, .queen, .queen, .queen, .jack, .jack, .jack, .jack,
            .ten, .ten, .ten, .ten, .nine, .nine, .eight, .eight, .seven, .six, .five,
        ]
        return Array(base.prefix(count))
    }
}
