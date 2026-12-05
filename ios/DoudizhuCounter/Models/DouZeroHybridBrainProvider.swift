//
// DouZeroHybridBrainProvider.swift
// DoudizhuCounterCore (v1.2.0 - WP+ResNet(0.50) Aggressive Win-Maximization + ResNet-ADP(v5.7) Mode Switch)
//
import Foundation

/// v1.2.0 Dual-Mode Policy Provider validated by 400-game Duplicate Deal Arena:
/// - `.balanced` ("强攻夺胜"): 0.50 * calibrated(DouZero-WP) + 0.50 * calibrated(ResNet-v5.7)
///   (Outperformed both standalone DouZero-WP 52.00% vs 48.00% and standalone ResNet-v5.7 50.25% vs 49.75%).
/// - `.aggressive` ("稳健控倍(ADP)"): standalone ResNet-ADP(v5.7) for multiplier/bomb-risk control.
struct DouZeroHybridBrainPolicyProvider: DouZeroPolicyProvider {
    static let shared = DouZeroHybridBrainPolicyProvider()
    static let defaultResNetFusionWeight: Double = 0.50

    let wpRepository: DouZeroWeightRepository
    let resnetRepository: DouZeroResNetRepository
    let biddingEvaluator: DouZeroResNetBiddingMonteCarloEvaluator
    let wpBiddingEvaluator: DouZeroBiddingMonteCarloEvaluator
    let fusionResNetWeight: Double
    private let fallbackBaseline = DouZeroBaselinePolicyProvider()

    init(
        wpRepository: DouZeroWeightRepository = .shared,
        resnetRepository: DouZeroResNetRepository = .shared,
        fusionResNetWeight: Double = defaultResNetFusionWeight
    ) {
        self.wpRepository = wpRepository
        self.resnetRepository = resnetRepository
        self.fusionResNetWeight = min(1.0, max(0.0, fusionResNetWeight))
        self.biddingEvaluator = (resnetRepository === DouZeroResNetRepository.shared)
            ? DouZeroResNetBiddingMonteCarloEvaluator.shared
            : DouZeroResNetBiddingMonteCarloEvaluator(repository: resnetRepository)
        self.wpBiddingEvaluator = (wpRepository === DouZeroWeightRepository.shared)
            ? DouZeroBiddingMonteCarloEvaluator.shared
            : DouZeroBiddingMonteCarloEvaluator(repository: wpRepository)
    }

    var isWPRawAvailable: Bool {
        wpRepository.verifyWPThreeModelsAvailable().errorMessage == nil
    }

    var isResNetAvailable: Bool {
        resnetRepository.verifyAllThreeModelsAvailable().errorMessage == nil
    }

    var providerName: String {
        if isWPRawAvailable && isResNetAvailable {
            return "WP+ResNet(0.50)-CoreML+Accelerate"
        }
        if isWPRawAvailable {
            return "DouZero-WP-Accelerate"
        }
        if isResNetAvailable {
            return "DouZero-ResNet(v5.7)-CoreML"
        }
        return "Fallback-Baseline(NoNeuralWeights)"
    }

    var isBaselineHeuristic: Bool {
        !isWPRawAvailable && !isResNetAvailable
    }

    func activeBrainDisplayName(for style: DouZeroPlayStyle) -> String {
        switch style {
        case .aggressive:
            return isResNetAvailable ? "ResNet-ADP(v5.7)" : (isWPRawAvailable ? "DouZero-WP" : "Baseline")
        case .balanced, .conservative:
            if isWPRawAvailable && isResNetAvailable { return "WP+ResNet" }
            if isWPRawAvailable { return "DouZero-WP" }
            if isResNetAvailable { return "ResNet-ADP(v5.7)" }
            return "Baseline"
        }
    }

    func evaluateWinProbability(
        move: DouZeroCandidateMove,
        snapshot: DouZeroStateSnapshot,
        encoded: DouZeroEncodedInput,
        style: DouZeroPlayStyle
    ) -> Double {
        let scored = evaluateCandidates([move], snapshot: snapshot, targetToBeat: nil, style: style)
        return scored.first?.displayWinProbability
            ?? fallbackBaseline.evaluateWinProbability(move: move, snapshot: snapshot, encoded: encoded, style: style)
    }

    func evaluateCandidates(
        _ candidates: [DouZeroCandidateMove],
        snapshot: DouZeroStateSnapshot,
        targetToBeat: HandPlay?,
        style: DouZeroPlayStyle
    ) -> [DouZeroCandidateScore] {
        _ = targetToBeat
        guard !candidates.isEmpty else { return [] }

        let role = DouZeroModelRole.from(selfRole: snapshot.selfRole)

        // Mode 1: `.aggressive` -> standalone ResNet-ADP(v5.7) (multiplier & bomb control)
        if style == .aggressive {
            if let rnScores = evaluateResNetOnly(candidates, snapshot: snapshot, role: role) {
                return rnScores
            }
            if let wpScores = evaluateWPOnly(candidates, snapshot: snapshot, role: role) {
                return wpScores
            }
            return evaluateBaseline(candidates, snapshot: snapshot, style: style)
        }

        // Mode 2 (Default): `.balanced` ("强攻夺胜") -> WP+ResNet(0.50) fusion
        let wpProbs = evaluateWPProbabilities(candidates, snapshot: snapshot, role: role)
        let rnProbs = evaluateResNetProbabilities(candidates, snapshot: snapshot, role: role)

        if let wp = wpProbs, let rn = rnProbs {
            let wRes = fusionResNetWeight
            let wWP = 1.0 - wRes
            return candidates.enumerated().map { idx, move in
                let fused = min(0.99, max(0.01, wWP * wp[idx] + wRes * rn[idx]))
                return DouZeroCandidateScore(
                    move: move,
                    rankScore: fused,
                    displayWinProbability: fused,
                    usedFallbackBaseline: false,
                    engineLabel: "WP+ResNet(0.50)-\(role.fileRoleName)"
                )
            }
        }
        if let wpScores = evaluateWPOnly(candidates, snapshot: snapshot, role: role) {
            return wpScores
        }
        if let rnScores = evaluateResNetOnly(candidates, snapshot: snapshot, role: role) {
            return rnScores
        }
        return evaluateBaseline(candidates, snapshot: snapshot, style: style)
    }

    func evaluateBidding(selfHand: [CardRank: Int], style: DouZeroPlayStyle) -> DouZeroRecommendation {
        // Primary: 1000-deal isotonic calibrated ResNet MC25; Fallback: WP MC25 -> Baseline
        if isResNetAvailable {
            do {
                let eval = try biddingEvaluator.evaluate(hand17: selfHand)
                return DouZeroRecommendation(
                    kind: .bidding,
                    primaryLabel: eval.tier.visualLabel,
                    winProbability: eval.meanWinProbability,
                    style: style,
                    engineBadge: "DouZero-ResNet(v5.7)-landlord·MC\(eval.sampleWinProbabilities.count)",
                    candidateMovesCount: eval.sampleWinProbabilities.count,
                    recommendedCards: [],
                    alternativeLabel: nil,
                    missingCardWarningCount: 0,
                    usedFallbackBaseline: false,
                    biddingSummary: DouZeroBiddingSummary(evaluation: eval)
                )
            } catch {
                NSLog("[DouZeroHybridBrainPolicyProvider] ResNet 叫牌失败，尝试 WP MC25: \(error.localizedDescription)")
            }
        }
        if isWPRawAvailable {
            do {
                let eval = try wpBiddingEvaluator.evaluate(hand17: selfHand)
                return DouZeroRecommendation(
                    kind: .bidding,
                    primaryLabel: eval.tier.visualLabel,
                    winProbability: eval.meanWinProbability,
                    style: style,
                    engineBadge: "kwai/douzero_WP-landlord·MC\(eval.sampleWinProbabilities.count)",
                    candidateMovesCount: eval.sampleWinProbabilities.count,
                    recommendedCards: [],
                    alternativeLabel: nil,
                    missingCardWarningCount: 0,
                    usedFallbackBaseline: false,
                    biddingSummary: DouZeroBiddingSummary(evaluation: eval)
                )
            } catch {
                NSLog("[DouZeroHybridBrainPolicyProvider] WP 叫牌失败，回退基线: \(error.localizedDescription)")
            }
        }
        let base = fallbackBaseline.evaluateBidding(selfHand: selfHand, style: style)
        let tier = DouZeroBiddingTier.from(winProbability: base.winProbability)
        return DouZeroRecommendation(
            kind: .bidding,
            primaryLabel: tier.visualLabel,
            winProbability: base.winProbability,
            style: base.style,
            engineBadge: "Fallback-BiddingBaseline",
            candidateMovesCount: base.candidateMovesCount,
            recommendedCards: [],
            alternativeLabel: nil,
            missingCardWarningCount: 0,
            usedFallbackBaseline: true
        )
    }

    // MARK: - Internal Evaluators

    private func evaluateWPProbabilities(
        _ candidates: [DouZeroCandidateMove],
        snapshot: DouZeroStateSnapshot,
        role: DouZeroModelRole
    ) -> [Double]? {
        let built = DouZeroOfficialFeatureBuilder.buildBatchInputs(snapshot: snapshot, candidates: candidates)
        guard let model = try? wpRepository.model(family: .wp, role: role) else { return nil }
        let rawValues = model.evaluateBatch(z5x162: built.z5x162, xBatch: built.xBatch, candidateCount: candidates.count)
        guard rawValues.count == candidates.count else { return nil }
        return rawValues.map { min(0.99, max(0.01, (Double($0) + 1.0) * 0.5)) }
    }

    private func evaluateResNetProbabilities(
        _ candidates: [DouZeroCandidateMove],
        snapshot: DouZeroStateSnapshot,
        role: DouZeroModelRole
    ) -> [Double]? {
        #if canImport(CoreML)
        let built = DouZeroResNetFeatureBuilder.buildBatchInputs(snapshot: snapshot, candidates: candidates)
        guard let model = try? resnetRepository.model(role: role),
              let rawValues = try? model.evaluateBatch(zBatch: built.zBatch, xBatch: built.xBatch, candidateCount: candidates.count),
              rawValues.count == candidates.count else {
            return nil
        }
        return rawValues.map { DouZeroResNetCalibration.playWinProbability(rawScore: Double($0), role: role) }
        #else
        return nil
        #endif
    }

    private func evaluateWPOnly(
        _ candidates: [DouZeroCandidateMove],
        snapshot: DouZeroStateSnapshot,
        role: DouZeroModelRole
    ) -> [DouZeroCandidateScore]? {
        let built = DouZeroOfficialFeatureBuilder.buildBatchInputs(snapshot: snapshot, candidates: candidates)
        guard let model = try? wpRepository.model(family: .wp, role: role) else { return nil }
        let rawValues = model.evaluateBatch(z5x162: built.z5x162, xBatch: built.xBatch, candidateCount: candidates.count)
        guard rawValues.count == candidates.count else { return nil }
        return candidates.enumerated().map { idx, move in
            let raw = Double(rawValues[idx])
            let prob = min(0.99, max(0.01, (raw + 1.0) * 0.5))
            return DouZeroCandidateScore(
                move: move,
                rankScore: raw,
                displayWinProbability: prob,
                usedFallbackBaseline: false,
                engineLabel: "kwai/douzero_WP-\(role.fileRoleName)"
            )
        }
    }

    private func evaluateResNetOnly(
        _ candidates: [DouZeroCandidateMove],
        snapshot: DouZeroStateSnapshot,
        role: DouZeroModelRole
    ) -> [DouZeroCandidateScore]? {
        #if canImport(CoreML)
        let built = DouZeroResNetFeatureBuilder.buildBatchInputs(snapshot: snapshot, candidates: candidates)
        guard let model = try? resnetRepository.model(role: role),
              let rawValues = try? model.evaluateBatch(zBatch: built.zBatch, xBatch: built.xBatch, candidateCount: candidates.count),
              rawValues.count == candidates.count else {
            return nil
        }
        return candidates.enumerated().map { idx, move in
            let raw = Double(rawValues[idx])
            let prob = DouZeroResNetCalibration.playWinProbability(rawScore: raw, role: role)
            return DouZeroCandidateScore(
                move: move,
                rankScore: raw,
                displayWinProbability: prob,
                usedFallbackBaseline: false,
                engineLabel: "DouZero-ResNet(v5.7)-\(role.fileRoleName)"
            )
        }
        #else
        return nil
        #endif
    }

    private func evaluateBaseline(
        _ candidates: [DouZeroCandidateMove],
        snapshot: DouZeroStateSnapshot,
        style: DouZeroPlayStyle
    ) -> [DouZeroCandidateScore] {
        candidates.map { move in
            let encoded = DouZeroFeatureEncoder.encode(snapshot: snapshot, candidateMove: move)
            let wp = fallbackBaseline.evaluateWinProbability(move: move, snapshot: snapshot, encoded: encoded, style: style)
            return DouZeroCandidateScore(
                move: move,
                rankScore: wp,
                displayWinProbability: wp,
                usedFallbackBaseline: true,
                engineLabel: "Fallback-Baseline"
            )
        }
    }
}
