import Foundation

/// v2.0.0 统一后验世界采样器与精确世界计数引擎：
/// - 0 漏牌且不同世界数 `<= 1000` 时执行 100% 精确穷举（结合超几何重数 × 历史证据权重，隐蔽炸弹/火箭世界优先排列）；
/// - 超过 1000 世界或存在 `0...4` 张未归档漏牌时，按动态炸弹聚集先验 `p_clump ∈ [0.12, 0.42]` 分层重要性采样。
enum EvidencePosteriorSampler {
    struct WorldDescriptor {
        let leftHand: CompactHand
        let rightHand: CompactHand
        let weight: Double
        let hasHiddenBombOrRocket: Bool
    }

    struct SamplingPlan {
        let worlds: [EndgameSampledWorld]
        let distinctWorlds: Int
        let isExhaustive: Bool
        let unaccountedDiff: Int
        let hasHiddenBombOrRocketInPool: Bool
        let calibratedBombPrior: Double
    }

    private static let binomial: [[Double]] = {
        var c = Array(repeating: Array(repeating: 0.0, count: 5), count: 5)
        for n in 0...4 {
            c[n][0] = 1.0
            if n > 0 {
                for k in 1...n {
                    c[n][k] = c[n - 1][k - 1] + c[n - 1][k]
                }
            }
        }
        return c
    }()

    /// O(15 * needLeft) 动态规划精确计算「可分辨牌面分配世界数」，超过 `cap`（默认 1001）立即截断。
    static func countDistinctWorlds(
        freeCounts: [Int],
        needLeft: Int,
        needRight: Int,
        cap: Int = 1001
    ) -> Int {
        guard needLeft >= 0, needRight >= 0 else { return 0 }
        let total = freeCounts.reduce(0, +)
        guard total == needLeft + needRight else { return cap }
        if needLeft == 0 || needRight == 0 { return 1 }

        var dp = [Int](repeating: 0, count: needLeft + 1)
        dp[0] = 1
        var prefixMax = 0
        for count in freeCounts where count > 0 {
            let nextMax = min(needLeft, prefixMax + count)
            for s in stride(from: nextMax, through: 0, by: -1) {
                var ways = 0
                let maxK = min(count, s)
                for k in 0...maxK {
                    ways += dp[s - k]
                    if ways >= cap {
                        ways = cap
                        break
                    }
                }
                dp[s] = ways
            }
            prefixMax = nextMax
        }
        return min(cap, max(0, dp[needLeft]))
    }

    static func poolContainsBombOrRocket(poolCounts: [CardRank: Int]) -> Bool {
        if (poolCounts[.bigJoker] ?? 0) >= 1 && (poolCounts[.smallJoker] ?? 0) >= 1 {
            return true
        }
        for rank in CardRank.allCases where rank != .smallJoker && rank != .bigJoker {
            if (poolCounts[rank] ?? 0) >= 4 {
                return true
            }
        }
        return false
    }

    /// 根据池内炸弹潜力和异常 PASS 行为动态校准隐蔽炸弹聚集先验 `p_clump ∈ [0.12, 0.42]`（无炸无王则为 0）。
    static func calibratedBombPrior(
        hasPotentialBombOrRocket: Bool,
        leftEnemyBombPassedCount: Int,
        rightEnemyBombPassedCount: Int,
        maxEnemySinglePassedPower: Int,
        outsideTotal: Int
    ) -> Double {
        guard hasPotentialBombOrRocket else { return 0.0 }
        var p = 0.24
        if outsideTotal <= 18 {
            p += 0.06
        }
        if leftEnemyBombPassedCount > 0 || rightEnemyBombPassedCount > 0 {
            // 敌方残局罕见过单牌（疑在留炸/等火箭）略降持有概率或保持高警戒区分，视牌池规模微调
            p -= 0.04
        } else if maxEnemySinglePassedPower >= CardRank.ace.power {
            p += 0.08
        }
        return min(0.42, max(0.12, p))
    }

    static func generateSamplingPlan(
        snapshot: DouZeroStateSnapshot,
        selfHand: CompactHand,
        selfRoleIndex: Int,
        leftCount: Int,
        rightCount: Int,
        sampleCount: Int
    ) -> SamplingPlan {
        let leftRole = roleIndex(DouZeroResNetFeatureBuilder.roleOfSeat(.left, selfRole: snapshot.selfRole))
        let rightRole = roleIndex(DouZeroResNetFeatureBuilder.roleOfSeat(.right, selfRole: snapshot.selfRole))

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

        var forcedLeft = CompactHand()
        var forcedRight = CompactHand()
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
                let currentForced = targetIsLeft ? forcedLeft.total : forcedRight.total
                if avail > 0 && currentForced < maxCap {
                    remainingPool[rank] = avail - 1
                    if targetIsLeft {
                        forcedLeft = forcedLeft.adding(rank: rank)
                    } else {
                        forcedRight = forcedRight.adding(rank: rank)
                    }
                }
            }
        }

        let sortedRanks = CardRank.allCases.sorted { $0.power < $1.power }
        var freeCounts = [Int](repeating: 0, count: 15)
        var freeTotal = 0
        for p in 0..<15 {
            let c = remainingPool[sortedRanks[p]] ?? 0
            freeCounts[p] = c
            freeTotal += c
        }

        let needLeft = max(0, leftCount - forcedLeft.total)
        let needRight = max(0, rightCount - forcedRight.total)
        let unaccountedDiff = freeTotal - (needLeft + needRight)
        guard unaccountedDiff >= 0 else {
            return SamplingPlan(
                worlds: [],
                distinctWorlds: 0,
                isExhaustive: false,
                unaccountedDiff: unaccountedDiff,
                hasHiddenBombOrRocketInPool: poolContainsBombOrRocket(poolCounts: snapshot.unknownOutsideHand),
                calibratedBombPrior: 0.0
            )
        }

        struct ActionRevealedBelief {
            var playedSingleBigJokerWhileMultiCards: Bool = false
            var passedEnemySmallJoker: Bool = false
            var passedRushingAceSingle: Bool = false
            var passedRushingKingPair: Bool = false
            var passedRushingAcePair: Bool = false
        }

        // 提取历史 PASS / 抢跑 / 出牌行为反推读牌证据
        var leftPassEv = EndgameOpponentPassEvidence()
        var rightPassEv = EndgameOpponentPassEvidence()
        var leftBelief = ActionRevealedBelief()
        var rightBelief = ActionRevealedBelief()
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
                    if (sRole == .landlord) != (aRole == .landlord) {
                        let activeRem = estRemaining[activeSeat] ?? 9
                        if activePlay.handType == .single {
                            if step.seat == .left {
                                leftPassEv.maxEnemySinglePassedPower = max(leftPassEv.maxEnemySinglePassedPower, activePlay.mainPower)
                                if activeRem <= 4 { leftPassEv.enemySingleBombPassedCount += 1 }
                                if activePlay.mainRank == .smallJoker { leftBelief.passedEnemySmallJoker = true }
                                if activeRem <= 5 && activePlay.mainRank == .ace { leftBelief.passedRushingAceSingle = true }
                            } else if step.seat == .right {
                                rightPassEv.maxEnemySinglePassedPower = max(rightPassEv.maxEnemySinglePassedPower, activePlay.mainPower)
                                if activeRem <= 4 { rightPassEv.enemySingleBombPassedCount += 1 }
                                if activePlay.mainRank == .smallJoker { rightBelief.passedEnemySmallJoker = true }
                                if activeRem <= 5 && activePlay.mainRank == .ace { rightBelief.passedRushingAceSingle = true }
                            }
                        } else if activePlay.handType == .pair {
                            if step.seat == .left {
                                leftPassEv.maxEnemyPairPassedPower = max(leftPassEv.maxEnemyPairPassedPower, activePlay.mainPower)
                                if activeRem <= 5 && activePlay.mainRank == .king { leftBelief.passedRushingKingPair = true }
                                if activeRem <= 5 && activePlay.mainRank == .ace { leftBelief.passedRushingAcePair = true }
                            } else if step.seat == .right {
                                rightPassEv.maxEnemyPairPassedPower = max(rightPassEv.maxEnemyPairPassedPower, activePlay.mainPower)
                                if activeRem <= 5 && activePlay.mainRank == .king { rightBelief.passedRushingKingPair = true }
                                if activeRem <= 5 && activePlay.mainRank == .ace { rightBelief.passedRushingAcePair = true }
                            }
                        }
                    }
                }
            } else if let classified = DoudizhuRules.classify(step.cards) {
                let seatRemBefore = estRemaining[step.seat] ?? 17
                if classified.handType == .single && classified.mainRank == .bigJoker && seatRemBefore >= 2 {
                    if step.seat == .left { leftBelief.playedSingleBigJokerWhileMultiCards = true }
                    else if step.seat == .right { rightBelief.playedSingleBigJokerWhileMultiCards = true }
                }
                currentActiveSeat = step.seat
                currentActivePlay = classified
                estRemaining[step.seat] = max(0, seatRemBefore - step.cards.count)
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

        let hasPotentialBomb = poolContainsBombOrRocket(poolCounts: snapshot.unknownOutsideHand)
        let pClump = calibratedBombPrior(
            hasPotentialBombOrRocket: hasPotentialBomb,
            leftEnemyBombPassedCount: leftPassEv.enemySingleBombPassedCount,
            rightEnemyBombPassedCount: rightPassEv.enemySingleBombPassedCount,
            maxEnemySinglePassedPower: max(leftPassEv.maxEnemySinglePassedPower, rightPassEv.maxEnemySinglePassedPower),
            outsideTotal: leftCount + rightCount
        )

        func softEvidenceWeight(
            hand: CompactHand,
            evidence: EndgameOpponentPassEvidence,
            belief: ActionRevealedBelief,
            isRushing: Bool
        ) -> Double {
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
            if evidence.enemySingleBombPassedCount > 0 && hasBombOrRocket(hand) {
                w *= 0.40
            }
            w = max(0.05, w)
            if isRushing {
                let topControls = Int(hand[CardRank.bigJoker.power])
                    + Int(hand[CardRank.smallJoker.power])
                    + Int(hand[CardRank.two.power])
                if topControls >= 2 { w *= 2.4 }
                else if topControls == 1 { w *= 1.9 }
            }
            // Action-Revealed Belief 强似然因子（严禁被 0.05 下限截断抵消）
            if belief.playedSingleBigJokerWhileMultiCards && hand[CardRank.smallJoker.power] >= 1 {
                w *= 0.005
            }
            if belief.passedEnemySmallJoker && hand[CardRank.bigJoker.power] >= 1 {
                w *= 0.08
            }
            if belief.passedRushingAceSingle && (hand[CardRank.two.power] >= 1 || hand[CardRank.smallJoker.power] >= 1 || hand[CardRank.bigJoker.power] >= 1) {
                w *= 0.25
            }
            if belief.passedRushingKingPair && ((hand[CardRank.ace.power] >= 2 && hand[CardRank.ace.power] < 4) || (hand[CardRank.two.power] >= 2 && hand[CardRank.two.power] < 4)) {
                w *= 0.20
            }
            if belief.passedRushingAcePair && (hand[CardRank.two.power] >= 2 && hand[CardRank.two.power] < 4) {
                w *= 0.15
            }
            return max(1e-6, w)
        }

        let totalCardsInGame = selfHand.total + leftCount + rightCount
        let maxExhaustiveBudget: Int = {
            if sampleCount <= 32 {
                return totalCardsInGame <= 20 ? min(32, sampleCount) : 16
            }
            return totalCardsInGame <= 28 ? 1000 : 64
        }()

        // 1. 仅对 0 漏牌且 <= 28 张局执行 100% 去重枚举（<= 1000 独立世界），超过预算走高速无偏随机采样
        let distinctCount = unaccountedDiff == 0
            ? countDistinctWorlds(freeCounts: freeCounts, needLeft: needLeft, needRight: needRight, cap: maxExhaustiveBudget + 1)
            : maxExhaustiveBudget + 1
        if unaccountedDiff == 0 && totalCardsInGame <= 28 && distinctCount <= maxExhaustiveBudget {
            var enumerated: [WorldDescriptor] = []
            enumerated.reserveCapacity(distinctCount)
            var suffixSums = [Int](repeating: 0, count: 16)
            for p in stride(from: 14, through: 0, by: -1) {
                suffixSums[p] = suffixSums[p + 1] + freeCounts[p]
            }

            var currentLeft = forcedLeft
            var currentRight = forcedRight
            func enumerateRank(_ p: Int, remLeft: Int, mult: Double) {
                if p == 15 {
                    if remLeft == 0 {
                        let evW = softEvidenceWeight(hand: currentLeft, evidence: leftPassEv, belief: leftBelief, isRushing: leftIsRushingThreat)
                            * softEvidenceWeight(hand: currentRight, evidence: rightPassEv, belief: rightBelief, isRushing: rightIsRushingThreat)
                        let bombFlag = hasBombOrRocket(currentLeft) || hasBombOrRocket(currentRight)
                        enumerated.append(WorldDescriptor(
                            leftHand: currentLeft,
                            rightHand: currentRight,
                            weight: max(1e-6, mult * evW),
                            hasHiddenBombOrRocket: bombFlag
                        ))
                    }
                    return
                }
                let avail = freeCounts[p]
                if avail == 0 {
                    enumerateRank(p + 1, remLeft: remLeft, mult: mult)
                    return
                }
                let maxAfter = suffixSums[p + 1]
                let minK = max(0, remLeft - maxAfter)
                let maxK = min(avail, remLeft)
                guard minK <= maxK else { return }

                for k in minK...maxK {
                    let rightAdd = avail - k
                    let savedLeft = currentLeft
                    let savedRight = currentRight
                    if k > 0 { currentLeft = currentLeft.adding(power: p, count: k) }
                    if rightAdd > 0 { currentRight = currentRight.adding(power: p, count: rightAdd) }
                    enumerateRank(p + 1, remLeft: remLeft - k, mult: mult * binomial[avail][k])
                    currentLeft = savedLeft
                    currentRight = savedRight
                }
            }
            enumerateRank(0, remLeft: needLeft, mult: 1.0)

            // 极小残局(<=16，必然毫秒级算完)将隐蔽炸弹世界排最前；更大穷举用确定性洗牌防止 240ms 截断时产生炸弹偏置
            if enumerated.count <= 16 {
                enumerated.sort { lhs, rhs in
                    if lhs.hasHiddenBombOrRocket != rhs.hasHiddenBombOrRocket {
                        return lhs.hasHiddenBombOrRocket
                    }
                    return lhs.weight > rhs.weight
                }
            } else {
                var s: UInt64 = 0x517C_C1B7_2722_0A95 ^ UInt64(enumerated.count &* 131 + leftCount &* 17)
                for i in stride(from: enumerated.count - 1, through: 1, by: -1) {
                    s &+= 0x9E37_79B9_7F4A_7C15
                    var z = s
                    z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
                    z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
                    z ^= z >> 31
                    let j = Int(z % UInt64(i + 1))
                    if i != j { enumerated.swapAt(i, j) }
                }
            }

            let mapped = enumerated.map { desc -> EndgameSampledWorld in
                var hands = (CompactHand(), CompactHand(), CompactHand())
                setHand(&hands, index: selfRoleIndex, to: selfHand)
                setHand(&hands, index: leftRole, to: desc.leftHand)
                setHand(&hands, index: rightRole, to: desc.rightHand)
                return EndgameSampledWorld(landlordHand: hands.0, downHand: hands.1, upHand: hands.2, weight: desc.weight)
            }
            return SamplingPlan(
                worlds: mapped,
                distinctWorlds: enumerated.count,
                isExhaustive: true,
                unaccountedDiff: 0,
                hasHiddenBombOrRocketInPool: hasPotentialBomb,
                calibratedBombPrior: pClump
            )
        }

        // 2. 高速无偏采样（targetCount <= 32 纯均匀洗牌保障 E2 无偏估计；> 32 前 2 样本注入炸弹反例探针防止虚标必胜）
        var seed: UInt64 = 0xCBF2_9CE4_8422_2325
        for p in 0..<15 {
            seed ^= UInt64(selfHand[p])
            seed &*= 0x1000_0000_1B3
        }
        seed ^= UInt64(leftCount * 31 + rightCount * 97 + turnSeq.count * 7 + unaccountedDiff * 131)
        seed &*= 0x1000_0000_1B3

        func nextRand() -> UInt64 {
            seed &+= 0x9E37_79B9_7F4A_7C15
            var z = seed
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }

        var flatPool: [Int] = []
        flatPool.reserveCapacity(freeTotal)
        for p in 0..<15 where freeCounts[p] > 0 {
            flatPool.append(contentsOf: repeatElement(p, count: freeCounts[p]))
        }

        var bombClusters: [[Int]] = []
        if freeCounts[13] >= 1 && freeCounts[14] >= 1 {
            bombClusters.append([13, 14])
        }
        for p in 0..<13 where freeCounts[p] == 4 {
            bombClusters.append([p, p, p, p])
        }

        let targetCount = min(max(1, sampleCount), 128)
        var worlds: [EndgameSampledWorld] = []
        worlds.reserveCapacity(min(targetCount, 1024))

        let clumpedQuota = 0
        for idx in 0..<targetCount {
            var lHand = forcedLeft
            var rHand = forcedRight
            var clumpedTarget = false

            if idx < clumpedQuota && !bombClusters.isEmpty {
                let cluster = bombClusters[idx % bombClusters.count]
                let assignToLeft: Bool = {
                    if cluster.count <= needLeft && cluster.count <= needRight {
                        return (idx & 1) == 0
                    }
                    return cluster.count <= needLeft
                }()
                if (assignToLeft && cluster.count <= needLeft) || (!assignToLeft && cluster.count <= needRight) {
                    clumpedTarget = true
                    var remPool = flatPool
                    for cp in cluster {
                        if let pos = remPool.firstIndex(of: cp) {
                            remPool.remove(at: pos)
                        }
                    }
                    for i in stride(from: remPool.count - 1, through: 1, by: -1) {
                        let j = Int(nextRand() % UInt64(i + 1))
                        if i != j { remPool.swapAt(i, j) }
                    }
                    if assignToLeft {
                        for cp in cluster { lHand = lHand.adding(power: cp, count: 1) }
                        let takeL = max(0, needLeft - cluster.count)
                        for k in 0..<takeL where k < remPool.count { lHand = lHand.adding(power: remPool[k], count: 1) }
                        for k in takeL..<min(remPool.count, takeL + needRight) { rHand = rHand.adding(power: remPool[k], count: 1) }
                    } else {
                        for cp in cluster { rHand = rHand.adding(power: cp, count: 1) }
                        let takeR = max(0, needRight - cluster.count)
                        for k in 0..<takeR where k < remPool.count { rHand = rHand.adding(power: remPool[k], count: 1) }
                        for k in takeR..<min(remPool.count, takeR + needLeft) { lHand = lHand.adding(power: remPool[k], count: 1) }
                    }
                }
            }

            if !clumpedTarget {
                var deck = flatPool
                if deck.count > 1 {
                    for i in stride(from: deck.count - 1, through: 1, by: -1) {
                        let j = Int(nextRand() % UInt64(i + 1))
                        if i != j { deck.swapAt(i, j) }
                    }
                }
                for k in 0..<needLeft where k < deck.count {
                    lHand = lHand.adding(power: deck[k], count: 1)
                }
                for k in needLeft..<min(deck.count, needLeft + needRight) {
                    rHand = rHand.adding(power: deck[k], count: 1)
                }
            }

            let evWeight = softEvidenceWeight(hand: lHand, evidence: leftPassEv, belief: leftBelief, isRushing: leftIsRushingThreat)
                * softEvidenceWeight(hand: rHand, evidence: rightPassEv, belief: rightBelief, isRushing: rightIsRushingThreat)
            let importanceFactor: Double = clumpedTarget ? 0.25 : 1.0
            let weight = max(1e-6, evWeight * importanceFactor)

            var hands = (CompactHand(), CompactHand(), CompactHand())
            setHand(&hands, index: selfRoleIndex, to: selfHand)
            setHand(&hands, index: leftRole, to: lHand)
            setHand(&hands, index: rightRole, to: rHand)
            worlds.append(EndgameSampledWorld(landlordHand: hands.0, downHand: hands.1, upHand: hands.2, weight: weight))
        }

        return SamplingPlan(
            worlds: worlds,
            distinctWorlds: distinctCount,
            isExhaustive: false,
            unaccountedDiff: unaccountedDiff,
            hasHiddenBombOrRocketInPool: hasPotentialBomb,
            calibratedBombPrior: pClump
        )
    }

    @inline(__always)
    static func hasBombOrRocket(_ hand: CompactHand) -> Bool {
        if hand[13] >= 1 && hand[14] >= 1 { return true }
        for p in 0..<13 where hand[p] == 4 { return true }
        return false
    }

    private static func roleIndex(_ role: DouZeroModelRole) -> Int {
        switch role {
        case .landlord: return 0
        case .landlordDown: return 1
        case .landlordUp: return 2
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
}
