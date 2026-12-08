//
// V073AtomicLedgerTests.swift
// DoudizhuCounterCoreTests (Alpha v0.7.3 - AtomicCardLedger 4-layer math kernel, 4-frame sequence replay, 1000-game stress, raised-hand immunity)
//
import Foundation
import XCTest
@testable import DoudizhuCounterCore

private struct SeededRNG {
    private var state: UInt64

    init(seed: UInt64) {
        self.state = seed == 0 ? 0x9E3779B97F4A7C15 : seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }

    mutating func nextInt(_ upperBound: Int) -> Int {
        Int(next() % UInt64(upperBound))
    }

    mutating func nextDouble() -> Double {
        Double(next() & 0x1F_FFFF_FFFF_FFFF) / Double(0x20_0000_0000_0000)
    }
}

final class V073AtomicLedgerTests: XCTestCase {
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

    private func seatPlay(_ seat: PlayerSeat, _ cards: [CardRank], tag: String, conf: Double = 0.94) -> TableSeatPlay {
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
            fingerprint: "v073-\(seat.rawValue)-\(tag)-\(cards.map(\.rawValue).joined(separator: "-"))",
            minConfidence: conf,
            minMargin: 0.26
        )
    }

    private func makeFrameReport(
        label: String,
        hand: [CardRank?],
        tablePlays: [TableSeatPlay] = [],
        leftCount: Int?,
        rightCount: Int?,
        recognizedAt: Date = Date()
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
                    conf: play.minConfidence ?? 0.95,
                    margin: play.minMargin ?? 0.28,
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
            publicKittyDetected: [],
            normalized: false,
            imageWidth: 2556,
            imageHeight: 1179,
            sourceLabel: label,
            recognizedAt: recognizedAt,
            processingTimeMs: 18.0,
            anomalyState: nil
        )
    }

    @MainActor
    func testReal4FrameSequence_37To35To34ImmediateAAndMissing7Alert() {
        let tracker = GameTrackerState(roundId: "v073-4frame")
        let pipeline = AutoFramePipeline(traceLogURL: nil)
        let baseTs = Date()

        // 农民视角 17 张手牌（含 1 张 A，开局外边余 A = 3 张）
        let self17: [CardRank] = [
            .bigJoker, .smallJoker, .two, .ace,
            .king, .queen, .queen, .jack, .jack,
            .ten, .ten, .nine, .eight, .seven, .six, .five, .four
        ]

        // 图 1：开局锁死 37 张（地主左=20，队友右=17）
        let f1 = pipeline.processReport(
            makeFrameReport(
                label: "real_fig1_open37",
                hand: self17.map { Optional($0) },
                tablePlays: [],
                leftCount: 20,
                rightCount: 17,
                recognizedAt: baseTs
            ),
            tracker: tracker,
            sourceKind: .appIntent
        )
        XCTAssertEqual(f1.decision, .acceptedAutoRegistered)
        XCTAssertEqual(tracker.unknownOutsideHandTotal, 37)
        XCTAssertEqual(tracker.unknownOutsideHand[.ace], 3)
        XCTAssertEqual(pipeline.reconciliationSummary.delta, 0)
        XCTAssertNil(pipeline.reconciliationSummary.pipAlertText)
        XCTAssertNotNil(pipeline.activeLedger)

        // 图 2：左家出 3 (20->19)，右家出 7 (17->16)，当场立刻余 35（零防抖延迟）
        let f2 = pipeline.processReport(
            makeFrameReport(
                label: "real_fig2_3_and_7_to35",
                hand: self17.map { Optional($0) },
                tablePlays: [
                    seatPlay(.left, [.three], tag: "f2L"),
                    seatPlay(.right, [.seven], tag: "f2R"),
                ],
                leftCount: 19,
                rightCount: 16,
                recognizedAt: baseTs.addingTimeInterval(0.6)
            ),
            tracker: tracker,
            sourceKind: .appIntent
        )
        XCTAssertEqual(f2.decision, .acceptedAutoRegistered)
        XCTAssertEqual(tracker.unknownOutsideHandTotal, 35)
        XCTAssertEqual(tracker.playedCards[.three], 1)
        XCTAssertEqual(tracker.playedCards[.seven], 1)
        XCTAssertEqual(pipeline.reconciliationSummary.delta, 0)
        XCTAssertNil(pipeline.reconciliationSummary.pipAlertText)

        // 重复投喂同角标（19, 16）帧：严禁重复扣牌
        let f2Dup = pipeline.processReport(
            makeFrameReport(
                label: "real_fig2_dup",
                hand: self17.map { Optional($0) },
                tablePlays: [
                    seatPlay(.left, [.three], tag: "f2L_dup"),
                    seatPlay(.right, [.seven], tag: "f2R_dup"),
                ],
                leftCount: 19,
                rightCount: 16,
                recognizedAt: baseTs.addingTimeInterval(0.9)
            ),
            tracker: tracker,
            sourceKind: .appIntent
        )
        XCTAssertEqual(f2Dup.decision, .duplicateSkipped)
        XCTAssertEqual(tracker.unknownOutsideHandTotal, 35)

        // 图 3：地主出单 A (19->18)，当场余 34 且 A=2（严禁停在 35）
        let f3 = pipeline.processReport(
            makeFrameReport(
                label: "real_fig3_landlord_A_to34",
                hand: self17.map { Optional($0) },
                tablePlays: [seatPlay(.left, [.ace], tag: "f3L")],
                leftCount: 18,
                rightCount: 16,
                recognizedAt: baseTs.addingTimeInterval(1.4)
            ),
            tracker: tracker,
            sourceKind: .appIntent
        )
        XCTAssertEqual(f3.decision, .acceptedAutoRegistered)
        XCTAssertEqual(tracker.unknownOutsideHandTotal, 34)
        XCTAssertEqual(tracker.unknownOutsideHand[.ace], 2)
        XCTAssertEqual(pipeline.reconciliationSummary.delta, 0)
        XCTAssertNil(pipeline.reconciliationSummary.pipAlertText)

        // 图 4：残局多手漏抓后（外边真实余 12 张 vs 账面 34? 不，先对齐左15右12漏7张或左11右16漏7张）
        // 此处模拟 34 -> 27（左 11 + 右 16 = 27）多轮空桌漏 7 张 -> 顶栏清晰显示 "漏7张"
        _ = pipeline.processReport(
            makeFrameReport(
                label: "real_fig4_missing7",
                hand: self17.map { Optional($0) },
                tablePlays: [],
                leftCount: 11,
                rightCount: 16,
                recognizedAt: baseTs.addingTimeInterval(3.5)
            ),
            tracker: tracker,
            sourceKind: .appIntent
        )
        XCTAssertEqual(pipeline.reconciliationSummary.delta, 7)
        XCTAssertEqual(pipeline.reconciliationSummary.alertLevel, .missingWarning)
        XCTAssertEqual(pipeline.reconciliationSummary.pipAlertText, "漏7张")

        // 多扣校验：人工多点 9 次快捷 -1，触发 "多扣2张"（34 - 9 = 25 < 27）
        for rank in [CardRank.king, .king, .king, .queen, .queen, .jack, .jack, .ten, .ten] {
            pipeline.applyManualQuickDecrement(rank: rank, tracker: tracker)
        }
        XCTAssertEqual(tracker.unknownOutsideHandTotal, 25)
        XCTAssertEqual(pipeline.reconciliationSummary.delta, -2)
        XCTAssertEqual(pipeline.reconciliationSummary.alertLevel, .overDeductWarning)
        XCTAssertEqual(pipeline.reconciliationSummary.pipAlertText, "多扣2张")
        XCTAssertTrue(tracker.verifyFiveViewConservation())
    }

    @MainActor
    func testAtomicLedger1000RandomGamesZeroErrorAndZeroFalseDeduction() throws {
        var rng = SeededRNG(seed: 20261201)
        let deckCards: [CardRank] = CardRank.allCases.flatMap { r in Array(repeating: r, count: r.initialCount) }
        XCTAssertEqual(deckCards.count, 54)

        var totalFalseDeductions = 0
        var totalAccountingErrors = 0

        for _ in 0..<1000 {
            var shuffled = deckCards
            for i in stride(from: shuffled.count - 1, through: 1, by: -1) {
                let j = rng.nextInt(i + 1)
                shuffled.swapAt(i, j)
            }
            let meCards = Array(shuffled[0..<17])
            var pL = AtomicCardAlgebra.vecFromRanks(Array(shuffled[17..<37]))
            var pR = AtomicCardAlgebra.vecFromRanks(Array(shuffled[37..<54]))
            let ledger = try AtomicCardLedger(
                myInitialHand: AtomicCardAlgebra.vecFromRanks(meCards),
                myRole: .peasant,
                leftInitCount: 20,
                rightInitCount: 17,
                bottom3: nil
            )

            var ts = 1.0
            var curSeat: PlayerSeat? = nil
            var curSig: MoveSignature? = nil
            var activeSeat: PlayerSeat = .left

            for _ in 0..<80 {
                let sumL = AtomicCardAlgebra.vecSum(pL)
                let sumR = AtomicCardAlgebra.vecSum(pR)
                if sumL == 0 && sumR == 0 {
                    break
                }
                if (activeSeat == .left && sumL == 0) || (activeSeat == .right && sumR == 0) {
                    activeSeat = (activeSeat == .left ? .right : .left)
                    curSeat = nil
                    curSig = nil
                }
                let isLeft = (activeSeat == .left)
                let hand = isLeft ? pL : pR
                let prevToBeat: MoveSignature? = (curSeat != nil && curSeat != activeSeat) ? curSig : nil
                if curSeat == activeSeat {
                    // Self never intercepts in this opponent simulation; returning to leader resets trick cleanly.
                    curSeat = nil
                    curSig = nil
                }

                // Build legal candidate moves in hand that either lead or strictly beat prevToBeat.
                var legalMoves: [([Int], MoveSignature)] = []
                if prevToBeat == nil || prevToBeat?.kind == .single {
                    for i in 0..<15 where hand[i] >= 1 {
                        var v = [Int](repeating: 0, count: 15)
                        v[i] = 1
                        if let sig = AtomicCardAlgebra.classifyMove(v), AtomicCardAlgebra.canBeat(sig, over: prevToBeat) {
                            legalMoves.append((v, sig))
                        }
                    }
                }
                if prevToBeat == nil || prevToBeat?.kind == .pair {
                    for i in 2..<15 where hand[i] >= 2 {
                        var v = [Int](repeating: 0, count: 15)
                        v[i] = 2
                        if let sig = AtomicCardAlgebra.classifyMove(v), AtomicCardAlgebra.canBeat(sig, over: prevToBeat) {
                            legalMoves.append((v, sig))
                        }
                    }
                    if hand[0] >= 1 && hand[1] >= 1 {
                        var v = [Int](repeating: 0, count: 15)
                        v[0] = 1; v[1] = 1
                        if let sig = AtomicCardAlgebra.classifyMove(v), AtomicCardAlgebra.canBeat(sig, over: prevToBeat) {
                            legalMoves.append((v, sig))
                        }
                    }
                }
                if prevToBeat == nil || prevToBeat?.kind == .triple {
                    for i in 2..<15 where hand[i] >= 3 {
                        var v = [Int](repeating: 0, count: 15)
                        v[i] = 3
                        if let sig = AtomicCardAlgebra.classifyMove(v), AtomicCardAlgebra.canBeat(sig, over: prevToBeat) {
                            legalMoves.append((v, sig))
                        }
                    }
                }
                for i in 2..<15 where hand[i] >= 4 {
                    var v = [Int](repeating: 0, count: 15)
                    v[i] = 4
                    if let sig = AtomicCardAlgebra.classifyMove(v), AtomicCardAlgebra.canBeat(sig, over: prevToBeat) {
                        legalMoves.append((v, sig))
                    }
                }

                if legalMoves.isEmpty || (prevToBeat != nil && rng.nextDouble() < 0.25) {
                    // Opponent passes cleanly -> turn passes to the other opponent (who leads if curSeat was them).
                    activeSeat = isLeft ? .right : .left
                    ts += 0.9
                    continue
                }

                let chosen = legalMoves[rng.nextInt(legalMoves.count)]
                let move = chosen.0
                curSeat = activeSeat
                curSig = chosen.1

                if isLeft {
                    pL = AtomicCardAlgebra.vecSub(pL, move)
                } else {
                    pR = AtomicCardAlgebra.vecSub(pR, move)
                }

                let cL = AtomicCardAlgebra.vecSum(pL)
                let cR = AtomicCardAlgebra.vecSum(pR)
                let missFrame = rng.nextDouble() < 0.08
                let injectDirty = !missFrame && rng.nextDouble() < 0.10
                var tblL: [Int]? = (!missFrame && isLeft) ? move : nil
                var tblR: [Int]? = (!missFrame && !isLeft) ? move : nil

                if injectDirty {
                    var bad = move
                    let moveLen = AtomicCardAlgebra.vecSum(move)
                    if moveLen >= 2, let nz = move.firstIndex(where: { $0 > 0 }) {
                        bad[nz] -= 1
                    } else {
                        bad = [Int](repeating: 0, count: 15)
                        let pairIdx = 2 + rng.nextInt(13)
                        bad[pairIdx] = 2
                    }
                    if isLeft { tblL = bad } else { tblR = bad }
                }

                _ = ledger.observeFrame(ts: ts, cLeft: cL, cRight: cR, tableLeft: tblL, tableRight: tblR)

                let trueRemaining = AtomicCardAlgebra.vecAdd(pL, pR)
                // No over-deduction allowed: W >= pL + pR elementwise at every single frame
                if !AtomicCardAlgebra.vecLe(trueRemaining, ledger.wPool) {
                    totalFalseDeductions += 1
                }
                let audit = ledger.audit()
                if audit.missingDelta < 0 {
                    totalAccountingErrors += 1
                }

                if injectDirty {
                    ts += 0.35
                    _ = ledger.observeFrame(
                        ts: ts,
                        cLeft: cL,
                        cRight: cR,
                        tableLeft: isLeft ? move : nil,
                        tableRight: !isLeft ? move : nil
                    )
                }
                activeSeat = isLeft ? .right : .left
                ts += 0.9
            }

            if AtomicCardAlgebra.vecSum(pL) == 0 && AtomicCardAlgebra.vecSum(pR) == 0 {
                if AtomicCardAlgebra.vecSum(ledger.wPool) != 0 {
                    totalAccountingErrors += 1
                }
            }
        }

        XCTAssertEqual(totalFalseDeductions, 0)
        XCTAssertEqual(totalAccountingErrors, 0)
    }

    @MainActor
    func testRaisedSelfHandNoiseNeverDelaysOpponentTableDeduction() {
        let tracker = GameTrackerState(roundId: "v073-raised-hand")
        let pipeline = AutoFramePipeline(traceLogURL: nil)
        let baseTs = Date()

        // 地主 20 张完整手牌开局锁死
        let landlord20: [CardRank] = [
            .bigJoker, .smallJoker, .two, .two, .ace, .ace,
            .king, .queen, .queen, .jack, .jack,
            .ten, .ten, .nine, .eight, .seven, .six, .five, .four, .three
        ]
        let f1 = pipeline.processReport(
            makeFrameReport(
                label: "open_landlord_20",
                hand: landlord20.map { Optional($0) },
                tablePlays: [],
                leftCount: 17,
                rightCount: 17,
                recognizedAt: baseTs
            ),
            tracker: tracker,
            sourceKind: .appIntent
        )
        XCTAssertEqual(f1.decision, .acceptedAutoRegistered)
        XCTAssertEqual(tracker.unknownOutsideHandTotal, 34)
        XCTAssertEqual(pipeline.activeLedger?.myRole, .landlord)

        // 己方正在选牌抬起（手牌区 2 张无法识别 nil），同时上家打出对 K (17->15) 且识别高置信
        var noisyHand: [CardRank?] = landlord20.map { Optional($0) }
        noisyHand[3] = nil
        noisyHand[8] = nil
        let f2 = pipeline.processReport(
            makeFrameReport(
                label: "raised_hand_while_left_kk",
                hand: noisyHand,
                tablePlays: [seatPlay(.left, [.king, .king], tag: "kk", conf: 0.96)],
                leftCount: 15,
                rightCount: 17,
                recognizedAt: baseTs.addingTimeInterval(0.7)
            ),
            tracker: tracker,
            sourceKind: .appIntent
        )

        XCTAssertEqual(f2.decision, .acceptedAutoRegistered)
        XCTAssertEqual(tracker.unknownOutsideHandTotal, 32)
        XCTAssertEqual(tracker.playedCards[.king], 2)
        XCTAssertEqual(tracker.knownHandTotal, 20)
        XCTAssertEqual(pipeline.reconciliationSummary.delta, 0)
        XCTAssertTrue(tracker.verifyFiveViewConservation())
    }
}
