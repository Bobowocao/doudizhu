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
}

struct EndgameSolveResult: Equatable, Sendable {
    let chosen: EndgameCandidateEval
    let alternatives: [EndgameCandidateEval]
    let completedWorlds: Int
    let targetWorlds: Int
    let elapsedMs: Double
    let isExactGuaranteedWin: Bool
    let timedOut: Bool
}

// MARK: - Exact Alpha-Beta Solver with Single-World Zobrist TT

final class EndgameExactSolver: @unchecked Sendable {
    let defaultTimeBudgetMs: Double
    let defaultTargetSamples: Int
    let minValidSamples: Int
    let maxRootMoves: Int

    init(
        defaultTimeBudgetMs: Double = 220.0,
        defaultTargetSamples: Int = 24,
        minValidSamples: Int = 6,
        maxRootMoves: Int = 18
    ) {
        self.defaultTimeBudgetMs = defaultTimeBudgetMs
        self.defaultTargetSamples = defaultTargetSamples
        self.minValidSamples = minValidSamples
        self.maxRootMoves = maxRootMoves
    }

    /// Strict engagement gate: clean ledger, known roles & counts, and genuine endgame density.
    func shouldEngage(
        snapshot: DouZeroStateSnapshot,
        targetToBeat: HandPlay?,
        candidates: [DouZeroCandidateMove]
    ) -> Bool {
        guard snapshot.isLedgerClean,
              (snapshot.reconciliationDelta ?? 0) == 0,
              !snapshot.hasLedgerConflict,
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
        guard leftCount + rightCount == outsideTotal else {
            return false
        }

        if outsideTotal <= 20 { return true }
        if min(leftCount, rightCount) <= 6 && selfTotal <= 12 && outsideTotal <= 22 { return true }
        if selfTotal <= 8 && outsideTotal <= 22 && (targetToBeat == nil || candidates.count >= 2) { return true }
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
        let targetWorlds = targetSamplesOverride ?? (outsideTotal <= 14 ? max(defaultTargetSamples, 32) : defaultTargetSamples)
        let roleOfSelf = Self.roleIndex(DouZeroModelRole.from(selfRole: snapshot.selfRole))

        // Build deterministic score map from main neural brain
        var neuralScoreMap: [CompactMove: Double] = [:]
        for item in neuralScores {
            let cm = CompactMove(candidate: item.move)
            neuralScoreMap[cm] = item.rankScore
        }

        // Order & trim root candidates using main brain priority while preserving critical moves (pass, bombs, extreme plays)
        let rootCandidates = selectRootCandidates(
            candidates: candidates,
            neuralScoreMap: neuralScoreMap,
            limit: maxRootMoves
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

        // Build constrained PIMC worlds (hard kitty-to-landlord constraint + soft pass attenuation)
        let selfHandCompact = CompactHand(rankMap: snapshot.selfHand)
        let worlds = sampleConstrainedWorlds(
            snapshot: snapshot,
            selfHand: selfHandCompact,
            selfRoleIndex: roleOfSelf,
            leftCount: leftCount,
            rightCount: rightCount,
            sampleCount: targetWorlds
        )
        guard !worlds.isEmpty else { return nil }

        // Accumulators per root candidate
        struct Acc {
            var weightedWins: Double = 0
            var totalWeight: Double = 0
            var winWorlds: Int = 0
            var exactWinWorlds: Int = 0
            var exactCompletedWorlds: Int = 0
        }
        var accs = [Acc](repeating: Acc(), count: rootCandidates.count)
        var completedWorlds = 0
        var timedOut = false
        let totalCardsInGame = selfHandCompact.total + outsideTotal
        let maxNodesPerWorld = totalCardsInGame <= 16 ? 120_000 : (totalCardsInGame <= 22 ? 55_000 : 28_000)

        var tt = [TTKey: TTEntry](minimumCapacity: 1024)
        tt.reserveCapacity(4096)

        for world in worlds {
            if CFAbsoluteTimeGetCurrent() >= deadline {
                timedOut = true
                break
            }

            var worldAborted = false
            var worldWins = [Bool](repeating: false, count: rootCandidates.count)
            var worldExacts = [Bool](repeating: true, count: rootCandidates.count)
            tt.removeAll(keepingCapacity: true)
            var ctx = SearchContext(deadline: deadline, nodeLimit: maxNodesPerWorld)

            for (idx, rootItem) in rootCandidates.enumerated() {
                if CFAbsoluteTimeGetCurrent() >= deadline {
                    timedOut = true
                    worldAborted = true
                    break
                }
                let cm = rootItem.compact
                var hands = (world.landlordHand, world.downHand, world.upHand)
                let selfAfter = selfHandCompact.subtracting(cm)
                Self.setHand(&hands, index: roleOfSelf, to: selfAfter)

                // Immediate self emptying win
                if selfAfter.total == 0 {
                    worldWins[idx] = true
                    worldExacts[idx] = true
                    continue
                }

                let nextTurn = (roleOfSelf + 1) % 3
                let nextLastPlay: CompactMove? = cm.isPass ? (lastActorIndex == nextTurn ? nil : tableCompactMove) : cm
                let nextLastActor: Int = cm.isPass ? lastActorIndex : roleOfSelf

                ctx.nodes = 0
                ctx.aborted = false
                ctx.truncatedByNodes = false

                // Evaluate landlord win (+1) vs farmer win (-1) in zero-sum null window [-1, +1]
                let score = alphaBeta(
                    hands: hands,
                    turn: nextTurn,
                    lastActor: nextLastActor,
                    lastPlay: nextLastPlay,
                    alpha: -1,
                    beta: 1,
                    tt: &tt,
                    ctx: &ctx
                )
                if ctx.aborted {
                    timedOut = true
                    worldAborted = true
                    break
                }
                let selfWon: Bool = (roleOfSelf == 0) ? (score > 0) : (score < 0)
                worldWins[idx] = selfWon
                worldExacts[idx] = !ctx.truncatedByNodes
            }

            if worldAborted {
                break
            }

            completedWorlds += 1
            for idx in 0..<rootCandidates.count {
                accs[idx].totalWeight += world.weight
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

            // Early exit when a single non-pass root move is already 100% proven across >= 12 worlds and time > 120ms
            if completedWorlds >= 12 && (CFAbsoluteTimeGetCurrent() - t0) > (budgetSec * 0.65) {
                let anyExactCleanSweep = accs.contains { $0.exactWinWorlds == completedWorlds }
                if anyExactCleanSweep { break }
            }
        }

        tt.removeAll(keepingCapacity: false)
        let elapsedMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
        guard completedWorlds >= minValidSamples else {
            return nil
        }

        var evals: [EndgameCandidateEval] = []
        evals.reserveCapacity(rootCandidates.count)
        for (idx, item) in rootCandidates.enumerated() {
            let a = accs[idx]
            let rate = a.totalWeight > 0 ? min(1.0, max(0.0, a.weightedWins / a.totalWeight)) : 0.0
            let exactGuaranteed = (a.exactWinWorlds == completedWorlds) && (a.exactCompletedWorlds == completedWorlds) && !item.compact.isPass
            evals.append(EndgameCandidateEval(
                move: item.candidate,
                neuralRankScore: item.neuralScore,
                weightedWinRate: rate,
                winWorlds: a.winWorlds,
                exactWinWorlds: a.exactWinWorlds,
                completedWorlds: completedWorlds,
                isExactGuaranteedWin: exactGuaranteed
            ))
        }

        evals.sort { lhs, rhs in
            if abs(lhs.weightedWinRate - rhs.weightedWinRate) > 1e-6 {
                return lhs.weightedWinRate > rhs.weightedWinRate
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

        guard let finalChosen = evals.first else { return nil }
        let finalAlternatives = Array(evals.dropFirst())

        return EndgameSolveResult(
            chosen: finalChosen,
            alternatives: finalAlternatives,
            completedWorlds: completedWorlds,
            targetWorlds: targetWorlds,
            elapsedMs: elapsedMs,
            isExactGuaranteedWin: finalChosen.isExactGuaranteedWin,
            timedOut: timedOut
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
        var tt = [TTKey: TTEntry](minimumCapacity: 1024)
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
            let score = alphaBeta(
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
        let leftRole = Self.roleIndex(DouZeroResNetFeatureBuilder.roleOfSeat(.left, selfRole: snapshot.selfRole))
        let rightRole = Self.roleIndex(DouZeroResNetFeatureBuilder.roleOfSeat(.right, selfRole: snapshot.selfRole))

        // Hard constraint: unplayed public kitty cards belong strictly to the landlord seat
        var remainingPool = snapshot.unknownOutsideHand
        let turnSeq = DouZeroOfficialFeatureBuilder.normalizedTurnSequence(from: snapshot.playHistory, isFreeLead: snapshot.isFreeLead)
        var landlordPlayed: [CardRank: Int] = [:]
        for step in turnSeq where !step.cards.isEmpty {
            let sr = DouZeroResNetFeatureBuilder.roleOfSeat(step.seat, selfRole: snapshot.selfRole)
            if sr == .landlord {
                for card in step.cards {
                    landlordPlayed[card, default: 0] += 1
                }
            }
        }
        var forcedLeft: [CardRank] = []
        var forcedRight: [CardRank] = []
        let unplayedKitty: [CardRank] = {
            if !snapshot.landlordGuaranteedKitty.isEmpty {
                return snapshot.landlordGuaranteedKitty
            }
            var remKitty = LegalMoveGenerator.countMap(from: snapshot.publicKittyCards)
            for (rank, kCnt) in remKitty where kCnt > 0 {
                remKitty[rank] = max(0, kCnt - (landlordPlayed[rank] ?? 0))
            }
            var out: [CardRank] = []
            for rank in CardRank.allCases {
                let cnt = remKitty[rank] ?? 0
                if cnt > 0 {
                    out.append(contentsOf: repeatElement(rank, count: cnt))
                }
            }
            return out
        }()

        if snapshot.landlordSeat == .leftOpponent || snapshot.landlordSeat == .rightOpponent {
            let targetIsLeft = (snapshot.landlordSeat == .leftOpponent)
            let maxCap = targetIsLeft ? leftCount : rightCount
            for rank in unplayedKitty {
                let avail = remainingPool[rank] ?? 0
                let currentForced = targetIsLeft ? forcedLeft.count : forcedRight.count
                if avail > 0 && currentForced < maxCap {
                    remainingPool[rank] = avail - 1
                    if targetIsLeft { forcedLeft.append(rank) } else { forcedRight.append(rank) }
                }
            }
        }

        // Flatten unforced pool
        var freeCards: [CardRank] = []
        freeCards.reserveCapacity(leftCount + rightCount)
        for rank in CardRank.allCases.sorted(by: { $0.power < $1.power }) {
            let c = remainingPool[rank] ?? 0
            if c > 0 {
                freeCards.append(contentsOf: repeatElement(rank, count: c))
            }
        }
        let needLeft = max(0, leftCount - forcedLeft.count)
        let needRight = max(0, rightCount - forcedRight.count)
        guard freeCards.count == needLeft + needRight else {
            return []
        }

        // Extract soft pass evidence & aggressive power-play signals per opponent seat
        var leftPassEv = EndgameOpponentPassEvidence()
        var rightPassEv = EndgameOpponentPassEvidence()
        var leftHadPowerPlay = false
        var rightHadPowerPlay = false
        var currentActiveSeat: PlayerSeat? = nil
        var currentActivePlay: HandPlay? = nil
        var estRemaining: [PlayerSeat: Int] = [
            .selfSeat: 17 + (snapshot.selfRole == .landlord ? 3 : 0),
            .left: 17 + (snapshot.landlordSeat == .leftOpponent ? 3 : 0),
            .right: 17 + (snapshot.landlordSeat == .rightOpponent ? 3 : 0),
        ]
        for step in turnSeq {
            if step.cards.isEmpty {
                if let activeSeat = currentActiveSeat,
                   let activePlay = currentActivePlay,
                   step.seat != activeSeat {
                    let sRole = DouZeroResNetFeatureBuilder.roleOfSeat(step.seat, selfRole: snapshot.selfRole)
                    let aRole = DouZeroResNetFeatureBuilder.roleOfSeat(activeSeat, selfRole: snapshot.selfRole)
                    let isEnemy = (sRole == .landlord) != (aRole == .landlord)
                    if isEnemy {
                        if activePlay.handType == .single {
                            if step.seat == .left {
                                leftPassEv.maxEnemySinglePassedPower = max(leftPassEv.maxEnemySinglePassedPower, activePlay.mainPower)
                                if (estRemaining[activeSeat] ?? 9) <= 4 { leftPassEv.enemySingleBombPassedCount += 1 }
                            } else if step.seat == .right {
                                rightPassEv.maxEnemySinglePassedPower = max(rightPassEv.maxEnemySinglePassedPower, activePlay.mainPower)
                                if (estRemaining[activeSeat] ?? 9) <= 4 { rightPassEv.enemySingleBombPassedCount += 1 }
                            }
                        } else if activePlay.handType == .pair {
                            if step.seat == .left {
                                leftPassEv.maxEnemyPairPassedPower = max(leftPassEv.maxEnemyPairPassedPower, activePlay.mainPower)
                            } else if step.seat == .right {
                                rightPassEv.maxEnemyPairPassedPower = max(rightPassEv.maxEnemyPairPassedPower, activePlay.mainPower)
                            }
                        }
                    }
                }
            } else if let classified = DoudizhuRules.classify(step.cards) {
                currentActiveSeat = step.seat
                currentActivePlay = classified
                estRemaining[step.seat] = max(0, (estRemaining[step.seat] ?? 0) - step.cards.count)
                let isPowerPlay: Bool = {
                    switch classified.handType {
                    case .bomb, .rocket, .airplane, .airplaneWithSingles, .airplaneWithPairs:
                        return true
                    case .straight:
                        return classified.length >= 5
                    case .doubleStraight:
                        return classified.length >= 6
                    default:
                        return false
                    }
                }()
                if isPowerPlay {
                    if step.seat == .left { leftHadPowerPlay = true }
                    else if step.seat == .right { rightHadPowerPlay = true }
                }
            }
        }
        let leftIsRushingThreat = (leftCount <= 5) && (snapshot.lastValidPlay?.seat == .left || leftHadPowerPlay)
        let rightIsRushingThreat = (rightCount <= 5) && (snapshot.lastValidPlay?.seat == .right || rightHadPowerPlay)

        // Deterministic reproducible FNV-1a seed from hand + counts + history len
        var seed: UInt64 = 0xCBF2_9CE4_8422_2325
        for p in 0..<15 {
            seed ^= UInt64(selfHand[p])
            seed &*= 0x1000_0000_1B3
        }
        seed ^= UInt64(leftCount * 31 + rightCount * 97 + turnSeq.count * 7)
        seed &*= 0x1000_0000_1B3

        func nextRand() -> UInt64 {
            seed &+= 0x9E37_79B9_7F4A_7C15
            var z = seed
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }

        func softWeight(hand: CompactHand, evidence: EndgameOpponentPassEvidence) -> Double {
            var w = 1.0
            if evidence.maxEnemySinglePassedPower >= 0 {
                let passedP = evidence.maxEnemySinglePassedPower
                var higherSingles = 0
                for p in (passedP + 1)..<15 where hand[p] == 1 {
                    higherSingles += 1
                }
                if higherSingles > 0 && passedP <= CardRank.ace.power {
                    w *= (hand[CardRank.two.power] >= 1 || hand[CardRank.smallJoker.power] >= 1 || hand[CardRank.bigJoker.power] >= 1)
                        ? 0.45 : 0.65
                }
            }
            if evidence.maxEnemyPairPassedPower >= 0 {
                let passedP = evidence.maxEnemyPairPassedPower
                for p in (passedP + 1)..<13 where hand[p] >= 2 && hand[p] < 4 {
                    w *= 0.50
                    break
                }
            }
            if evidence.enemySingleBombPassedCount > 0 {
                let hasRocket = hand[13] == 1 && hand[14] == 1
                var hasBomb = hasRocket
                if !hasBomb {
                    for p in 0..<13 where hand[p] == 4 { hasBomb = true; break }
                }
                if hasBomb { w *= 0.40 }
            }
            return max(0.05, w)
        }

        func rushingThreatBoost(hand: CompactHand, isRushingThreat: Bool) -> Double {
            guard isRushingThreat else { return 1.0 }
            let topControls = Int(hand[CardRank.bigJoker.power])
                + Int(hand[CardRank.smallJoker.power])
                + Int(hand[CardRank.two.power])
            if topControls >= 2 { return 2.4 }
            if topControls == 1 { return 1.9 }
            return 1.0
        }

        var worlds: [EndgameSampledWorld] = []
        worlds.reserveCapacity(sampleCount)

        for worldIdx in 0..<sampleCount {
            var deck = freeCards
            if worldIdx > 0 || !deck.isEmpty {
                for i in stride(from: deck.count - 1, through: 1, by: -1) {
                    let j = Int(nextRand() % UInt64(i + 1))
                    if i != j { deck.swapAt(i, j) }
                }
            }
            let lHand = CompactHand(cards: forcedLeft + Array(deck.prefix(needLeft)))
            let rHand = CompactHand(cards: forcedRight + Array(deck.dropFirst(needLeft)))
            let weight = softWeight(hand: lHand, evidence: leftPassEv)
                * softWeight(hand: rHand, evidence: rightPassEv)
                * rushingThreatBoost(hand: lHand, isRushingThreat: leftIsRushingThreat)
                * rushingThreatBoost(hand: rHand, isRushingThreat: rightIsRushingThreat)

            var hands = (CompactHand(), CompactHand(), CompactHand())
            Self.setHand(&hands, index: selfRoleIndex, to: selfHand)
            Self.setHand(&hands, index: leftRole, to: lHand)
            Self.setHand(&hands, index: rightRole, to: rHand)
            worlds.append(EndgameSampledWorld(landlordHand: hands.0, downHand: hands.1, upHand: hands.2, weight: weight))
        }
        return worlds
    }

    // MARK: - Alpha-Beta Minimax Core & Transposition Table

    private struct TTKey: Hashable {
        let h0: CompactHand
        let h1: CompactHand
        let h2: CompactHand
        let turn: UInt8
        let lastActor: UInt8
        let lastPlay: CompactMove?
    }

    private enum TTBound: UInt8 {
        case exact = 0
        case lower = 1
        case upper = 2
    }

    private struct TTEntry {
        let bound: TTBound
        let value: Int8
    }

    private struct SearchContext {
        let deadline: CFAbsoluteTime
        let nodeLimit: Int
        var nodes: Int = 0
        var aborted: Bool = false
        var truncatedByNodes: Bool = false
    }

    /// Returns +1 if Landlord wins, -1 if Farmers win.
    private func alphaBeta(
        hands: (CompactHand, CompactHand, CompactHand),
        turn: Int,
        lastActor: Int,
        lastPlay: CompactMove?,
        alpha initialAlpha: Int,
        beta initialBeta: Int,
        tt: inout [TTKey: TTEntry],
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
            return heuristicFallbackScore(hands: hands, turn: turn)
        }

        let effLastPlay: CompactMove? = (lastPlay != nil && lastActor != turn) ? lastPlay : nil
        let myHand = Self.getHand(hands, index: turn)

        // Immediate 1-hand finishing win check (O(1))
        if let whole = EndgameMoveCodec.classifyWholeHand(myHand) {
            if let req = effLastPlay {
                if whole.beats(req) {
                    return turn == 0 ? 1 : -1
                }
            } else {
                return turn == 0 ? 1 : -1
            }
        }

        // 2-hand absolute control win pruning on free lead:
        // If turn holds a rocket or unbeatable bomb AND remaining hand after it is 1 legal move,
        // and NEITHER opponent has a higher bomb/rocket (checked cleanly), turn wins unconditionally in 2 turns!
        if effLastPlay == nil && hasTwoStepAbsoluteControlWin(hands: hands, turn: turn) {
            return turn == 0 ? 1 : -1
        }

        let key = TTKey(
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
            case .exact:
                return v
            case .lower:
                alpha = max(alpha, v)
            case .upper:
                beta = min(beta, v)
            }
            if alpha >= beta { return v }
        }

        let isMax = (turn == 0) // Landlord maximizes (+1), Farmers minimize (-1)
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
                childVal = alphaBeta(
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
            let bound: TTBound
            if bestVal <= origAlpha {
                bound = .upper
            } else if bestVal >= origBeta {
                bound = .lower
            } else {
                bound = .exact
            }
            tt[key] = TTEntry(bound: bound, value: Int8(bestVal))
        }
        return bestVal
    }

    /// Mathematically sound 2-step absolute-control win check (zero false positives).
    private func hasTwoStepAbsoluteControlWin(hands: (CompactHand, CompactHand, CompactHand), turn: Int) -> Bool {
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
            if rem.total > 0 && EndgameMoveCodec.classifyWholeHand(rem) != nil {
                return true
            }
        }
        // Unbeatable bomb + 1 remaining legal hand
        if !oppHasRocket {
            for p in 0..<13 where my[p] == 4 && p > oppMaxBomb {
                var rem = my
                rem.counts[p] = 0; rem.counts[15] &-= 4
                if rem.total > 0 && EndgameMoveCodec.classifyWholeHand(rem) != nil {
                    return true
                }
            }
        }
        // Unbeatable top single + 1 remaining legal hand (only when opponents have NO bomb/rocket & NO higher single)
        if !oppHasRocket && oppMaxBomb < 0 {
            var oppMaxSingle = -1
            for p in stride(from: 14, through: 0, by: -1) {
                if oppA[p] >= 1 || oppB[p] >= 1 { oppMaxSingle = p; break }
            }
            for p in 0..<15 where my[p] >= 1 && p > oppMaxSingle {
                var rem = my
                rem.counts[p] &-= 1; rem.counts[15] &-= 1
                if rem.total > 0 && EndgameMoveCodec.classifyWholeHand(rem) != nil {
                    return true
                }
            }
            // Unbeatable top pair + 1 remaining legal hand
            var oppMaxPair = -1
            for p in stride(from: 12, through: 0, by: -1) {
                if oppA[p] >= 2 || oppB[p] >= 2 { oppMaxPair = p; break }
            }
            for p in 0..<13 where my[p] >= 2 && p > oppMaxPair {
                var rem = my
                rem.counts[p] &-= 2; rem.counts[15] &-= 2
                if rem.total > 0 && EndgameMoveCodec.classifyWholeHand(rem) != nil {
                    return true
                }
            }
        }
        return false
    }

    private func heuristicFallbackScore(hands: (CompactHand, CompactHand, CompactHand), turn: Int) -> Int {
        let minFarmer = min(hands.1.total, hands.2.total)
        let ll = hands.0.total
        if ll + 2 <= minFarmer { return 1 }
        if minFarmer + 2 <= ll { return -1 }
        return turn == 0 ? 1 : -1
    }
}
