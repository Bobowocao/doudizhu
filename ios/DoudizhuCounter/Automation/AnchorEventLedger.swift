import Foundation

/// 牌局三阶段显式生命周期：彻底隔离叫分/抢地主期与正式打牌期，防止叫牌气泡误扣及错误锁定地主。
enum RoundLifecyclePhase: String, Codable, Sendable, Equatable {
    case idleSettlement = "休眠/结算"
    case bidding = "叫分/抢地主"
    case playing = "正式打牌"
}

/// v2.0.0 锚点事件账本辅助契约：
/// 1. 生命周期阶段推导与叫牌期铁律拦截；
/// 2. 统一牌库守恒健康度快照；
/// 3. 单纯视觉丢失造成的非多扣悬案不强行永久熔断大脑。
enum AnchorEventLedger {
    struct ConservationHealth: Equatable, Sendable {
        let isLegalSelfHand: Bool
        let outsideUnknownTotal: Int
        let screenKnownTotal: Int?
        let missingDelta: Int?
        let isOverDeducted: Bool
        let allowsBrainOnline: Bool
    }

    static func derivePhase(
        tableStatus: String,
        isBiddingOrDoublingStage: Bool,
        biddingUIMode: BiddingUIMode,
        isSelfActionTurnVisible: Bool,
        knownHandTotal: Int,
        playedCardsTotal: Int,
        landlordSeat: LandlordSeat,
        leftRemainingCount: Int?,
        rightRemainingCount: Int?,
        isKittyPending: Bool,
        trackerPhase: GamePhase
    ) -> RoundLifecyclePhase {
        if tableStatus == "settlement"
            || leftRemainingCount == 0
            || rightRemainingCount == 0
            || trackerPhase == .settlement {
            return .idleSettlement
        }
        if knownHandTotal == 0 && playedCardsTotal == 0 {
            return .idleSettlement
        }

        let anySeatHasTwenty = (knownHandTotal == 20)
            || (leftRemainingCount == 20)
            || (rightRemainingCount == 20)

        // 只要尚未确定地主、已出牌为 0、三家无人持有 20 张且本手为 17 张（非己方打牌按钮轮），即处于叫牌/翻底前阶段。
        let inSeventeenOpening = (landlordSeat == .unknown)
            && (playedCardsTotal == 0)
            && !anySeatHasTwenty
            && (knownHandTotal == 17)
            && !isSelfActionTurnVisible

        if inSeventeenOpening {
            let hasExplicitBiddingSignal = isBiddingOrDoublingStage
                || isKittyPending
                || trackerPhase == .kittyPending
                || biddingUIMode != .waitingPreview
                || (leftRemainingCount == 17 && rightRemainingCount == 17)
            if hasExplicitBiddingSignal {
                return .bidding
            }
        }

        return .playing
    }

    /// Bidding 阶段铁律：禁止一切桌面识别扣牌（防「1分/2分/抢地主」气泡误识为单 2 等误扣）。
    static func shouldBlockBiddingBubbleTableDeduction(
        phase: RoundLifecyclePhase,
        landlordSeat: LandlordSeat,
        knownHandTotal: Int,
        leftRemainingCount: Int?,
        rightRemainingCount: Int?,
        playedCardsTotal: Int
    ) -> Bool {
        if phase == .bidding {
            return true
        }
        let anySeatHasTwenty = (knownHandTotal == 20)
            || (leftRemainingCount == 20)
            || (rightRemainingCount == 20)
        return landlordSeat == .unknown
            && playedCardsTotal == 0
            && knownHandTotal == 17
            && !anySeatHasTwenty
            && leftRemainingCount == 17
            && rightRemainingCount == 17
    }

    static func evaluateConservationHealth(
        knownHandTotal: Int,
        outsideUnknownTotal: Int,
        leftRemainingCount: Int?,
        rightRemainingCount: Int?
    ) -> ConservationHealth {
        let legalHand = (1...20).contains(knownHandTotal)
        let screenKnownTotal: Int? = {
            guard let l = leftRemainingCount, let r = rightRemainingCount else { return nil }
            return l + r
        }()
        let delta = screenKnownTotal.map { outsideUnknownTotal - $0 }
        let overDeducted = delta.map { $0 < 0 } ?? false
        let sampleable = screenKnownTotal.map { outsideUnknownTotal >= $0 } ?? (outsideUnknownTotal >= 2)
        return ConservationHealth(
            isLegalSelfHand: legalHand,
            outsideUnknownTotal: outsideUnknownTotal,
            screenKnownTotal: screenKnownTotal,
            missingDelta: delta,
            isOverDeducted: overDeducted,
            allowsBrainOnline: legalHand && !overDeducted && sampleable
        )
    }
}
