//
// LegalMoveGenerator.swift
// DoudizhuCounterCore (Alpha v0.9.0 - Exhaustive 14-type classic 3-player Dou Dizhu legal move generator)
//
import Foundation

struct DouZeroCandidateMove: Equatable, Codable, Sendable {
    let cards: [CardRank]
    let handPlay: HandPlay?

    var isPass: Bool { cards.isEmpty }

    static let pass = DouZeroCandidateMove(cards: [], handPlay: nil)

    var compactLabel: String {
        guard let play = handPlay, !cards.isEmpty else {
            return "不出"
        }
        let mainTitle = play.mainRank.displayTitle
        switch play.handType {
        case .rocket:
            return "王炸"
        case .bomb:
            return "炸弹\(mainTitle)"
        case .single:
            if play.mainRank == .bigJoker || play.mainRank == .smallJoker {
                return "\(mainTitle)王"
            }
            return "单\(mainTitle)"
        case .pair:
            return "对\(mainTitle)"
        case .triple:
            return "三\(mainTitle)"
        case .tripleWithSingle:
            let kicker = cards.first(where: { $0 != play.mainRank }) ?? play.mainRank
            if mainTitle.count == 1 {
                return "\(mainTitle)\(mainTitle)\(mainTitle)带\(kicker.displayTitle)"
            }
            return "三\(mainTitle)带\(kicker.displayTitle)"
        case .tripleWithPair:
            let kicker = cards.first(where: { $0 != play.mainRank }) ?? play.mainRank
            return "三\(mainTitle)带对\(kicker.displayTitle)"
        case .straight:
            let endRank = cards.last ?? play.mainRank
            return "\(mainTitle)-\(endRank.displayTitle)顺"
        case .doubleStraight:
            let endRank = cards.last ?? play.mainRank
            return "\(mainTitle)-\(endRank.displayTitle)连"
        case .airplane:
            let endRank = rankWithPower(play.mainPower + play.sequenceLength - 1) ?? play.mainRank
            return "\(mainTitle)-\(endRank.displayTitle)飞"
        case .airplaneWithSingles:
            let endRank = rankWithPower(play.mainPower + play.sequenceLength - 1) ?? play.mainRank
            return "\(mainTitle)-\(endRank.displayTitle)飞单"
        case .airplaneWithPairs:
            let endRank = rankWithPower(play.mainPower + play.sequenceLength - 1) ?? play.mainRank
            return "\(mainTitle)-\(endRank.displayTitle)飞对"
        case .fourWithTwoSingles, .fourWithTwoPairs:
            return "四\(mainTitle)带二"
        }
    }

    private func rankWithPower(_ power: Int) -> CardRank? {
        CardRank.allCases.first(where: { $0.power == power })
    }
}

enum LegalMoveGenerator {
    private static let ascendingRanks: [CardRank] = CardRank.allCases.sorted { $0.power < $1.power }

    static func countMap(from cards: [CardRank]) -> [CardRank: Int] {
        var map = CardRank.emptyCountMap()
        for c in cards {
            map[c, default: 0] += 1
        }
        return map
    }

    /// Hard conservation & legality guard: ensures subset containment, rule legality, beat relation & non-empty lead.
    static func isStrictlyLegal(
        move: DouZeroCandidateMove,
        handCounts: [CardRank: Int],
        targetToBeat: HandPlay?
    ) -> Bool {
        if move.isPass {
            return targetToBeat != nil
        }
        var needed: [CardRank: Int] = [:]
        for card in move.cards {
            needed[card, default: 0] += 1
        }
        for (rank, cnt) in needed where cnt > (handCounts[rank] ?? 0) {
            return false
        }
        guard let play = DoudizhuRules.classify(move.cards) else {
            return false
        }
        if let target = targetToBeat {
            return DoudizhuRules.canBeat(play, target: target)
        }
        return true
    }

    static func generate(hand: [CardRank], targetToBeat: HandPlay? = nil) -> [DouZeroCandidateMove] {
        generate(handCounts: countMap(from: hand), targetToBeat: targetToBeat)
    }

    static func generate(
        handCounts: [CardRank: Int],
        targetToBeat: HandPlay?
    ) -> [DouZeroCandidateMove] {
        var rawCandidates: [[CardRank]] = []

        if let target = targetToBeat {
            if target.handType != .rocket {
                generateBeatingSameType(handCounts: handCounts, target: target, into: &rawCandidates)
                generateBombsAndRocket(handCounts: handCounts, minBombPower: target.handType == .bomb ? target.mainPower : -1, into: &rawCandidates)
            }
        } else {
            generateAllLeadMoves(handCounts: handCounts, into: &rawCandidates)
        }

        var result: [DouZeroCandidateMove] = []
        var seenKeys: Set<String> = []
        if targetToBeat != nil {
            result.append(.pass)
        }

        for raw in rawCandidates {
            guard let classified = DoudizhuRules.classify(raw) else { continue }
            if let target = targetToBeat, !DoudizhuRules.canBeat(classified, target: target) {
                continue
            }
            let key = classified.cards.map(\.rawValue).joined(separator: ",")
            if seenKeys.insert(key).inserted {
                result.append(DouZeroCandidateMove(cards: classified.cards, handPlay: classified))
            }
        }
        return result
    }

    private static func generateAllLeadMoves(handCounts: [CardRank: Int], into out: inout [[CardRank]]) {
        // 1. Singles, pairs, triples, bombs
        for r in ascendingRanks {
            let c = handCounts[r] ?? 0
            if c >= 1 { out.append([r]) }
            if c >= 2 { out.append([r, r]) }
            if c >= 3 { out.append([r, r, r]) }
            if c == 4 { out.append([r, r, r, r]) }
        }

        // 2. Rocket
        if (handCounts[.bigJoker] ?? 0) >= 1 && (handCounts[.smallJoker] ?? 0) >= 1 {
            out.append([.smallJoker, .bigJoker])
        }

        // 3. Triple + single / Triple + pair
        for main in ascendingRanks where (handCounts[main] ?? 0) >= 3 {
            for kicker in ascendingRanks where kicker != main && (handCounts[kicker] ?? 0) >= 1 {
                out.append([main, main, main, kicker])
            }
            for pairKicker in ascendingRanks where pairKicker != main && (handCounts[pairKicker] ?? 0) >= 2 {
                out.append([main, main, main, pairKicker, pairKicker])
            }
        }

        // 4. Straights (length 5...12)
        generateRuns(handCounts: handCounts, minCountPerRank: 1, minLen: 5, minStartPower: 0, fixedLen: nil, into: &out)

        // 5. Double straights (length 3...10 pairs)
        generateRuns(handCounts: handCounts, minCountPerRank: 2, minLen: 3, minStartPower: 0, fixedLen: nil, into: &out)

        // 6. Airplanes (length 2...6 triples) + airplanes with wings
        var airplaneCores: [[CardRank]] = []
        generateRuns(handCounts: handCounts, minCountPerRank: 3, minLen: 2, minStartPower: 0, fixedLen: nil, into: &airplaneCores)
        for core in airplaneCores {
            out.append(core)
            let k = core.count / 3
            var rem = handCounts
            for c in core { rem[c, default: 0] -= 1 }
            appendSingleWings(base: core, wingCount: k, remaining: rem, limit: 24, into: &out)
            appendPairWings(base: core, wingPairCount: k, remaining: rem, limit: 24, into: &out)
        }

        // 7. Four with two singles / Four with two pairs
        for main in ascendingRanks where (handCounts[main] ?? 0) == 4 {
            var rem = handCounts
            rem[main] = 0
            appendSingleWings(base: [main, main, main, main], wingCount: 2, remaining: rem, limit: 36, into: &out)
            appendPairWings(base: [main, main, main, main], wingPairCount: 2, remaining: rem, limit: 24, into: &out)
        }
    }

    private static func generateBeatingSameType(
        handCounts: [CardRank: Int],
        target: HandPlay,
        into out: inout [[CardRank]]
    ) {
        let minPower = target.mainPower + 1
        switch target.handType {
        case .single:
            for r in ascendingRanks where r.power >= minPower && (handCounts[r] ?? 0) >= 1 {
                out.append([r])
            }
        case .pair:
            for r in ascendingRanks where r.power >= minPower && (handCounts[r] ?? 0) >= 2 {
                out.append([r, r])
            }
        case .triple:
            for r in ascendingRanks where r.power >= minPower && (handCounts[r] ?? 0) >= 3 {
                out.append([r, r, r])
            }
        case .tripleWithSingle:
            for main in ascendingRanks where main.power >= minPower && (handCounts[main] ?? 0) >= 3 {
                for kicker in ascendingRanks where kicker != main && (handCounts[kicker] ?? 0) >= 1 {
                    out.append([main, main, main, kicker])
                }
            }
        case .tripleWithPair:
            for main in ascendingRanks where main.power >= minPower && (handCounts[main] ?? 0) >= 3 {
                for kicker in ascendingRanks where kicker != main && (handCounts[kicker] ?? 0) >= 2 {
                    out.append([main, main, main, kicker, kicker])
                }
            }
        case .straight:
            generateRuns(handCounts: handCounts, minCountPerRank: 1, minLen: target.sequenceLength, minStartPower: minPower, fixedLen: target.sequenceLength, into: &out)
        case .doubleStraight:
            generateRuns(handCounts: handCounts, minCountPerRank: 2, minLen: target.sequenceLength, minStartPower: minPower, fixedLen: target.sequenceLength, into: &out)
        case .airplane:
            generateRuns(handCounts: handCounts, minCountPerRank: 3, minLen: target.sequenceLength, minStartPower: minPower, fixedLen: target.sequenceLength, into: &out)
        case .airplaneWithSingles:
            var cores: [[CardRank]] = []
            generateRuns(handCounts: handCounts, minCountPerRank: 3, minLen: target.sequenceLength, minStartPower: minPower, fixedLen: target.sequenceLength, into: &cores)
            for core in cores {
                var rem = handCounts
                for c in core { rem[c, default: 0] -= 1 }
                appendSingleWings(base: core, wingCount: target.sequenceLength, remaining: rem, limit: 24, into: &out)
            }
        case .airplaneWithPairs:
            var cores: [[CardRank]] = []
            generateRuns(handCounts: handCounts, minCountPerRank: 3, minLen: target.sequenceLength, minStartPower: minPower, fixedLen: target.sequenceLength, into: &cores)
            for core in cores {
                var rem = handCounts
                for c in core { rem[c, default: 0] -= 1 }
                appendPairWings(base: core, wingPairCount: target.sequenceLength, remaining: rem, limit: 24, into: &out)
            }
        case .fourWithTwoSingles:
            for main in ascendingRanks where main.power >= minPower && (handCounts[main] ?? 0) == 4 {
                var rem = handCounts
                rem[main] = 0
                appendSingleWings(base: [main, main, main, main], wingCount: 2, remaining: rem, limit: 36, into: &out)
            }
        case .fourWithTwoPairs:
            for main in ascendingRanks where main.power >= minPower && (handCounts[main] ?? 0) == 4 {
                var rem = handCounts
                rem[main] = 0
                appendPairWings(base: [main, main, main, main], wingPairCount: 2, remaining: rem, limit: 24, into: &out)
            }
        case .bomb, .rocket:
            break
        }
    }

    private static func generateBombsAndRocket(handCounts: [CardRank: Int], minBombPower: Int, into out: inout [[CardRank]]) {
        for r in ascendingRanks where r.power > minBombPower && (handCounts[r] ?? 0) == 4 {
            out.append([r, r, r, r])
        }
        if (handCounts[.bigJoker] ?? 0) >= 1 && (handCounts[.smallJoker] ?? 0) >= 1 {
            out.append([.smallJoker, .bigJoker])
        }
    }

    private static func generateRuns(
        handCounts: [CardRank: Int],
        minCountPerRank: Int,
        minLen: Int,
        minStartPower: Int,
        fixedLen: Int?,
        into out: inout [[CardRank]]
    ) {
        let seqRanks = ascendingRanks.filter { $0.canFormSequence }
        let maxStart = seqRanks.count - minLen
        guard maxStart >= 0 else { return }

        for startIdx in 0...maxStart {
            if seqRanks[startIdx].power < minStartPower { continue }
            var acc: [CardRank] = []
            for endIdx in startIdx..<seqRanks.count {
                let r = seqRanks[endIdx]
                guard (handCounts[r] ?? 0) >= minCountPerRank else { break }
                acc.append(contentsOf: repeatElement(r, count: minCountPerRank))
                let seqLen = endIdx - startIdx + 1
                if let fixedLen {
                    if seqLen == fixedLen {
                        out.append(acc)
                        break
                    }
                } else if seqLen >= minLen {
                    out.append(acc)
                }
            }
        }
    }

    private static func appendSingleWings(
        base: [CardRank],
        wingCount: Int,
        remaining: [CardRank: Int],
        limit: Int,
        into out: inout [[CardRank]]
    ) {
        guard wingCount > 0 else { return }
        var pool: [CardRank] = []
        // Prefer lower non-bomb single cards first so weak wings are always explored within cap.
        let ordered = ascendingRanks.sorted { a, b in
            let ca = remaining[a] ?? 0
            let cb = remaining[b] ?? 0
            let ba = (ca == 4 || a == .bigJoker || a == .smallJoker) ? 1 : 0
            let bb = (cb == 4 || b == .bigJoker || b == .smallJoker) ? 1 : 0
            if ba != bb { return ba < bb }
            if ca != cb { return ca < cb }
            return a.power < b.power
        }
        for r in ordered {
            let c = min(remaining[r] ?? 0, wingCount)
            if c > 0 {
                pool.append(contentsOf: repeatElement(r, count: c))
            }
        }
        guard pool.count >= wingCount else { return }

        var chosen: [CardRank] = []
        var produced = 0
        var seenWingKeys: Set<String> = []
        func dfs(_ start: Int) {
            if produced >= limit { return }
            if chosen.count == wingCount {
                if Set(chosen).isSuperset(of: [.bigJoker, .smallJoker]) { return }
                let full = (base + chosen).sorted { $0.power < $1.power }
                let key = full.map(\.rawValue).joined(separator: ",")
                if seenWingKeys.insert(key).inserted {
                    out.append(full)
                    produced += 1
                }
                return
            }
            for i in start..<pool.count {
                chosen.append(pool[i])
                dfs(i + 1)
                chosen.removeLast()
                if produced >= limit { return }
            }
        }
        dfs(0)
    }

    private static func appendPairWings(
        base: [CardRank],
        wingPairCount: Int,
        remaining: [CardRank: Int],
        limit: Int,
        into out: inout [[CardRank]]
    ) {
        guard wingPairCount > 0 else { return }
        let pairRanks = ascendingRanks.filter {
            $0 != .bigJoker && $0 != .smallJoker && (remaining[$0] ?? 0) >= 2
        }
        guard pairRanks.count >= wingPairCount else { return }

        var chosen: [CardRank] = []
        var produced = 0
        func dfs(_ start: Int) {
            if produced >= limit { return }
            if chosen.count == wingPairCount {
                var full = base
                for r in chosen {
                    full.append(r)
                    full.append(r)
                }
                out.append(full.sorted { $0.power < $1.power })
                produced += 1
                return
            }
            for i in start..<pairRanks.count {
                chosen.append(pairRanks[i])
                dfs(i + 1)
                chosen.removeLast()
                if produced >= limit { return }
            }
        }
        dfs(0)
    }
}
