//
// EndgameExactSolver.swift
// DoudizhuCounterCore (v1.2.0 - Constrained PIMC + Fast Alpha-Beta Exact Endgame Search Engine)
//
import Foundation

// MARK: - Compact Zero-Allocation Hand & Move Types

/// 16-byte register-friendly hand representation:
/// indices 0..12 = 3..2, index 13 = smallJoker, index 14 = bigJoker, index 15 = total card count.
struct CompactHand: Equatable, Hashable, Sendable {
    var counts: SIMD16<UInt8>

    init() {
        counts = SIMD16<UInt8>(repeating: 0)
    }

    init(rankMap: [CardRank: Int]) {
        var c = SIMD16<UInt8>(repeating: 0)
        var total = 0
        for rank in CardRank.allCases {
            let n = max(0, min(4, rankMap[rank] ?? 0))
            c[rank.power] = UInt8(n)
            total += n
        }
        c[15] = UInt8(min(255, total))
        self.counts = c
    }

    init(cards: [CardRank]) {
        var c = SIMD16<UInt8>(repeating: 0)
        for rank in cards {
            c[rank.power] &+= 1
            c[15] &+= 1
        }
        self.counts = c
    }

    var total: Int { Int(counts[15]) }

    @inline(__always)
    subscript(power: Int) -> UInt8 {
        get { counts[power] }
        set { counts[power] = newValue }
    }

    mutating func subtract(_ move: CompactMove) {
        if move.length == 0 { return }
        for p in 0..<15 {
            counts[p] &-= move.cards[p]
        }
        counts[15] &-= move.length
    }

    func subtracting(_ move: CompactMove) -> CompactHand {
        var copy = self
        copy.subtract(move)
        return copy
    }

    @inline(__always)
    func adding(rank: CardRank) -> CompactHand {
        var copy = self
        copy.counts[rank.power] &+= 1
        copy.counts[15] &+= 1
        return copy
    }

    @inline(__always)
    func adding(power: Int, count: Int) -> CompactHand {
        var copy = self
        copy.counts[power] &+= UInt8(count)
        copy.counts[15] &+= UInt8(count)
        return copy
    }

    func toCardRanks() -> [CardRank] {
        var out: [CardRank] = []
        out.reserveCapacity(total)
        for rank in CardRank.allCases.sorted(by: { $0.power < $1.power }) {
            let n = Int(counts[rank.power])
            if n > 0 {
                out.append(contentsOf: repeatElement(rank, count: n))
            }
        }
        return out
    }
}

struct CompactMove: Equatable, Hashable, Sendable {
    let handType: HandType? // nil => PASS
    let mainPower: UInt8
    let sequenceLength: UInt8
    let length: UInt8
    let cards: SIMD16<UInt8>

    var isPass: Bool { handType == nil }

    static let pass = CompactMove(
        handType: nil,
        mainPower: 0,
        sequenceLength: 0,
        length: 0,
        cards: SIMD16<UInt8>(repeating: 0)
    )

    init(handType: HandType?, mainPower: UInt8, sequenceLength: UInt8, length: UInt8, cards: SIMD16<UInt8>) {
        self.handType = handType
        self.mainPower = mainPower
        self.sequenceLength = sequenceLength
        self.length = length
        self.cards = cards
    }

    init(candidate: DouZeroCandidateMove) {
        if candidate.isPass || candidate.cards.isEmpty {
            self = .pass
            return
        }
        let hand = CompactHand(cards: candidate.cards)
        if let hp = candidate.handPlay ?? DoudizhuRules.classify(candidate.cards) {
            self.init(
                handType: hp.handType,
                mainPower: UInt8(hp.mainPower),
                sequenceLength: UInt8(hp.sequenceLength),
                length: UInt8(hp.length),
                cards: hand.counts
            )
        } else {
            self = .pass
        }
    }

    func toCandidateMove() -> DouZeroCandidateMove {
        if isPass { return .pass }
        var ranks: [CardRank] = []
        ranks.reserveCapacity(Int(length))
        for p in 0..<15 {
            let n = Int(cards[p])
            if n > 0 {
                let rank = EndgameMoveCodec.rankForPower[p]
                ranks.append(contentsOf: repeatElement(rank, count: n))
            }
        }
        return DouZeroCandidateMove(cards: ranks, handPlay: DoudizhuRules.classify(ranks))
    }

    @inline(__always)
    func beats(_ target: CompactMove) -> Bool {
        guard let myType = handType else { return false }
        guard let tgtType = target.handType else { return true }
        if tgtType == .rocket { return false }
        if myType == .rocket { return true }
        if myType == .bomb {
            return tgtType == .bomb ? mainPower > target.mainPower : true
        }
        if tgtType == .bomb { return false }
        return myType == tgtType
            && length == target.length
            && sequenceLength == target.sequenceLength
            && mainPower > target.mainPower
    }
}

private enum EndgameMoveCodec {
    static let rankForPower: [CardRank] = CardRank.allCases.sorted { $0.power < $1.power }

    @inline(__always)
    static func makeMove(_ type: HandType, main: Int, seqLen: Int = 1, length: Int, build: (inout SIMD16<UInt8>) -> Void) -> CompactMove {
        var c = SIMD16<UInt8>(repeating: 0)
        build(&c)
        c[15] = UInt8(length)
        return CompactMove(handType: type, mainPower: UInt8(main), sequenceLength: UInt8(seqLen), length: UInt8(length), cards: c)
    }

    /// O(1) check if an entire hand constitutes a single legal Dou Dizhu play.
    static func classifyWholeHand(_ hand: CompactHand) -> CompactMove? {
        let n = hand.total
        guard n > 0 else { return nil }
        let c = hand.counts

        if n == 1 {
            for p in 0..<15 where c[p] == 1 {
                return makeMove(.single, main: p, length: 1) { $0[p] = 1 }
            }
            return nil
        }
        if n == 2 {
            if c[13] == 1 && c[14] == 1 {
                return makeMove(.rocket, main: 14, length: 2) { $0[13] = 1; $0[14] = 1 }
            }
            for p in 0..<13 where c[p] == 2 {
                return makeMove(.pair, main: p, length: 2) { $0[p] = 2 }
            }
            return nil
        }
        if n == 3 {
            for p in 0..<13 where c[p] == 3 {
                return makeMove(.triple, main: p, length: 3) { $0[p] = 3 }
            }
            return nil
        }
        if n == 4 {
            for p in 0..<13 where c[p] == 4 {
                return makeMove(.bomb, main: p, length: 4) { $0[p] = 4 }
            }
            var tri = -1
            var sng = -1
            for p in 0..<15 {
                if c[p] == 3 { tri = p }
                else if c[p] == 1 { sng = p }
                else if c[p] != 0 { return nil }
            }
            if tri >= 0 && sng >= 0 {
                return CompactMove(handType: .tripleWithSingle, mainPower: UInt8(tri), sequenceLength: 1, length: 4, cards: c)
            }
            return nil
        }
        if n == 5 {
            var tri = -1
            var pair = -1
            for p in 0..<15 {
                if c[p] == 3 { tri = p }
                else if c[p] == 2 { pair = p }
                else if c[p] != 0 {
                    // Check straight of 5 below
                    tri = -2
                    break
                }
            }
            if tri >= 0 && pair >= 0 {
                return CompactMove(handType: .tripleWithPair, mainPower: UInt8(tri), sequenceLength: 1, length: 5, cards: c)
            }
        }
        // Straight (5..12)
        if n >= 5 && n <= 12 && c[12] == 0 && c[13] == 0 && c[14] == 0 {
            var runStart = -1
            var allOnes = true
            var runCount = 0
            for p in 0..<12 {
                if c[p] == 1 {
                    if runStart == -1 { runStart = p }
                    else if runStart + runCount != p { allOnes = false; break }
                    runCount += 1
                } else if c[p] != 0 {
                    allOnes = false; break
                }
            }
            if allOnes && runCount == n && runStart >= 0 {
                return CompactMove(handType: .straight, mainPower: UInt8(runStart), sequenceLength: UInt8(n), length: UInt8(n), cards: c)
            }
        }
        // Double straight (even >= 6)
        if n >= 6 && n % 2 == 0 && c[12] == 0 && c[13] == 0 && c[14] == 0 {
            let k = n / 2
            var runStart = -1
            var ok = true
            var runCount = 0
            for p in 0..<12 {
                if c[p] == 2 {
                    if runStart == -1 { runStart = p }
                    else if runStart + runCount != p { ok = false; break }
                    runCount += 1
                } else if c[p] != 0 { ok = false; break }
            }
            if ok && runCount == k && runStart >= 0 {
                return CompactMove(handType: .doubleStraight, mainPower: UInt8(runStart), sequenceLength: UInt8(k), length: UInt8(n), cards: c)
            }
        }
        // O(15) Fast check for 4-with-2 singles (n == 6) & 4-with-2 pairs (n == 8)
        if n == 6 || n == 8 {
            var quad = -1
            for p in 0..<13 where c[p] == 4 { quad = p; break }
            if quad >= 0 {
                if n == 6 {
                    // Any remaining 2 cards (including a pair) form legal fourWithTwoSingles
                    return CompactMove(handType: .fourWithTwoSingles, mainPower: UInt8(quad), sequenceLength: 1, length: 6, cards: c)
                } else {
                    var pairCount = 0
                    var valid = true
                    for p in 0..<15 where p != quad && c[p] > 0 {
                        if c[p] == 2 { pairCount += 1 }
                        else if c[p] == 4 { pairCount += 2 }
                        else { valid = false; break }
                    }
                    if valid && pairCount == 2 {
                        return CompactMove(handType: .fourWithTwoPairs, mainPower: UInt8(quad), sequenceLength: 1, length: 8, cards: c)
                    }
                }
            }
        }
        // Fallback for rare 1-hand combos (6..20 cards: airplane, 4+2, etc.)
        guard let classified = DoudizhuRules.classify(hand.toCardRanks()) else { return nil }
        return CompactMove(
            handType: classified.handType,
            mainPower: UInt8(classified.mainPower),
            sequenceLength: UInt8(classified.sequenceLength),
            length: UInt8(classified.length),
            cards: c
        )
    }

    static func generateInternalMoves(hand: CompactHand, target: CompactMove?, teammateJustPlayed: Bool) -> [CompactMove] {
        var moves: [CompactMove] = []
        moves.reserveCapacity(24)
        let c = hand.counts

        if let tgt = target, let tgtType = tgt.handType {
            if tgtType == .rocket {
                return [.pass]
            }
            let minP = Int(tgt.mainPower) + 1
            switch tgtType {
            case .single:
                for p in minP..<15 where c[p] >= 1 {
                    moves.append(makeMove(.single, main: p, length: 1) { $0[p] = 1 })
                }
            case .pair:
                for p in minP..<13 where c[p] >= 2 {
                    moves.append(makeMove(.pair, main: p, length: 2) { $0[p] = 2 })
                }
            case .triple:
                for p in minP..<13 where c[p] >= 3 {
                    moves.append(makeMove(.triple, main: p, length: 3) { $0[p] = 3 })
                }
            case .tripleWithSingle:
                for p in minP..<13 where c[p] >= 3 {
                    var added = 0
                    for k in 0..<15 where k != p && c[k] >= 1 {
                        // Prefer non-bomb singles as kickers; allow up to 3 distinct kickers per triple in search
                        if c[k] == 4 || k == 13 && c[14] == 1 || k == 14 && c[13] == 1 { continue }
                        moves.append(makeMove(.tripleWithSingle, main: p, length: 4) { $0[p] = 3; $0[k] = 1 })
                        added += 1
                        if added >= 3 { break }
                    }
                    if added == 0 {
                        for k in 0..<15 where k != p && c[k] >= 1 {
                            moves.append(makeMove(.tripleWithSingle, main: p, length: 4) { $0[p] = 3; $0[k] = 1 })
                            break
                        }
                    }
                }
            case .tripleWithPair:
                for p in minP..<13 where c[p] >= 3 {
                    var added = 0
                    for k in 0..<13 where k != p && c[k] >= 2 {
                        if c[k] == 4 { continue }
                        moves.append(makeMove(.tripleWithPair, main: p, length: 5) { $0[p] = 3; $0[k] = 2 })
                        added += 1
                        if added >= 3 { break }
                    }
                    if added == 0 {
                        for k in 0..<13 where k != p && c[k] >= 2 {
                            moves.append(makeMove(.tripleWithPair, main: p, length: 5) { $0[p] = 3; $0[k] = 2 })
                            break
                        }
                    }
                }
            case .straight:
                let kLen = Int(tgt.sequenceLength)
                if kLen >= 5 && minP <= 12 - kLen {
                    for s in minP...(12 - kLen) {
                        var ok = true
                        for p in s..<(s + kLen) where c[p] < 1 { ok = false; break }
                        if ok {
                            moves.append(makeMove(.straight, main: s, seqLen: kLen, length: kLen) { m in
                                for p in s..<(s + kLen) { m[p] = 1 }
                            })
                        }
                    }
                }
            case .doubleStraight:
                let kLen = Int(tgt.sequenceLength)
                if kLen >= 3 && minP <= 12 - kLen {
                    for s in minP...(12 - kLen) {
                        var ok = true
                        for p in s..<(s + kLen) where c[p] < 2 { ok = false; break }
                        if ok {
                            moves.append(makeMove(.doubleStraight, main: s, seqLen: kLen, length: kLen * 2) { m in
                                for p in s..<(s + kLen) { m[p] = 2 }
                            })
                        }
                    }
                }
            case .airplane:
                let kLen = Int(tgt.sequenceLength)
                if kLen >= 2 && minP <= 12 - kLen {
                    for s in minP...(12 - kLen) {
                        var ok = true
                        for p in s..<(s + kLen) where c[p] < 3 { ok = false; break }
                        if ok {
                            moves.append(makeMove(.airplane, main: s, seqLen: kLen, length: kLen * 3) { m in
                                for p in s..<(s + kLen) { m[p] = 3 }
                            })
                        }
                    }
                }
            case .airplaneWithSingles, .airplaneWithPairs, .fourWithTwoSingles, .fourWithTwoPairs:
                if let fallbackTarget = tgt.toCandidateMove().handPlay {
                    let generated = LegalMoveGenerator.generate(handCounts: toMap(c), targetToBeat: fallbackTarget)
                    for g in generated where !g.isPass {
                        let cm = CompactMove(candidate: g)
                        if cm.handType != .bomb && cm.handType != .rocket {
                            moves.append(cm)
                        }
                    }
                }
            case .bomb, .rocket:
                break
            }

            // Bombs & rocket
            let minBomb = (tgtType == .bomb) ? minP : 0
            for p in minBomb..<13 where c[p] == 4 {
                moves.append(makeMove(.bomb, main: p, length: 4) { $0[p] = 4 })
            }
            if c[13] >= 1 && c[14] >= 1 {
                moves.append(makeMove(.rocket, main: 14, length: 2) { $0[13] = 1; $0[14] = 1 })
            }

            if teammateJustPlayed {
                moves.insert(.pass, at: 0)
            } else {
                moves.append(.pass)
            }
            return moves
        }

        // Free lead generation: prioritize multi-card clearing plays, then low singles/pairs
        // 1. Straights & Double Straights
        for s in 0...7 {
            var e = s
            while e < 12 && c[e] >= 1 {
                let len = e - s + 1
                if len >= 5 {
                    moves.append(makeMove(.straight, main: s, seqLen: len, length: len) { m in
                        for p in s...e { m[p] = 1 }
                    })
                }
                e += 1
            }
        }
        for s in 0...9 {
            var e = s
            while e < 12 && c[e] >= 2 {
                let seq = e - s + 1
                if seq >= 3 {
                    moves.append(makeMove(.doubleStraight, main: s, seqLen: seq, length: seq * 2) { m in
                        for p in s...e { m[p] = 2 }
                    })
                }
                e += 1
            }
        }
        // 2. Airplanes
        for s in 0...10 {
            var e = s
            while e < 12 && c[e] >= 3 {
                let seq = e - s + 1
                if seq >= 2 {
                    moves.append(makeMove(.airplane, main: s, seqLen: seq, length: seq * 3) { m in
                        for p in s...e { m[p] = 3 }
                    })
                    var wings: [Int] = []
                    for k in 0..<15 where (k < s || k > e) && c[k] >= 1 {
                        if wings.count < seq {
                            let take = min(Int(c[k]), seq - wings.count)
                            wings.append(contentsOf: repeatElement(k, count: take))
                        }
                    }
                    if wings.count == seq && !(wings.contains(13) && wings.contains(14)) {
                        moves.append(makeMove(.airplaneWithSingles, main: s, seqLen: seq, length: seq * 4) { m in
                            for p in s...e { m[p] = 3 }
                            for w in wings { m[w] &+= 1 }
                        })
                    }
                    var pairWings: [Int] = []
                    for k in 0..<13 where (k < s || k > e) && c[k] >= 2 {
                        if pairWings.count < seq { pairWings.append(k) }
                    }
                    if pairWings.count == seq {
                        moves.append(makeMove(.airplaneWithPairs, main: s, seqLen: seq, length: seq * 5) { m in
                            for p in s...e { m[p] = 3 }
                            for w in pairWings { m[w] &+= 2 }
                        })
                    }
                }
                e += 1
            }
        }
        // 3. Triples & triple+1 / triple+2
        for p in 0..<13 where c[p] >= 3 {
            // Kickers: lowest pure single/pair first, plus largest single if small hand
            var singleKickers: [Int] = []
            for k in 0..<15 where k != p && c[k] >= 1 {
                if c[k] == 1 { singleKickers.append(k) }
            }
            if singleKickers.isEmpty {
                for k in 0..<15 where k != p && c[k] >= 1 && c[k] < 4 {
                    singleKickers.append(k)
                }
            }
            var addedSingle = 0
            for k in singleKickers {
                moves.append(makeMove(.tripleWithSingle, main: p, length: 4) { $0[p] = 3; $0[k] = 1 })
                addedSingle += 1
                if addedSingle >= 3 { break }
            }
            var pairKickers: [Int] = []
            for k in 0..<13 where k != p && c[k] == 2 { pairKickers.append(k) }
            if pairKickers.isEmpty {
                for k in 0..<13 where k != p && c[k] >= 2 && c[k] < 4 { pairKickers.append(k) }
            }
            var addedPair = 0
            for k in pairKickers {
                moves.append(makeMove(.tripleWithPair, main: p, length: 5) { $0[p] = 3; $0[k] = 2 })
                addedPair += 1
                if addedPair >= 2 { break }
            }
            moves.append(makeMove(.triple, main: p, length: 3) { $0[p] = 3 })
        }
        // 4. Pairs & Singles (try pairs and low singles cleanly)
        for p in 0..<13 where c[p] >= 2 {
            moves.append(makeMove(.pair, main: p, length: 2) { $0[p] = 2 })
        }
        for p in 0..<15 where c[p] >= 1 {
            moves.append(makeMove(.single, main: p, length: 1) { $0[p] = 1 })
        }
        // 5. Four-with-two & Bombs & Rocket
        for p in 0..<13 where c[p] == 4 {
            moves.append(makeMove(.bomb, main: p, length: 4) { $0[p] = 4 })
            var sKickers: [Int] = []
            for k in 0..<15 where k != p && c[k] >= 1 {
                for _ in 0..<min(2, Int(c[k])) where sKickers.count < 2 {
                    sKickers.append(k)
                }
                if sKickers.count == 2 { break }
            }
            if sKickers.count == 2 {
                moves.append(makeMove(.fourWithTwoSingles, main: p, length: 6) { m in
                    m[p] = 4
                    for k in sKickers { m[k] &+= 1 }
                })
            }
        }
        if c[13] >= 1 && c[14] >= 1 {
            moves.append(makeMove(.rocket, main: 14, length: 2) { $0[13] = 1; $0[14] = 1 })
        }
        return moves
    }

    private static func toMap(_ c: SIMD16<UInt8>) -> [CardRank: Int] {
        var map = CardRank.emptyCountMap()
        for p in 0..<15 where c[p] > 0 {
            map[rankForPower[p]] = Int(c[p])
        }
        return map
    }
}

// MARK: - Constrained PIMC World + Soft Pass Constraints

struct EndgameOpponentPassEvidence: Sendable {
    var maxEnemySinglePassedPower: Int = -1
    var maxEnemyPairPassedPower: Int = -1
    var enemySingleBombPassedCount: Int = 0
}

struct EndgameSampledWorld: Sendable {
    let landlordHand: CompactHand
    let downHand: CompactHand
    let upHand: CompactHand
    let weight: Double
}

struct EndgameCandidateEval: Equatable, Sendable {
    let move: DouZeroCandidateMove
    let neuralRankScore: Double
    let weightedWinRate: Double
    let winWorlds: Int
    let exactWinWorlds: Int
    let completedWorlds: Int
    let isExactGuaranteedWin: Bool
    var expectedEV: Double = 0.0
    var compositeScore: Double = 0.0
    var exactCompletedWorlds: Int = 0
}

struct EndgameSolveResult: Equatable, Sendable {
    let chosen: EndgameCandidateEval
    let alternatives: [EndgameCandidateEval]
    let completedWorlds: Int
    let targetWorlds: Int
    let elapsedMs: Double
    let isExactGuaranteedWin: Bool
    let timedOut: Bool
    var isExhaustive: Bool = false
    var unaccountedDiff: Int = 0
    var distinctWorlds: Int = 0
}

// MARK: - Exact Alpha-Beta Solver with Single-World Zobrist TT

final class EndgameExactSolver: @unchecked Sendable {
    let defaultTimeBudgetMs: Double
    let defaultTargetSamples: Int
    let minValidSamples: Int
    let maxRootMoves: Int

    init(
        defaultTimeBudgetMs: Double = 240.0,
        defaultTargetSamples: Int = 5_000,
        minValidSamples: Int = 24,
        maxRootMoves: Int = 18
    ) {
        self.defaultTimeBudgetMs = defaultTimeBudgetMs
        self.defaultTargetSamples = defaultTargetSamples
        self.minValidSamples = minValidSamples
        self.maxRootMoves = maxRootMoves
    }

    /// v2.0.0 统一残局/中后盘边界：`0...4` 张未归档漏牌下，只要外边总余牌 `<= 24` 或 己方 `<= 9` 或 任一对手 `<= 6` 即无缝接管。
    func shouldEngage(
        snapshot: DouZeroStateSnapshot,
        targetToBeat: HandPlay?,
        candidates: [DouZeroCandidateMove]
    ) -> Bool {
        _ = targetToBeat
        guard !snapshot.hasLedgerConflict,
              snapshot.landlordSeat != .unknown,
              candidates.count >= 2 else {
            return false
        }
        let selfTotal = snapshot.selfHand.values.reduce(0, +)
        guard selfTotal >= 1,
              let leftCount = snapshot.leftRemainingCount,
              let rightCount = snapshot.rightRemainingCount,
              leftCount >= 1,
              rightCount >= 1 else {
            return false
        }
        let outsideTotal = snapshot.unknownOutsideHand.values.reduce(0, +)
        let diff = outsideTotal - (leftCount + rightCount)
        guard (0...4).contains(diff) else {
            return false
        }
        if let recDelta = snapshot.reconciliationDelta, !(0...4).contains(recDelta) {
            return false
        }

        if outsideTotal <= 24 { return true }
        if selfTotal <= 9 { return true }
        if min(leftCount, rightCount) <= 6 { return true }
        return false
    }

    func solve(
        snapshot: DouZeroStateSnapshot,
        targetToBeat: HandPlay?,
        candidates: [DouZeroCandidateMove],
        neuralScores: [DouZeroCandidateScore],
        timeBudgetMs: Double? = nil,
        targetSamplesOverride: Int? = nil
    ) -> EndgameSolveResult? {
        guard shouldEngage(snapshot: snapshot, targetToBeat: targetToBeat, candidates: candidates) else {
            return nil
        }
        guard let leftCount = snapshot.leftRemainingCount,
              let rightCount = snapshot.rightRemainingCount else {
            return nil
        }

        let t0 = CFAbsoluteTimeGetCurrent()
        let budgetSec = max(0.020, (timeBudgetMs ?? defaultTimeBudgetMs) / 1000.0)
        let deadline = t0 + budgetSec

        let outsideTotal = leftCount + rightCount
        let selfHandCompact = CompactHand(rankMap: snapshot.selfHand)
        let totalCardsInGame = selfHandCompact.total + outsideTotal
        let useExactNullWindow = (totalCardsInGame <= 28) && (
            outsideTotal <= 20
            || (outsideTotal <= 22 && (selfHandCompact.total <= 8 || (min(leftCount, rightCount) <= 6 && selfHandCompact.total <= 12)))
        )
        let defaultRequested = useExactNullWindow
            ? (outsideTotal <= 14 ? max(defaultTargetSamples, 32) : defaultTargetSamples)
            : min(defaultTargetSamples, 128)
        let targetWorlds = targetSamplesOverride ?? defaultRequested
        let roleOfSelf = Self.roleIndex(DouZeroModelRole.from(selfRole: snapshot.selfRole))

        // Build deterministic score map from main neural brain
        var neuralScoreMap: [CompactMove: Double] = [:]
        for item in neuralScores {
            let cm = CompactMove(candidate: item.move)
            neuralScoreMap[cm] = item.rankScore
        }

        // Order & trim root candidates using main brain priority while preserving critical moves
        let effectiveRootLimit = useExactNullWindow ? maxRootMoves : min(maxRootMoves, 10)
        let rootCandidates = selectRootCandidates(
            candidates: candidates,
            neuralScoreMap: neuralScoreMap,
            limit: effectiveRootLimit
        )
        guard !rootCandidates.isEmpty else { return nil }

        // Build target CompactMove on the table (nil when free lead or self was last actor)
        let tableCompactMove: CompactMove? = {
            if snapshot.isFreeLead { return nil }
            guard let target = targetToBeat else { return nil }
            return CompactMove(candidate: DouZeroCandidateMove(cards: target.cards, handPlay: target))
        }()
        let lastActorIndex: Int = {
            guard tableCompactMove != nil, let lastSeat = snapshot.lastValidPlay?.seat else {
                return roleOfSelf
            }
            return Self.roleIndex(DouZeroResNetFeatureBuilder.roleOfSeat(lastSeat, selfRole: snapshot.selfRole))
        }()

        // Build posterior sampling plan (exact <= 1000 distinct worlds when 0 missing; stratified bomb-clumped otherwise)
        let plan = EvidencePosteriorSampler.generateSamplingPlan(
            snapshot: snapshot,
            selfHand: selfHandCompact,
            selfRoleIndex: roleOfSelf,
            leftCount: leftCount,
            rightCount: rightCount,
            sampleCount: targetWorlds
        )
        let worlds = plan.worlds
        guard !worlds.isEmpty else { return nil }

        // Accumulators per root candidate
        struct Acc {
            var weightedWins: Double = 0
            var weightedEVSum: Double = 0
            var totalWeight: Double = 0
            var winWorlds: Int = 0
            var exactWinWorlds: Int = 0
            var exactCompletedWorlds: Int = 0
        }
        var accs = [Acc](repeating: Acc(), count: rootCandidates.count)
        var completedWorlds = 0
        var timedOut = false

        let exactNodeLimit = totalCardsInGame <= 16 ? 120_000 : (totalCardsInGame <= 22 ? 55_000 : 28_000)
        let boundedMaxPlies = totalCardsInGame <= 28 ? 4 : 3
        let boundedNodeLimit = 220

        var exactTT = [ExactTTKey: ExactTTEntry](minimumCapacity: useExactNullWindow ? 1024 : 16)
        var boundedTT = [BoundedTTKey: BoundedTTEntry](minimumCapacity: useExactNullWindow ? 16 : 512)
        if useExactNullWindow {
            exactTT.reserveCapacity(4096)
        } else {
            boundedTT.reserveCapacity(1024)
        }

        let oppIndexA = (roleOfSelf + 1) % 3
        let oppIndexB = (roleOfSelf + 2) % 3

        for world in worlds {
            if CFAbsoluteTimeGetCurrent() >= deadline {
                timedOut = true
                break
            }

            var worldAborted = false
            var worldWins = [Bool](repeating: false, count: rootCandidates.count)
            var worldEVs = [Double](repeating: 0.0, count: rootCandidates.count)
            var worldExacts = [Bool](repeating: useExactNullWindow, count: rootCandidates.count)

            if useExactNullWindow {
                exactTT.removeAll(keepingCapacity: true)
            } else {
                boundedTT.removeAll(keepingCapacity: true)
            }
            var ctx = SearchContext(
                deadline: deadline,
                nodeLimit: useExactNullWindow ? exactNodeLimit : boundedNodeLimit
            )

            for (idx, rootItem) in rootCandidates.enumerated() {
                if CFAbsoluteTimeGetCurrent() >= deadline {
                    timedOut = true
                    worldAborted = true
                    break
                }
                let cm = rootItem.compact
                let rootBombCount: UInt8 = (cm.handType == .bomb || cm.handType == .rocket) ? 1 : 0
                var hands = (world.landlordHand, world.downHand, world.upHand)
                let selfAfter = selfHandCompact.subtracting(cm)
                Self.setHand(&hands, index: roleOfSelf, to: selfAfter)

                // Immediate self emptying win (multiplier = 2 if bomb/rocket)
                if selfAfter.total == 0 {
                    worldWins[idx] = true
                    worldEVs[idx] = rootBombCount > 0 ? 2.0 : 1.0
                    worldExacts[idx] = true
                    continue
                }

                let nextTurn = (roleOfSelf + 1) % 3
                let nextLastPlay: CompactMove? = cm.isPass ? (lastActorIndex == nextTurn ? nil : tableCompactMove) : cm
                let nextLastActor: Int = cm.isPass ? lastActorIndex : roleOfSelf

                ctx.nodes = 0
                ctx.aborted = false
                ctx.truncatedByNodes = false

                if useExactNullWindow {
                    let score = alphaBetaExact(
                        hands: hands,
                        turn: nextTurn,
                        lastActor: nextLastActor,
                        lastPlay: nextLastPlay,
                        alpha: -1,
                        beta: 1,
                        tt: &exactTT,
                        ctx: &ctx
                    )
                    if ctx.aborted {
                        timedOut = true
                        worldAborted = true
                        break
                    }
                    let selfWon: Bool = (roleOfSelf == 0) ? (score > 0) : (score < 0)
                    let rootMult = rootBombCount > 0 ? 2.0 : 1.0
                    let selfEV: Double = {
                        if selfWon { return rootMult }
                        if rootBombCount > 0 {
                            let oppA = Self.getHand(hands, index: oppIndexA)
                            let oppB = Self.getHand(hands, index: oppIndexB)
                            let oppCanCounter: Bool = {
                                if cm.handType == .rocket { return false }
                                let myBombP = Int(cm.mainPower)
                                for h in [oppA, oppB] {
                                    if h[13] >= 1 && h[14] >= 1 { return true }
                                    for p in (myBombP + 1)..<13 where h[p] == 4 { return true }
                                }
                                return false
                            }()
                            return oppCanCounter ? -4.0 : -2.0
                        }
                        return -1.0
                    }()
                    worldWins[idx] = selfWon
                    worldEVs[idx] = selfEV
                    worldExacts[idx] = !ctx.truncatedByNodes
                } else {
                    let score = alphaBetaBounded(
                        hands: hands,
                        turn: nextTurn,
                        lastActor: nextLastActor,
                        lastPlay: nextLastPlay,
                        bombCount: rootBombCount,
                        depth: 1,
                        maxPlies: boundedMaxPlies,
                        alpha: -800,
                        beta: 800,
                        tt: &boundedTT,
                        ctx: &ctx
                    )
                    if ctx.aborted {
                        timedOut = true
                        worldAborted = true
                        break
                    }
                    let selfWon: Bool = (roleOfSelf == 0) ? (score > 0) : (score < 0)
                    var selfEV: Double = (roleOfSelf == 0 ? Double(score) : Double(-score)) / 100.0
                    // 防盲目 4+2 / 非收官炸弹失血校正（对手仍大把牌且外边藏炸时）
                    if !selfWon && (cm.handType == .bomb || cm.handType == .fourWithTwoSingles || cm.handType == .fourWithTwoPairs) {
                        selfEV -= 0.45
                    }
                    worldWins[idx] = selfWon
                    worldEVs[idx] = selfEV
                    worldExacts[idx] = !ctx.truncatedByNodes && abs(score) >= 100
                }
            }

            if worldAborted {
                break
            }

            completedWorlds += 1
            for idx in 0..<rootCandidates.count {
                accs[idx].totalWeight += world.weight
                accs[idx].weightedEVSum += world.weight * worldEVs[idx]
                if worldWins[idx] {
                    accs[idx].weightedWins += world.weight
                    accs[idx].winWorlds += 1
                    if worldExacts[idx] {
                        accs[idx].exactWinWorlds += 1
                    }
                }
                if worldExacts[idx] {
                    accs[idx].exactCompletedWorlds += 1
                }
            }

            // Early exit ONLY when no hidden bombs/rockets exist and a non-pass move is 100% cleanly swept
            if useExactNullWindow && !plan.hasHiddenBombOrRocketInPool && completedWorlds >= 12 && (CFAbsoluteTimeGetCurrent() - t0) > (budgetSec * 0.65) {
                let anyExactCleanSweep = zip(rootCandidates, accs).contains { item, a in
                    !item.compact.isPass && a.exactWinWorlds == completedWorlds && a.exactCompletedWorlds == completedWorlds
                }
                if anyExactCleanSweep { break }
            }
        }

        exactTT.removeAll(keepingCapacity: false)
        boundedTT.removeAll(keepingCapacity: false)
        let elapsedMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
        let effectiveMinSamples = useExactNullWindow ? min(minValidSamples, 6) : minValidSamples
        let requiredCompleted = min(worlds.count, effectiveMinSamples)
        guard completedWorlds >= requiredCompleted else {
            return nil
        }

        var evals: [EndgameCandidateEval] = []
        evals.reserveCapacity(rootCandidates.count)
        for (idx, item) in rootCandidates.enumerated() {
            let a = accs[idx]
            let rate = a.totalWeight > 0 ? min(1.0, max(0.0, a.weightedWins / a.totalWeight)) : 0.0
            let ev = a.totalWeight > 0 ? (a.weightedEVSum / a.totalWeight) : 0.0
            let scaledEV = tanh(ev / 2.0) * 0.5 + 0.5
            let composite = useExactNullWindow
                ? rate
                : (0.70 * rate + 0.30 * scaledEV)

            let exactGuaranteed = (plan.unaccountedDiff == 0)
                && !item.compact.isPass
                && (a.exactWinWorlds == completedWorlds)
                && (a.exactCompletedWorlds == completedWorlds)
                && (plan.isExhaustive ? (completedWorlds == plan.distinctWorlds) : !plan.hasHiddenBombOrRocketInPool)

            evals.append(EndgameCandidateEval(
                move: item.candidate,
                neuralRankScore: item.neuralScore,
                weightedWinRate: rate,
                winWorlds: a.winWorlds,
                exactWinWorlds: a.exactWinWorlds,
                completedWorlds: completedWorlds,
                isExactGuaranteedWin: exactGuaranteed,
                expectedEV: ev,
                compositeScore: composite,
                exactCompletedWorlds: a.exactCompletedWorlds
            ))
        }

        evals.sort { lhs, rhs in
            if useExactNullWindow {
                if abs(lhs.weightedWinRate - rhs.weightedWinRate) > 1e-6 {
                    return lhs.weightedWinRate > rhs.weightedWinRate
                }
                let bothHopeless = (lhs.weightedWinRate <= 0.05 && rhs.weightedWinRate <= 0.05)
                let bothExactWin = plan.isExhaustive && (completedWorlds == plan.distinctWorlds) && lhs.isExactGuaranteedWin && rhs.isExactGuaranteedWin
                if (bothHopeless || bothExactWin), abs(lhs.expectedEV - rhs.expectedEV) > 0.05 {
                    return lhs.expectedEV > rhs.expectedEV
                }
            } else {
                if abs(lhs.compositeScore - rhs.compositeScore) > 1e-6 {
                    return lhs.compositeScore > rhs.compositeScore
                }
                if abs(lhs.weightedWinRate - rhs.weightedWinRate) > 1e-6 {
                    return lhs.weightedWinRate > rhs.weightedWinRate
                }
            }
            if lhs.isExactGuaranteedWin != rhs.isExactGuaranteedWin {
                return lhs.isExactGuaranteedWin
            }
            if abs(lhs.neuralRankScore - rhs.neuralRankScore) > 1e-6 {
                return lhs.neuralRankScore > rhs.neuralRankScore
            }
            if lhs.move.isPass != rhs.move.isPass {
                return !lhs.move.isPass
            }
            return lhs.move.cards.count > rhs.move.cards.count
        }

        // 1) 非精确 3-ply 浅层有界模式下，仅在真实算到短程必胜或拦截自由先手盲炸/四带二时篡改 WP 主脑，其余退让主脑避免 3-ply 启发误杀
        if !useExactNullWindow,
           let topEval = evals.first,
           let brainBestIdx = evals.indices.max(by: { evals[$0].neuralRankScore < evals[$1].neuralRankScore }),
           brainBestIdx != 0,
           evals[brainBestIdx].neuralRankScore > topEval.neuralRankScore + 1e-9 {
            let brainCandidate = evals[brainBestIdx]
            let bType = brainCandidate.move.handPlay?.handType
            let isFreeLeadLandlordRiskyBombOrQuad = (roleOfSelf == 0)
                && snapshot.isFreeLead
                && (bType == .bomb || bType == .rocket || bType == .fourWithTwoSingles || bType == .fourWithTwoPairs)
            let hasProvenShortTermWin = (topEval.exactWinWorlds > brainCandidate.exactWinWorlds)
                && (topEval.exactWinWorlds * 2 >= completedWorlds)
            if !hasProvenShortTermWin && !isFreeLeadLandlordRiskyBombOrQuad {
                evals.swapAt(0, brainBestIdx)
            }
        }

        // 2) 精确零窗模式下，若全量世界节点截断（exactCompletedWorlds == 0）或大残局(>=25张)过半世界节点截断，
        //    且非双双绝望止损避炸场景，退让主脑避免 3 行牌数差兜底噪音误篡（E1/E3/G04/G08-A/G10-A 均 <=23 张不受影响）
        if useExactNullWindow,
           let topEval = evals.first,
           (topEval.exactCompletedWorlds == 0 || (totalCardsInGame >= 25 && topEval.exactCompletedWorlds * 2 < completedWorlds)),
           let brainBestIdx = evals.indices.max(by: { evals[$0].neuralRankScore < evals[$1].neuralRankScore }),
           brainBestIdx != 0,
           evals[brainBestIdx].neuralRankScore > topEval.neuralRankScore + 1e-9 {
            let brainCandidate = evals[brainBestIdx]
            let bothHopeless = (topEval.weightedWinRate <= 0.05 && brainCandidate.weightedWinRate <= 0.05)
            if !bothHopeless {
                evals.swapAt(0, brainBestIdx)
            }
        }

        guard let finalChosen = evals.first else { return nil }
        let finalAlternatives = Array(evals.dropFirst())

        return EndgameSolveResult(
            chosen: finalChosen,
            alternatives: finalAlternatives,
            completedWorlds: completedWorlds,
            targetWorlds: worlds.count,
            elapsedMs: elapsedMs,
            isExactGuaranteedWin: finalChosen.isExactGuaranteedWin,
            timedOut: timedOut,
            isExhaustive: plan.isExhaustive && completedWorlds == plan.distinctWorlds,
            unaccountedDiff: plan.unaccountedDiff,
            distinctWorlds: plan.distinctWorlds
        )
    }

    /// Evaluates every candidate move in an exact known single-world state for deterministic unit testing.
    internal func solveExactWorld(
        hands: (CompactHand, CompactHand, CompactHand),
        turn: Int,
        lastActor: Int,
        lastPlay: CompactMove?,
        candidates: [DouZeroCandidateMove],
        nodeLimit: Int = 120_000,
        timeBudgetMs: Double = 1_500.0
    ) -> [(move: DouZeroCandidateMove, isWin: Bool)] {
        let myHand = Self.getHand(hands, index: turn)
        let effLastPlay: CompactMove? = (lastPlay != nil && lastActor != turn) ? lastPlay : nil
        let deadline = CFAbsoluteTimeGetCurrent() + max(0.05, timeBudgetMs / 1000.0)
        var tt = [ExactTTKey: ExactTTEntry](minimumCapacity: 1024)
        var ctx = SearchContext(deadline: deadline, nodeLimit: nodeLimit)
        var out: [(move: DouZeroCandidateMove, isWin: Bool)] = []
        out.reserveCapacity(candidates.count)

        for cand in candidates {
            let cm = CompactMove(candidate: cand)
            let selfAfter = myHand.subtracting(cm)
            if selfAfter.total == 0 {
                out.append((move: cand, isWin: true))
                continue
            }
            var nextHands = hands
            Self.setHand(&nextHands, index: turn, to: selfAfter)
            let nextTurn = (turn + 1) % 3
            let nextLastPlay = cm.isPass ? (lastActor == nextTurn ? nil : effLastPlay) : cm
            let nextLastActor = cm.isPass ? (effLastPlay == nil ? turn : lastActor) : turn
            ctx.nodes = 0
            ctx.aborted = false
            ctx.truncatedByNodes = false
            let score = alphaBetaExact(
                hands: nextHands,
                turn: nextTurn,
                lastActor: nextLastActor,
                lastPlay: nextLastPlay,
                alpha: -1,
                beta: 1,
                tt: &tt,
                ctx: &ctx
            )
            let selfWon = !ctx.aborted && ((turn == 0) ? (score > 0) : (score < 0))
            out.append((move: cand, isWin: selfWon))
        }
        return out
    }

    // MARK: - Helpers & Selection

    private struct RootCandidateItem {
        let candidate: DouZeroCandidateMove
        let compact: CompactMove
        let neuralScore: Double
    }

    private func selectRootCandidates(
        candidates: [DouZeroCandidateMove],
        neuralScoreMap: [CompactMove: Double],
        limit: Int
    ) -> [RootCandidateItem] {
        let mapped: [RootCandidateItem] = candidates.map { cand in
            let cm = CompactMove(candidate: cand)
            return RootCandidateItem(
                candidate: cand,
                compact: cm,
                neuralScore: neuralScoreMap[cm] ?? 0.0
            )
        }
        let sortedByBrain = mapped.sorted { lhs, rhs in
            if abs(lhs.neuralScore - rhs.neuralScore) > 1e-6 {
                return lhs.neuralScore > rhs.neuralScore
            }
            if lhs.compact.isPass != rhs.compact.isPass { return !lhs.compact.isPass }
            return lhs.compact.length > rhs.compact.length
        }
        guard sortedByBrain.count > limit else { return sortedByBrain }

        var chosen: [RootCandidateItem] = []
        var seen: Set<CompactMove> = []
        func add(_ item: RootCandidateItem?) {
            guard let item, chosen.count < limit else { return }
            if seen.insert(item.compact).inserted {
                chosen.append(item)
            }
        }
        // Always include Pass, bombs/rocket, smallest & largest single/pair
        add(sortedByBrain.first(where: { $0.compact.isPass }))
        for item in sortedByBrain where item.compact.handType == .bomb || item.compact.handType == .rocket {
            add(item)
        }
        add(sortedByBrain.filter { $0.compact.handType == .single }.min { $0.compact.mainPower < $1.compact.mainPower })
        add(sortedByBrain.filter { $0.compact.handType == .single }.max { $0.compact.mainPower < $1.compact.mainPower })
        add(sortedByBrain.filter { $0.compact.handType == .pair }.min { $0.compact.mainPower < $1.compact.mainPower })
        add(sortedByBrain.filter { $0.compact.handType == .pair }.max { $0.compact.mainPower < $1.compact.mainPower })
        for item in sortedByBrain {
            add(item)
            if chosen.count >= limit { break }
        }
        return chosen
    }

    private static func roleIndex(_ role: DouZeroModelRole) -> Int {
        switch role {
        case .landlord: return 0
        case .landlordDown: return 1
        case .landlordUp: return 2
        }
    }

    @inline(__always)
    private static func getHand(_ hands: (CompactHand, CompactHand, CompactHand), index: Int) -> CompactHand {
        switch index {
        case 0: return hands.0
        case 1: return hands.1
        default: return hands.2
        }
    }

    @inline(__always)
    private static func setHand(_ hands: inout (CompactHand, CompactHand, CompactHand), index: Int, to value: CompactHand) {
        switch index {
        case 0: hands.0 = value
        case 1: hands.1 = value
        default: hands.2 = value
        }
    }

    // MARK: - Constrained PIMC World Sampler

    func sampleConstrainedWorlds(
        snapshot: DouZeroStateSnapshot,
        selfHand: CompactHand,
        selfRoleIndex: Int,
        leftCount: Int,
        rightCount: Int,
        sampleCount: Int
    ) -> [EndgameSampledWorld] {
        EvidencePosteriorSampler.generateSamplingPlan(
            snapshot: snapshot,
            selfHand: selfHand,
            selfRoleIndex: selfRoleIndex,
            leftCount: leftCount,
            rightCount: rightCount,
            sampleCount: sampleCount
        ).worlds
    }

    // MARK: - Alpha-Beta Exact Null-Window & Bounded EV Cores

    private struct ExactTTKey: Hashable {
        let h0: CompactHand
        let h1: CompactHand
        let h2: CompactHand
        let turn: UInt8
        let lastActor: UInt8
        let lastPlay: CompactMove?
    }

    private struct BoundedTTKey: Hashable {
        let h0: CompactHand
        let h1: CompactHand
        let h2: CompactHand
        let turn: UInt8
        let lastActor: UInt8
        let lastPlay: CompactMove?
        let bombCount: UInt8
        let remainingPlies: UInt8
    }

    private enum TTBound: UInt8 {
        case exact = 0
        case lower = 1
        case upper = 2
    }

    private struct ExactTTEntry {
        let bound: TTBound
        let value: Int8
    }

    private struct BoundedTTEntry {
        let bound: TTBound
        let value: Int16
    }

    private struct SearchContext {
        let deadline: CFAbsoluteTime
        let nodeLimit: Int
        var nodes: Int = 0
        var aborted: Bool = false
        var truncatedByNodes: Bool = false
    }

    /// 精确零窗剪枝（`totalCards <= 24`）：Landlord win +1, Farmers win -1（保持 v1.2.1 等速剪枝效率）。
    private func alphaBetaExact(
        hands: (CompactHand, CompactHand, CompactHand),
        turn: Int,
        lastActor: Int,
        lastPlay: CompactMove?,
        alpha initialAlpha: Int,
        beta initialBeta: Int,
        tt: inout [ExactTTKey: ExactTTEntry],
        ctx: inout SearchContext
    ) -> Int {
        if hands.0.total == 0 { return 1 }
        if hands.1.total == 0 || hands.2.total == 0 { return -1 }

        ctx.nodes += 1
        if (ctx.nodes & 255) == 0 && CFAbsoluteTimeGetCurrent() >= ctx.deadline {
            ctx.aborted = true
            return 0
        }
        if ctx.nodes >= ctx.nodeLimit {
            ctx.truncatedByNodes = true
            return heuristicExactFallbackScore(hands: hands, turn: turn)
        }

        let effLastPlay: CompactMove? = (lastPlay != nil && lastActor != turn) ? lastPlay : nil
        let myHand = Self.getHand(hands, index: turn)

        if let whole = EndgameMoveCodec.classifyWholeHand(myHand) {
            if let req = effLastPlay {
                if whole.beats(req) { return turn == 0 ? 1 : -1 }
            } else {
                return turn == 0 ? 1 : -1
            }
        }

        if effLastPlay == nil && twoStepAbsoluteControlBombDelta(hands: hands, turn: turn) != nil {
            return turn == 0 ? 1 : -1
        }

        let key = ExactTTKey(
            h0: hands.0,
            h1: hands.1,
            h2: hands.2,
            turn: UInt8(turn),
            lastActor: UInt8(effLastPlay == nil ? turn : lastActor),
            lastPlay: effLastPlay
        )
        var alpha = initialAlpha
        var beta = initialBeta
        if let entry = tt[key] {
            let v = Int(entry.value)
            switch entry.bound {
            case .exact: return v
            case .lower: alpha = max(alpha, v)
            case .upper: beta = min(beta, v)
            }
            if alpha >= beta { return v }
        }

        let isMax = (turn == 0)
        let teammateJustPlayed = (turn != 0) && (effLastPlay != nil) && (lastActor != 0)
        let moves = EndgameMoveCodec.generateInternalMoves(
            hand: myHand,
            target: effLastPlay,
            teammateJustPlayed: teammateJustPlayed
        )

        var bestVal = isMax ? -2 : 2
        let nextTurn = (turn + 1) % 3
        let origAlpha = initialAlpha
        let origBeta = initialBeta

        for move in moves {
            var nextHands = hands
            let nextMyHand = myHand.subtracting(move)
            Self.setHand(&nextHands, index: turn, to: nextMyHand)

            let childVal: Int
            if nextMyHand.total == 0 {
                childVal = isMax ? 1 : -1
            } else {
                let nextLastPlay = move.isPass ? effLastPlay : move
                let nextLastActor = move.isPass ? (effLastPlay == nil ? turn : lastActor) : turn
                childVal = alphaBetaExact(
                    hands: nextHands,
                    turn: nextTurn,
                    lastActor: nextLastActor,
                    lastPlay: nextLastPlay,
                    alpha: alpha,
                    beta: beta,
                    tt: &tt,
                    ctx: &ctx
                )
            }
            if ctx.aborted { return 0 }
            if isMax {
                if childVal > bestVal { bestVal = childVal }
                if bestVal > alpha { alpha = bestVal }
                if alpha >= beta { break }
            } else {
                if childVal < bestVal { bestVal = childVal }
                if bestVal < beta { beta = bestVal }
                if alpha >= beta { break }
            }
        }

        if !ctx.truncatedByNodes && tt.count < 16_384 {
            let bound: TTBound = (bestVal <= origAlpha) ? .upper : (bestVal >= origBeta ? .lower : .exact)
            tt[key] = ExactTTEntry(bound: bound, value: Int8(bestVal))
        }
        return bestVal
    }

    private func heuristicExactFallbackScore(hands: (CompactHand, CompactHand, CompactHand), turn: Int) -> Int {
        let minFarmer = min(hands.1.total, hands.2.total)
        let ll = hands.0.total
        if ll + 2 <= minFarmer { return 1 }
        if minFarmer + 2 <= ll { return -1 }
        return turn == 0 ? 1 : -1
    }

    /// 轻量倍率感知有界深搜（`totalCards > 24`）：3~4 ply 完整轮转 + SIMD 微观结构叶子估值，240ms 内跑满 >= 24 世界。
    private func alphaBetaBounded(
        hands: (CompactHand, CompactHand, CompactHand),
        turn: Int,
        lastActor: Int,
        lastPlay: CompactMove?,
        bombCount: UInt8,
        depth: Int,
        maxPlies: Int,
        alpha initialAlpha: Int,
        beta initialBeta: Int,
        tt: inout [BoundedTTKey: BoundedTTEntry],
        ctx: inout SearchContext
    ) -> Int {
        let effBombs = min(3, Int(bombCount))
        let mult = 1 << effBombs
        if hands.0.total == 0 { return 100 * mult }
        if hands.1.total == 0 || hands.2.total == 0 { return -100 * mult }

        ctx.nodes += 1
        if (ctx.nodes & 63) == 0 && CFAbsoluteTimeGetCurrent() >= ctx.deadline {
            ctx.aborted = true
            return 0
        }

        let effLastPlay: CompactMove? = (lastPlay != nil && lastActor != turn) ? lastPlay : nil
        if depth >= maxPlies || ctx.nodes >= ctx.nodeLimit {
            ctx.truncatedByNodes = true
            return evaluateBoundedLeaf(hands: hands, turn: turn, effLastPlay: effLastPlay, bombCount: bombCount)
        }

        let myHand = Self.getHand(hands, index: turn)
        if let whole = EndgameMoveCodec.classifyWholeHand(myHand) {
            let beats: Bool = effLastPlay.map { whole.beats($0) } ?? true
            if beats {
                let winMult = (whole.handType == .bomb || whole.handType == .rocket)
                    ? (1 << min(3, effBombs + 1))
                    : mult
                return (turn == 0 ? 100 : -100) * winMult
            }
        }

        let remPliesKey = UInt8(clamping: max(0, maxPlies - depth))
        let key = BoundedTTKey(
            h0: hands.0,
            h1: hands.1,
            h2: hands.2,
            turn: UInt8(turn),
            lastActor: UInt8(effLastPlay == nil ? turn : lastActor),
            lastPlay: effLastPlay,
            bombCount: UInt8(effBombs),
            remainingPlies: remPliesKey
        )
        var alpha = initialAlpha
        var beta = initialBeta
        if let entry = tt[key] {
            let v = Int(entry.value)
            switch entry.bound {
            case .exact: return v
            case .lower: alpha = max(alpha, v)
            case .upper: beta = min(beta, v)
            }
            if alpha >= beta { return v }
        }

        let isMax = (turn == 0)
        let teammateJustPlayed = (turn != 0) && (effLastPlay != nil) && (lastActor != 0)
        let allMoves = EndgameMoveCodec.generateInternalMoves(
            hand: myHand,
            target: effLastPlay,
            teammateJustPlayed: teammateJustPlayed
        )
        let moves = boundedBranchSubset(allMoves, maxCount: 8)

        var bestVal = isMax ? -2000 : 2000
        let nextTurn = (turn + 1) % 3
        let origAlpha = initialAlpha
        let origBeta = initialBeta
        let nodeCapReachedBeforeLoop = ctx.nodes >= ctx.nodeLimit

        for move in moves {
            var nextHands = hands
            let nextMyHand = myHand.subtracting(move)
            Self.setHand(&nextHands, index: turn, to: nextMyHand)
            let nextBombs: UInt8 = (move.handType == .bomb || move.handType == .rocket)
                ? UInt8(min(3, effBombs + 1))
                : UInt8(effBombs)

            let childVal: Int
            if nextMyHand.total == 0 {
                let winMult = 1 << Int(nextBombs)
                childVal = (isMax ? 100 : -100) * winMult
            } else {
                let nextLastPlay = move.isPass ? effLastPlay : move
                let nextLastActor = move.isPass ? (effLastPlay == nil ? turn : lastActor) : turn
                childVal = alphaBetaBounded(
                    hands: nextHands,
                    turn: nextTurn,
                    lastActor: nextLastActor,
                    lastPlay: nextLastPlay,
                    bombCount: nextBombs,
                    depth: depth + 1,
                    maxPlies: maxPlies,
                    alpha: alpha,
                    beta: beta,
                    tt: &tt,
                    ctx: &ctx
                )
            }

            if ctx.aborted { return 0 }
            if isMax {
                if childVal > bestVal { bestVal = childVal }
                if bestVal > alpha { alpha = bestVal }
                if alpha >= beta { break }
            } else {
                if childVal < bestVal { bestVal = childVal }
                if bestVal < beta { beta = bestVal }
                if alpha >= beta { break }
            }
        }

        if !nodeCapReachedBeforeLoop && ctx.nodes < ctx.nodeLimit && tt.count < 8_192 {
            let bound: TTBound = (bestVal <= origAlpha) ? .upper : (bestVal >= origBeta ? .lower : .exact)
            tt[key] = BoundedTTEntry(bound: bound, value: Int16(clamping: bestVal))
        }
        return bestVal
    }

    private func boundedBranchSubset(_ moves: [CompactMove], maxCount: Int) -> [CompactMove] {
        guard moves.count > maxCount else { return moves }
        var out: [CompactMove] = []
        out.reserveCapacity(maxCount)
        // Prioritize pass, first 2 non-bomb replies, bomb/rocket, and lowest/highest singles
        for m in moves where m.isPass || m.handType == .bomb || m.handType == .rocket {
            out.append(m)
            if out.count >= maxCount { return out }
        }
        for m in moves where !m.isPass && m.handType != .bomb && m.handType != .rocket {
            if !out.contains(m) {
                out.append(m)
                if out.count >= maxCount { break }
            }
        }
        return out
    }

    /// Mathematically sound 2-step absolute-control win check (returns additional bomb count used in winning move, or nil).
    private func twoStepAbsoluteControlBombDelta(hands: (CompactHand, CompactHand, CompactHand), turn: Int) -> Int? {
        let my = Self.getHand(hands, index: turn)
        let oppA = Self.getHand(hands, index: (turn + 1) % 3)
        let oppB = Self.getHand(hands, index: (turn + 2) % 3)
        let oppHasRocket = (oppA[13] == 1 && oppA[14] == 1) || (oppB[13] == 1 && oppB[14] == 1)
        let oppMaxBomb: Int = {
            var best = -1
            for p in 0..<13 {
                if oppA[p] == 4 || oppB[p] == 4 { best = max(best, p) }
            }
            return best
        }()

        // Rocket + 1 remaining legal hand
        if my[13] == 1 && my[14] == 1 {
            var rem = my
            rem.counts[13] = 0; rem.counts[14] = 0; rem.counts[15] &-= 2
            if rem.total > 0, let remMove = EndgameMoveCodec.classifyWholeHand(rem) {
                return (remMove.handType == .bomb) ? 2 : 1
            }
        }
        // Unbeatable bomb + 1 remaining legal hand
        if !oppHasRocket {
            for p in 0..<13 where my[p] == 4 && p > oppMaxBomb {
                var rem = my
                rem.counts[p] = 0; rem.counts[15] &-= 4
                if rem.total > 0, let remMove = EndgameMoveCodec.classifyWholeHand(rem) {
                    return (remMove.handType == .bomb || remMove.handType == .rocket) ? 2 : 1
                }
            }
        }
        // Unbeatable top single / pair + 1 remaining legal hand (when opponents have NO bomb/rocket & NO higher card)
        if !oppHasRocket && oppMaxBomb < 0 {
            var oppMaxSingle = -1
            for p in stride(from: 14, through: 0, by: -1) {
                if oppA[p] >= 1 || oppB[p] >= 1 { oppMaxSingle = p; break }
            }
            for p in 0..<15 where my[p] >= 1 && p > oppMaxSingle {
                var rem = my
                rem.counts[p] &-= 1; rem.counts[15] &-= 1
                if rem.total > 0 && EndgameMoveCodec.classifyWholeHand(rem) != nil {
                    return 0
                }
            }
            var oppMaxPair = -1
            for p in stride(from: 12, through: 0, by: -1) {
                if oppA[p] >= 2 || oppB[p] >= 2 { oppMaxPair = p; break }
            }
            for p in 0..<13 where my[p] >= 2 && p > oppMaxPair {
                var rem = my
                rem.counts[p] &-= 2; rem.counts[15] &-= 2
                if rem.total > 0 && EndgameMoveCodec.classifyWholeHand(rem) != nil {
                    return 0
                }
            }
        }
        return nil
    }

    /// 有界搜索叶子 micro-evaluator（O(15) SIMD 结构评估，严格落在 `(-100*mult, +100*mult)` 内）。
    private func evaluateBoundedLeaf(
        hands: (CompactHand, CompactHand, CompactHand),
        turn: Int,
        effLastPlay: CompactMove?,
        bombCount: UInt8
    ) -> Int {
        func hasTwoStepBombPlusCombo(_ h: CompactHand) -> Bool {
            for p in 0..<13 where h[p] == 4 && h.total > 4 {
                var rem = h
                rem.counts[p] = 0; rem.counts[15] &-= 4
                if EndgameMoveCodec.classifyWholeHand(rem) != nil { return true }
            }
            if h[13] >= 1 && h[14] >= 1 && h.total > 2 {
                var rem = h
                rem.counts[13] &-= 1; rem.counts[14] &-= 1; rem.counts[15] &-= 2
                if EndgameMoveCodec.classifyWholeHand(rem) != nil { return true }
            }
            return false
        }

        func maxRankInHand(_ h: CompactHand) -> Int {
            for p in stride(from: 14, through: 0, by: -1) where h[p] > 0 { return p }
            return -1
        }

        let max0 = maxRankInHand(hands.0)
        let max1 = maxRankInHand(hands.1)
        let max2 = maxRankInHand(hands.2)

        func scoreHand(_ h: CompactHand, hasFreeLead: Bool, maxEnemyRank: Int, oppMinCount: Int) -> Double {
            var s = -7.5 * Double(h.total)
            if h[13] >= 1 && h[14] >= 1 { s += 24.0 }
            for p in 0..<13 where h[p] == 4 { s += 18.0 }
            s += 11.0 * Double(h[14]) + 8.5 * Double(h[13]) + 7.0 * Double(h[12])
            s += 3.5 * Double(h[11]) + 1.8 * Double(h[10])

            var isolatedSingles = 0
            for p in 0..<10 { // 3..Q
                let cnt = h[p]
                if cnt == 1 {
                    let prevHas = p > 0 && h[p - 1] >= 1
                    let nextHas = h[p + 1] >= 1
                    if !prevHas && !nextHas {
                        isolatedSingles += 1
                    }
                } else if cnt == 2 {
                    s -= 1.2
                } else if cnt == 3 {
                    s += 3.0
                }
            }
            s -= 6.5 * Double(isolatedSingles)
            if h.total <= 3 { s += 12.0 }
            if hasFreeLead { s += 9.0 }
            if hasTwoStepBombPlusCombo(h) { s += 26.0 }
            if EndgameMoveCodec.classifyWholeHand(h) != nil { s += 32.0 }

            // 孤立残单受困惩罚：己方仅余 1~2 张无大牌控制且未握主动权，对手握更高牌压制
            if !hasFreeLead && h.total <= 2 && maxRankInHand(h) < maxEnemyRank && oppMinCount >= 2 {
                s -= 38.0
            }
            return s
        }

        let s0 = scoreHand(hands.0, hasFreeLead: turn == 0 && effLastPlay == nil, maxEnemyRank: max(max1, max2), oppMinCount: min(hands.1.total, hands.2.total))
        let s1 = scoreHand(hands.1, hasFreeLead: turn == 1 && effLastPlay == nil, maxEnemyRank: max0, oppMinCount: hands.0.total)
        let s2 = scoreHand(hands.2, hasFreeLead: turn == 2 && effLastPlay == nil, maxEnemyRank: max0, oppMinCount: hands.0.total)
        let farmerTeam = 0.65 * max(s1, s2) + 0.35 * min(s1, s2)
        var adv = s0 - farmerTeam
        if bombCount > 0 && hands.0.total >= 2 && min(hands.1.total, hands.2.total) >= 10 {
            // 提前空甩炸弹未清手而对手仍大把牌，额外扣除结构浪费分
            adv -= 28.0
        }
        let clampedBase = max(-95, min(95, Int((adv * 0.75).rounded())))
        let resolvedBase = clampedBase == 0 ? (turn == 0 ? 1 : -1) : clampedBase
        let mult = 1 << min(3, Int(bombCount))
        // 非终局启发叶仅对负分劣势乘以倍率（避险扩损），正分启发严禁未胜先翻倍
        return resolvedBase < 0 ? (resolvedBase * mult) : resolvedBase
    }
}
