//
// LegalMoveGenerator.swift
// DoudizhuCounterCore (Alpha v0.9.0 - Exhaustive 14-type classic 3-player Dou Dizhu legal move generator)
//
import Foundation

enum DoudizhuMoveFormatter {
    static func visualRankTitle(_ rank: CardRank) -> String {
        switch rank {
        case .bigJoker: return "大王"
        case .smallJoker: return "小王"
        default: return rank.displayTitle
        }
    }

    static func spokenRank(_ rank: CardRank) -> String {
        switch rank {
        case .three: return "三"
        case .four: return "四"
        case .five: return "五"
        case .six: return "六"
        case .seven: return "七"
        case .eight: return "八"
        case .nine: return "九"
        case .ten: return "十"
        case .jack: return "勾"
        case .queen: return "圈"
        case .king: return "K"
        case .ace: return "尖"
        case .two: return "二"
        case .smallJoker: return "小王"
        case .bigJoker: return "大王"
        }
    }

    static func rankWithPower(_ power: Int) -> CardRank? {
        CardRank.allCases.first(where: { $0.power == power })
    }

    static func airplaneBodyRanks(for play: HandPlay) -> [CardRank] {
        guard play.sequenceLength > 0 else { return [play.mainRank] }
        return (0..<play.sequenceLength).compactMap { rankWithPower(play.mainPower + $0) }
    }

    static func extractFourWithTwoSinglesKickers(for play: HandPlay) -> [CardRank] {
        var rem = LegalMoveGenerator.countMap(from: play.cards)
        rem[play.mainRank] = max(0, (rem[play.mainRank] ?? 0) - 4)
        var kickers: [CardRank] = []
        for rank in CardRank.allCases where (rem[rank] ?? 0) > 0 {
            kickers.append(contentsOf: repeatElement(rank, count: rem[rank] ?? 0))
        }
        return kickers.sorted { $0.power > $1.power }
    }

    static func extractFourWithTwoPairsKickers(for play: HandPlay) -> [CardRank] {
        var rem = LegalMoveGenerator.countMap(from: play.cards)
        rem[play.mainRank] = max(0, (rem[play.mainRank] ?? 0) - 4)
        var pairs: [CardRank] = []
        for rank in CardRank.allCases {
            let count = rem[rank] ?? 0
            if count >= 2 {
                pairs.append(contentsOf: repeatElement(rank, count: count / 2))
            }
        }
        return pairs.sorted { $0.power > $1.power }
    }

    static func extractAirplaneSingleWings(for play: HandPlay) -> [CardRank] {
        var rem = LegalMoveGenerator.countMap(from: play.cards)
        for rank in airplaneBodyRanks(for: play) {
            rem[rank] = max(0, (rem[rank] ?? 0) - 3)
        }
        var wings: [CardRank] = []
        for rank in CardRank.allCases where (rem[rank] ?? 0) > 0 {
            wings.append(contentsOf: repeatElement(rank, count: rem[rank] ?? 0))
        }
        return wings.sorted { $0.power < $1.power }
    }

    static func extractAirplanePairWings(for play: HandPlay) -> [CardRank] {
        var rem = LegalMoveGenerator.countMap(from: play.cards)
        for rank in airplaneBodyRanks(for: play) {
            rem[rank] = max(0, (rem[rank] ?? 0) - 3)
        }
        var pairs: [CardRank] = []
        for rank in CardRank.allCases {
            let count = rem[rank] ?? 0
            if count >= 2 {
                pairs.append(contentsOf: repeatElement(rank, count: count / 2))
            }
        }
        return pairs.sorted { $0.power < $1.power }
    }

    static func visualLabel(for play: HandPlay) -> String {
        let main = play.mainRank.displayTitle
        switch play.handType {
        case .rocket:
            return "王炸"
        case .bomb:
            return "炸弹\(main)"
        case .single:
            if play.mainRank == .bigJoker || play.mainRank == .smallJoker {
                return visualRankTitle(play.mainRank)
            }
            return "单\(main)"
        case .pair:
            return "对\(main)"
        case .triple:
            return "三\(main)"
        case .tripleWithSingle:
            let kicker = play.cards.first(where: { $0 != play.mainRank }) ?? play.mainRank
            return "三\(main)带\(visualRankTitle(kicker))"
        case .tripleWithPair:
            let kicker = play.cards.first(where: { $0 != play.mainRank }) ?? play.mainRank
            return "三\(main)带对\(visualRankTitle(kicker))"
        case .fourWithTwoSingles:
            let kickers = extractFourWithTwoSinglesKickers(for: play)
            return "四\(main)带\(kickers.map(visualRankTitle).joined())"
        case .fourWithTwoPairs:
            let pairs = extractFourWithTwoPairsKickers(for: play)
            return "四\(main)带\(pairs.map { "对\(visualRankTitle($0))" }.joined())"
        case .straight:
            let sorted = play.cards.sorted { $0.power < $1.power }
            let endRank = sorted.last ?? play.mainRank
            return "\(main)-\(endRank.displayTitle)顺"
        case .doubleStraight:
            let sorted = play.cards.sorted { $0.power < $1.power }
            let endRank = sorted.last ?? play.mainRank
            return "\(main)-\(endRank.displayTitle)连对"
        case .airplane:
            let body = airplaneBodyRanks(for: play).map(\.displayTitle).joined()
            return "飞机\(body)"
        case .airplaneWithSingles:
            let body = airplaneBodyRanks(for: play).map(\.displayTitle).joined()
            let wings = extractAirplaneSingleWings(for: play).map(visualRankTitle).joined()
            return "飞机\(body)带\(wings)"
        case .airplaneWithPairs:
            let body = airplaneBodyRanks(for: play).map(\.displayTitle).joined()
            let pairs = extractAirplanePairWings(for: play).map { "对\(visualRankTitle($0))" }.joined()
            return "飞机\(body)带\(pairs)"
        }
    }

    static func spokenText(for play: HandPlay) -> String {
        let main = spokenRank(play.mainRank)
        switch play.handType {
        case .rocket:
            return "王炸"
        case .bomb:
            return "炸弹，\(main)"
        case .single:
            return main
        case .pair:
            return "对\(main)"
        case .triple:
            return "三个\(main)"
        case .tripleWithSingle:
            let kicker = play.cards.first(where: { $0 != play.mainRank }) ?? play.mainRank
            return "三个\(main)带\(spokenRank(kicker))"
        case .tripleWithPair:
            let kicker = play.cards.first(where: { $0 != play.mainRank }) ?? play.mainRank
            return "三个\(main)带对\(spokenRank(kicker))"
        case .fourWithTwoSingles:
            let kickers = extractFourWithTwoSinglesKickers(for: play).map(spokenRank)
            if kickers.count == 2 {
                return "四个\(main)，带\(kickers[0])和\(kickers[1])"
            }
            return "四个\(main)，带\(kickers.joined())"
        case .fourWithTwoPairs:
            let pairs = extractFourWithTwoPairsKickers(for: play).map { "对\(spokenRank($0))" }.joined()
            return "四个\(main)，带\(pairs)"
        case .straight:
            let sorted = play.cards.sorted { $0.power < $1.power }
            let start = spokenRank(sorted.first ?? play.mainRank)
            let end = spokenRank(sorted.last ?? play.mainRank)
            return "顺子，\(start)到\(end)"
        case .doubleStraight:
            let sorted = play.cards.sorted { $0.power < $1.power }
            let start = spokenRank(sorted.first ?? play.mainRank)
            let end = spokenRank(sorted.last ?? play.mainRank)
            return "连对，\(start)到\(end)"
        case .airplane:
            let body = airplaneBodyRanks(for: play).map(spokenRank).joined()
            return "飞机\(body)"
        case .airplaneWithSingles:
            let body = airplaneBodyRanks(for: play).map(spokenRank).joined()
            let wings = extractAirplaneSingleWings(for: play).map(spokenRank)
            if wings.count == 2 {
                return "飞机\(body)，带\(wings[0])和\(wings[1])"
            }
            if wings.count >= 3 {
                let prefix = wings.dropLast().joined(separator: "、")
                return "飞机\(body)，带\(prefix)和\(wings.last!)"
            }
            return "飞机\(body)"
        case .airplaneWithPairs:
            let body = airplaneBodyRanks(for: play).map(spokenRank).joined()
            let pairs = extractAirplanePairWings(for: play).map { "对\(spokenRank($0))" }.joined()
            return "飞机\(body)，带\(pairs)"
        }
    }

    static func rightPanelLines(for play: HandPlay) -> (line1: String, line1Font: Double, line2: String?, line2Font: Double) {
        let main = play.mainRank.displayTitle
        switch play.handType {
        case .rocket:
            return ("王炸", 70, nil, 0)
        case .bomb:
            let text = "炸弹\(main)"
            return (text, main.count == 1 ? 58 : 52, nil, 0)
        case .single:
            if play.mainRank == .bigJoker || play.mainRank == .smallJoker {
                return (visualRankTitle(play.mainRank), 66, nil, 0)
            }
            let text = "单\(main)"
            return (text, main.count == 1 ? 66 : 58, nil, 0)
        case .pair:
            let text = "对\(main)"
            return (text, main.count == 1 ? 68 : 60, nil, 0)
        case .triple:
            let text = "三\(main)"
            return (text, main.count == 1 ? 66 : 58, nil, 0)
        case .tripleWithSingle:
            let kicker = play.cards.first(where: { $0 != play.mainRank }) ?? play.mainRank
            return ("三\(main)", 52, "带\(visualRankTitle(kicker))", 46)
        case .tripleWithPair:
            let kicker = play.cards.first(where: { $0 != play.mainRank }) ?? play.mainRank
            return ("三\(main)", 50, "带对\(visualRankTitle(kicker))", 44)
        case .fourWithTwoSingles:
            let kickers = extractFourWithTwoSinglesKickers(for: play).map(visualRankTitle).joined()
            return ("四\(main)", 52, "带\(kickers)", 44)
        case .fourWithTwoPairs:
            let pairs = extractFourWithTwoPairsKickers(for: play).map { "对\(visualRankTitle($0))" }.joined()
            return ("四\(main)", 50, "带\(pairs)", 38)
        case .straight:
            let sorted = play.cards.sorted { $0.power < $1.power }
            let startT = sorted.first?.displayTitle ?? main
            let endT = sorted.last?.displayTitle ?? main
            return ("\(startT)-\(endT)", 52, "\(max(5, play.sequenceLength))顺", 46)
        case .doubleStraight:
            let sorted = play.cards.sorted { $0.power < $1.power }
            let startT = sorted.first?.displayTitle ?? main
            let endT = sorted.last?.displayTitle ?? main
            return ("\(startT)-\(endT)", 52, "连对", 46)
        case .airplane:
            let body = airplaneBodyRanks(for: play).map(\.displayTitle).joined()
            return ("飞机\(body)", 52, nil, 0)
        case .airplaneWithSingles:
            let body = airplaneBodyRanks(for: play).map(\.displayTitle).joined()
            let wings = extractAirplaneSingleWings(for: play).map(visualRankTitle).joined()
            return ("飞机\(body)", 48, wings.isEmpty ? nil : "带\(wings)", 42)
        case .airplaneWithPairs:
            let body = airplaneBodyRanks(for: play).map(\.displayTitle).joined()
            let pairs = extractAirplanePairWings(for: play).map { "对\(visualRankTitle($0))" }.joined()
            return ("飞机\(body)", 48, pairs.isEmpty ? nil : "带\(pairs)", 38)
        }
    }
}

struct DouZeroCandidateMove: Equatable, Codable, Sendable {
    let cards: [CardRank]
    let handPlay: HandPlay?

    var isPass: Bool { cards.isEmpty }

    static let pass = DouZeroCandidateMove(cards: [], handPlay: nil)

    var compactLabel: String {
        guard let play = handPlay, !cards.isEmpty else {
            return "不要"
        }
        return DoudizhuMoveFormatter.visualLabel(for: play)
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
