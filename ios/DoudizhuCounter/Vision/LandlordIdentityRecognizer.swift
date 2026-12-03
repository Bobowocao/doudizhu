//
// LandlordIdentityRecognizer.swift
// DoudizhuCounterCore (Alpha v0.8.0 - 20-card physical math + calibrated 3-seat golden hat dual insurance)
//
import Foundation

struct LandlordIdentityEvaluation: Sendable, Equatable {
    let seat: LandlordSeat
    let source: LandlordLockSource
    let conflictNote: String?
}

enum LandlordIdentityRecognizer {
    // Calibrated 2556x1179 ROIs verified across 33 archived real iPhone 15 screenshots:
    // True seat scores 0.096..0.109; non-landlord seats score 0.000.
    static let selfHatROI = IntRect(x: 840, y: 1076, width: 80, height: 54)
    static let leftHatROI = IntRect(x: 306, y: 391, width: 80, height: 54)
    static let rightHatROI = IntRect(x: 2171, y: 390, width: 82, height: 54)

    static let minHatScore = 0.055
    static let minHatMargin = 0.045

    static func detectHat(in calibratedBuffer: BGRImageBuffer) -> LandlordHatDetectionResult {
        guard calibratedBuffer.width == BGRImageBuffer.calibratedWidth,
              calibratedBuffer.height == BGRImageBuffer.calibratedHeight else {
            return LandlordHatDetectionResult(
                detectedSeat: .unknown,
                confidence: 0,
                selfScore: 0,
                leftScore: 0,
                rightScore: 0
            )
        }

        let sScore = goldenHatFraction(in: calibratedBuffer, roi: selfHatROI)
        let lScore = goldenHatFraction(in: calibratedBuffer, roi: leftHatROI)
        let rScore = goldenHatFraction(in: calibratedBuffer, roi: rightHatROI)

        let candidates: [(LandlordSeat, Double)] = [
            (.selfPlayer, sScore),
            (.leftOpponent, lScore),
            (.rightOpponent, rScore),
        ].sorted { $0.1 > $1.1 }

        let top = candidates[0]
        let second = candidates[1]
        let margin = top.1 - second.1
        if top.1 >= minHatScore && margin >= minHatMargin {
            // Normalize empirical 0.055..0.11+ golden pixel fraction into a intuitive 0.85..0.99 confidence score.
            let normConf = min(0.99, 0.78 + top.1 * 2.0)
            return LandlordHatDetectionResult(
                detectedSeat: top.0,
                confidence: normConf,
                selfScore: sScore,
                leftScore: lScore,
                rightScore: rScore
            )
        }
        return LandlordHatDetectionResult(
            detectedSeat: .unknown,
            confidence: 0,
            selfScore: sScore,
            leftScore: lScore,
            rightScore: rScore
        )
    }

    /// Dual-insurance landlord locking:
    /// 1) Opening 20-card physical conservation (including first-lead badge + table play == 20 with peers at 17);
    /// 2) Calibrated 3-seat golden landlord hat badge detection;
    /// 3) Locks once confirmed for the entire round (never flips mid-round due to animation occlusion).
    static func evaluateDualInsurance(
        existingLocked: LandlordSeat,
        existingSource: LandlordLockSource,
        selfHandCount: Int,
        hasOpeningSelfHand: Bool,
        playedTotal: Int,
        leftCount: Int?,
        rightCount: Int?,
        leftTableCount: Int,
        rightTableCount: Int,
        publicKittyVisible: Bool,
        hatResult: LandlordHatDetectionResult?
    ) -> LandlordIdentityEvaluation {
        let mathSeat = inferFromMath20(
            selfHandCount: selfHandCount,
            hasOpeningSelfHand: hasOpeningSelfHand,
            playedTotal: playedTotal,
            leftCount: leftCount,
            rightCount: rightCount,
            leftTableCount: leftTableCount,
            rightTableCount: rightTableCount,
            publicKittyVisible: publicKittyVisible
        )
        let hatSeat = hatResult?.detectedSeat ?? .unknown

        if existingLocked != .unknown {
            var nextSource = existingSource
            var note: String? = nil
            if (existingSource == .math20 && hatSeat == existingLocked)
                || (existingSource == .hatBadge && mathSeat == existingLocked) {
                nextSource = .both
            } else if mathSeat != .unknown && mathSeat != existingLocked {
                note = "地主识别已整局锁定 \(existingLocked.displayTitle)，忽略后续冲突数学信号(\(mathSeat.displayTitle))"
            } else if hatSeat != .unknown && hatSeat != existingLocked {
                note = "地主识别已整局锁定 \(existingLocked.displayTitle)，忽略后续地主帽干扰(\(hatSeat.displayTitle))"
            }
            return LandlordIdentityEvaluation(seat: existingLocked, source: nextSource, conflictNote: note)
        }

        if mathSeat != .unknown && hatSeat != .unknown {
            if mathSeat == hatSeat {
                return LandlordIdentityEvaluation(seat: mathSeat, source: .both, conflictNote: nil)
            }
            // Physical 20-card conservation outweighs hat visual noise; log discrepancy cleanly.
            return LandlordIdentityEvaluation(
                seat: mathSeat,
                source: .math20,
                conflictNote: "地主双保险冲突(数学=\(mathSeat.displayTitle), 地主帽=\(hatSeat.displayTitle))，已按物理20张优先锁定"
            )
        }
        if mathSeat != .unknown {
            return LandlordIdentityEvaluation(seat: mathSeat, source: .math20, conflictNote: nil)
        }
        if hatSeat != .unknown {
            return LandlordIdentityEvaluation(seat: hatSeat, source: .hatBadge, conflictNote: nil)
        }
        return LandlordIdentityEvaluation(seat: .unknown, source: .none, conflictNote: nil)
    }

    private static func inferFromMath20(
        selfHandCount: Int,
        hasOpeningSelfHand: Bool,
        playedTotal: Int,
        leftCount: Int?,
        rightCount: Int?,
        leftTableCount: Int,
        rightTableCount: Int,
        publicKittyVisible: Bool
    ) -> LandlordSeat {
        // Note: During 17+17+17 doubling screen (publicKittyVisible && selfHand == 17 && left == 17 && right == 17),
        // landlord has not yet absorbed the 3 kitty cards on badge counts -> return .unknown until 20 or hat decides.
        let leftC = leftCount
        let rightC = rightCount

        if hasOpeningSelfHand && selfHandCount == 20 {
            if (leftC ?? 17) <= 17 && (rightC ?? 17) <= 17 {
                return .selfPlayer
            }
        }
        if let l = leftC, l == 20, (!hasOpeningSelfHand || selfHandCount <= 17), (rightC ?? 17) <= 17 {
            return .leftOpponent
        }
        if let r = rightC, r == 20, (!hasOpeningSelfHand || selfHandCount <= 17), (leftC ?? 17) <= 17 {
            return .rightOpponent
        }

        // Fallback if first screenshot arrives right after landlord led their opening hand:
        // opponentRemaining + opponentFirstTableCount == 20 while both other players remain at 17 cards.
        if !publicKittyVisible,
           let l = leftC,
           let r = rightC,
           hasOpeningSelfHand,
           selfHandCount == 17 {
            if l + leftTableCount == 20 && leftTableCount > 0 && r == 17 && playedTotal <= leftTableCount {
                return .leftOpponent
            }
            if r + rightTableCount == 20 && rightTableCount > 0 && l == 17 && playedTotal <= rightTableCount {
                return .rightOpponent
            }
        }
        return .unknown
    }

    private static func goldenHatFraction(in image: BGRImageBuffer, roi: IntRect) -> Double {
        let crop = image.crop(x: roi.x, y: roi.y, width: roi.width, height: roi.height)
        let total = max(1, crop.width * crop.height)
        var goldCount = 0
        for y in 0..<crop.height {
            let rowOff = y * crop.width
            for x in 0..<crop.width {
                let p = (rowOff + x) * 3
                let b = Int(crop.bytes[p])
                let g = Int(crop.bytes[p + 1])
                let r = Int(crop.bytes[p + 2])
                if r >= 180 && g >= 115 && b <= 95 && (r - b) >= 100 && (g - b) >= 40 {
                    goldCount += 1
                }
            }
        }
        return Double(goldCount) / Double(total)
    }
}
