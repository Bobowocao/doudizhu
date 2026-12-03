//
// DoudizhuRules.swift
// DoudizhuCounter (iOS Skeleton - Pending macOS/Xcode Build)
// 1:1 Swift port specification of rules/doudizhu_rules.py (11 classic 3-player Dou Dizhu hand categories).
//
import Foundation

enum HandType: String, Codable, Sendable {
    case single
    case pair
    case triple
    case tripleWithSingle
    case tripleWithPair
    case straight
    case doubleStraight
    case airplane
    case airplaneWithSingles
    case airplaneWithPairs
    case fourWithTwoSingles
    case fourWithTwoPairs
    case bomb
    case rocket
}

struct HandPlay: Equatable, Codable, Sendable {
    let handType: HandType
    let mainRank: CardRank
    let mainPower: Int
    let length: Int
    let sequenceLength: Int
    let cards: [CardRank]
}

enum DoudizhuRules {
    static func classify(_ rawCards: [CardRank]) -> HandPlay? {
        guard !rawCards.isEmpty else { return nil }
        let canonical = rawCards.sorted { $0.power < $1.power }
        var counts: [CardRank: Int] = [:]
        for card in canonical {
            counts[card, default: 0] += 1
            if counts[card, default: 0] > card.initialCount { return nil }
        }
        let n = canonical.count
        let uniqueCount = counts.count

        if n == 1, let r = canonical.first {
            return HandPlay(handType: .single, mainRank: r, mainPower: r.power, length: 1, sequenceLength: 1, cards: canonical)
        }
        if n == 2 {
            if Set(counts.keys) == [.bigJoker, .smallJoker] {
                return HandPlay(handType: .rocket, mainRank: .bigJoker, mainPower: CardRank.bigJoker.power, length: 2, sequenceLength: 1, cards: canonical)
            }
            if uniqueCount == 1, let r = canonical.first {
                return HandPlay(handType: .pair, mainRank: r, mainPower: r.power, length: 2, sequenceLength: 1, cards: canonical)
            }
            return nil
        }
        if n == 3, uniqueCount == 1, let r = canonical.first {
            return HandPlay(handType: .triple, mainRank: r, mainPower: r.power, length: 3, sequenceLength: 1, cards: canonical)
        }
        if n == 4 {
            if uniqueCount == 1, let r = canonical.first {
                return HandPlay(handType: .bomb, mainRank: r, mainPower: r.power, length: 4, sequenceLength: 1, cards: canonical)
            }
            if let tripleRank = counts.first(where: { $0.value == 3 })?.key, uniqueCount == 2 {
                return HandPlay(handType: .tripleWithSingle, mainRank: tripleRank, mainPower: tripleRank.power, length: 4, sequenceLength: 1, cards: canonical)
            }
            return nil
        }
        if n == 5, uniqueCount == 2,
           let tripleRank = counts.first(where: { $0.value == 3 })?.key,
           counts.values.contains(2) {
            return HandPlay(handType: .tripleWithPair, mainRank: tripleRank, mainPower: tripleRank.power, length: 5, sequenceLength: 1, cards: canonical)
        }
        if n >= 5 && uniqueCount == n,
           let first = canonical.first, let last = canonical.last,
           last.canFormSequence && isConsecutive(canonical.map(\.power)) {
            return HandPlay(handType: .straight, mainRank: first, mainPower: first.power, length: n, sequenceLength: n, cards: canonical)
        }
        if n >= 6 && n % 2 == 0 && counts.values.allSatisfy({ $0 == 2 }) {
            let seq = counts.keys.sorted { $0.power < $1.power }
            if let first = seq.first, let last = seq.last,
               last.canFormSequence && isConsecutive(seq.map(\.power)) {
                return HandPlay(handType: .doubleStraight, mainRank: first, mainPower: first.power, length: n, sequenceLength: seq.count, cards: canonical)
            }
        }
        if n >= 6 && n % 3 == 0 && counts.values.allSatisfy({ $0 == 3 }) {
            let seq = counts.keys.sorted { $0.power < $1.power }
            if let first = seq.first, let last = seq.last,
               last.canFormSequence && isConsecutive(seq.map(\.power)) {
                return HandPlay(handType: .airplane, mainRank: first, mainPower: first.power, length: n, sequenceLength: seq.count, cards: canonical)
            }
        }
        if n == 6 {
            let fours = counts.filter { $0.value == 4 }.map(\.key)
            if fours.count == 1, let main = fours.first {
                return HandPlay(handType: .fourWithTwoSingles, mainRank: main, mainPower: main.power, length: 6, sequenceLength: 1, cards: canonical)
            }
        }
        if n == 8 {
            let fours = counts.filter { $0.value == 4 }.map(\.key).sorted { $0.power > $1.power }
            for main in fours {
                var rem = counts
                rem[main, default: 0] -= 4
                if rem[main] == 0 { rem.removeValue(forKey: main) }
                if rem.values.reduce(0, +) == 4 && rem[.bigJoker] == nil && rem[.smallJoker] == nil && rem.values.allSatisfy({ $0 % 2 == 0 }) {
                    return HandPlay(handType: .fourWithTwoPairs, mainRank: main, mainPower: main.power, length: 8, sequenceLength: 1, cards: canonical)
                }
            }
        }
        if n >= 8 && n % 4 == 0 {
            let k = n / 4
            if let best = airplaneRuns(counts: counts, length: k).first, let first = best.first {
                return HandPlay(handType: .airplaneWithSingles, mainRank: first, mainPower: first.power, length: n, sequenceLength: k, cards: canonical)
            }
        }
        if n >= 10 && n % 5 == 0 {
            let k = n / 5
            for seq in airplaneRuns(counts: counts, length: k) {
                var rem = counts
                for r in seq {
                    rem[r, default: 0] -= 3
                    if rem[r] == 0 { rem.removeValue(forKey: r) }
                }
                if rem.values.reduce(0, +) == 2 * k && rem[.bigJoker] == nil && rem[.smallJoker] == nil && rem.values.allSatisfy({ $0 % 2 == 0 }) {
                    if let first = seq.first {
                        return HandPlay(handType: .airplaneWithPairs, mainRank: first, mainPower: first.power, length: n, sequenceLength: k, cards: canonical)
                    }
                }
            }
        }
        return nil
    }

    static func canBeat(_ play: HandPlay, target: HandPlay) -> Bool {
        if target.handType == .rocket { return false }
        if play.handType == .rocket { return true }
        if play.handType == .bomb {
            return target.handType == .bomb ? play.mainPower > target.mainPower : true
        }
        if target.handType == .bomb { return false }
        guard play.handType == target.handType,
              play.length == target.length,
              play.sequenceLength == target.sequenceLength else { return false }
        return play.mainPower > target.mainPower
    }

    private static func isConsecutive(_ powers: [Int]) -> Bool {
        guard powers.count >= 2 else { return !powers.isEmpty }
        for i in 0..<(powers.count - 1) where powers[i] + 1 != powers[i + 1] {
            return false
        }
        return true
    }

    private static func airplaneRuns(counts: [CardRank: Int], length k: Int) -> [[CardRank]] {
        let eligible = counts.filter { $0.value >= 3 && $0.key.canFormSequence }
            .map(\.key)
            .sorted { $0.power < $1.power }
        guard eligible.count >= k else { return [] }
        var runs: [[CardRank]] = []
        for i in 0...(eligible.count - k) {
            let slice = Array(eligible[i..<(i + k)])
            if isConsecutive(slice.map(\.power)) {
                runs.append(slice)
            }
        }
        return runs.sorted { ($0.first?.power ?? 0) > ($1.first?.power ?? 0) }
    }
}
