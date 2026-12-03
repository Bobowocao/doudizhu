//
// PublicKittyRecognizer.swift
// DoudizhuCounterCore (Alpha v0.8.2 - Calibrated 3-card public kitty recognition with strict anti-occlusion guard)
//
import Foundation

enum PublicKittySource: String, Codable, Sendable {
    case topCenterMini = "顶中三底牌"
    case doublingCenterEnlarged = "加倍放大底牌"
}

struct PublicKittyDetectionResult: Codable, Sendable, Equatable {
    let cards: [CardRank]
    let source: PublicKittySource
    let minScore: Double
    let minMargin: Double
}

enum PublicKittyRecognizer {
    // Calibrated 2556x1179 ROIs verified across archived real iPhone 15 screenshots (fig1 = 5♥ 3♠ 3♣):
    // 3 mini card rects at top center + 2 narrow table-green gaps between them to reject wide white overlays.
    static let topMiniSlotROIs: [IntRect] = [
        IntRect(x: 1090, y: 26, width: 84, height: 68),
        IntRect(x: 1184, y: 26, width: 84, height: 68),
        IntRect(x: 1278, y: 26, width: 84, height: 68),
    ]
    static let topMiniGapROIs: [IntRect] = [
        IntRect(x: 1175, y: 28, width: 8, height: 60),
        IntRect(x: 1269, y: 28, width: 8, height: 60),
    ]
    static let rankInsetInCard = IntRect(x: 5, y: 8, width: 38, height: 53)

    static let maxGapWhiteFraction = 0.35
    static let minCardWhiteFraction = 0.50
    static let minSlotScore = 0.78
    static let minSlotMargin = 0.075

    static func recognize(
        in calibratedBuffer: BGRImageBuffer,
        templateBank: TemplateBank,
        doublingStageCards: [CardRank] = []
    ) -> PublicKittyDetectionResult? {
        if doublingStageCards.count == 3 {
            return PublicKittyDetectionResult(
                cards: doublingStageCards,
                source: .doublingCenterEnlarged,
                minScore: 0.90,
                minMargin: 0.15
            )
        }
        return recognizeTopCenterMiniKitty(in: calibratedBuffer, templateBank: templateBank)
    }

    static func recognizeTopCenterMiniKitty(
        in calibratedBuffer: BGRImageBuffer,
        templateBank: TemplateBank
    ) -> PublicKittyDetectionResult? {
        guard calibratedBuffer.width == BGRImageBuffer.calibratedWidth,
              calibratedBuffer.height == BGRImageBuffer.calibratedHeight else {
            return nil
        }

        // Reject merged wide white banners or overlays bridging across gaps between the 3 kitty cards.
        for gap in topMiniGapROIs {
            let wf = whiteCardFraction(in: calibratedBuffer, rect: gap)
            if wf > maxGapWhiteFraction {
                return nil
            }
        }

        var cards: [CardRank] = []
        cards.reserveCapacity(3)
        var minScore = 1.0
        var minMargin = 1.0

        for slot in topMiniSlotROIs {
            let cardWhite = whiteCardFraction(in: calibratedBuffer, rect: slot)
            guard cardWhite >= minCardWhiteFraction else {
                return nil
            }

            let rankRect = IntRect(
                x: slot.x + rankInsetInCard.x,
                y: slot.y + rankInsetInCard.y,
                width: rankInsetInCard.width,
                height: rankInsetInCard.height
            )
            let glyphCrop = calibratedBuffer.crop(
                x: rankRect.x,
                y: rankRect.y,
                width: rankRect.width,
                height: rankRect.height
            )
            guard let feat = TemplateBank.extractFeature(crop: glyphCrop),
                  let match = templateBank.match(feature: feat),
                  match.score >= minSlotScore,
                  match.margin >= minSlotMargin else {
                return nil
            }

            let resolvedRank: CardRank?
            if match.bestCode == "BJ" || match.bestCode == "SJ" {
                resolvedRank = disambiguateJokerRank(crop: glyphCrop)
            } else {
                resolvedRank = CardRank(rawValue: match.bestCode)
            }
            guard let rank = resolvedRank else {
                return nil
            }
            cards.append(rank)
            minScore = min(minScore, match.score)
            minMargin = min(minMargin, match.margin)
        }

        guard cards.count == 3 else {
            return nil
        }
        return PublicKittyDetectionResult(
            cards: cards,
            source: .topCenterMini,
            minScore: minScore,
            minMargin: minMargin
        )
    }

    private static func whiteCardFraction(in buffer: BGRImageBuffer, rect: IntRect) -> Double {
        guard rect.x >= 0, rect.y >= 0, rect.width > 0, rect.height > 0,
              rect.x + rect.width <= buffer.width, rect.y + rect.height <= buffer.height else {
            return 0.0
        }
        var whiteCount = 0
        let total = rect.width * rect.height
        for y in rect.y..<(rect.y + rect.height) {
            for x in rect.x..<(rect.x + rect.width) {
                let p = (y * buffer.width + x) * 3
                let b = Int(buffer.bytes[p])
                let g = Int(buffer.bytes[p + 1])
                let r = Int(buffer.bytes[p + 2])
                let maxC = max(b, max(g, r))
                let minC = min(b, min(g, r))
                let luma = (299 * r + 587 * g + 114 * b) / 1000
                if luma >= 180 && (maxC - minC) * 255 <= 55 * max(1, maxC) {
                    whiteCount += 1
                }
            }
        }
        return Double(whiteCount) / Double(max(1, total))
    }

    private static func disambiguateJokerRank(crop: BGRImageBuffer) -> CardRank? {
        var inkCount = 0
        var redCount = 0
        let total = crop.width * crop.height
        for i in 0..<total {
            let p = i * 3
            let b = Int(crop.bytes[p])
            let g = Int(crop.bytes[p + 1])
            let r = Int(crop.bytes[p + 2])
            let maxC = max(b, max(g, r))
            let isRed = (r >= 60) && (r - g >= 28) && (r - b >= 22) && (g <= 135)
            let isInk = (maxC < 130) || isRed
            if isInk {
                inkCount += 1
                if isRed { redCount += 1 }
            }
        }
        guard inkCount > 0 else { return nil }
        let redFrac = Double(redCount) / Double(inkCount)
        if redFrac >= 0.50 { return .bigJoker }
        if redFrac <= 0.20 { return .smallJoker }
        return nil
    }
}
