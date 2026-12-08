//
// GameTrackerState.swift
// DoudizhuCounterCore (Alpha v0.4.0 - Complete round lifecycle, history archive & strict 5-view 54-card conservation)
//
import Combine
import Foundation

enum CountingViewMode: String, CaseIterable, Identifiable {
    case unknownOutsideHand = "排除己方手牌后的未知牌"
    case unplayedTotal = "全牌库尚未打出的牌"
    var id: String { rawValue }

    var shortBadge: String {
        switch self {
        case .unknownOutsideHand: return "未知牌(不含己方)"
        case .unplayedTotal: return "全桌未出"
        }
    }
}

enum GamePhase: String {
    case waiting = "待开局"
    case dealing = "发牌/确认手牌"
    case kittyPending = "待落底牌"
    case playing = "对局中"
    case settlement = "已结算"
}

struct AnomalyLogItem: Identifiable {
    let id = UUID()
    let kind: String
    let detail: String
    let timestamp = Date()
}

struct RoundArchiveEntry: Identifiable, Codable, Sendable {
    let id: UUID
    let roundSequence: Int
    let roundId: String
    let startedAt: Date
    let endedAt: Date
    let endReason: String
    let playedTotal: Int
    let knownHandTotal: Int
    let unknownOutsideHandTotal: Int
    let confirmedEventCount: Int
    let viewModeRaw: String
}

struct PiPColumnItem: Equatable {
    let rank: CardRank
    let display: String
    let count: Int
}

struct PiPPayload: Equatable {
    let roundId: String
    let mode: CountingViewMode
    let targetAspect: String
    let totalCount: Int
    let columns: [PiPColumnItem]
}

@MainActor
final class GameTrackerState: ObservableObject {
    @Published private(set) var roundSequence: Int = 1
    @Published private(set) var roundId: String
    @Published private(set) var roundStartedAt: Date = Date()
    @Published private(set) var roundHistory: [RoundArchiveEntry] = []
    @Published private(set) var phase: GamePhase = .waiting
    @Published private(set) var landlord: PlayerSeat?
    @Published private(set) var knownHand: [CardRank: Int] = CardRank.emptyCountMap()
    @Published private(set) var publicKitty: [CardRank] = []
    @Published private(set) var playedCards: [CardRank: Int] = CardRank.emptyCountMap()
    @Published private(set) var anomalies: [AnomalyLogItem] = []
    @Published private(set) var lastRestoredSessionNotice: String?
    @Published private(set) var canUndoManualChange: Bool = false
    @Published private(set) var initialHandLocked: Bool = false
    @Published private(set) var unknownOutsideHandCeiling: Int? = nil
    @Published private(set) var playHistory: [DouZeroPlayRecord] = []
    @Published private(set) var lastValidPlay: DouZeroPlayRecord? = nil
    @Published private(set) var activeCatalogEntry: GameCatalogEntry = GameCatalogStore.classicDoudizhuFallback
    @Published private(set) var currentLevelRank: CardRank = .two
    @Published private(set) var extraWildcardsRemaining: Int = 0
    @Published var viewMode: CountingViewMode = .unknownOutsideHand

    private(set) var hasSelfHand = false
    private var kittyMerged = false
    private var confirmedEventIds: Set<String> = []
    private var activePlay: HandPlay?
    private var activePlayer: PlayerSeat?
    private var consecutivePasses = 0
    private var manualUndoStack: [(rank: CardRank, deltaPlayed: Int)] = []
    let confidenceThreshold: Double = 0.60

    init(roundId: String = UUID().uuidString, catalogEntry: GameCatalogEntry = GameCatalogStore.classicDoudizhuFallback) {
        self.roundId = roundId
        self.activeCatalogEntry = catalogEntry
        self.extraWildcardsRemaining = catalogEntry.extraWildcardCount
    }

    func configure(catalogEntry: GameCatalogEntry, archiveReason: String? = nil) {
        activeCatalogEntry = catalogEntry
        startNewRound(archiveReason: archiveReason ?? "切换玩法 \(catalogEntry.name)")
    }

    func setLevelRank(_ rank: CardRank) {
        guard rank != .bigJoker && rank != .smallJoker else { return }
        currentLevelRank = rank
    }

    var standardRankDeckTotal: Int {
        CardRank.allCases.reduce(0) { $0 + activeCatalogEntry.maxCount(for: $1) }
    }

    var fengRenPeiRemaining: Int {
        guard activeCatalogEntry.specialRules.hasFengRenPei else { return 0 }
        return min(2, unknownOutsideHand[currentLevelRank] ?? 0)
    }

    /// 口径 4: 全桌尚未打出的牌（总牌库标准点数上限 - 已打出）
    var unplayedTotal: [CardRank: Int] {
        var result = CardRank.emptyCountMap()
        for rank in CardRank.allCases {
            let cap = activeCatalogEntry.maxCount(for: rank)
            result[rank] = max(0, cap - (playedCards[rank] ?? 0))
        }
        return result
    }

    /// 口径 5: 排除已知己方手牌后的未知牌（全桌未出 - 已知己方手牌）
    var unknownOutsideHand: [CardRank: Int] {
        let unplayed = unplayedTotal
        var result = CardRank.emptyCountMap()
        for rank in CardRank.allCases {
            result[rank] = max(0, (unplayed[rank] ?? 0) - (knownHand[rank] ?? 0))
        }
        return result
    }

    var activeDisplayCounts: [CardRank: Int] {
        viewMode == .unknownOutsideHand ? unknownOutsideHand : unplayedTotal
    }

    var activeTotalRemaining: Int {
        activeDisplayCounts.values.reduce(0, +)
    }

    var knownHandTotal: Int { knownHand.values.reduce(0, +) }
    var playedCardsTotal: Int { playedCards.values.reduce(0, +) }
    var unplayedTotalCount: Int { unplayedTotal.values.reduce(0, +) }
    var unknownOutsideHandTotal: Int { unknownOutsideHand.values.reduce(0, +) }
    var confirmedEventCount: Int { confirmedEventIds.count }
    var isKittyMerged: Bool { kittyMerged }

    var isStandardInitialDeck: Bool {
        playedCardsTotal == 0
            && knownHandTotal == 0
            && publicKitty.isEmpty
            && extraWildcardsRemaining == activeCatalogEntry.extraWildcardCount
            && unplayedTotal == activeCatalogEntry.initialCountMap()
            && verifyFiveViewConservation()
    }

    var fiveViewSnapshotText: String {
        "手牌\(knownHandTotal)|底牌\(publicKitty.count)|已出\(playedCardsTotal)|全桌未出\(unplayedTotalCount)|未知\(unknownOutsideHandTotal)"
    }

    func verifyFiveViewConservation() -> Bool {
        let unp = unplayedTotal
        let unk = unknownOutsideHand
        for rank in CardRank.allCases {
            let cap = activeCatalogEntry.maxCount(for: rank)
            let k = knownHand[rank] ?? 0
            let p = playedCards[rank] ?? 0
            let u1 = unp[rank] ?? -1
            let u2 = unk[rank] ?? -1
            if p < 0 || k < 0 || p + k > cap { return false }
            if u1 != cap - p { return false }
            if u2 != u1 - k { return false }
        }
        let targetStdTotal = standardRankDeckTotal
        return (unplayedTotalCount + playedCardsTotal == targetStdTotal)
            && (unknownOutsideHandTotal + knownHandTotal + playedCardsTotal == targetStdTotal)
            && (targetStdTotal + extraWildcardsRemaining == activeCatalogEntry.totalCards)
    }

    private func tightenUnknownCeiling() {
        let current = unknownOutsideHandTotal
        if let ceiling = unknownOutsideHandCeiling {
            unknownOutsideHandCeiling = min(ceiling, current)
        } else if initialHandLocked || hasSelfHand {
            unknownOutsideHandCeiling = current
        }
    }

    @discardableResult
    func setSelfHand(_ cards: [CardRank]) -> Bool {
        let maxHand = activeCatalogEntry.effectiveMaxSelfHandCount
        guard cards.count <= maxHand else {
            anomalies.append(AnomalyLogItem(kind: "self_hand_limit", detail: "己方手牌总数不能超过 \(maxHand) 张"))
            return false
        }
        var next = CardRank.emptyCountMap()
        let unplayed = unplayedTotal
        for card in cards {
            next[card, default: 0] += 1
            if (next[card] ?? 0) > (unplayed[card] ?? 0) {
                anomalies.append(AnomalyLogItem(kind: "self_hand_overflow", detail: "\(card.displayTitle) 超出未出总数"))
                return false
            }
        }

        if !hasSelfHand {
            knownHand = next
            hasSelfHand = true
            let initHandTarget = activeCatalogEntry.handSizePerPlayer ?? 17
            if cards.count == initHandTarget || cards.count == maxHand {
                initialHandLocked = true
            }
            unknownOutsideHandCeiling = unknownOutsideHandTotal
            if phase == .waiting { phase = .dealing }
            return true
        }

        // Same-round update: a strict subset reduction must atomically transfer delta into playedCards,
        // never silently dropping cards back into unknownOutsideHand.
        var removedCountMap = CardRank.emptyCountMap()
        var addedCount = 0
        var removedCount = 0
        for rank in CardRank.allCases {
            let prev = knownHand[rank] ?? 0
            let curr = next[rank] ?? 0
            if curr > prev {
                addedCount += (curr - prev)
            } else if prev > curr {
                let diff = prev - curr
                removedCountMap[rank] = diff
                removedCount += diff
            }
        }

        if addedCount == 0 && removedCount == 0 {
            return true
        }
        guard addedCount == 0 else {
            anomalies.append(AnomalyLogItem(kind: "unknown_outside_increase_blocked", detail: "局中手牌同步含未登记新增牌，已拦截以防未知牌异常上涨"))
            return false
        }

        let beforeUnknown = unknownOutsideHandTotal
        for (rank, count) in removedCountMap where count > 0 {
            knownHand[rank, default: 0] -= count
            playedCards[rank, default: 0] += count
        }
        if unknownOutsideHandTotal > beforeUnknown || unknownOutsideHandTotal > (unknownOutsideHandCeiling ?? standardRankDeckTotal) {
            for (rank, count) in removedCountMap where count > 0 {
                knownHand[rank, default: 0] += count
                playedCards[rank, default: 0] -= count
            }
            anomalies.append(AnomalyLogItem(kind: "unknown_outside_increase_blocked", detail: "未知牌单调不增保护拦截"))
            return false
        }
        phase = .playing
        tightenUnknownCeiling()
        return true
    }

    @discardableResult
    func setPublicKitty(_ cards: [CardRank], landlord: PlayerSeat, mergeIntoSelfHand: Bool = false) -> Bool {
        guard cards.count == 3 else {
            anomalies.append(AnomalyLogItem(kind: "kitty_invalid_len", detail: "底牌必须为 3 张"))
            return false
        }
        var kittyCounts = CardRank.emptyCountMap()
        for c in cards { kittyCounts[c, default: 0] += 1 }
        let unplayed = unplayedTotal
        for (rank, count) in kittyCounts where count > rank.initialCount {
            anomalies.append(AnomalyLogItem(kind: "kitty_invalid_count", detail: "底牌数量非法"))
            return false
        }

        if landlord == .selfSeat && mergeIntoSelfHand && !kittyMerged {
            guard knownHandTotal + 3 <= 20 else {
                anomalies.append(AnomalyLogItem(kind: "kitty_overflow", detail: "合并底牌后超过 20 张"))
                return false
            }
            for (rank, count) in kittyCounts where (knownHand[rank] ?? 0) + count > (unplayed[rank] ?? 0) {
                anomalies.append(AnomalyLogItem(kind: "kitty_overflow", detail: "合并底牌超出未出总数"))
                return false
            }
            for (rank, count) in kittyCounts where count > 0 {
                knownHand[rank, default: 0] += count
            }
            kittyMerged = true
            hasSelfHand = true
        } else if landlord != .selfSeat && hasSelfHand && confirmedEventIds.isEmpty {
            for (rank, count) in kittyCounts where (knownHand[rank] ?? 0) + count > (unplayed[rank] ?? 0) {
                anomalies.append(AnomalyLogItem(kind: "kitty_conflict", detail: "对手底牌与己方手牌冲突"))
                return false
            }
        }
        self.landlord = landlord
        self.publicKitty = cards
        if phase == .waiting || phase == .dealing { phase = .playing }
        tightenUnknownCeiling()
        return true
    }

    /// Locks round landlord seat cleanly for Rule 5 & identity display without altering card counts.
    func setLockedLandlordIfNeeded(_ seat: PlayerSeat) {
        if landlord == nil {
            landlord = seat
        }
    }

    /// Locks the visible 3 public kitty cards cleanly for Rule 5 & DouZero state export without altering hand or played counts.
    func setLockedPublicKittyMetadata(_ cards: [CardRank]) {
        guard cards.count == 3, publicKitty.isEmpty else { return }
        publicKitty = cards
    }

    @discardableResult
    func mergeLandlordKittyFromHandGrowth(addedKitty: [CardRank]) -> Bool {
        guard playedCardsTotal == 0,
              knownHandTotal == 17,
              addedKitty.count == 3,
              !kittyMerged else {
            return false
        }
        let ok = setPublicKitty(addedKitty, landlord: .selfSeat, mergeIntoSelfHand: true)
        if ok {
            initialHandLocked = true
            tightenUnknownCeiling()
        }
        return ok
    }

    /// Smoothly merges 1-3 newly revealed landlord kitty cards (e.g. 17 -> 20) or missed opening cards (e.g. 18 -> 20)
    /// from unknownOutsideHand into knownHand when no plays have happened yet.
    @discardableResult
    func mergeOpeningHandGrowth(addedCards: [CardRank]) -> Bool {
        guard playedCardsTotal == 0,
              (15...19).contains(knownHandTotal),
              (1...3).contains(addedCards.count),
              knownHandTotal + addedCards.count <= 20 else {
            return false
        }
        if knownHandTotal == 17 && addedCards.count == 3 && !kittyMerged {
            return mergeLandlordKittyFromHandGrowth(addedKitty: addedCards)
        }
        var addMap = CardRank.emptyCountMap()
        for c in addedCards { addMap[c, default: 0] += 1 }
        let unplayed = unplayedTotal
        for (rank, addC) in addMap where addC > 0 {
            if (knownHand[rank] ?? 0) + addC > (unplayed[rank] ?? 0) {
                anomalies.append(AnomalyLogItem(kind: "opening_growth_overflow", detail: "开局手牌补齐超出未出总数"))
                return false
            }
        }
        for (rank, addC) in addMap where addC > 0 {
            knownHand[rank, default: 0] += addC
        }
        hasSelfHand = true
        if knownHandTotal == 20 {
            landlord = .selfSeat
            kittyMerged = true
            initialHandLocked = true
        }
        if phase == .waiting { phase = .dealing }
        tightenUnknownCeiling()
        return true
    }

    /// Handles landlord taking the 3 kitty cards and playing cards in the gap before the next screenshot.
    @discardableResult
    func mergeKittyAndSelfHandReduction(addedKitty: [CardRank], removed: [CardRank], eventId: String) -> Bool {
        guard !confirmedEventIds.contains(eventId) else { return true }
        guard playedCardsTotal == 0,
              knownHandTotal == 17,
              (1...3).contains(addedKitty.count),
              !removed.isEmpty,
              !kittyMerged else {
            return false
        }
        var addMap = CardRank.emptyCountMap()
        for c in addedKitty { addMap[c, default: 0] += 1 }
        var remMap = CardRank.emptyCountMap()
        for c in removed { remMap[c, default: 0] += 1 }

        let unplayed = unplayedTotal
        for (rank, addC) in addMap where addC > 0 {
            if (knownHand[rank] ?? 0) + addC > (unplayed[rank] ?? 0) {
                anomalies.append(AnomalyLogItem(kind: "kitty_overflow", detail: "合并底牌并出牌超出未出总数"))
                return false
            }
        }
        for (rank, remC) in remMap where remC > 0 {
            if remC > (knownHand[rank] ?? 0) + (addMap[rank] ?? 0) {
                anomalies.append(AnomalyLogItem(kind: "hand_sync_overflow", detail: "底牌后手牌扣减数量不足"))
                return false
            }
        }

        let newHandTotal = knownHandTotal + addedKitty.count - removed.count
        guard (0...20).contains(newHandTotal) else { return false }

        for (rank, addC) in addMap where addC > 0 {
            knownHand[rank, default: 0] += addC
        }
        for (rank, remC) in remMap where remC > 0 {
            knownHand[rank, default: 0] -= remC
            playedCards[rank, default: 0] += remC
        }
        landlord = .selfSeat
        kittyMerged = true
        initialHandLocked = true
        confirmedEventIds.insert(eventId)
        appendPlayHistory(seat: .selfSeat, cards: removed)
        phase = .playing
        tightenUnknownCeiling()
        return true
    }

    /// Reconciles cards that disappeared from self hand across missed intermediate frames
    /// without double-counting against unknownOutsideHand.
    @discardableResult
    func syncSelfHandReduction(removed: [CardRank], eventId: String) -> Bool {
        guard !confirmedEventIds.contains(eventId) else { return true }
        guard !removed.isEmpty else { return true }
        var needed = CardRank.emptyCountMap()
        for c in removed { needed[c, default: 0] += 1 }
        let unplayed = unplayedTotal
        for (rank, count) in needed where count > 0 {
            if count > (knownHand[rank] ?? 0) || count > (unplayed[rank] ?? 0) {
                anomalies.append(AnomalyLogItem(kind: "hand_sync_overflow", detail: "手牌同步扣减失败：\(rank.displayTitle) 数量不足"))
                return false
            }
        }
        let beforeUnknown = unknownOutsideHandTotal
        let beforeUnknownMap = unknownOutsideHand
        for (rank, count) in needed where count > 0 {
            knownHand[rank, default: 0] -= count
            playedCards[rank, default: 0] += count
        }
        if unknownOutsideHandTotal > beforeUnknown
            || unknownOutsideHandTotal > (unknownOutsideHandCeiling ?? standardRankDeckTotal)
            || unknownOutsideHand != beforeUnknownMap {
            for (rank, count) in needed where count > 0 {
                knownHand[rank, default: 0] += count
                playedCards[rank, default: 0] -= count
            }
            anomalies.append(AnomalyLogItem(kind: "unknown_outside_increase_blocked", detail: "手牌扣减后未知牌单调性异常，已回滚"))
            return false
        }
        confirmedEventIds.insert(eventId)
        appendPlayHistory(seat: .selfSeat, cards: removed)
        phase = .playing
        tightenUnknownCeiling()
        return true
    }

    /// A4: Atomically rolls back a tentative self-hand healing deduction when subsequent frames restore the temporarily occluded cards.
    @discardableResult
    func rollbackPendingSelfHandReduction(eventId: String, removed: [CardRank]) -> Bool {
        guard confirmedEventIds.contains(eventId), !removed.isEmpty else { return false }
        var toRestore = CardRank.emptyCountMap()
        for c in removed { toRestore[c, default: 0] += 1 }
        for (rank, count) in toRestore where count > 0 {
            guard (playedCards[rank] ?? 0) >= count,
                  knownHandTotal + removed.count <= activeCatalogEntry.effectiveMaxSelfHandCount,
                  (knownHand[rank] ?? 0) + count <= activeCatalogEntry.maxCount(for: rank) else {
                return false
            }
        }
        let beforeUnknown = unknownOutsideHand
        for (rank, count) in toRestore where count > 0 {
            playedCards[rank, default: 0] -= count
            knownHand[rank, default: 0] += count
        }
        guard unknownOutsideHand == beforeUnknown, verifyFiveViewConservation() else {
            for (rank, count) in toRestore where count > 0 {
                playedCards[rank, default: 0] += count
                knownHand[rank, default: 0] -= count
            }
            return false
        }
        confirmedEventIds.remove(eventId)
        let targetCards = removed.sorted { $0.power > $1.power }
        if let idx = playHistory.lastIndex(where: { $0.seat == .selfSeat && $0.cards == targetCards }) {
            playHistory.remove(at: idx)
            playHistory = playHistory.enumerated().map { offset, rec in
                DouZeroPlayRecord(seq: offset + 1, seat: rec.seat, cards: rec.cards, timestamp: rec.timestamp)
            }
            lastValidPlay = playHistory.last
        }
        if let last = lastValidPlay {
            activePlayer = last.seat
            activePlay = DoudizhuRules.classify(last.cards)
        } else {
            activePlayer = nil
            activePlay = nil
        }
        consecutivePasses = 0
        return true
    }

    /// v0.9.6 时序校正：把末尾 `count` 手（排除法/账本唯一解补扣的前序漏拍）整体前插到它前面紧邻的
    /// `beforePrecedingCount` 手（本帧桌面新登记出牌）之前，并重排 seq、刷新 last_move。
    func moveTrailingPlays(count trailing: Int, beforePrecedingCount current: Int) {
        let n = playHistory.count
        guard trailing > 0, current > 0, trailing + current <= n else { return }
        let start = n - trailing - current
        let currentBlock = Array(playHistory[start..<(start + current)])
        let trailingBlock = Array(playHistory[(start + current)..<n])
        let reordered = Array(playHistory[0..<start]) + trailingBlock + currentBlock
        playHistory = reordered.enumerated().map { offset, rec in
            DouZeroPlayRecord(seq: offset + 1, seat: rec.seat, cards: rec.cards, timestamp: rec.timestamp)
        }
        lastValidPlay = playHistory.last
        activePlayer = lastValidPlay?.seat
        activePlay = lastValidPlay.flatMap { DoudizhuRules.classify($0.cards) }
    }

    /// Ensures the last two playHistory entries follow valid counter-clockwise / beat order when registered in the same frame.
    func reorderLastTwoPlaysIfNeeded(firstSeat: PlayerSeat, secondSeat: PlayerSeat) {
        guard playHistory.count >= 2 else { return }
        let idxA = playHistory.count - 2
        let idxB = playHistory.count - 1
        let a = playHistory[idxA]
        let b = playHistory[idxB]
        guard a.seat == secondSeat && b.seat == firstSeat else { return }
        playHistory[idxA] = DouZeroPlayRecord(seq: idxA + 1, seat: b.seat, cards: b.cards, timestamp: b.timestamp)
        playHistory[idxB] = DouZeroPlayRecord(seq: idxB + 1, seat: a.seat, cards: a.cards, timestamp: a.timestamp)
        lastValidPlay = playHistory.last
        activePlayer = lastValidPlay?.seat
        if let lastCards = lastValidPlay?.cards {
            activePlay = DoudizhuRules.classify(lastCards)
        }
    }

    @discardableResult
    func recordPlay(
        eventId: String,
        player: PlayerSeat,
        cards: [CardRank],
        confidence: Double?,
        enforceBeatRule: Bool = true,
        deductFromSelfHand: Bool = true
    ) -> Bool {
        guard !confirmedEventIds.contains(eventId) else { return true }
        if let conf = confidence, (!conf.isFinite || conf < confidenceThreshold) {
            anomalies.append(AnomalyLogItem(kind: "low_confidence", detail: "置信度不足 (\(conf))，已拦截自动扣牌"))
            return false
        }
        let classifiedPlay = DoudizhuRules.classify(cards)
        if activeCatalogEntry.isClassicDouZeroDoudizhu {
            guard let play = classifiedPlay else {
                anomalies.append(AnomalyLogItem(kind: "invalid_hand", detail: "非法牌型，已拦截"))
                return false
            }
            if enforceBeatRule, let target = activePlay, let leader = activePlayer, leader != player {
                guard DoudizhuRules.canBeat(play, target: target) else {
                    anomalies.append(AnomalyLogItem(kind: "cannot_beat", detail: "出牌压不过当前桌面牌"))
                    return false
                }
            }
        } else if cards.isEmpty {
            anomalies.append(AnomalyLogItem(kind: "invalid_hand", detail: "出牌为空，已拦截"))
            return false
        }
        let play = classifiedPlay
        var needed = CardRank.emptyCountMap()
        for c in cards { needed[c, default: 0] += 1 }
        let unplayed = unplayedTotal
        let unknown = unknownOutsideHand
        let shouldDeductSelf = (player == .selfSeat && hasSelfHand && deductFromSelfHand)
        for (rank, count) in needed where count > 0 {
            if count > (unplayed[rank] ?? 0) {
                anomalies.append(AnomalyLogItem(kind: "exceeds_unplayed", detail: "\(rank.displayTitle) 剩余不足"))
                return false
            }
            if shouldDeductSelf {
                if count > (knownHand[rank] ?? 0) {
                    anomalies.append(AnomalyLogItem(kind: "exceeds_self_hand", detail: "己方手牌中 \(rank.displayTitle) 不足"))
                    return false
                }
            } else if hasSelfHand && count > (unknown[rank] ?? 0) {
                anomalies.append(AnomalyLogItem(kind: "conflict_self_hand", detail: "出牌与当前已知己方手牌冲突"))
                return false
            }
        }
        let beforeUnknownMap = shouldDeductSelf ? unknownOutsideHand : [:]
        for (rank, count) in needed where count > 0 {
            playedCards[rank, default: 0] += count
            if shouldDeductSelf {
                knownHand[rank, default: 0] -= count
            }
        }
        if shouldDeductSelf && unknownOutsideHand != beforeUnknownMap {
            for (rank, count) in needed where count > 0 {
                playedCards[rank, default: 0] -= count
                knownHand[rank, default: 0] += count
            }
            anomalies.append(AnomalyLogItem(kind: "unknown_outside_mutated_by_self", detail: "己方出牌禁止修改外边未知牌库，已回滚"))
            return false
        }
        confirmedEventIds.insert(eventId)
        appendPlayHistory(seat: player, cards: cards)
        activePlay = play
        activePlayer = player
        consecutivePasses = 0
        phase = .playing
        tightenUnknownCeiling()
        return true
    }

    private func appendPlayHistory(seat: PlayerSeat, cards: [CardRank]) {
        guard !cards.isEmpty else { return }
        let record = DouZeroPlayRecord(
            seq: playHistory.count + 1,
            seat: seat,
            cards: cards.sorted { $0.power > $1.power },
            timestamp: Date()
        )
        playHistory.append(record)
        lastValidPlay = record
    }

    @discardableResult
    func recordPass(eventId: String, player: PlayerSeat) -> Bool {
        guard !confirmedEventIds.contains(eventId) else { return true }
        guard activePlay != nil, activePlayer != player else {
            anomalies.append(AnomalyLogItem(kind: "illegal_lead_pass", detail: "拥有领出权时不能过牌"))
            return false
        }
        confirmedEventIds.insert(eventId)
        consecutivePasses += 1
        if consecutivePasses >= max(1, activeCatalogEntry.playerCount - 1) {
            activePlay = nil
            activePlayer = nil
            consecutivePasses = 0
        }
        return true
    }

    func toPiPPayload(mode: CountingViewMode? = nil) -> PiPPayload {
        let selected = mode ?? viewMode
        let source = selected == .unknownOutsideHand ? unknownOutsideHand : unplayedTotal
        let cols = activeCatalogEntry.activeDisplayRanks.map {
            PiPColumnItem(rank: $0, display: $0.displayTitle, count: source[$0] ?? 0)
        }
        return PiPPayload(
            roundId: roundId,
            mode: selected,
            targetAspect: "7:1",
            totalCount: source.values.reduce(0, +),
            columns: cols
        )
    }

    func manualDecrement(_ rank: CardRank) {
        let cap = activeCatalogEntry.maxCount(for: rank)
        let currentPlayed = playedCards[rank] ?? 0
        guard currentPlayed < cap else { return }
        if hasSelfHand && (knownHand[rank] ?? 0) > cap - (currentPlayed + 1) {
            return
        }
        playedCards[rank] = currentPlayed + 1
        manualUndoStack.append((rank: rank, deltaPlayed: 1))
        canUndoManualChange = true
        tightenUnknownCeiling()
    }

    func manualIncrement(_ rank: CardRank) {
        let currentPlayed = playedCards[rank] ?? 0
        guard currentPlayed > 0 else { return }
        playedCards[rank] = currentPlayed - 1
        manualUndoStack.append((rank: rank, deltaPlayed: -1))
        canUndoManualChange = true
    }

    @discardableResult
    func undoLastManualChange() -> Bool {
        guard let last = manualUndoStack.popLast() else {
            canUndoManualChange = false
            return false
        }
        let cap = activeCatalogEntry.maxCount(for: last.rank)
        let current = playedCards[last.rank] ?? 0
        let reverted = max(0, min(cap, current - last.deltaPlayed))
        playedCards[last.rank] = reverted
        canUndoManualChange = !manualUndoStack.isEmpty
        return true
    }

    func markSettlement() {
        phase = .settlement
    }

    func markKittyPending() {
        phase = .kittyPending
    }

    /// Archives the finished/stale round into roundHistory and initializes a completely isolated next round.
    func startNewRound(archiveReason: String, newRoundId: String = UUID().uuidString) {
        if playedCardsTotal > 0 || knownHandTotal > 0 || phase == .settlement || !publicKitty.isEmpty || !confirmedEventIds.isEmpty {
            let entry = RoundArchiveEntry(
                id: UUID(),
                roundSequence: roundSequence,
                roundId: roundId,
                startedAt: roundStartedAt,
                endedAt: Date(),
                endReason: archiveReason,
                playedTotal: playedCardsTotal,
                knownHandTotal: knownHandTotal,
                unknownOutsideHandTotal: unknownOutsideHandTotal,
                confirmedEventCount: confirmedEventIds.count,
                viewModeRaw: viewMode.rawValue
            )
            roundHistory.append(entry)
            if roundHistory.count > 30 {
                roundHistory.removeFirst(roundHistory.count - 30)
            }
            roundSequence += 1
        }
        reset(newRoundId: newRoundId)
    }

    func reset(newRoundId: String = UUID().uuidString) {
        roundId = newRoundId
        roundStartedAt = Date()
        phase = .waiting
        landlord = nil
        knownHand = CardRank.emptyCountMap()
        publicKitty = []
        playedCards = CardRank.emptyCountMap()
        anomalies.removeAll()
        hasSelfHand = false
        kittyMerged = false
        confirmedEventIds.removeAll()
        activePlay = nil
        activePlayer = nil
        consecutivePasses = 0
        manualUndoStack.removeAll()
        canUndoManualChange = false
        initialHandLocked = false
        unknownOutsideHandCeiling = nil
        playHistory.removeAll()
        lastValidPlay = nil
        lastRestoredSessionNotice = nil
        extraWildcardsRemaining = activeCatalogEntry.extraWildcardCount
    }

    func makeSnapshot() -> GameTrackerSnapshot {
        GameTrackerSnapshot(
            formatVersion: SessionPersistence.formatVersion,
            appVersion: SessionPersistence.currentAppVersion,
            appBuild: SessionPersistence.currentAppBuild,
            savedAt: Date(),
            roundSequence: roundSequence,
            roundId: roundId,
            phaseRaw: phase.rawValue,
            landlordRaw: landlord?.rawValue,
            hasSelfHand: hasSelfHand,
            kittyMerged: kittyMerged,
            knownHand: Dictionary(uniqueKeysWithValues: knownHand.map { ($0.key.rawValue, $0.value) }),
            publicKitty: publicKitty.map(\.rawValue),
            playedCards: Dictionary(uniqueKeysWithValues: playedCards.map { ($0.key.rawValue, $0.value) }),
            confirmedEventIds: Array(confirmedEventIds).sorted(),
            consecutivePasses: consecutivePasses,
            viewModeRaw: viewMode.rawValue,
            playHistory: playHistory
        )
    }

    func restore(from snapshot: GameTrackerSnapshot) -> Bool {
        var nextKnown = CardRank.emptyCountMap()
        var nextPlayed = CardRank.emptyCountMap()
        for rank in CardRank.allCases {
            let cap = activeCatalogEntry.maxCount(for: rank)
            let p = snapshot.playedCards[rank.rawValue] ?? 0
            let k = snapshot.knownHand[rank.rawValue] ?? 0
            guard p >= 0, p <= cap, k >= 0, k <= cap - p else {
                anomalies.append(AnomalyLogItem(kind: "restore_corrupted", detail: "恢复存档计数校验失败，已重置为当前牌库默认值"))
                reset()
                return false
            }
            nextPlayed[rank] = p
            nextKnown[rank] = k
        }
        roundSequence = max(1, snapshot.roundSequence)
        roundId = snapshot.roundId
        roundStartedAt = snapshot.savedAt
        phase = GamePhase(rawValue: snapshot.phaseRaw) ?? .playing
        landlord = snapshot.landlordRaw.flatMap { PlayerSeat(rawValue: $0) }
        hasSelfHand = snapshot.hasSelfHand
        kittyMerged = snapshot.kittyMerged
        knownHand = nextKnown
        playedCards = nextPlayed
        publicKitty = snapshot.publicKitty.compactMap { CardRank(rawValue: $0) }
        confirmedEventIds = Set(snapshot.confirmedEventIds)
        consecutivePasses = snapshot.consecutivePasses
        activePlay = nil
        activePlayer = nil
        manualUndoStack.removeAll()
        canUndoManualChange = false
        initialHandLocked = snapshot.hasSelfHand && (knownHandTotal == 17 || knownHandTotal == 20 || playedCardsTotal > 0)
        unknownOutsideHandCeiling = snapshot.hasSelfHand ? unknownOutsideHandTotal : nil
        playHistory = snapshot.playHistory ?? []
        lastValidPlay = playHistory.last
        // Fixed view mode: permanently locked to unknownOutsideHand (exclude self hand)
        viewMode = .unknownOutsideHand
        if playedCardsTotal > 0 || knownHandTotal > 0 {
            lastRestoredSessionNotice = "已恢复第 \(roundSequence) 局存档（已出 \(playedCardsTotal) 张，已知手牌 \(knownHandTotal) 张）"
        } else {
            lastRestoredSessionNotice = nil
        }
        return true
    }

    @discardableResult
    func restoreExactRoundState(from snapshot: GameTrackerSnapshot, roundHistory: [RoundArchiveEntry]) -> Bool {
        guard restore(from: snapshot) else { return false }
        self.roundHistory = roundHistory
        self.lastRestoredSessionNotice = nil
        return true
    }
}
