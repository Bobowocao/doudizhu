//
// DouZeroBiddingMonteCarlo.swift
// DoudizhuCounterCore (v0.9.6 - 真 WP 蒙特卡洛叫地主：25 组模拟底牌 × 官方 WP landlord 模型 Qmax 期望胜率)
//
// 与 tests/audit_v096_bidding_mc.py 完全同构（指纹 / FNV-1a 种子 / SplitMix64 / 部分 Fisher-Yates / 牌池顺序一致），
// 便于官方 Python 逐组对拍。
//
import Foundation

enum DouZeroBiddingTier: String, Codable, Sendable, Equatable {
    case pass = "不叫"
    case callNoGrab = "可叫(不抢)"
    case mustGrab = "必抢"

    static let callThreshold: Double = 0.50
    static let grabThreshold: Double = 0.68

    static func from(winProbability p: Double) -> DouZeroBiddingTier {
        if p < callThreshold { return .pass }
        if p < grabThreshold { return .callNoGrab }
        return .mustGrab
    }

    var visualLabel: String {
        switch self {
        case .pass: return "不叫"
        case .callNoGrab: return "可叫(不抢)"
        case .mustGrab: return "抢地主"
        }
    }

    var spokenText: String {
        switch self {
        case .pass: return "不叫"
        case .callNoGrab: return "可叫，不抢"
        case .mustGrab: return "抢地主"
        }
    }
}

struct MappedBiddingDecision: Equatable, Sendable {
    let primaryLabel: String
    let spokenLabel: String
    let intrinsicScore: Int
    let constraintNote: String?
}

/// 将底层蒙特卡洛胜率数值（可复用缓存）动态映射到当前 UI 叫牌动作（亲友房 4 键叫分 / 经典双键抢地主 / 等待预估）。
enum BiddingDecisionMapper {
    static func intrinsicTargetScore(winProbability p: Double, hand17: [CardRank: Int]) -> Int {
        let hasBombOrRocket = (hand17.values.contains { $0 == 4 })
            || ((hand17[.bigJoker] ?? 0) > 0 && (hand17[.smallJoker] ?? 0) > 0)
        let topControlCount = (hand17[.bigJoker] ?? 0) + (hand17[.smallJoker] ?? 0) + (hand17[.two] ?? 0)
        if p >= 0.72 || (p >= 0.67 && hasBombOrRocket && topControlCount >= 2) {
            return 3
        }
        if p >= 0.60 {
            return 2
        }
        if p >= 0.50 {
            return 1
        }
        return 0
    }

    static func resolve(
        winProbability p: Double,
        hand17: [CardRank: Int],
        biddingUI: BiddingUIMode
    ) -> MappedBiddingDecision {
        let targetScore = intrinsicTargetScore(winProbability: p, hand17: hand17)
        switch biddingUI {
        case .scoreMode(let minCallableScore):
            if targetScore >= minCallableScore && targetScore >= 1 {
                let label = "叫\(targetScore)分"
                return MappedBiddingDecision(
                    primaryLabel: label,
                    spokenLabel: spokenScoreText(targetScore),
                    intrinsicScore: targetScore,
                    constraintNote: nil
                )
            }
            let pct = Int((p * 100.0).rounded())
            let note = targetScore == 0
                ? "[叫分决策: 牌值0分(\(pct)%) -> 不叫]"
                : "[叫分受限降级: 牌值\(targetScore)分 < 最低可叫\(minCallableScore)分 -> 不叫]"
            return MappedBiddingDecision(
                primaryLabel: "不叫",
                spokenLabel: "不叫",
                intrinsicScore: targetScore,
                constraintNote: note
            )
        case .waitingPreview:
            if targetScore >= 1 {
                return MappedBiddingDecision(
                    primaryLabel: "叫\(targetScore)分",
                    spokenLabel: spokenScoreText(targetScore),
                    intrinsicScore: targetScore,
                    constraintNote: nil
                )
            }
            return MappedBiddingDecision(
                primaryLabel: "不叫",
                spokenLabel: "不叫",
                intrinsicScore: 0,
                constraintNote: nil
            )
        case .grabMode:
            let tier = DouZeroBiddingTier.from(winProbability: p)
            return MappedBiddingDecision(
                primaryLabel: tier.visualLabel,
                spokenLabel: tier.spokenText,
                intrinsicScore: targetScore,
                constraintNote: nil
            )
        }
    }

    private static func spokenScoreText(_ score: Int) -> String {
        switch score {
        case 1: return "叫一分"
        case 2: return "叫二分"
        case 3: return "叫三分"
        default: return "不叫"
        }
    }
}

struct DouZeroBiddingEvaluation: Sendable, Equatable {
    let fingerprint: String
    let seed: UInt64
    let kitties: [[CardRank]]
    let sampleWinProbabilities: [Double]
    let meanWinProbability: Double
    let tier: DouZeroBiddingTier
    let elapsedMs: Double
    let fromCache: Bool

    var minWinProbability: Double { sampleWinProbabilities.min() ?? 0 }
    var maxWinProbability: Double { sampleWinProbabilities.max() ?? 0 }
}

/// SplitMix64：与 Python 参考实现逐位一致的确定性伪随机数发生器。
struct DouZeroSplitMix64 {
    private(set) var state: UInt64

    init(seed: UInt64) {
        state = seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

final class DouZeroBiddingMonteCarloEvaluator: @unchecked Sendable {
    static let shared = DouZeroBiddingMonteCarloEvaluator()
    static let sampleCount = 25
    private static let cacheLimit = 64

    private let repository: DouZeroWeightRepository
    private let lock = NSLock()
    private var cache: [String: DouZeroBiddingEvaluation] = [:]
    private var cacheOrder: [String] = []

    init(repository: DouZeroWeightRepository = .shared) {
        self.repository = repository
    }

    static func envCode(_ rank: CardRank) -> Int {
        switch rank {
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

    /// 整副牌按 env 码升序（3333 4444 ... 2222 小 大）。
    static var fullDeckAscending: [CardRank] {
        CardRank.allCases
            .sorted { envCode($0) < envCode($1) }
            .flatMap { repeatElement($0, count: $0.initialCount) }
    }

    static func fingerprint(hand17: [CardRank: Int]) -> String {
        var codes: [Int] = []
        for (rank, count) in hand17 where count > 0 {
            codes.append(contentsOf: repeatElement(envCode(rank), count: count))
        }
        return codes.sorted().map(String.init).joined(separator: ",")
    }

    static func fnv1a64(_ text: String) -> UInt64 {
        var hash: UInt64 = 0xCBF2_9CE4_8422_2325
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01B3
        }
        return hash
    }

    static func unknownPool(excluding hand17: [CardRank: Int]) -> [CardRank] {
        var remaining = hand17
        var pool: [CardRank] = []
        for card in fullDeckAscending {
            if (remaining[card] ?? 0) > 0 {
                remaining[card, default: 0] -= 1
            } else {
                pool.append(card)
            }
        }
        return pool
    }

    static func sampleKitties(pool: [CardRank], seed: UInt64, count: Int = sampleCount) -> [[CardRank]] {
        var rng = DouZeroSplitMix64(seed: seed)
        var result: [[CardRank]] = []
        result.reserveCapacity(count)
        for _ in 0..<count {
            var arr = pool
            let n = arr.count
            for i in 0..<3 {
                let j = i + Int(rng.next() % UInt64(n - i))
                arr.swapAt(i, j)
            }
            result.append(Array(arr[0..<3]).sorted { envCode($0) < envCode($1) })
        }
        return result
    }

    func cachedEvaluation(hand17: [CardRank: Int]) -> DouZeroBiddingEvaluation? {
        let key = Self.fingerprint(hand17: hand17)
        lock.lock()
        defer { lock.unlock() }
        return cache[key]
    }

    func clearCache() {
        lock.lock()
        cache.removeAll()
        cacheOrder.removeAll()
        lock.unlock()
    }

    /// 对 17 张起手牌执行 25 组 WP 蒙特卡洛模拟；同一指纹命中缓存直接返回（同一局叫牌阶段只推理一次）。
    func evaluate(hand17: [CardRank: Int]) throws -> DouZeroBiddingEvaluation {
        let total = hand17.values.reduce(0, +)
        guard total == 17 else {
            throw DouZeroNeuralLoadError.invalidPayload("叫牌评估需要 17 张起手牌（当前 \(total) 张）")
        }
        let t0 = CFAbsoluteTimeGetCurrent()
        let key = Self.fingerprint(hand17: hand17)
        lock.lock()
        if let hit = cache[key] {
            lock.unlock()
            let elapsed = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
            return DouZeroBiddingEvaluation(
                fingerprint: hit.fingerprint,
                seed: hit.seed,
                kitties: hit.kitties,
                sampleWinProbabilities: hit.sampleWinProbabilities,
                meanWinProbability: hit.meanWinProbability,
                tier: hit.tier,
                elapsedMs: elapsed,
                fromCache: true
            )
        }
        lock.unlock()

        let model = try repository.model(family: .wp, role: .landlord)
        let seed = Self.fnv1a64(key)
        let pool = Self.unknownPool(excluding: hand17)
        let kitties = Self.sampleKitties(pool: pool, seed: seed)
        let poolCounts = LegalMoveGenerator.countMap(from: pool)
        let handCards = CardRank.allCases.flatMap { repeatElement($0, count: hand17[$0] ?? 0) }

        var samples: [Double] = []
        samples.reserveCapacity(kitties.count)
        for kitty in kitties {
            var hand20 = hand17
            var outside = poolCounts
            for c in kitty {
                hand20[c, default: 0] += 1
                outside[c, default: 0] -= 1
            }
            let snapshot = DouZeroStateSnapshot(
                roundSequence: 0,
                roundId: "bidding-mc",
                selfHand: hand20,
                selfHandCards: handCards + kitty,
                landlordSeat: .selfPlayer,
                selfRole: .landlord,
                publicKittyCards: kitty,
                landlordGuaranteedKitty: [],
                unknownOutsideHand: outside,
                leftRemainingCount: 17,
                rightRemainingCount: 17,
                playHistory: [],
                lastValidPlay: nil,
                isLedgerClean: true,
                isFreeLead: true
            )
            let candidates = LegalMoveGenerator.generate(handCounts: hand20, targetToBeat: nil).filter {
                !$0.isPass && LegalMoveGenerator.isStrictlyLegal(move: $0, handCounts: hand20, targetToBeat: nil)
            }
            guard !candidates.isEmpty else { continue }
            let built = DouZeroOfficialFeatureBuilder.buildBatchInputs(snapshot: snapshot, candidates: candidates)
            let values = model.evaluateBatch(z5x162: built.z5x162, xBatch: built.xBatch, candidateCount: candidates.count)
            guard let qMax = values.max() else { continue }
            samples.append(min(1.0, max(0.0, (Double(qMax) + 1.0) * 0.5)))
        }
        guard !samples.isEmpty else {
            throw DouZeroNeuralLoadError.invalidPayload("叫牌蒙特卡洛无有效样本")
        }
        let mean = samples.reduce(0, +) / Double(samples.count)
        let evaluation = DouZeroBiddingEvaluation(
            fingerprint: key,
            seed: seed,
            kitties: kitties,
            sampleWinProbabilities: samples,
            meanWinProbability: mean,
            tier: DouZeroBiddingTier.from(winProbability: mean),
            elapsedMs: (CFAbsoluteTimeGetCurrent() - t0) * 1000.0,
            fromCache: false
        )
        lock.lock()
        if cache[key] == nil {
            cache[key] = evaluation
            cacheOrder.append(key)
            if cacheOrder.count > Self.cacheLimit {
                let evicted = cacheOrder.removeFirst()
                cache.removeValue(forKey: evicted)
            }
        }
        lock.unlock()
        return evaluation
    }
}
