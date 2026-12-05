//
// AtomicCardLedger.swift
// DoudizhuCounterCore (Alpha v0.7.3 - 4-layer zero-delay mathematical ledger engine)
// 1:1 Swift port of verified 10,000-game tests/verify_card_counter_math.py + snapshot/undo support.
//
import Foundation

enum AtomicRole: String, Codable, Sendable {
    case landlord
    case peasant

    var expectedInitialHandCount: Int {
        self == .landlord ? 20 : 17
    }
}

enum MoveKind: String, Codable, Sendable, Equatable, Hashable {
    case single
    case pair
    case triple
    case triple1 = "triple_1"
    case triple2 = "triple_2"
    case bomb
    case rocket
    case straight
    case doubleStraight = "double_straight"
    case four2s = "four_2s"
    case four2p = "four_2p"
    case airplane0 = "airplane_0"
    case airplane1 = "airplane_1"
    case airplane2 = "airplane_2"
}

struct MoveSignature: Equatable, Hashable, Codable, Sendable {
    let kind: MoveKind
    let mainPower: Int
    let length: Int
}

struct AtomicPendingTx: Codable, Sendable, Equatable {
    let player: PlayerSeat
    let cBefore: Int
    let cAfter: Int
    let size: Int
    let singleTurnGuaranteed: Bool
    let prevMove: MoveSignature?
    var resolvedVec: [Int]?
}

struct AtomicCommittedKey: Hashable, Codable, Sendable {
    let player: PlayerSeat
    let cBefore: Int
    let cAfter: Int
}

struct AtomicLedgerAudit: Sendable, Equatable {
    let pool: [Int]
    let poolMap: [CardRank: Int]
    let outsideTrueTotal: Int
    let poolTotal: Int
    let missingDelta: Int
    let statusText: String
}

struct AtomicLedgerFrameOutcome: Sendable {
    let committedPlays: [(seat: PlayerSeat, cards: [CardRank], key: AtomicCommittedKey)]
    let uniquelyDeducedPlays: [(seat: PlayerSeat, cards: [CardRank], theorem: String)]
    let didMutatePool: Bool
    let audit: AtomicLedgerAudit
}

struct AtomicCardLedgerSnapshot: Codable, Sendable, Equatable {
    let o0: [Int]
    let wPool: [Int]
    let leftCount: Int
    let rightCount: Int
    let activeLeftTx: AtomicPendingTx?
    let activeRightTx: AtomicPendingTx?
    let unresolvedTxs: [AtomicPendingTx]
    let committedKeys: [AtomicCommittedKey]
    let lastTableMoveSeat: PlayerSeat?
    let lastTableMoveSig: MoveSignature?
    let lastFrameTs: Double
    let myRole: AtomicRole
    let bottom3: [Int]?
}

enum AtomicLedgerError: Error, LocalizedError {
    case invalidInitialHandCount(expected: Int, actual: Int)
    case nonConservingInitialTotals(left: Int, right: Int, me: Int)
    case initialHandExceedsDeck
    case kittyConflictsWithInitialHand

    var errorDescription: String? {
        switch self {
        case .invalidInitialHandCount(let expected, let actual):
            return "己方初始手牌张数不合法（期望 \(expected)，实际 \(actual)）"
        case .nonConservingInitialTotals(let l, let r, let m):
            return "开局总张数不守恒（左\(l)+右\(r)+己\(m) != 54）"
        case .initialHandExceedsDeck:
            return "初始手牌超过54张牌库上限"
        case .kittyConflictsWithInitialHand:
            return "地主底牌与己方初始手牌冲突(OCR需重检)"
        }
    }
}

enum AtomicCardAlgebra {
    static let deckVector: [Int] = CardRank.allCases.map(\.initialCount)
    static let powerTable: [Int] = CardRank.allCases.map(\.power)
    static let rankIndex: [CardRank: Int] = Dictionary(uniqueKeysWithValues: CardRank.allCases.enumerated().map { ($0.element, $0.offset) })

    static func vecFromRanks(_ cards: [CardRank]) -> [Int] {
        var v = [Int](repeating: 0, count: 15)
        for c in cards {
            if let idx = rankIndex[c] {
                v[idx] += 1
            }
        }
        return v
    }

    static func vecFromMap(_ map: [CardRank: Int]) -> [Int] {
        CardRank.allCases.map { map[$0] ?? 0 }
    }

    static func ranksFromVec(_ v: [Int]) -> [CardRank] {
        var res: [CardRank] = []
        for (i, count) in v.enumerated() where count > 0 && i < CardRank.allCases.count {
            res.append(contentsOf: repeatElement(CardRank.allCases[i], count: count))
        }
        return res
    }

    static func mapFromVec(_ v: [Int]) -> [CardRank: Int] {
        var map = CardRank.emptyCountMap()
        for (i, rank) in CardRank.allCases.enumerated() where i < v.count {
            map[rank] = v[i]
        }
        return map
    }

    static func vecAdd(_ a: [Int], _ b: [Int]) -> [Int] {
        zip(a, b).map(+)
    }

    static func vecSub(_ a: [Int], _ b: [Int]) -> [Int] {
        zip(a, b).map(-)
    }

    static func vecLe(_ a: [Int], _ b: [Int]) -> Bool {
        zip(a, b).allSatisfy { $0 <= $1 }
    }

    static func vecSum(_ a: [Int]) -> Int {
        a.reduce(0, +)
    }

    static func classifyRanks(_ cards: [CardRank]) -> MoveSignature? {
        classifyMove(vecFromRanks(cards))
    }

    /// Strictly classifies a 15-element rank vector into a legal Dou Dizhu move signature, or nil.
    static func classifyMove(_ v: [Int]) -> MoveSignature? {
        guard v.count == 15 else { return nil }
        let n = v.reduce(0, +)
        guard n > 0 else { return nil }
        if n == 2 && v[0] == 1 && v[1] == 1 {
            return MoveSignature(kind: .rocket, mainPower: 100, length: 2)
        }

        let nonzero = v.enumerated().filter { $0.element > 0 }
        let counts = nonzero.map(\.element).sorted(by: >)

        if n == 1, let only = nonzero.first {
            return MoveSignature(kind: .single, mainPower: powerTable[only.offset], length: 1)
        }
        if n == 2 {
            if counts == [2], let only = nonzero.first {
                return MoveSignature(kind: .pair, mainPower: powerTable[only.offset], length: 2)
            }
            return nil
        }
        if n == 3 {
            if counts == [3], let only = nonzero.first {
                return MoveSignature(kind: .triple, mainPower: powerTable[only.offset], length: 3)
            }
            return nil
        }
        if n == 4 {
            if counts == [4], let only = nonzero.first {
                return MoveSignature(kind: .bomb, mainPower: powerTable[only.offset], length: 4)
            }
            if counts == [3, 1], let main = nonzero.first(where: { $0.element == 3 }) {
                return MoveSignature(kind: .triple1, mainPower: powerTable[main.offset], length: 4)
            }
            return nil
        }
        if n == 5 && counts == [3, 2], let main = nonzero.first(where: { $0.element == 3 }) {
            return MoveSignature(kind: .triple2, mainPower: powerTable[main.offset], length: 5)
        }

        // Straight (>= 5 cards, excludes BJ/SJ/2 so min index >= 3)
        if n >= 5 && nonzero.allSatisfy({ $0.element == 1 }) {
            let idxs = nonzero.map(\.offset)
            if let minIdx = idxs.min(), let maxIdx = idxs.max(), minIdx >= 3, (maxIdx - minIdx) == (n - 1) {
                return MoveSignature(kind: .straight, mainPower: powerTable[idxs[0]], length: n)
            }
        }

        // Double straight (>= 3 pairs, min index >= 3)
        if n >= 6 && n % 2 == 0 && nonzero.allSatisfy({ $0.element == 2 }) {
            let idxs = nonzero.map(\.offset)
            let k = n / 2
            if let minIdx = idxs.min(), let maxIdx = idxs.max(), minIdx >= 3, (maxIdx - minIdx) == (k - 1) {
                return MoveSignature(kind: .doubleStraight, mainPower: powerTable[idxs[0]], length: n)
            }
        }

        // Four with two singles/pair (6) or four with two pairs (8)
        if n == 6 && (counts == [4, 1, 1] || counts == [4, 2]),
           let main = nonzero.first(where: { $0.element == 4 }) {
            return MoveSignature(kind: .four2s, mainPower: powerTable[main.offset], length: 6)
        }
        if n == 8 && counts == [4, 2, 2],
           let main = nonzero.first(where: { $0.element == 4 }) {
            return MoveSignature(kind: .four2p, mainPower: powerTable[main.offset], length: 8)
        }

        // Airplanes (pure, +singles, +pairs)
        let tripleIdxs = nonzero.filter { $0.element >= 3 && $0.offset >= 3 }.map(\.offset)
        if tripleIdxs.count >= 2 {
            for k in stride(from: tripleIdxs.count, through: 2, by: -1) {
                for start in 0...(tripleIdxs.count - k) {
                    let seg = Array(tripleIdxs[start..<(start + k)])
                    if seg.last! - seg.first! == k - 1 {
                        var rem = v
                        for i in seg { rem[i] -= 3 }
                        let remSum = rem.reduce(0, +)
                        if remSum == 0 {
                            return MoveSignature(kind: .airplane0, mainPower: powerTable[seg[0]], length: n)
                        }
                        if remSum == k {
                            return MoveSignature(kind: .airplane1, mainPower: powerTable[seg[0]], length: n)
                        }
                        if remSum == 2 * k && rem.allSatisfy({ $0 % 2 == 0 }) {
                            return MoveSignature(kind: .airplane2, mainPower: powerTable[seg[0]], length: n)
                        }
                    }
                }
            }
        }
        return nil
    }

    static func canBeat(_ curr: MoveSignature, over prev: MoveSignature?) -> Bool {
        guard let prev else { return true }
        if curr.kind == .rocket { return true }
        if prev.kind == .rocket { return false }
        if curr.kind == .bomb {
            if prev.kind != .bomb { return true }
            return curr.mainPower > prev.mainPower
        }
        if curr.kind == prev.kind && curr.length == prev.length {
            return curr.mainPower > prev.mainPower
        }
        return false
    }
}

@MainActor
final class AtomicCardLedger {
    private(set) var o0: [Int]
    private(set) var wPool: [Int]
    private(set) var leftCount: Int
    private(set) var rightCount: Int
    private(set) var activeLeftTx: AtomicPendingTx?
    private(set) var activeRightTx: AtomicPendingTx?
    private(set) var unresolvedTxs: [AtomicPendingTx] = []
    private(set) var committedKeys: Set<AtomicCommittedKey> = []
    private(set) var lastTableMoveSeat: PlayerSeat?
    private(set) var lastTableMoveSig: MoveSignature?
    private(set) var lastFrameTs: Double = 0
    let myRole: AtomicRole
    let bottom3: [Int]?

    init(
        myInitialHand: [Int],
        myRole: AtomicRole,
        leftInitCount: Int,
        rightInitCount: Int,
        bottom3: [Int]? = nil
    ) throws {
        let expectedMe = myRole.expectedInitialHandCount
        let actualMe = AtomicCardAlgebra.vecSum(myInitialHand)
        guard actualMe == expectedMe else {
            throw AtomicLedgerError.invalidInitialHandCount(expected: expectedMe, actual: actualMe)
        }
        guard leftInitCount + rightInitCount + expectedMe == 54 else {
            throw AtomicLedgerError.nonConservingInitialTotals(left: leftInitCount, right: rightInitCount, me: expectedMe)
        }
        let o0Vec = AtomicCardAlgebra.vecSub(AtomicCardAlgebra.deckVector, myInitialHand)
        guard o0Vec.allSatisfy({ $0 >= 0 }) else {
            throw AtomicLedgerError.initialHandExceedsDeck
        }
        if myRole == .peasant, let b3 = bottom3 {
            guard AtomicCardAlgebra.vecLe(b3, o0Vec) else {
                throw AtomicLedgerError.kittyConflictsWithInitialHand
            }
        }
        self.myRole = myRole
        self.bottom3 = bottom3
        self.o0 = o0Vec
        self.wPool = o0Vec
        self.leftCount = leftInitCount
        self.rightCount = rightInitCount
    }

    init(snapshot: AtomicCardLedgerSnapshot) {
        self.myRole = snapshot.myRole
        self.bottom3 = snapshot.bottom3
        self.o0 = snapshot.o0
        self.wPool = snapshot.wPool
        self.leftCount = snapshot.leftCount
        self.rightCount = snapshot.rightCount
        self.activeLeftTx = snapshot.activeLeftTx
        self.activeRightTx = snapshot.activeRightTx
        self.unresolvedTxs = snapshot.unresolvedTxs
        self.committedKeys = Set(snapshot.committedKeys)
        self.lastTableMoveSeat = snapshot.lastTableMoveSeat
        self.lastTableMoveSig = snapshot.lastTableMoveSig
        self.lastFrameTs = snapshot.lastFrameTs
    }

    func makeSnapshot() -> AtomicCardLedgerSnapshot {
        AtomicCardLedgerSnapshot(
            o0: o0,
            wPool: wPool,
            leftCount: leftCount,
            rightCount: rightCount,
            activeLeftTx: activeLeftTx,
            activeRightTx: activeRightTx,
            unresolvedTxs: unresolvedTxs,
            committedKeys: Array(committedKeys),
            lastTableMoveSeat: lastTableMoveSeat,
            lastTableMoveSig: lastTableMoveSig,
            lastFrameTs: lastFrameTs,
            myRole: myRole,
            bottom3: bottom3
        )
    }

    func restore(from snapshot: AtomicCardLedgerSnapshot) {
        self.o0 = snapshot.o0
        self.wPool = snapshot.wPool
        self.leftCount = snapshot.leftCount
        self.rightCount = snapshot.rightCount
        self.activeLeftTx = snapshot.activeLeftTx
        self.activeRightTx = snapshot.activeRightTx
        self.unresolvedTxs = snapshot.unresolvedTxs
        self.committedKeys = Set(snapshot.committedKeys)
        self.lastTableMoveSeat = snapshot.lastTableMoveSeat
        self.lastTableMoveSig = snapshot.lastTableMoveSig
        self.lastFrameTs = snapshot.lastFrameTs
    }

    private func activeTx(for seat: PlayerSeat) -> AtomicPendingTx? {
        seat == .left ? activeLeftTx : activeRightTx
    }

    private func setActiveTx(_ tx: AtomicPendingTx?, for seat: PlayerSeat) {
        if seat == .left {
            activeLeftTx = tx
        } else if seat == .right {
            activeRightTx = tx
        }
    }

    private func currentCount(for seat: PlayerSeat) -> Int {
        seat == .left ? leftCount : rightCount
    }

    private func setCurrentCount(_ count: Int, for seat: PlayerSeat) {
        if seat == .left {
            leftCount = count
        } else if seat == .right {
            rightCount = count
        }
    }

    func hasActivePendingTx(for seat: PlayerSeat) -> AtomicPendingTx? {
        activeTx(for: seat)
    }

    func hasCommittedBadgeCount(_ count: Int, for seat: PlayerSeat) -> Bool {
        committedKeys.contains { $0.player == seat && $0.cAfter == count }
    }

    /// Reversibly heals a seat's remaining count upward when subsequent clear frames recover from a
    /// temporary low/occluded badge misread, shrinking matching unresolved false-missing transactions.
    func healReboundCount(seat: PlayerSeat, to reboundCount: Int) {
        guard seat == .left || seat == .right else { return }
        let oldC = currentCount(for: seat)
        guard reboundCount > oldC, reboundCount <= 20 else { return }
        var remainingGain = reboundCount - oldC
        setCurrentCount(reboundCount, for: seat)

        if let tx = activeTx(for: seat), tx.resolvedVec == nil {
            if tx.size <= remainingGain {
                remainingGain -= tx.size
                setActiveTx(nil, for: seat)
            } else {
                let shrunk = AtomicPendingTx(
                    player: tx.player,
                    cBefore: tx.cBefore,
                    cAfter: min(20, tx.cAfter + remainingGain),
                    size: tx.size - remainingGain,
                    singleTurnGuaranteed: false,
                    prevMove: tx.prevMove,
                    resolvedVec: nil
                )
                setActiveTx(shrunk, for: seat)
                remainingGain = 0
            }
        }

        if remainingGain > 0 {
            var nextTxs: [AtomicPendingTx] = []
            nextTxs.reserveCapacity(unresolvedTxs.count)
            for tx in unresolvedTxs.reversed() {
                if remainingGain > 0, tx.player == seat, tx.resolvedVec == nil {
                    if tx.size <= remainingGain {
                        remainingGain -= tx.size
                        continue
                    } else {
                        nextTxs.append(AtomicPendingTx(
                            player: tx.player,
                            cBefore: tx.cBefore,
                            cAfter: min(20, tx.cAfter + remainingGain),
                            size: tx.size - remainingGain,
                            singleTurnGuaranteed: false,
                            prevMove: nil,
                            resolvedVec: nil
                        ))
                        remainingGain = 0
                        continue
                    }
                }
                nextTxs.append(tx)
            }
            unresolvedTxs = nextTxs.reversed()
        }
    }

    func unresolvedMissingCount(for seat: PlayerSeat) -> Int {
        unresolvedTxs
            .filter { $0.player == seat && $0.resolvedVec == nil }
            .reduce(0) { $0 + $1.size }
    }

    /// Reclaims a previously obscured opponent table play once clearly recognized on a later frame,
    /// deducting it from `wPool`, reconciling `unresolvedTxs`, and marking the committed badge key.
    @discardableResult
    func reclaimUnresolvedPlay(seat: PlayerSeat, cards: [CardRank]) -> Bool {
        guard (seat == .left || seat == .right), !cards.isEmpty else { return false }
        let vec = AtomicCardAlgebra.vecFromRanks(cards)
        guard AtomicCardAlgebra.vecLe(vec, wPool) else { return false }
        wPool = AtomicCardAlgebra.vecSub(wPool, vec)
        if let sig = AtomicCardAlgebra.classifyMove(vec) {
            lastTableMoveSeat = seat
            lastTableMoveSig = sig
        }

        if let exactIdx = unresolvedTxs.firstIndex(where: {
            $0.player == seat && $0.resolvedVec == nil && $0.size == cards.count
        }) {
            let tx = unresolvedTxs.remove(at: exactIdx)
            committedKeys.insert(AtomicCommittedKey(player: seat, cBefore: tx.cBefore, cAfter: tx.cAfter))
            return true
        }

        var remaining = cards.count
        var nextTxs: [AtomicPendingTx] = []
        nextTxs.reserveCapacity(unresolvedTxs.count)
        for tx in unresolvedTxs {
            if remaining > 0, tx.player == seat, tx.resolvedVec == nil {
                if tx.size <= remaining {
                    remaining -= tx.size
                    committedKeys.insert(AtomicCommittedKey(player: seat, cBefore: tx.cBefore, cAfter: tx.cAfter))
                } else {
                    let shrunk = AtomicPendingTx(
                        player: tx.player,
                        cBefore: tx.cBefore - remaining,
                        cAfter: tx.cAfter,
                        size: tx.size - remaining,
                        singleTurnGuaranteed: false,
                        prevMove: nil,
                        resolvedVec: nil
                    )
                    nextTxs.append(shrunk)
                    remaining = 0
                }
            } else {
                nextTxs.append(tx)
            }
        }
        unresolvedTxs = nextTxs
        return true
    }

    func resolveUniqueHiddenPlays() -> [(seat: PlayerSeat, cards: [CardRank], theorem: String)] {
        let deduced = tryExactUniqueDeduction()
        return deduced
    }

    /// Processes a single snapshot frame with monotonic badge filtering, same-frame dual-seat ordering,
    /// zero-delay legal-move commitment, and exact Theorems 1-3 unique deduction.
    @discardableResult
    func observeFrame(
        ts: Double,
        cLeft: Int?,
        cRight: Int?,
        tableLeft: [Int]?,
        tableRight: [Int]?,
        myPlayedSig: MoveSignature? = nil,
        autoSolveHidden: Bool = true
    ) -> AtomicLedgerFrameOutcome {
        let dt = lastFrameTs > 0 ? max(0.0, ts - lastFrameTs) : 0.0
        lastFrameTs = ts
        let singleTurn = (dt <= 1.5)

        if let myPlayedSig {
            lastTableMoveSeat = .selfSeat
            lastTableMoveSig = myPlayedSig
        }

        // Order dual-seat simultaneous observations so the weaker lead move precedes the stronger counter move.
        var seatOrder: [PlayerSeat] = [.left, .right]
        if let tl = tableLeft, let tr = tableRight,
           let sigL = AtomicCardAlgebra.classifyMove(tl),
           let sigR = AtomicCardAlgebra.classifyMove(tr),
           AtomicCardAlgebra.canBeat(sigL, over: sigR),
           !AtomicCardAlgebra.canBeat(sigR, over: sigL) {
            seatOrder = [.right, .left]
        }

        var committedPlays: [(seat: PlayerSeat, cards: [CardRank], key: AtomicCommittedKey)] = []
        var didMutate = false
        var dirtyVisible = false

        for seat in seatOrder {
            let obsC = (seat == .left ? cLeft : cRight) ?? currentCount(for: seat)
            let oldC = currentCount(for: seat)
            if obsC > oldC || obsC < 0 {
                // Ignore upward badge OCR bounce within the same round.
                continue
            }

            if obsC < oldC {
                if let prevTx = activeTx(for: seat), prevTx.resolvedVec == nil {
                    unresolvedTxs.append(prevTx)
                }
                let key = AtomicCommittedKey(player: seat, cBefore: oldC, cAfter: obsC)
                if !committedKeys.contains(key) {
                    let prevSig = (lastTableMoveSeat != nil && lastTableMoveSeat != seat && unresolvedTxs.isEmpty) ? lastTableMoveSig : nil
                    setActiveTx(
                        AtomicPendingTx(
                            player: seat,
                            cBefore: oldC,
                            cAfter: obsC,
                            size: oldC - obsC,
                            singleTurnGuaranteed: singleTurn && unresolvedTxs.isEmpty,
                            prevMove: prevSig,
                            resolvedVec: nil
                        ),
                        for: seat
                    )
                }
                setCurrentCount(obsC, for: seat)
            }

            let obsTbl = (seat == .left ? tableLeft : tableRight)
            if var tx = activeTx(for: seat), tx.resolvedVec == nil, let tbl = obsTbl {
                if AtomicCardAlgebra.vecSum(tbl) == tx.size && AtomicCardAlgebra.vecLe(tbl, wPool),
                   let sig = AtomicCardAlgebra.classifyMove(tbl) {
                    wPool = AtomicCardAlgebra.vecSub(wPool, tbl)
                    tx.resolvedVec = tbl
                    let committedKey = AtomicCommittedKey(player: seat, cBefore: tx.cBefore, cAfter: tx.cAfter)
                    committedKeys.insert(committedKey)
                    setActiveTx(nil, for: seat)
                    lastTableMoveSeat = seat
                    lastTableMoveSig = sig
                    committedPlays.append((seat: seat, cards: AtomicCardAlgebra.ranksFromVec(tbl), key: committedKey))
                    didMutate = true
                } else {
                    dirtyVisible = true
                }
            } else if let tx = activeTx(for: seat), tx.resolvedVec == nil, obsTbl == nil, dt > 1.0 {
                unresolvedTxs.append(tx)
                setActiveTx(nil, for: seat)
            }
        }

        let deduced = (autoSolveHidden && !dirtyVisible) ? tryExactUniqueDeduction() : []
        if !deduced.isEmpty {
            didMutate = true
        }
        return AtomicLedgerFrameOutcome(
            committedPlays: committedPlays,
            uniquelyDeducedPlays: deduced,
            didMutatePool: didMutate,
            audit: audit()
        )
    }

    /// Synchronizes an external deduction (manual quick -1 or exclusion engine) into wPool without violating W >= 0.
    @discardableResult
    func applyExternalDeduction(cards: [CardRank]) -> Bool {
        let vec = AtomicCardAlgebra.vecFromRanks(cards)
        guard AtomicCardAlgebra.vecLe(vec, wPool) else { return false }
        wPool = AtomicCardAlgebra.vecSub(wPool, vec)
        return true
    }

    /// Synchronizes an opponent table play recognized while that seat's badge was nil:
    /// deducts from wPool, advances that seat's expected badge baseline, and commits the key so
    /// subsequent frames when the badge recovers will not double-deduct the same play.
    @discardableResult
    func recordExternalTablePlay(seat: PlayerSeat, cards: [CardRank]) -> Bool {
        guard seat == .left || seat == .right, !cards.isEmpty else { return false }
        let vec = AtomicCardAlgebra.vecFromRanks(cards)
        guard AtomicCardAlgebra.vecLe(vec, wPool) else { return false }
        wPool = AtomicCardAlgebra.vecSub(wPool, vec)

        let oldC = currentCount(for: seat)
        let newC = max(0, oldC - cards.count)
        setCurrentCount(newC, for: seat)
        committedKeys.insert(AtomicCommittedKey(player: seat, cBefore: oldC, cAfter: newC))
        if let sig = AtomicCardAlgebra.classifyMove(vec) {
            lastTableMoveSeat = seat
            lastTableMoveSig = sig
        }
        if let tx = activeTx(for: seat), tx.size <= cards.count {
            setActiveTx(nil, for: seat)
        }
        return true
    }

    func audit() -> AtomicLedgerAudit {
        let cOut = leftCount + rightCount
        let poolSum = AtomicCardAlgebra.vecSum(wPool)
        let delta = poolSum - cOut
        let status: String
        if delta == 0 {
            status = "EXACT"
        } else if delta > 0 {
            status = "漏\(delta)张"
        } else {
            status = "多扣\(-delta)张"
        }
        return AtomicLedgerAudit(
            pool: wPool,
            poolMap: AtomicCardAlgebra.mapFromVec(wPool),
            outsideTrueTotal: cOut,
            poolTotal: poolSum,
            missingDelta: delta,
            statusText: status
        )
    }

    private func tryExactUniqueDeduction() -> [(seat: PlayerSeat, cards: [CardRank], theorem: String)] {
        let cOut = leftCount + rightCount
        let delta = AtomicCardAlgebra.vecSum(wPool) - cOut
        guard delta > 0 else { return [] }

        // Theorem 1: Both opponents finished (cOut == 0) -> entire remaining pool was played.
        if cOut == 0 {
            let cards = AtomicCardAlgebra.ranksFromVec(wPool)
            wPool = [Int](repeating: 0, count: 15)
            unresolvedTxs.removeAll()
            activeLeftTx = nil
            activeRightTx = nil
            return cards.isEmpty ? [] : [(seat: .right, cards: cards, theorem: "定理1(残局清零)")]
        }

        // Theorem 2: Only one non-zero rank remains in W -> all delta cards must be that rank.
        let nonzero = wPool.enumerated().filter { $0.element > 0 }
        if nonzero.count == 1, let only = nonzero.first, only.element >= delta {
            wPool[only.offset] -= delta
            let rank = CardRank.allCases[only.offset]
            let cards = Array(repeating: rank, count: delta)
            unresolvedTxs.removeAll()
            activeLeftTx = nil
            activeRightTx = nil
            return [(seat: .left, cards: cards, theorem: "定理2(单花色池)")]
        }

        // Theorem 3: Exactly 1 single-turn unresolved transaction whose unique legal candidate in W matches delta.
        var pendingAll = unresolvedTxs
        if let txL = activeLeftTx, txL.resolvedVec == nil { pendingAll.append(txL) }
        if let txR = activeRightTx, txR.resolvedVec == nil { pendingAll.append(txR) }

        if pendingAll.count == 1, let tx = pendingAll.first, tx.singleTurnGuaranteed,
           tx.size == delta, (1...4).contains(tx.size) {
            let cands = Self.enumerateLegalCandidates(wPool: wPool, count: tx.size, prev: tx.prevMove)
            if cands.count == 1, let sol = cands.first {
                wPool = AtomicCardAlgebra.vecSub(wPool, sol)
                let key = AtomicCommittedKey(player: tx.player, cBefore: tx.cBefore, cAfter: tx.cAfter)
                committedKeys.insert(key)
                unresolvedTxs.removeAll()
                setActiveTx(nil, for: tx.player)
                if let sigSol = AtomicCardAlgebra.classifyMove(sol) {
                    lastTableMoveSeat = tx.player
                    lastTableMoveSig = sigSol
                }
                return [(seat: tx.player, cards: AtomicCardAlgebra.ranksFromVec(sol), theorem: "定理3(唯一合法解)")]
            }
        }
        return []
    }

    static func enumerateLegalCandidates(wPool: [Int], count m: Int, prev: MoveSignature?) -> [[Int]] {
        var cands: [[Int]] = []
        switch m {
        case 1:
            for i in 0..<15 where wPool[i] >= 1 {
                var v = [Int](repeating: 0, count: 15)
                v[i] = 1
                let sig = MoveSignature(kind: .single, mainPower: AtomicCardAlgebra.powerTable[i], length: 1)
                if AtomicCardAlgebra.canBeat(sig, over: prev) {
                    cands.append(v)
                    if cands.count > 1 { return cands }
                }
            }
        case 2:
            if wPool[0] >= 1 && wPool[1] >= 1 {
                var v = [Int](repeating: 0, count: 15)
                v[0] = 1
                v[1] = 1
                cands.append(v)
                if cands.count > 1 { return cands }
            }
            for i in 2..<15 where wPool[i] >= 2 {
                var v = [Int](repeating: 0, count: 15)
                v[i] = 2
                let sig = MoveSignature(kind: .pair, mainPower: AtomicCardAlgebra.powerTable[i], length: 2)
                if AtomicCardAlgebra.canBeat(sig, over: prev) {
                    cands.append(v)
                    if cands.count > 1 { return cands }
                }
            }
        case 3:
            for i in 2..<15 where wPool[i] >= 3 {
                var v = [Int](repeating: 0, count: 15)
                v[i] = 3
                let sig = MoveSignature(kind: .triple, mainPower: AtomicCardAlgebra.powerTable[i], length: 3)
                if AtomicCardAlgebra.canBeat(sig, over: prev) {
                    cands.append(v)
                    if cands.count > 1 { return cands }
                }
            }
        case 4:
            for i in 2..<15 {
                if wPool[i] >= 4 {
                    var v = [Int](repeating: 0, count: 15)
                    v[i] = 4
                    let sig = MoveSignature(kind: .bomb, mainPower: AtomicCardAlgebra.powerTable[i], length: 4)
                    if AtomicCardAlgebra.canBeat(sig, over: prev) {
                        cands.append(v)
                        if cands.count > 1 { return cands }
                    }
                }
                if wPool[i] >= 3 {
                    for k in 0..<15 where k != i && wPool[k] >= 1 {
                        var v = [Int](repeating: 0, count: 15)
                        v[i] = 3
                        v[k] = 1
                        let sig = MoveSignature(kind: .triple1, mainPower: AtomicCardAlgebra.powerTable[i], length: 4)
                        if AtomicCardAlgebra.canBeat(sig, over: prev) {
                            cands.append(v)
                            if cands.count > 1 { return cands }
                        }
                    }
                }
            }
        default:
            break
        }
        return cands
    }
}
