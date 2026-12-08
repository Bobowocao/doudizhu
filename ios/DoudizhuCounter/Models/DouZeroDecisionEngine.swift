//
// DouZeroDecisionEngine.swift
// DoudizhuCounterCore (Alpha v0.9.0 - DouZero 54-dim encoder, pluggable DouZeroPolicyProvider, 3 styles & dirty-ledger breaker)
//
import Foundation

enum DouZeroPlayStyle: String, CaseIterable, Identifiable, Codable, Sendable {
    case conservative = "保守"
    case balanced = "稳健"
    case aggressive = "激进"

    /// Official zero-interference dual modes presented in the main UI.
    static let userSelectableStyles: [DouZeroPlayStyle] = [.balanced, .aggressive]
    /// v2.0.1 清晰语义别名：明确区分 WP+ResNet(0.50) 主脑与 ADP 控倍备选档。
    static let wpResNetAttack: DouZeroPlayStyle = .balanced
    static let adpControlMultiplier: DouZeroPlayStyle = .aggressive

    var id: String { rawValue }

    var displayTitle: String {
        switch self {
        case .conservative: return "保守"
        case .balanced: return "强攻夺胜"
        case .aggressive: return "稳健控倍(ADP)"
        }
    }

    var pickerLabel: String {
        switch self {
        case .conservative: return "仅控倍率·偏保守(ADP 5.7)"
        case .balanced: return "强攻夺胜(WP+ResNet)"
        case .aggressive: return "仅控倍率·偏保守(ADP 5.7)"
        }
    }

    var pipStyleTag: String {
        switch self {
        case .conservative: return "保守"
        case .balanced: return "强攻"
        case .aggressive: return "稳健"
        }
    }

    var shortDescription: String {
        switch self {
        case .conservative: return "仅控倍率·偏保守(ADP 5.7)（兼容模式）"
        case .balanced: return "WP+ResNet(0.50) 强攻夺胜 · 纯胜率最大化 + 残局算杀"
        case .aggressive: return "仅控倍率·偏保守(ADP 5.7) · 控倍防炸 + 残局算杀"
        }
    }

    var targetModelFamily: String {
        switch self {
        case .conservative, .balanced: return "wp_resnet_fusion"
        case .aggressive: return "resnet_adp"
        }
    }
}

enum DouZeroPreferencesStore {
    static let enabledStorageKey = "douzero.ai.enabled.v1"
    static let styleStorageKey = "douzero.ai.style.v1"
    static let migratedDefaultStyleV201Key = "didMigrateDefaultStyleV201"
    static let defaultEnabled = true
    static let defaultStyle: DouZeroPlayStyle = .balanced

    static func loadEnabled(from defaults: UserDefaults = .standard) -> Bool {
        if defaults.object(forKey: enabledStorageKey) == nil {
            return defaultEnabled
        }
        return defaults.bool(forKey: enabledStorageKey)
    }

    @discardableResult
    static func saveEnabled(_ enabled: Bool, to defaults: UserDefaults = .standard) -> Bool {
        defaults.set(enabled, forKey: enabledStorageKey)
        return enabled
    }

    static func loadStyle(from defaults: UserDefaults = .standard) -> DouZeroPlayStyle {
        guard let raw = defaults.string(forKey: styleStorageKey),
              let parsed = DouZeroPlayStyle(rawValue: raw) else {
            return defaultStyle
        }
        return parsed
    }

    static func loadUserSelectableStyle(from defaults: UserDefaults = .standard) -> DouZeroPlayStyle {
        if !defaults.bool(forKey: migratedDefaultStyleV201Key) {
            defaults.set(true, forKey: migratedDefaultStyleV201Key)
            defaults.set(defaultStyle.rawValue, forKey: styleStorageKey)
            return defaultStyle
        }
        let style = loadStyle(from: defaults)
        if style == .conservative {
            defaults.set(defaultStyle.rawValue, forKey: styleStorageKey)
            return defaultStyle
        }
        return style
    }

    @discardableResult
    static func saveStyle(_ style: DouZeroPlayStyle, to defaults: UserDefaults = .standard) -> DouZeroPlayStyle {
        defaults.set(true, forKey: migratedDefaultStyleV201Key)
        defaults.set(style.rawValue, forKey: styleStorageKey)
        return style
    }
}

struct DouZeroEncodedInput: Sendable, Equatable {
    let myHand54: [Float]
    let otherHand54: [Float]
    let lastMove54: [Float]
    let action54: [Float]
    let history15x54: [[Float]]
    let selfRole: SelfPlayerRole
    let leftCount: Int
    let rightCount: Int
    let isLandlord: Bool
}

enum DouZeroFeatureEncoder {
    static let recentHistoryTurns = 15
    static let rankVectorDim = 54

    /// Official DouZero 54-bit thermometer encoding:
    /// index 0..51 = 3..2 (4 slots per rank sorted by ascending power), 52 = small joker, 53 = big joker.
    static func encode54(_ counts: [CardRank: Int]) -> [Float] {
        var vec = [Float](repeating: 0.0, count: rankVectorDim)
        let normalRanks = CardRank.allCases
            .filter { $0 != .bigJoker && $0 != .smallJoker }
            .sorted { $0.power < $1.power }

        for (idx, rank) in normalRanks.enumerated() {
            let count = min(4, max(0, counts[rank] ?? 0))
            let base = idx * 4
            if count > 0 {
                for slot in 0..<count {
                    vec[base + slot] = 1.0
                }
            }
        }
        vec[52] = (counts[.smallJoker] ?? 0) > 0 ? 1.0 : 0.0
        vec[53] = (counts[.bigJoker] ?? 0) > 0 ? 1.0 : 0.0
        return vec
    }

    static func encode54(_ cards: [CardRank]) -> [Float] {
        encode54(LegalMoveGenerator.countMap(from: cards))
    }

    static func encode(
        snapshot: DouZeroStateSnapshot,
        candidateMove: DouZeroCandidateMove
    ) -> DouZeroEncodedInput {
        let myHand54 = encode54(snapshot.selfHand)
        let otherHand54 = encode54(snapshot.unknownOutsideHand)
        let lastMove54 = encode54(snapshot.lastValidPlay?.cards ?? [])
        let action54 = encode54(candidateMove.cards)

        let recent = Array(snapshot.playHistory.suffix(recentHistoryTurns))
        var history: [[Float]] = Array(
            repeating: [Float](repeating: 0.0, count: rankVectorDim),
            count: recentHistoryTurns
        )
        let startSlot = max(0, recentHistoryTurns - recent.count)
        for (i, rec) in recent.enumerated() {
            history[startSlot + i] = encode54(rec.cards)
        }

        return DouZeroEncodedInput(
            myHand54: myHand54,
            otherHand54: otherHand54,
            lastMove54: lastMove54,
            action54: action54,
            history15x54: history,
            selfRole: snapshot.selfRole,
            leftCount: snapshot.leftRemainingCount ?? 17,
            rightCount: snapshot.rightRemainingCount ?? 17,
            isLandlord: snapshot.selfRole == .landlord
        )
    }
}

struct DouZeroCandidateAudit: Equatable, Codable, Sendable {
    let label: String
    let rawScore: Double
    let winPercent: Int
    let isPass: Bool
}

struct DouZeroEndgameAuditSummary: Equatable, Codable, Sendable {
    let brainName: String
    let sampleCount: Int
    let elapsedMs: Double
    let winPercent: Int
    let isExactGuaranteedWin: Bool
    var isExhaustive: Bool? = nil
    var expectedEV: Double? = nil
    var totalDistinctWorlds: Int? = nil
    var isPartialEnumeration: Bool? = nil
}

struct DouZeroDecisionAudit: Equatable, Codable, Sendable {
    let modeLabel: String
    let landlordSeatLabel: String
    let modelRoleName: String
    let lastMoveDescription: String
    let zBatchRecent6: [String]
    let topCandidates: [DouZeroCandidateAudit]
    let chosenLabel: String
    var elapsedMs: Double? = nil
    /// SHA256(行字节排序后的 x_batch float32-LE ‖ z_batch float32-LE) 前 8 位十六进制，便于离线与官方 get_obs 精准复现。
    var xzHash: String? = nil
    /// 账本摘要 [己/左/右/外]。
    var ledgerCounts: String? = nil
    /// v1.2.0 残局精确算杀摘要（触发 PIMC + Alpha-Beta 接管决策时非空）。
    var endgameSummary: DouZeroEndgameAuditSummary? = nil
}

/// 蒙特卡洛叫牌摘要（只保留确定性字段，避免缓存命中耗时差异导致推荐对象抖动）。
struct DouZeroBiddingSummary: Equatable, Codable, Sendable {
    let samples: Int
    let meanWinProbability: Double
    let minWinProbability: Double
    let maxWinProbability: Double
    let seedHex: String

    init(evaluation: DouZeroBiddingEvaluation) {
        samples = evaluation.sampleWinProbabilities.count
        meanWinProbability = evaluation.meanWinProbability
        minWinProbability = evaluation.minWinProbability
        maxWinProbability = evaluation.maxWinProbability
        seedHex = String(format: "%016llx", evaluation.seed)
    }
}

enum DouZeroXZHasher {
    /// 行顺序无关：先把 x_batch 每行的 float32-LE 字节按字典序排序再拼接，最后接上 z 的 float32-LE 字节。
    static func hash(xBatch: [Float], z5x162: [Float], xDim: Int) -> String {
        guard xDim > 0, xBatch.count % xDim == 0 else { return "-" }
        func bytes(_ values: ArraySlice<Float>) -> [UInt8] {
            var out: [UInt8] = []
            out.reserveCapacity(values.count * 4)
            for v in values {
                let b = v.bitPattern.littleEndian
                out.append(UInt8(truncatingIfNeeded: b))
                out.append(UInt8(truncatingIfNeeded: b >> 8))
                out.append(UInt8(truncatingIfNeeded: b >> 16))
                out.append(UInt8(truncatingIfNeeded: b >> 24))
            }
            return out
        }
        let rows = stride(from: 0, to: xBatch.count, by: xDim).map { bytes(xBatch[$0..<($0 + xDim)]) }
        let sortedRows = rows.sorted { $0.lexicographicallyPrecedes($1) }
        var payload: [UInt8] = []
        payload.reserveCapacity(xBatch.count * 4 + z5x162.count * 4)
        for r in sortedRows { payload.append(contentsOf: r) }
        payload.append(contentsOf: bytes(z5x162[...]))
        return String(DouZeroSHA256.hexDigest(payload).prefix(8))
    }
}

/// 纯 Swift SHA-256（FIPS 180-4），不依赖 CryptoKit，保证 iOS / macOS / Linux 工具链输出一致。
enum DouZeroSHA256 {
    private static let k: [UInt32] = [
        0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
        0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
        0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
        0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
        0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
        0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
        0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
        0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
    ]

    static func hexDigest(_ message: [UInt8]) -> String {
        var h: [UInt32] = [0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19]
        var data = message
        let bitLen = UInt64(message.count) &* 8
        data.append(0x80)
        while data.count % 64 != 56 { data.append(0) }
        for shift in stride(from: 56, through: 0, by: -8) {
            data.append(UInt8(truncatingIfNeeded: bitLen >> UInt64(shift)))
        }
        func rotr(_ x: UInt32, _ n: UInt32) -> UInt32 { (x >> n) | (x << (32 - n)) }
        var w = [UInt32](repeating: 0, count: 64)
        for chunk in stride(from: 0, to: data.count, by: 64) {
            for i in 0..<16 {
                let b = chunk + i * 4
                w[i] = (UInt32(data[b]) << 24) | (UInt32(data[b + 1]) << 16) | (UInt32(data[b + 2]) << 8) | UInt32(data[b + 3])
            }
            for i in 16..<64 {
                let s0 = rotr(w[i - 15], 7) ^ rotr(w[i - 15], 18) ^ (w[i - 15] >> 3)
                let s1 = rotr(w[i - 2], 17) ^ rotr(w[i - 2], 19) ^ (w[i - 2] >> 10)
                w[i] = w[i - 16] &+ s0 &+ w[i - 7] &+ s1
            }
            var a = h[0], b = h[1], c = h[2], d = h[3], e = h[4], f = h[5], g = h[6], hh = h[7]
            for i in 0..<64 {
                let s1 = rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25)
                let ch = (e & f) ^ (~e & g)
                let t1 = hh &+ s1 &+ ch &+ k[i] &+ w[i]
                let s0 = rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22)
                let maj = (a & b) ^ (a & c) ^ (b & c)
                let t2 = s0 &+ maj
                hh = g; g = f; f = e; e = d &+ t1; d = c; c = b; b = a; a = t1 &+ t2
            }
            h[0] &+= a; h[1] &+= b; h[2] &+= c; h[3] &+= d; h[4] &+= e; h[5] &+= f; h[6] &+= g; h[7] &+= hh
        }
        return h.map { String(format: "%08x", $0) }.joined()
    }
}

struct DouZeroRecommendation: Equatable, Codable, Sendable {
    enum RecommendationKind: String, Codable, Sendable {
        case bidding = "叫地主建议"
        case playMove = "出牌建议"
        case pass = "过牌建议"
        case waitingTurn = "等待回合"
    }

    let kind: RecommendationKind
    let primaryLabel: String
    let winProbability: Double
    let style: DouZeroPlayStyle
    let engineBadge: String
    let candidateMovesCount: Int
    let recommendedCards: [CardRank]
    let alternativeLabel: String?
    let missingCardWarningCount: Int
    let usedFallbackBaseline: Bool
    var isGuaranteedWin: Bool = false
    var isCannotBeatShortCircuit: Bool = false
    var isEndgameSolved: Bool = false
    var decisionAudit: DouZeroDecisionAudit? = nil
    var biddingSummary: DouZeroBiddingSummary? = nil
    var endgameSummary: DouZeroEndgameAuditSummary? = nil

    init(
        kind: RecommendationKind,
        primaryLabel: String,
        winProbability: Double,
        style: DouZeroPlayStyle,
        engineBadge: String,
        candidateMovesCount: Int,
        recommendedCards: [CardRank],
        alternativeLabel: String?,
        missingCardWarningCount: Int = 0,
        usedFallbackBaseline: Bool = false,
        isGuaranteedWin: Bool = false,
        isCannotBeatShortCircuit: Bool = false,
        isEndgameSolved: Bool = false,
        decisionAudit: DouZeroDecisionAudit? = nil,
        biddingSummary: DouZeroBiddingSummary? = nil,
        endgameSummary: DouZeroEndgameAuditSummary? = nil
    ) {
        self.kind = kind
        self.primaryLabel = primaryLabel
        self.winProbability = winProbability
        self.style = style
        self.engineBadge = engineBadge
        self.candidateMovesCount = candidateMovesCount
        self.recommendedCards = recommendedCards
        self.alternativeLabel = alternativeLabel
        self.missingCardWarningCount = missingCardWarningCount
        self.usedFallbackBaseline = usedFallbackBaseline
        self.isGuaranteedWin = isGuaranteedWin
        self.isCannotBeatShortCircuit = isCannotBeatShortCircuit
        self.isEndgameSolved = isEndgameSolved
        self.decisionAudit = decisionAudit
        self.biddingSummary = biddingSummary
        self.endgameSummary = endgameSummary
    }

    var winPercentInt: Int {
        if isGuaranteedWin {
            return 100
        }
        return Int((min(0.99, max(0.01, winProbability)) * 100.0).rounded())
    }

    var pipCompactText: String {
        guard kind != .waitingTurn, !primaryLabel.isEmpty else {
            return ""
        }
        if isCannotBeatShortCircuit {
            return primaryLabel
        }
        if isGuaranteedWin && kind == .playMove {
            return "必胜·\(primaryLabel)"
        }
        if isEndgameSolved {
            return "算杀·\(primaryLabel)"
        }
        let prefix = missingCardWarningCount > 0 ? "参(漏\(missingCardWarningCount)):" : "荐:"
        switch kind {
        case .pass:
            return "\(prefix)不要"
        case .bidding:
            if primaryLabel == "不叫" {
                return "\(prefix)不叫"
            }
            return "\(prefix)\(primaryLabel) \(winPercentInt)%"
        case .playMove:
            if primaryLabel.count >= 6 {
                return "\(prefix)\(primaryLabel)"
            }
            return "\(prefix)\(primaryLabel) \(winPercentInt)%"
        case .waitingTurn:
            return ""
        }
    }
}

struct DouZeroCandidateScore: Equatable, Sendable {
    let move: DouZeroCandidateMove
    let rankScore: Double
    let displayWinProbability: Double
    let usedFallbackBaseline: Bool
    let engineLabel: String
}

/// Pluggable neural/baseline policy interface:
/// v0.9.1 defaults to DouZeroRealNeuralPolicyProvider (kwai/DouZero WP & ADP weights via Apple Accelerate).
protocol DouZeroPolicyProvider: Sendable {
    var providerName: String { get }
    var isBaselineHeuristic: Bool { get }
    func evaluateWinProbability(
        move: DouZeroCandidateMove,
        snapshot: DouZeroStateSnapshot,
        encoded: DouZeroEncodedInput,
        style: DouZeroPlayStyle
    ) -> Double
    func evaluateCandidates(
        _ candidates: [DouZeroCandidateMove],
        snapshot: DouZeroStateSnapshot,
        targetToBeat: HandPlay?,
        style: DouZeroPlayStyle
    ) -> [DouZeroCandidateScore]
    func evaluateBidding(
        selfHand: [CardRank: Int],
        style: DouZeroPlayStyle
    ) -> DouZeroRecommendation
}

extension DouZeroPolicyProvider {
    func evaluateCandidates(
        _ candidates: [DouZeroCandidateMove],
        snapshot: DouZeroStateSnapshot,
        targetToBeat: HandPlay?,
        style: DouZeroPlayStyle
    ) -> [DouZeroCandidateScore] {
        _ = targetToBeat
        return candidates.map { move in
            let encoded = DouZeroFeatureEncoder.encode(snapshot: snapshot, candidateMove: move)
            let wp = evaluateWinProbability(
                move: move,
                snapshot: snapshot,
                encoded: encoded,
                style: style
            )
            return DouZeroCandidateScore(
                move: move,
                rankScore: wp,
                displayWinProbability: wp,
                usedFallbackBaseline: isBaselineHeuristic,
                engineLabel: providerName
            )
        }
    }
}

struct DouZeroBaselinePolicyProvider: DouZeroPolicyProvider {
    let providerName = "Baseline-Policy-v0.9"
    let isBaselineHeuristic = true

    func evaluateWinProbability(
        move: DouZeroCandidateMove,
        snapshot: DouZeroStateSnapshot,
        encoded: DouZeroEncodedInput,
        style: DouZeroPlayStyle
    ) -> Double {
        _ = encoded
        let beforeCounts = snapshot.selfHand
        let beforeTotal = beforeCounts.values.reduce(0, +)
        guard beforeTotal > 0 else { return 0.50 }

        var afterCounts = beforeCounts
        for card in move.cards {
            afterCounts[card, default: 0] = max(0, (afterCounts[card] ?? 0) - 1)
        }
        let afterTotal = afterCounts.values.reduce(0, +)

        // Guaranteed immediate win when this move empties our hand.
        if !move.isPass && afterTotal == 0 {
            return 0.99
        }

        let afterEst = estimateHandStructure(counts: afterCounts, outside: snapshot.unknownOutsideHand)
        let beforeEst = estimateHandStructure(counts: beforeCounts, outside: snapshot.unknownOutsideHand)

        let leftCount = snapshot.leftRemainingCount ?? 17
        let rightCount = snapshot.rightRemainingCount ?? 17
        let minEnemyCount = minEnemyRemainingCards(
            selfRole: snapshot.selfRole,
            leftCount: leftCount,
            rightCount: rightCount
        )

        let tableSeat = snapshot.lastValidPlay?.seat
        let tablePlay = snapshot.lastValidPlay.flatMap { DoudizhuRules.classify($0.cards) }
        let isLeading = (tablePlay == nil || tableSeat == .selfSeat)
        let teammateLastPlayed = isTeammate(seat: tableSeat, selfRole: snapshot.selfRole)

        // Base win probability from remaining hand structure + outside card control.
        var score: Double = 0.56
        score -= Double(max(0, afterEst.turnCount - 1)) * 0.048
        score += Double(afterEst.absoluteControlCount) * 0.065
        score += Double(afterEst.bombCount) * 0.095
        score -= Double(afterEst.isolatedSingles) * 0.022

        if afterTotal <= 3 {
            score += 0.08
        }
        if minEnemyCount <= 2 {
            score -= 0.14
        } else if minEnemyCount <= 5 {
            score -= 0.05
        } else if afterTotal < minEnemyCount {
            score += 0.05
        }

        if move.isPass {
            if teammateLastPlayed, let tp = tablePlay {
                let isStrongTeammatePlay = tp.mainPower >= CardRank.queen.power || tp.length >= 2
                score += isStrongTeammatePlay ? 0.14 : 0.04
            } else {
                score -= (minEnemyCount <= 2) ? 0.24 : 0.06
            }
            switch style {
            case .conservative:
                score += teammateLastPlayed ? 0.10 : 0.07
            case .balanced:
                break
            case .aggressive:
                score -= 0.08
            }
            return clampProb(score)
        }

        guard let play = move.handPlay else {
            return clampProb(score)
        }

        // Bombs and rocket modulation across the 3 play styles.
        if play.handType == .bomb || play.handType == .rocket {
            let urgentBlock = (minEnemyCount <= 4) || (tablePlay?.handType == .bomb)
            switch style {
            case .conservative:
                if !isLeading && minEnemyCount <= 2 {
                    score += 0.10
                } else if afterEst.turnCount <= 1 {
                    score += 0.08
                } else {
                    score -= isLeading ? 0.28 : 0.22
                }
            case .balanced:
                if !isLeading && urgentBlock {
                    score += 0.14
                } else if afterEst.turnCount <= 1 {
                    score += 0.12
                } else {
                    score -= isLeading ? 0.18 : 0.12
                }
            case .aggressive:
                // ADP style seeks multiplier / control takeover via bomb even at medium opponent counts.
                if !isLeading && (minEnemyCount <= 10 || (tablePlay?.mainPower ?? 0) >= CardRank.ten.power) {
                    score += 0.20
                } else if afterEst.turnCount <= 2 {
                    score += 0.15
                } else {
                    score += 0.02
                }
            }
        }

        if afterEst.turnCount > beforeEst.turnCount {
            score -= (style == .aggressive ? 0.06 : 0.11)
        } else if afterEst.turnCount < beforeEst.turnCount {
            score += 0.07
        }

        if isLeading {
            if play.length >= 5 {
                score += (style == .aggressive ? 0.13 : 0.10)
            } else if play.handType == .doubleStraight || play.handType == .tripleWithSingle || play.handType == .tripleWithPair {
                score += 0.07
            } else if play.handType == .pair {
                score += 0.03
            }

            if minEnemyCount == 1 && play.handType == .single {
                let maxOutsideSingle = highestSinglePower(in: snapshot.unknownOutsideHand)
                if play.mainPower > maxOutsideSingle {
                    score += 0.12
                } else {
                    score -= 0.24
                }
            } else if minEnemyCount == 2 && play.handType == .pair {
                let maxOutsidePair = highestPairPower(in: snapshot.unknownOutsideHand)
                if play.mainPower <= maxOutsidePair {
                    score -= 0.18
                }
            } else if play.handType == .single && play.mainPower <= CardRank.ten.power {
                score += (style == .conservative ? 0.065 : 0.045)
            } else if play.handType == .single && play.mainPower >= CardRank.two.power && afterTotal > 2 {
                score -= (style == .aggressive ? 0.02 : 0.07)
            }
        } else {
            if teammateLastPlayed {
                score -= (style == .conservative ? 0.22 : 0.16)
            }
            if minEnemyCount == 1 && !teammateLastPlayed {
                score += 0.12
            }
            let powerCost = Double(max(0, play.mainPower - (tablePlay?.mainPower ?? 0)))
            let costPenaltyWeight = (style == .conservative) ? 0.011 : ((style == .balanced) ? 0.008 : 0.004)
            score -= min(0.10, powerCost * costPenaltyWeight)
            if play.mainPower >= CardRank.two.power && (tablePlay?.mainPower ?? 0) <= CardRank.nine.power && minEnemyCount > 3 {
                score -= (style == .conservative ? 0.09 : (style == .balanced ? 0.05 : 0.01))
            }
            if style == .aggressive && !teammateLastPlayed {
                score += 0.05
            }
        }

        return clampProb(score)
    }

    func evaluateBidding(selfHand counts: [CardRank: Int], style: DouZeroPlayStyle) -> DouZeroRecommendation {
        let total = counts.values.reduce(0, +)
        guard total > 0 else {
            return DouZeroRecommendation(
                kind: .bidding,
                primaryLabel: "不叫",
                winProbability: 0.28,
                style: style,
                engineBadge: "BiddingEvaluator(\(style.targetModelFamily))",
                candidateMovesCount: 2,
                recommendedCards: [],
                alternativeLabel: nil
            )
        }

        let bigJ = counts[.bigJoker] ?? 0
        let smallJ = counts[.smallJoker] ?? 0
        let twos = counts[.two] ?? 0
        let aces = counts[.ace] ?? 0
        let kings = counts[.king] ?? 0
        let hasRocket = (bigJ == 1 && smallJ == 1)
        var bombCount = hasRocket ? 1 : 0
        var tripleCount = 0
        for r in CardRank.allCases where r != .bigJoker && r != .smallJoker {
            let c = counts[r] ?? 0
            if c == 4 { bombCount += 1 }
            else if c == 3 { tripleCount += 1 }
        }

        let seqRanks = CardRank.allCases.filter { $0.canFormSequence }.sorted { $0.power < $1.power }
        var isolatedLow = 0
        for (i, r) in seqRanks.enumerated() where r.power <= CardRank.ten.power && (counts[r] ?? 0) == 1 {
            let prevHas = i > 0 && (counts[seqRanks[i - 1]] ?? 0) > 0
            let nextHas = i + 1 < seqRanks.count && (counts[seqRanks[i + 1]] ?? 0) > 0
            if !prevHas && !nextHas {
                isolatedLow += 1
            }
        }

        // Strict weak-hand veto: no joker + at most one 2 + zero bombs -> NEVER bait player into weak landlord!
        let lacksTopControl = (bigJ == 0 && smallJ == 0 && twos <= 1 && bombCount == 0)

        var pts: Double = 0
        pts += Double(bigJ) * 3.6
        pts += Double(smallJ) * 2.5
        if hasRocket { pts += 1.8 }
        pts += Double(twos) * 2.0
        if twos >= 3 { pts += 0.6 }
        pts += Double(aces) * 0.75
        pts += Double(kings) * 0.25
        pts += Double(bombCount) * 3.0
        pts += Double(tripleCount) * 0.45

        if bigJ == 0 && smallJ == 0 {
            pts -= 1.2
        }
        if twos == 0 {
            pts -= 2.0
        } else if twos == 1 {
            pts -= 0.8
        }
        pts -= Double(max(0, isolatedLow - 1)) * 0.55
        if isolatedLow == 0 {
            pts += 0.6
        }

        let baseProb = 0.26 + (pts / 11.5) * 0.60
        let styleBias: Double = {
            switch style {
            case .conservative: return -0.09
            case .balanced: return 0.0
            case .aggressive: return 0.07
            }
        }()
        let prob = min(0.95, max(0.12, baseProb + styleBias))

        let callThreshold: Double
        let maybeThreshold: Double
        switch style {
        case .conservative:
            callThreshold = 0.72
            maybeThreshold = 0.60
        case .balanced:
            callThreshold = 0.64
            maybeThreshold = 0.52
        case .aggressive:
            callThreshold = 0.57
            maybeThreshold = 0.47
        }

        let label: String
        if lacksTopControl {
            label = "不叫"
        } else if prob >= callThreshold {
            label = "抢地主"
        } else if prob >= maybeThreshold {
            label = "可叫"
        } else {
            label = "不叫"
        }

        return DouZeroRecommendation(
            kind: .bidding,
            primaryLabel: label,
            winProbability: lacksTopControl ? min(prob, 0.36) : prob,
            style: style,
            engineBadge: "BiddingEvaluator(\(style.targetModelFamily))",
            candidateMovesCount: 2,
            recommendedCards: [],
            alternativeLabel: nil
        )
    }

    private func clampProb(_ v: Double) -> Double {
        min(0.97, max(0.05, v))
    }

    private func isTeammate(seat: PlayerSeat?, selfRole: SelfPlayerRole) -> Bool {
        guard let seat, seat != .selfSeat else { return false }
        switch selfRole {
        case .landlord, .unknown:
            return false
        case .landlordDownriver:
            return seat == .right
        case .landlordUpriver:
            return seat == .left
        }
    }

    private func minEnemyRemainingCards(selfRole: SelfPlayerRole, leftCount: Int, rightCount: Int) -> Int {
        switch selfRole {
        case .landlord, .unknown: return min(leftCount, rightCount)
        case .landlordDownriver: return leftCount
        case .landlordUpriver: return rightCount
        }
    }

    private func highestSinglePower(in outside: [CardRank: Int]) -> Int {
        for r in CardRank.allCases where (outside[r] ?? 0) > 0 { return r.power }
        return -1
    }

    private func highestPairPower(in outside: [CardRank: Int]) -> Int {
        for r in CardRank.allCases where r != .bigJoker && r != .smallJoker && (outside[r] ?? 0) >= 2 { return r.power }
        return -1
    }

    private struct HandStructureEstimate {
        let turnCount: Int
        let bombCount: Int
        let absoluteControlCount: Int
        let isolatedSingles: Int
    }

    private func estimateHandStructure(counts: [CardRank: Int], outside: [CardRank: Int]) -> HandStructureEstimate {
        var rem = counts
        var turns = 0
        var bombs = 0

        if (rem[.bigJoker] ?? 0) > 0 && (rem[.smallJoker] ?? 0) > 0 {
            bombs += 1
            turns += 1
            rem[.bigJoker] = 0
            rem[.smallJoker] = 0
        }
        for r in CardRank.allCases where (rem[r] ?? 0) == 4 {
            bombs += 1
            turns += 1
            rem[r] = 0
        }

        let seqRanks = CardRank.allCases.filter { $0.canFormSequence }.sorted { $0.power < $1.power }
        while true {
            var bestRun: [CardRank] = []
            var cur: [CardRank] = []
            for r in seqRanks {
                if (rem[r] ?? 0) >= 1 {
                    cur.append(r)
                } else {
                    if cur.count >= 5 && cur.count > bestRun.count { bestRun = cur }
                    cur = []
                }
            }
            if cur.count >= 5 && cur.count > bestRun.count { bestRun = cur }
            guard bestRun.count >= 5 else { break }
            for r in bestRun { rem[r, default: 0] -= 1 }
            turns += 1
        }

        var triples = 0
        var pairs = 0
        var singles = 0
        for r in CardRank.allCases {
            let c = rem[r] ?? 0
            if c == 3 { triples += 1 }
            else if c == 2 { pairs += 1 }
            else if c == 1 { singles += 1 }
        }
        let attachedWings = min(triples, singles + pairs)
        let isolatedSingles = max(0, singles - triples)
        turns += triples + max(0, singles + pairs - attachedWings)

        let maxOutSingle = highestSinglePower(in: outside)
        let maxOutPair = highestPairPower(in: outside)
        var controlCount = 0
        for r in CardRank.allCases {
            let c = counts[r] ?? 0
            if c >= 1 && r.power > maxOutSingle {
                controlCount += c
            } else if c >= 2 && r != .bigJoker && r != .smallJoker && r.power > maxOutPair {
                controlCount += 1
            }
        }

        return HandStructureEstimate(
            turnCount: turns,
            bombCount: bombs,
            absoluteControlCount: controlCount,
            isolatedSingles: isolatedSingles
        )
    }
}

struct DouZeroDecisionEngine: Sendable {
    let provider: any DouZeroPolicyProvider
    let endgameSolver: EndgameExactSolver?

    init(
        provider: any DouZeroPolicyProvider = DouZeroHybridBrainPolicyProvider.shared,
        endgameSolver: EndgameExactSolver? = EndgameExactSolver()
    ) {
        self.provider = provider
        self.endgameSolver = endgameSolver
    }

    var isUsingRealWeights: Bool {
        !provider.isBaselineHeuristic
    }

    /// Hard zero-stale gate: any playMove recommendation must be 100% contained in live self hand.
    static func isRecommendationStillValid(
        _ recommendation: DouZeroRecommendation?,
        forHand handCounts: [CardRank: Int]
    ) -> Bool {
        guard let rec = recommendation else { return true }
        guard rec.kind == .playMove else { return true }
        guard !rec.recommendedCards.isEmpty else { return false }
        let needed = LegalMoveGenerator.countMap(from: rec.recommendedCards)
        for (rank, cnt) in needed where cnt > (handCounts[rank] ?? 0) {
            return false
        }
        return true
    }

    func recommendBidding(
        selfHand: [CardRank: Int],
        style: DouZeroPlayStyle = .balanced,
        missingWarningCount: Int = 0,
        biddingUI: BiddingUIMode = .grabMode
    ) -> DouZeroRecommendation? {
        guard selfHand.values.reduce(0, +) == 17 else { return nil }
        let base = provider.evaluateBidding(selfHand: selfHand, style: style)
        let isHybrid = (provider is DouZeroHybridBrainPolicyProvider)
        let isResNet = (provider is DouZeroResNetPolicyProvider)
        let summary = base.biddingSummary
        let mapped = BiddingDecisionMapper.resolve(
            winProbability: base.winProbability,
            hand17: selfHand,
            biddingUI: biddingUI
        )
        let resolvedPrimaryLabel = mapped.primaryLabel
        var candidates: [DouZeroCandidateAudit] = [
            DouZeroCandidateAudit(
                label: resolvedPrimaryLabel,
                rawScore: base.winProbability,
                winPercent: base.winPercentInt,
                isPass: resolvedPrimaryLabel == DouZeroBiddingTier.pass.rawValue
            )
        ]
        if let s = summary {
            candidates.append(DouZeroCandidateAudit(label: "样本最高", rawScore: s.maxWinProbability, winPercent: Int((s.maxWinProbability * 100).rounded()), isPass: false))
            candidates.append(DouZeroCandidateAudit(label: "样本最低", rawScore: s.minWinProbability, winPercent: Int((s.minWinProbability * 100).rounded()), isPass: false))
        }
        let lastMoveDesc: String = {
            let uiTag = biddingUI.logDescription
            let constraint = mapped.constraintNote.map { " · \($0)" } ?? ""
            guard let s = summary else { return "叫牌阶段[\(uiTag)](基线回退)\(constraint)" }
            return "叫牌阶段[\(uiTag)](\(s.samples)组模拟底牌,期望胜率=\(String(format: "%.1f", s.meanWinProbability * 100))%,牌值=\(mapped.intrinsicScore)分,seed=\(s.seedHex))\(constraint)"
        }()
        let modeLabel: String = {
            if isHybrid {
                let brain = (provider as? DouZeroHybridBrainPolicyProvider)?.activeBrainDisplayName(for: style) ?? "WP+ResNet"
                return summary != nil ? "\(brain)/25组MC校准叫牌" : "\(brain)/叫牌基线回退"
            }
            if isResNet {
                return summary != nil ? "ResNet-ADP(v5.7)/25组MC校准叫牌" : "ResNet-ADP(v5.7)/叫牌基线回退"
            }
            return summary != nil ? "WP(胜率优先)/真WP蒙特卡洛叫牌" : "WP(胜率优先)/叫牌基线回退"
        }()
        let audit = DouZeroDecisionAudit(
            modeLabel: modeLabel,
            landlordSeatLabel: "叫牌阶段",
            modelRoleName: summary != nil ? "landlord" : "bidding_baseline",
            lastMoveDescription: lastMoveDesc,
            zBatchRecent6: [],
            topCandidates: candidates,
            chosenLabel: resolvedPrimaryLabel,
            ledgerCounts: "[17/17/17/37]"
        )
        return DouZeroRecommendation(
            kind: base.kind,
            primaryLabel: resolvedPrimaryLabel,
            winProbability: base.winProbability,
            style: base.style,
            engineBadge: base.engineBadge,
            candidateMovesCount: base.candidateMovesCount,
            recommendedCards: base.recommendedCards,
            alternativeLabel: base.alternativeLabel,
            missingCardWarningCount: missingWarningCount,
            usedFallbackBaseline: base.usedFallbackBaseline,
            decisionAudit: audit,
            biddingSummary: summary
        )
    }

    func recommendPlay(
        snapshot: DouZeroStateSnapshot,
        targetToBeat: HandPlay?,
        style: DouZeroPlayStyle = .balanced
    ) -> DouZeroRecommendation? {
        // v0.9.1 fuse policy: allow clean & mildMissing(1..2); block >=3 missing, over-deduct, or conflict.
        let safety = snapshot.ledgerSafetyState
        guard safety.allowsRecommendation else { return nil }
        guard snapshot.selfHand.values.reduce(0, +) > 0 else { return nil }

        let candidates = LegalMoveGenerator.generate(
            handCounts: snapshot.selfHand,
            targetToBeat: targetToBeat
        ).filter {
            LegalMoveGenerator.isStrictlyLegal(move: $0, handCounts: snapshot.selfHand, targetToBeat: targetToBeat)
        }
        guard !candidates.isEmpty else { return nil }

        // A1: One-hand finishing move hard short-circuit (100% guaranteed win, bypasses WP/ADP splitting noise).
        let totalSelfCards = snapshot.selfHand.values.reduce(0, +)
        let finishingMoves = candidates.filter { !$0.isPass && $0.cards.count == totalSelfCards }
        if !finishingMoves.isEmpty {
            let sortedWinners = finishingMoves.sorted { lhs, rhs in
                func tier(_ m: DouZeroCandidateMove) -> Int {
                    guard let p = m.handPlay else { return 0 }
                    if p.handType == .rocket { return 3 }
                    if p.handType == .bomb { return 2 }
                    return 1
                }
                let tl = tier(lhs)
                let tr = tier(rhs)
                if tl != tr { return tl > tr }
                let pl = lhs.handPlay?.mainPower ?? 0
                let pr = rhs.handPlay?.mainPower ?? 0
                if pl != pr { return pl > pr }
                return lhs.cards.count > rhs.cards.count
            }
            if let winner = sortedWinners.first {
                let winnerScore = DouZeroCandidateScore(
                    move: winner,
                    rankScore: 100.0,
                    displayWinProbability: 1.0,
                    usedFallbackBaseline: false,
                    engineLabel: "GuaranteedWinShortCircuit"
                )
                let otherScores = sortedWinners.dropFirst().map {
                    DouZeroCandidateScore(
                        move: $0,
                        rankScore: 99.0,
                        displayWinProbability: 1.0,
                        usedFallbackBaseline: false,
                        engineLabel: "GuaranteedWinShortCircuit"
                    )
                }
                let audit = buildReadOnlyAudit(
                    snapshot: snapshot,
                    style: style,
                    scored: [winnerScore] + otherScores,
                    chosenLabel: "必胜·\(winner.compactLabel)",
                    modeSuffix: "/必胜短路",
                    winPercentOverride: 100
                )
                return DouZeroRecommendation(
                    kind: .playMove,
                    primaryLabel: winner.compactLabel,
                    winProbability: 1.0,
                    style: style,
                    engineBadge: "GuaranteedWinShortCircuit",
                    candidateMovesCount: candidates.count,
                    recommendedCards: winner.cards,
                    alternativeLabel: sortedWinners.dropFirst().first?.compactLabel,
                    missingCardWarningCount: safety.mildMissingCount,
                    usedFallbackBaseline: false,
                    isGuaranteedWin: true,
                    decisionAudit: audit
                )
            }
        }

        var scored = provider.evaluateCandidates(
            candidates,
            snapshot: snapshot,
            targetToBeat: targetToBeat,
            style: style
        )
        guard !scored.isEmpty else { return nil }

        scored.sort { lhs, rhs in
            if abs(lhs.rankScore - rhs.rankScore) > 0.0001 {
                return lhs.rankScore > rhs.rankScore
            }
            if lhs.move.isPass != rhs.move.isPass {
                return !lhs.move.isPass
            }
            return lhs.move.cards.count > rhs.move.cards.count
        }

        // Stage 3 (v1.2.0 / v2.0.1): Constrained PIMC + Alpha-Beta Endgame Search takeover when eligible.
        var didFallbackDueToInsufficientSamples = false
        if let solver = endgameSolver,
           solver.shouldEngage(snapshot: snapshot, targetToBeat: targetToBeat, candidates: candidates) {
            if let egResult = solver.solve(
                snapshot: snapshot,
                targetToBeat: targetToBeat,
                candidates: candidates,
                neuralScores: scored
            ) {
                let brainName: String = {
                    if let hybrid = provider as? DouZeroHybridBrainPolicyProvider {
                        return hybrid.activeBrainDisplayName(for: style)
                    }
                    if provider is DouZeroResNetPolicyProvider { return "ResNet-ADP(v5.7)" }
                    return (style == .aggressive) ? "DouZero-ADP" : "DouZero-WP"
                }()
                let bestEg = egResult.chosen
                if LegalMoveGenerator.isStrictlyLegal(move: bestEg.move, handCounts: snapshot.selfHand, targetToBeat: targetToBeat),
                   !(targetToBeat == nil && bestEg.move.isPass) {
                    let orderedEvals = [bestEg] + egResult.alternatives
                    let egScored: [DouZeroCandidateScore] = orderedEvals.map { item in
                        let p = item.isExactGuaranteedWin ? 1.0 : min(0.99, max(0.01, item.weightedWinRate))
                        return DouZeroCandidateScore(
                            move: item.move,
                            rankScore: item.compositeScore,
                            displayWinProbability: p,
                            usedFallbackBaseline: false,
                            engineLabel: "\(brainName)+EndgameSolver"
                        )
                    }
                    let winPct = egResult.isExactGuaranteedWin
                        ? 100
                        : Int((min(0.99, max(0.0, bestEg.weightedWinRate)) * 100.0).rounded())
                    let egSummary = DouZeroEndgameAuditSummary(
                        brainName: brainName,
                        sampleCount: egResult.completedWorlds,
                        elapsedMs: egResult.elapsedMs,
                        winPercent: winPct,
                        isExactGuaranteedWin: egResult.isExactGuaranteedWin,
                        isExhaustive: egResult.isExhaustive,
                        expectedEV: bestEg.expectedEV,
                        totalDistinctWorlds: egResult.distinctWorlds > 0 ? egResult.distinctWorlds : nil,
                        isPartialEnumeration: egResult.isPartialEnumeration
                    )
                    let chosenPrefix = egResult.isExactGuaranteedWin ? "必胜·" : "算杀·"
                    let alt = egScored.count > 1 ? egScored[1].move.compactLabel : nil
                    let audit = buildReadOnlyAudit(
                        snapshot: snapshot,
                        style: style,
                        scored: egScored,
                        chosenLabel: "\(chosenPrefix)\(bestEg.move.compactLabel)",
                        modeSuffix: "/残局算杀",
                        winPercentOverride: egResult.isExactGuaranteedWin ? 100 : nil,
                        candidatesFedToModel: candidates,
                        endgameSummary: egSummary
                    )
                    return DouZeroRecommendation(
                        kind: bestEg.move.isPass ? .pass : .playMove,
                        primaryLabel: bestEg.move.compactLabel,
                        winProbability: egResult.isExactGuaranteedWin ? 1.0 : min(0.99, max(0.01, bestEg.weightedWinRate)),
                        style: style,
                        engineBadge: "\(brainName)+EndgameSolver(\(egResult.completedWorlds)w)",
                        candidateMovesCount: candidates.count,
                        recommendedCards: bestEg.move.cards,
                        alternativeLabel: alt,
                        missingCardWarningCount: safety.mildMissingCount,
                        usedFallbackBaseline: false,
                        isGuaranteedWin: egResult.isExactGuaranteedWin,
                        isEndgameSolved: true,
                        decisionAudit: audit,
                        endgameSummary: egSummary
                    )
                }
            } else {
                didFallbackDueToInsufficientSamples = true
            }
        }

        guard let best = scored.first,
              LegalMoveGenerator.isStrictlyLegal(move: best.move, handCounts: snapshot.selfHand, targetToBeat: targetToBeat) else {
            return nil
        }
        if targetToBeat == nil && best.move.isPass {
            return nil
        }

        let alt = scored.count > 1 ? scored[1].move.compactLabel : nil
        let audit = buildReadOnlyAudit(
            snapshot: snapshot,
            style: style,
            scored: scored,
            chosenLabel: best.move.compactLabel,
            modeSuffix: didFallbackDueToInsufficientSamples ? "/样本不足回退" : "",
            candidatesFedToModel: candidates
        )
        return DouZeroRecommendation(
            kind: best.move.isPass ? .pass : .playMove,
            primaryLabel: best.move.compactLabel,
            winProbability: best.displayWinProbability,
            style: style,
            engineBadge: best.engineLabel,
            candidateMovesCount: candidates.count,
            recommendedCards: best.move.cards,
            alternativeLabel: alt,
            missingCardWarningCount: safety.mildMissingCount,
            usedFallbackBaseline: best.usedFallbackBaseline,
            decisionAudit: audit
        )
    }

    /// Read-only forensic snapshot capturing exact DouZero inputs & Top-3 candidates without altering inference/sorting.
    private func buildReadOnlyAudit(
        snapshot: DouZeroStateSnapshot,
        style: DouZeroPlayStyle,
        scored: [DouZeroCandidateScore],
        chosenLabel: String,
        modeSuffix: String = "",
        winPercentOverride: Int? = nil,
        candidatesFedToModel: [DouZeroCandidateMove]? = nil,
        endgameSummary: DouZeroEndgameAuditSummary? = nil
    ) -> DouZeroDecisionAudit {
        let modelRole = DouZeroModelRole.from(selfRole: snapshot.selfRole)
        let isHybrid = (provider is DouZeroHybridBrainPolicyProvider)
        let isResNet = (provider is DouZeroResNetPolicyProvider)
        let modeLabel: String = {
            if isHybrid {
                let hybrid = provider as? DouZeroHybridBrainPolicyProvider
                let brain = hybrid?.activeBrainDisplayName(for: style) ?? "WP+ResNet"
                return brain + (style == .aggressive ? "/稳健控倍" : "/强攻夺胜") + modeSuffix
            }
            if isResNet {
                return "ResNet-ADP(v5.7)/校准胜率" + modeSuffix
            }
            return ((style == .aggressive) ? "ADP(赢豆优先)" : "WP(胜率优先)") + modeSuffix
        }()
        let landlordLabel = snapshot.landlordSeat.shortPiPBadge ?? "身份待定"

        func seatRoleTag(_ seat: PlayerSeat) -> String {
            switch (seat, snapshot.landlordSeat) {
            case (.selfSeat, .selfPlayer): return "己(地主)"
            case (.selfSeat, .unknown): return "己"
            case (.selfSeat, _): return "己(农民)"
            case (.left, .leftOpponent): return "左(地主)"
            case (.left, .rightOpponent): return "左(队友)"
            case (.left, _): return "左"
            case (.right, .rightOpponent): return "右(地主)"
            case (.right, .leftOpponent): return "右(队友)"
            case (.right, _): return "右"
            case (.top, _): return "顶"
            }
        }

        let lastMoveDesc: String = {
            if snapshot.isFreeLead {
                return "自由先手(last_move=空)"
            }
            guard let last = snapshot.lastValidPlay, !last.cards.isEmpty else {
                return "开局先手(last_move=空)"
            }
            if last.seat == .selfSeat {
                return "自由先手/己方牌权(last_move=空)"
            }
            let cardsText = last.cards.map(\.displayTitle).joined(separator: " ")
            return "\(seatRoleTag(last.seat)):\(cardsText)"
        }()

        let normSeq = DouZeroOfficialFeatureBuilder.normalizedTurnSequence(
            from: snapshot.playHistory,
            isFreeLead: snapshot.isFreeLead
        )
        let recent6: [String] = normSeq.suffix(6).map { step in
            let sTag: String = {
                switch step.seat {
                case .selfSeat: return "己"
                case .left: return "左"
                case .top: return "顶"
                case .right: return "右"
                }
            }()
            if step.cards.isEmpty {
                return "\(sTag):PASS"
            }
            return "\(sTag):\(step.cards.map(\.displayTitle).joined(separator: " "))"
        }

        let top3: [DouZeroCandidateAudit] = scored.prefix(3).map { item in
            let pct = winPercentOverride ?? Int((min(0.99, max(0.01, item.displayWinProbability)) * 100.0).rounded())
            return DouZeroCandidateAudit(
                label: item.move.compactLabel,
                rawScore: item.rankScore,
                winPercent: pct,
                isPass: item.move.isPass
            )
        }

        let xzHash: String = {
            guard let fed = candidatesFedToModel, !fed.isEmpty, !provider.isBaselineHeuristic else {
                return winPercentOverride != nil ? "短路未推理" : "-"
            }
            let useResNetHash: Bool = {
                if isResNet { return true }
                if let hybrid = provider as? DouZeroHybridBrainPolicyProvider {
                    return (style == .aggressive && hybrid.isResNetAvailable) || !hybrid.isWPRawAvailable
                }
                return false
            }()
            if useResNetHash {
                let built = DouZeroResNetFeatureBuilder.buildBatchInputs(snapshot: snapshot, candidates: fed)
                return DouZeroResNetFeatureBuilder.xzHash(
                    zBatch: built.zBatch,
                    xBatch: built.xBatch,
                    candidateCount: fed.count
                )
            }
            let built = DouZeroOfficialFeatureBuilder.buildBatchInputs(snapshot: snapshot, candidates: fed)
            return DouZeroXZHasher.hash(xBatch: built.xBatch, z5x162: built.z5x162, xDim: built.role.expectedXDim)
        }()
        let selfCount = snapshot.selfHand.values.reduce(0, +)
        let outsideCount = snapshot.unknownOutsideHand.values.reduce(0, +)
        let ledgerCounts = "[\(selfCount)/\(snapshot.leftRemainingCount.map(String.init) ?? "-")/\(snapshot.rightRemainingCount.map(String.init) ?? "-")/\(outsideCount)]"

        return DouZeroDecisionAudit(
            modeLabel: modeLabel,
            landlordSeatLabel: landlordLabel,
            modelRoleName: modelRole.fileRoleName,
            lastMoveDescription: lastMoveDesc,
            zBatchRecent6: recent6,
            topCandidates: top3,
            chosenLabel: chosenLabel,
            xzHash: xzHash,
            ledgerCounts: ledgerCounts,
            endgameSummary: endgameSummary
        )
    }

    /// Runs legal move generation and policy evaluation off the main thread (< 50 ms).
    nonisolated func recommendAsync(
        snapshot: DouZeroStateSnapshot,
        targetToBeat: HandPlay?,
        isBidding: Bool,
        style: DouZeroPlayStyle,
        biddingUI: BiddingUIMode = .grabMode
    ) async -> (recommendation: DouZeroRecommendation?, elapsedMs: Double) {
        let engine = self
        return await Task.detached(priority: .userInitiated) {
            let t0 = Date()
            let safety = snapshot.ledgerSafetyState
            let rec: DouZeroRecommendation?
            if !safety.allowsRecommendation {
                rec = nil
            } else if isBidding {
                rec = engine.recommendBidding(
                    selfHand: snapshot.selfHand,
                    style: style,
                    missingWarningCount: safety.mildMissingCount,
                    biddingUI: biddingUI
                )
            } else {
                rec = engine.recommendPlay(snapshot: snapshot, targetToBeat: targetToBeat, style: style)
            }
            let elapsedMs = Date().timeIntervalSince(t0) * 1000.0
            return (rec, elapsedMs)
        }.value
    }
}
