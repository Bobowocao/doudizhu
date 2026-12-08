//
// PiPBoardAppearance.swift
// DoudizhuCounterCore (Alpha v0.9.1 - 8:1 left-compressed 15-col board + full-height 300x200 right DouZero big-font zone)
//
import Foundation
#if canImport(CoreGraphics) && canImport(CoreVideo)
import CoreGraphics
import CoreVideo
#endif
#if canImport(CoreText)
import CoreText
#endif
#if canImport(CoreMedia)
import CoreMedia
#endif

enum PiPAspectPreset: String, CaseIterable, Identifiable, Sendable {
    case slim7to1 = "8:1（单行纤薄 1600×200）"
    case standard16to9 = "16:9（系统标准兼容 1280×720）"

    static let defaultPreset: PiPAspectPreset = .slim7to1

    var id: String { rawValue }

    var canvasSize: CGSize {
        switch self {
        case .slim7to1: return CGSize(width: 1600, height: 200)
        case .standard16to9: return CGSize(width: 1280, height: 720)
        }
    }
}

enum PiPCellThreatLevel: Equatable, Sendable {
    case fourBomb
    case rocket
    case levelCard
    case normal
    case zero
}

/// PiP 悬浮窗多游戏动态上下文（支持 1~2 副牌、2~4 人余牌、留底、级牌与逢人配显示）
struct PiPGameContext: Equatable, Sendable {
    let gameId: String
    let gameShortName: String
    let platformShortName: String
    let playerCount: Int
    let decks: Int
    let totalCards: Int
    let displayRanks: [CardRank]
    let allowsAI: Bool
    let hasLevelCard: Bool
    let hasFengRenPei: Bool
    let hasTrumpSuit: Bool
    let currentLevelRank: CardRank
    let fengRenPeiRemaining: Int
    let undealtReserveCount: Int
    let leftRemainingCount: Int?
    let topRemainingCount: Int?
    let rightRemainingCount: Int?
    let variant: GameVariant

    var activeOpponentSeatSummary: String? {
        func fmt(_ seat: String, _ val: Int?) -> String {
            "\(seat)\(val.map(String.init) ?? "-")"
        }
        switch playerCount {
        case 2:
            guard topRemainingCount != nil else { return nil }
            return fmt("顶", topRemainingCount)
        case 4:
            guard leftRemainingCount != nil || topRemainingCount != nil || rightRemainingCount != nil else { return nil }
            return [fmt("左", leftRemainingCount), fmt("顶", topRemainingCount), fmt("右", rightRemainingCount)].joined(separator: "/")
        default:
            guard leftRemainingCount != nil || rightRemainingCount != nil else { return nil }
            return [fmt("左", leftRemainingCount), fmt("右", rightRemainingCount)].joined(separator: "/")
        }
    }
}

struct PiPRGBAColor: Sendable, Equatable {
    let r: Double
    let g: Double
    let b: Double
    let a: Double
}

struct PiPCellVisualTheme: Sendable, Equatable {
    let fillRGBA: PiPRGBAColor
    let borderRGBA: PiPRGBAColor?
    let borderWidth: Double
    let titleFillRGBA: PiPRGBAColor
    let countFillRGBA: PiPRGBAColor
    let textStrokeRGBA: PiPRGBAColor?
    let titleStrokeWidth: Double
    let countStrokeWidth: Double
    let textGlowRGBA: PiPRGBAColor?
    let textGlowBlur: Double
}

enum PiPThreatStyleResolver {
    static let backdropRGBA = PiPRGBAColor(r: 0.11, g: 0.115, b: 0.135, a: 1.0)
    static let rightPanelBackdropRGBA = PiPRGBAColor(r: 0.082, g: 0.106, b: 0.145, a: 1.0)
    static let rightPanelStandbyBackdropRGBA = PiPRGBAColor(r: 0.095, g: 0.100, b: 0.120, a: 1.0)
    static let rightPanelHardFuseBackdropRGBA = PiPRGBAColor(r: 0.165, g: 0.092, b: 0.075, a: 1.0)
    static let cellCharcoalFillRGBA = PiPRGBAColor(r: 0.145, g: 0.150, b: 0.175, a: 1.0)
    static let zeroCellFillRGBA = PiPRGBAColor(r: 0.09, g: 0.094, b: 0.11, a: 1.0)
    static let subtleCellBorderRGBA = PiPRGBAColor(r: 1.0, g: 1.0, b: 1.0, a: 0.08)

    // Bright crimson-red (#FF3B30) outer stroke for 4-card bomb with pure white core.
    static let fourBombTheme = PiPCellVisualTheme(
        fillRGBA: cellCharcoalFillRGBA,
        borderRGBA: subtleCellBorderRGBA,
        borderWidth: 1.0,
        titleFillRGBA: PiPRGBAColor(r: 1.0, g: 1.0, b: 1.0, a: 1.0),
        countFillRGBA: PiPRGBAColor(r: 1.0, g: 1.0, b: 1.0, a: 1.0),
        textStrokeRGBA: PiPRGBAColor(r: 1.0, g: 0.231, b: 0.188, a: 1.0),
        titleStrokeWidth: 5.5,
        countStrokeWidth: 6.0,
        textGlowRGBA: PiPRGBAColor(r: 1.0, g: 0.231, b: 0.188, a: 0.50),
        textGlowBlur: 3.5
    )

    // Bright electric purple (#C850FF) outer stroke for Rocket (both jokers remaining) with pure white core.
    static let rocketTheme = PiPCellVisualTheme(
        fillRGBA: cellCharcoalFillRGBA,
        borderRGBA: subtleCellBorderRGBA,
        borderWidth: 1.0,
        titleFillRGBA: PiPRGBAColor(r: 1.0, g: 1.0, b: 1.0, a: 1.0),
        countFillRGBA: PiPRGBAColor(r: 1.0, g: 1.0, b: 1.0, a: 1.0),
        textStrokeRGBA: PiPRGBAColor(r: 0.784, g: 0.314, b: 1.0, a: 1.0),
        titleStrokeWidth: 5.5,
        countStrokeWidth: 6.0,
        textGlowRGBA: PiPRGBAColor(r: 0.784, g: 0.314, b: 1.0, a: 0.50),
        textGlowBlur: 3.5
    )

    static let normalTheme = PiPCellVisualTheme(
        fillRGBA: cellCharcoalFillRGBA,
        borderRGBA: subtleCellBorderRGBA,
        borderWidth: 1.0,
        titleFillRGBA: PiPRGBAColor(r: 0.86, g: 0.87, b: 0.90, a: 1.0),
        countFillRGBA: PiPRGBAColor(r: 0.96, g: 0.97, b: 0.99, a: 1.0),
        textStrokeRGBA: PiPRGBAColor(r: 0.03, g: 0.03, b: 0.04, a: 0.90),
        titleStrokeWidth: 2.0,
        countStrokeWidth: 2.2,
        textGlowRGBA: nil,
        textGlowBlur: 0
    )

    static let zeroTheme = PiPCellVisualTheme(
        fillRGBA: zeroCellFillRGBA,
        borderRGBA: nil,
        borderWidth: 0,
        titleFillRGBA: PiPRGBAColor(r: 0.42, g: 0.42, b: 0.46, a: 0.55),
        countFillRGBA: PiPRGBAColor(r: 0.35, g: 0.35, b: 0.39, a: 0.48),
        textStrokeRGBA: nil,
        titleStrokeWidth: 0,
        countStrokeWidth: 0,
        textGlowRGBA: nil,
        textGlowBlur: 0
    )

    // 级牌/逢人配金色高亮主题（用于掼蛋/升级当前打几列）
    static let levelCardTheme = PiPCellVisualTheme(
        fillRGBA: PiPRGBAColor(r: 0.21, g: 0.17, b: 0.08, a: 1.0),
        borderRGBA: PiPRGBAColor(r: 1.0, g: 0.82, b: 0.24, a: 0.85),
        borderWidth: 2.0,
        titleFillRGBA: PiPRGBAColor(r: 1.0, g: 0.88, b: 0.36, a: 1.0),
        countFillRGBA: PiPRGBAColor(r: 1.0, g: 0.96, b: 0.80, a: 1.0),
        textStrokeRGBA: PiPRGBAColor(r: 0.12, g: 0.08, b: 0.02, a: 0.95),
        titleStrokeWidth: 2.5,
        countStrokeWidth: 2.8,
        textGlowRGBA: PiPRGBAColor(r: 1.0, g: 0.78, b: 0.18, a: 0.35),
        textGlowBlur: 2.5
    )

    static func shouldEnableThreatHighlight(
        hasSelfHand: Bool,
        counts: [CardRank: Int],
        variant: GameVariant = .doudizhu,
        gameContext: PiPGameContext? = nil
    ) -> Bool {
        guard hasSelfHand else { return false }
        let total = counts.values.reduce(0, +)
        if let ctx = gameContext, !ctx.allowsAI {
            if ctx.decks >= 2 {
                return total <= Int(Double(ctx.totalCards) * 0.80)
            }
            return total <= max(28, ctx.totalCards - 12)
        }
        switch variant {
        case .doudizhu: return total <= 37
        case .wakeng: return total <= 36
        case .sandai: return total <= 34
        }
    }

    static func isRocketThreat(counts: [CardRank: Int], decks: Int = 1) -> Bool {
        if decks >= 2 {
            return (counts[.bigJoker] ?? 0) >= 2 && (counts[.smallJoker] ?? 0) >= 2
        }
        return (counts[.bigJoker] ?? 0) == 1 && (counts[.smallJoker] ?? 0) == 1
    }

    static func threatLevel(
        for rank: CardRank,
        counts: [CardRank: Int],
        hasSelfHand: Bool = true,
        variant: GameVariant = .doudizhu,
        gameContext: PiPGameContext? = nil
    ) -> PiPCellThreatLevel {
        let count = counts[rank] ?? 0
        guard count > 0 else { return .zero }
        let decks = gameContext?.decks ?? 1
        if shouldEnableThreatHighlight(hasSelfHand: hasSelfHand, counts: counts, variant: variant, gameContext: gameContext) {
            if (gameContext == nil ? variant == .doudizhu : (gameContext?.displayRanks.contains(.bigJoker) == true)),
               (rank == .bigJoker || rank == .smallJoker),
               isRocketThreat(counts: counts, decks: decks) {
                return .rocket
            }
            if gameContext?.builtInSandaiOrThreeCap == true || (gameContext == nil && variant == .sandai) {
                if rank == .three && count == 3 {
                    return .fourBomb
                }
            }
            if rank != .bigJoker && rank != .smallJoker && count >= 4 {
                return .fourBomb
            }
        }
        if let ctx = gameContext, ctx.hasLevelCard && rank == ctx.currentLevelRank {
            return .levelCard
        }
        return .normal
    }

    static func theme(
        for rank: CardRank,
        counts: [CardRank: Int],
        hasSelfHand: Bool = true,
        variant: GameVariant = .doudizhu,
        gameContext: PiPGameContext? = nil
    ) -> PiPCellVisualTheme {
        switch threatLevel(for: rank, counts: counts, hasSelfHand: hasSelfHand, variant: variant, gameContext: gameContext) {
        case .fourBomb: return fourBombTheme
        case .rocket: return rocketTheme
        case .levelCard: return levelCardTheme
        case .normal: return normalTheme
        case .zero: return zeroTheme
        }
    }
}

private extension PiPGameContext {
    var builtInSandaiOrThreeCap: Bool {
        gameId == "sandai_shaanxi_3p"
    }
}

enum PiPBoardHeaderFormatter {
    static func format(
        roundSequence: Int,
        landlordSeat: LandlordSeat,
        totalRemaining: Int,
        isPaused: Bool,
        variant: GameVariant = .doudizhu,
        gameContext: PiPGameContext? = nil
    ) -> String {
        var parts: [String] = []
        if let ctx = gameContext {
            if ctx.gameId == "doudizhu_classic_3p" {
                parts.append("第\(roundSequence)局")
                if let badge = landlordSeat.shortPiPBadge {
                    parts.append(badge)
                }
            } else {
                parts.append("\(ctx.gameShortName)·\(ctx.platformShortName)·第\(roundSequence)局")
                if let seatSummary = ctx.activeOpponentSeatSummary {
                    parts.append(seatSummary)
                }
                if ctx.undealtReserveCount > 0 {
                    parts.append("留\(ctx.undealtReserveCount)")
                }
                if ctx.hasLevelCard {
                    parts.append("打\(ctx.currentLevelRank.displayTitle)")
                    if ctx.hasFengRenPei {
                        parts.append("配\(ctx.fengRenPeiRemaining)")
                    }
                }
            }
        } else {
            switch variant {
            case .doudizhu:
                parts.append("第\(roundSequence)局")
                if let badge = landlordSeat.shortPiPBadge {
                    parts.append(badge)
                }
            case .wakeng:
                parts.append("挖坑·第\(roundSequence)局")
            case .sandai:
                parts.append("三代·第\(roundSequence)局")
            }
        }
        parts.append("余\(totalRemaining)")
        if isPaused {
            parts.append("暂停")
        }
        return parts.joined(separator: "·")
    }
}

struct DouZeroRightPanelLayoutSpec: Equatable, Sendable {
    let microTag: String
    let microTagColor: PiPRGBAColor
    let line1: String
    let line1FontSize: CGFloat
    let line2: String?
    let line2FontSize: CGFloat
    let mainColor: PiPRGBAColor
    let isStandby: Bool
    let isHardFuse: Bool
}

enum DouZeroRightPanelFormatter {
    static func format(
        recommendation: DouZeroRecommendation?,
        style: DouZeroPlayStyle,
        alertBanner: String?,
        isHardFuse: Bool,
        rightPlayConfirmationText: String? = nil
    ) -> DouZeroRightPanelLayoutSpec {
        let amber = PiPRGBAColor(r: 1.0, g: 0.76, b: 0.18, a: 1.0)
        let red = PiPRGBAColor(r: 1.0, g: 0.34, b: 0.30, a: 1.0)
        let orange = PiPRGBAColor(r: 1.0, g: 0.58, b: 0.0, a: 1.0)
        let cyanTag = PiPRGBAColor(r: 0.35, g: 0.82, b: 0.99, a: 1.0)
        let cyanMain = PiPRGBAColor(r: 0.88, g: 0.98, b: 1.0, a: 1.0)
        let goldMain = PiPRGBAColor(r: 1.0, g: 0.86, b: 0.24, a: 1.0)
        let passMain = PiPRGBAColor(r: 0.82, g: 0.86, b: 0.92, a: 1.0)
        let standbyGray = PiPRGBAColor(r: 0.48, g: 0.52, b: 0.60, a: 0.92)
        let rightConfirmMint = PiPRGBAColor(r: 0.52, g: 0.90, b: 0.72, a: 1.0)

        // 1. Hard fuse: missing >= 3, over-deduction, or logic conflict
        if isHardFuse || (recommendation == nil && isSevereAlertBanner(alertBanner)) {
            let alert = alertBanner ?? "账本异常"
            let isOver = alert.contains("多扣") || alert.contains("矛盾")
            let topMain = alert.count <= 5 ? alert : "账本异常"
            return DouZeroRightPanelLayoutSpec(
                microTag: isOver ? "异常熔断" : "漏牌熔断",
                microTagColor: isOver ? red : amber,
                line1: topMain,
                line1FontSize: topMain.count <= 3 ? 58 : 48,
                line2: "先核账",
                line2FontSize: 36,
                mainColor: isOver ? red : amber,
                isStandby: false,
                isHardFuse: true
            )
        }

        // 2. Standby OR right-seat just recorded confirmation
        guard let rec = recommendation, rec.kind != .waitingTurn, !rec.primaryLabel.isEmpty else {
            if let confirm = rightPlayConfirmationText, !confirm.isEmpty {
                let isShort = confirm.count <= 6
                let line1 = isShort ? confirm : "已记右"
                let line2: String? = isShort ? nil : String(confirm.dropFirst(3))
                return DouZeroRightPanelLayoutSpec(
                    microTag: "已入账·等左",
                    microTagColor: rightConfirmMint,
                    line1: line1,
                    line1FontSize: isShort ? 42 : 48,
                    line2: line2,
                    line2FontSize: line2 == nil ? 0 : 36,
                    mainColor: rightConfirmMint,
                    isStandby: false,
                    isHardFuse: false
                )
            }
            return DouZeroRightPanelLayoutSpec(
                microTag: "斗零·\(style.pipStyleTag)",
                microTagColor: standbyGray,
                line1: "待命",
                line1FontSize: 48,
                line2: nil,
                line2FontSize: 0,
                mainColor: standbyGray,
                isStandby: true,
                isHardFuse: false
            )
        }

        // 3. Top micro-tag: mild missing (orange 参·漏1/参·漏2) takes priority over normal style tag
        let mildCount = rec.missingCardWarningCount
        let microTag: String
        let microColor: PiPRGBAColor
        if rec.isCannotBeatShortCircuit {
            microTag = mildCount > 0 ? "参·漏\(mildCount)" : "要不起·0ms"
            microColor = mildCount > 0 ? orange : amber
        } else if rec.isGuaranteedWin {
            microTag = rec.isEndgameSolved ? "必胜·算杀" : "必胜·100%"
            microColor = goldMain
        } else if mildCount > 0 {
            microTag = "参·漏\(mildCount)"
            microColor = orange
        } else if rec.isEndgameSolved {
            microTag = "算杀·\(rec.winPercentInt)%"
            microColor = goldMain
        } else if rec.kind == .bidding {
            microTag = "叫牌·WP"
            microColor = cyanTag
        } else {
            microTag = "荐出·\(rec.style.pipStyleTag)"
            microColor = cyanTag
        }

        if rec.isCannotBeatShortCircuit || rec.primaryLabel.hasPrefix("要不起") {
            let targetText = (rec.alternativeLabel?.isEmpty == false)
                ? "已记\(rec.alternativeLabel!)"
                : String(rec.primaryLabel.replacingOccurrences(of: "要不起·", with: ""))
            return DouZeroRightPanelLayoutSpec(
                microTag: microTag,
                microTagColor: microColor,
                line1: "要不起",
                line1FontSize: 56,
                line2: targetText.isEmpty ? nil : targetText,
                line2FontSize: targetText.isEmpty ? 0 : (targetText.count <= 6 ? 36 : 30),
                mainColor: passMain,
                isStandby: false,
                isHardFuse: false
            )
        }

        // 4. Special handling for bidding / pass / rocket / bombs
        if rec.kind == .pass || rec.primaryLabel == "不要" || rec.primaryLabel == "不出" {
            return DouZeroRightPanelLayoutSpec(
                microTag: microTag,
                microTagColor: microColor,
                line1: "不要",
                line1FontSize: 68,
                line2: nil,
                line2FontSize: 0,
                mainColor: passMain,
                isStandby: false,
                isHardFuse: false
            )
        }

        if rec.kind == .bidding {
            // v1.0.1 三档：不叫 / 可叫(不抢) / 抢地主；第二行给出蒙特卡洛期望胜率。
            let isPassBid = (rec.primaryLabel == DouZeroBiddingTier.pass.rawValue)
            let mainClr = isPassBid ? passMain : goldMain
            let pct = "\(rec.winPercentInt)%"
            let line1: String
            let line2: String?
            switch rec.primaryLabel {
            case DouZeroBiddingTier.callNoGrab.rawValue:
                line1 = "可叫"
                line2 = "不抢 \(pct)"
            case DouZeroBiddingTier.mustGrab.rawValue, DouZeroBiddingTier.mustGrab.visualLabel:
                line1 = "抢地主"
                line2 = pct
            case "叫1分", "叫2分", "叫3分":
                line1 = rec.primaryLabel
                line2 = pct
            default:
                line1 = rec.primaryLabel.count <= 4 ? rec.primaryLabel : String(rec.primaryLabel.prefix(4))
                line2 = isPassBid ? pct : nil
            }
            return DouZeroRightPanelLayoutSpec(
                microTag: microTag,
                microTagColor: microColor,
                line1: line1,
                line1FontSize: line1.count <= 2 ? 68 : 52,
                line2: line2,
                line2FontSize: line2 == nil ? 0 : 36,
                mainColor: mainClr,
                isStandby: false,
                isHardFuse: false
            )
        }

        let play = DoudizhuRules.classify(rec.recommendedCards)
        let isBombOrRocket = (play?.handType == .bomb || play?.handType == .rocket || rec.primaryLabel == "王炸" || rec.primaryLabel.hasPrefix("炸"))
        let chosenColor = isBombOrRocket ? goldMain : cyanMain

        let formatted = splitLinesForRightPanel(primaryLabel: rec.primaryLabel, cards: rec.recommendedCards, handPlay: play)
        return DouZeroRightPanelLayoutSpec(
            microTag: microTag,
            microTagColor: microColor,
            line1: formatted.line1,
            line1FontSize: formatted.line1Font,
            line2: formatted.line2,
            line2FontSize: formatted.line2Font,
            mainColor: chosenColor,
            isStandby: false,
            isHardFuse: false
        )
    }

    private static func isSevereAlertBanner(_ banner: String?) -> Bool {
        guard let banner, !banner.isEmpty else { return false }
        if banner.contains("多扣") || banner.contains("矛盾") || banner.contains("异常") {
            return true
        }
        if banner.hasPrefix("漏") {
            let digits = banner.filter(\.isNumber)
            if let val = Int(digits), val >= 3 {
                return true
            }
        }
        return false
    }

    private static func splitLinesForRightPanel(
        primaryLabel: String,
        cards: [CardRank],
        handPlay: HandPlay?
    ) -> (line1: String, line1Font: CGFloat, line2: String?, line2Font: CGFloat) {
        if let play = handPlay {
            let lines = DoudizhuMoveFormatter.rightPanelLines(for: play)
            return (lines.line1, CGFloat(lines.line1Font), lines.line2, CGFloat(lines.line2Font))
        }

        // String-based fallback when cards array is empty in synthetic unit tests (e.g. primaryLabel = "3-9顺", "三8带3").
        if primaryLabel.count <= 3 {
            let sz: CGFloat = primaryLabel.count == 1 ? 74 : (primaryLabel.count == 2 ? 70 : 62)
            return (primaryLabel, sz, nil, 0)
        }
        if primaryLabel.hasSuffix("顺") {
            let core = String(primaryLabel.dropLast())
            return (core, 52, "顺子", 46)
        }
        if primaryLabel.hasSuffix("连对") {
            let core = String(primaryLabel.dropLast(2))
            return (core, 52, "连对", 46)
        }
        if primaryLabel.hasSuffix("连") {
            let core = String(primaryLabel.dropLast())
            return (core, 52, "连对", 46)
        }
        if let range = primaryLabel.range(of: "带") {
            let head = String(primaryLabel[..<range.lowerBound])
            let tail = String(primaryLabel[range.lowerBound...])
            return (head, 50, tail, 45)
        }
        let mid = primaryLabel.index(primaryLabel.startIndex, offsetBy: (primaryLabel.count + 1) / 2)
        return (String(primaryLabel[..<mid]), 48, String(primaryLabel[mid...]), 44)
    }
}

#if canImport(CoreGraphics) && canImport(CoreVideo)
enum PiPCoreGraphicsBackdropRenderer {
    static let singleRowCanvasSize = CGSize(width: 1600, height: 200)
    static let headerLeftMaxX: CGFloat = 440
    static let headerCenterSafeRange: ClosedRange<CGFloat> = 620...980
    static let headerRightMinX: CGFloat = 1440

    // v0.9.1 Split-mode constants (canvas stays 1600x200 strictly):
    static let leftBoardWidthWithAI: CGFloat = 1296
    static let dividerXWithAI: CGFloat = 1298
    static let rightPanelStartX: CGFloat = 1300
    static let rightPanelWidth: CGFloat = 300
    static let headerHeightWithAI: CGFloat = 30

    static func makePixelBuffer(size: CGSize) -> CVPixelBuffer? {
        var pixelBuffer: CVPixelBuffer?
        let attrs: [CFString: Any] = [
            kCVPixelBufferCGImageCompatibilityKey: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey: true,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
            kCVPixelBufferMetalCompatibilityKey: true,
        ]
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            Int(size.width),
            Int(size.height),
            kCVPixelFormatType_32BGRA,
            attrs as CFDictionary,
            &pixelBuffer
        )
        guard status == kCVReturnSuccess else { return nil }
        return pixelBuffer
    }

    static func makeCGColor(_ rgba: PiPRGBAColor) -> CGColor {
        CGColor(srgbRed: rgba.r, green: rgba.g, blue: rgba.b, alpha: rgba.a)
    }

    static func fillCharcoalBackdrop(in context: CGContext, canvasSize: CGSize) {
        let bounds = CGRect(origin: .zero, size: canvasSize)
        context.setFillColor(makeCGColor(PiPThreatStyleResolver.backdropRGBA))
        context.fill(bounds)
    }

    /// 伪装态纯黑极简渲染：整块画布全黑，仅右侧极简显示数字「0」，零牌面/余牌/建议泄露。
    static func drawDisguiseCalculatorFrame(in context: CGContext, canvasSize: CGSize) {
        let bounds = CGRect(origin: .zero, size: canvasSize)
        context.saveGState()
        context.setFillColor(CGColor(srgbRed: 0.0, green: 0.0, blue: 0.0, alpha: 1.0))
        context.fill(bounds)
        context.restoreGState()

        let digitRect = CGRect(
            x: max(12, canvasSize.width - 140),
            y: max(8, (canvasSize.height - 92) * 0.5),
            width: 108,
            height: 92
        )
        drawTwoPassCenteredText(
            in: context,
            text: "0",
            fontSize: 64,
            inTopDownRect: digitRect,
            fillColor: makeCGColor(PiPRGBAColor(r: 0.78, g: 0.78, b: 0.80, a: 0.92)),
            strokeColor: nil,
            strokeWidth: 0,
            glowColor: nil,
            glowBlur: 0
        )
    }

    static func singleRowCellRect(
        for rank: CardRank,
        canvasSize: CGSize = singleRowCanvasSize,
        areaWidth: CGFloat? = nil,
        topOffset: CGFloat = 24,
        boardHeight: CGFloat = 176,
        ranks: [CardRank] = CardRank.allCases
    ) -> CGRect {
        let effectiveWidth = areaWidth ?? canvasSize.width
        let colWidth = effectiveWidth / CGFloat(max(1, ranks.count))
        let idx = ranks.firstIndex(of: rank) ?? 0
        let hInset: CGFloat = effectiveWidth < 1400 ? 2.5 : 3.5
        return CGRect(
            x: CGFloat(idx) * colWidth + hInset,
            y: topOffset + 3,
            width: colWidth - hInset * 2,
            height: boardHeight - 8
        )
    }

    static func cellBackgroundSamplePoint(for rank: CardRank, areaWidth: CGFloat? = nil) -> (x: Int, y: Int) {
        let topOff: CGFloat = (areaWidth ?? 1600) < 1400 ? headerHeightWithAI : 24
        let boardH: CGFloat = 200 - topOff
        let rect = singleRowCellRect(for: rank, areaWidth: areaWidth, topOffset: topOff, boardHeight: boardH)
        return (Int(rect.minX + 8), Int(rect.minY + 8))
    }

    static func drawTwoPassCenteredText(
        in context: CGContext,
        text: String,
        fontSize: CGFloat,
        inTopDownRect rect: CGRect,
        fillColor: CGColor,
        strokeColor: CGColor?,
        strokeWidth: CGFloat,
        glowColor: CGColor?,
        glowBlur: CGFloat,
        maxWidthFit: CGFloat? = nil
    ) {
        #if canImport(CoreText)
        func makeLine(_ sz: CGFloat) -> (CTLine, CGFloat, CGFloat, CGFloat)? {
            let font = CTFontCreateUIFontForLanguage(.emphasizedSystem, sz, nil)
                ?? CTFontCreateWithName("HelveticaNeue-Bold" as CFString, sz, nil)
            let attrs: [CFString: Any] = [
                kCTFontAttributeName: font,
                kCTForegroundColorFromContextAttributeName: kCFBooleanTrue as Any,
            ]
            guard let attrStr = CFAttributedStringCreate(kCFAllocatorDefault, text as CFString, attrs as CFDictionary) else {
                return nil
            }
            let line = CTLineCreateWithAttributedString(attrStr)
            var ascent: CGFloat = 0
            var descent: CGFloat = 0
            var leading: CGFloat = 0
            let w = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))
            return (line, w, ascent, descent)
        }

        var chosenSize = fontSize
        guard var measured = makeLine(chosenSize) else { return }
        if let maxWidthFit, measured.1 > maxWidthFit, measured.1 > 0 {
            let ratio = maxWidthFit / measured.1
            chosenSize = max(14, chosenSize * ratio)
            if let shrunk = makeLine(chosenSize) {
                measured = shrunk
            }
        }

        let (line, lineWidth, ascent, descent) = measured
        let originX = rect.midX - lineWidth * 0.5
        let baselineY = rect.midY + (ascent - descent) * 0.5

        context.saveGState()
        context.translateBy(x: originX, y: baselineY)
        context.scaleBy(x: 1.0, y: -1.0)
        context.textMatrix = .identity

        // Pass 1: crisp rounded outer stroke (+ optional subtle glow) beneath the glyph core.
        if let strokeColor, strokeWidth > 0 {
            context.setLineJoin(.round)
            context.setLineCap(.round)
            context.setLineWidth(strokeWidth)
            context.setStrokeColor(strokeColor)
            if let glowColor, glowBlur > 0 {
                context.setShadow(offset: .zero, blur: glowBlur, color: glowColor)
            } else {
                context.setShadow(offset: .zero, blur: 0, color: nil)
            }
            context.setTextDrawingMode(.stroke)
            context.textPosition = .zero
            CTLineDraw(line, context)
        }

        // Pass 2: sharp pure solid fill on top so stroke never muddies or thins the glyph interior.
        context.setShadow(offset: .zero, blur: 0, color: nil)
        context.setFillColor(fillColor)
        context.setTextDrawingMode(.fill)
        context.textPosition = .zero
        CTLineDraw(line, context)

        context.restoreGState()
        #endif
    }

    static func drawSingleRowCells(
        in context: CGContext,
        counts: [CardRank: Int],
        hasSelfHand: Bool,
        canvasSize: CGSize = singleRowCanvasSize,
        areaWidth: CGFloat? = nil,
        topOffset: CGFloat = 24,
        boardHeight: CGFloat = 176,
        titleFontSize: CGFloat = 38,
        countFontSize: CGFloat = 44,
        ranks: [CardRank] = CardRank.allCases,
        variant: GameVariant = .doudizhu,
        gameContext: PiPGameContext? = nil
    ) {
        let effectiveWidth = areaWidth ?? canvasSize.width
        for rank in ranks {
            let cellRect = singleRowCellRect(
                for: rank,
                canvasSize: canvasSize,
                areaWidth: effectiveWidth,
                topOffset: topOffset,
                boardHeight: boardHeight,
                ranks: ranks
            )
            let count = counts[rank] ?? 0
            let theme = PiPThreatStyleResolver.theme(
                for: rank,
                counts: counts,
                hasSelfHand: hasSelfHand,
                variant: variant,
                gameContext: gameContext
            )
            let corner: CGFloat = effectiveWidth < 1400 ? 8 : 10
            let cellPath = CGPath(roundedRect: cellRect, cornerWidth: corner, cornerHeight: corner, transform: nil)

            context.saveGState()
            context.setFillColor(makeCGColor(theme.fillRGBA))
            context.addPath(cellPath)
            context.fillPath()

            if let border = theme.borderRGBA, theme.borderWidth > 0 {
                context.setStrokeColor(makeCGColor(border))
                context.setLineWidth(CGFloat(theme.borderWidth))
                context.addPath(cellPath)
                context.strokePath()
            }
            context.restoreGState()

            let titleRect = CGRect(
                x: cellRect.minX,
                y: cellRect.minY + 6,
                width: cellRect.width,
                height: cellRect.height * 0.44
            )
            let countRect = CGRect(
                x: cellRect.minX,
                y: cellRect.minY + cellRect.height * 0.44,
                width: cellRect.width,
                height: cellRect.height * 0.54
            )
            let strokeCG = theme.textStrokeRGBA.map(makeCGColor)
            let glowCG = theme.textGlowRGBA.map(makeCGColor)

            drawTwoPassCenteredText(
                in: context,
                text: rank.displayTitle,
                fontSize: titleFontSize,
                inTopDownRect: titleRect,
                fillColor: makeCGColor(theme.titleFillRGBA),
                strokeColor: strokeCG,
                strokeWidth: CGFloat(theme.titleStrokeWidth),
                glowColor: glowCG,
                glowBlur: CGFloat(theme.textGlowBlur),
                maxWidthFit: cellRect.width - 8
            )

            drawTwoPassCenteredText(
                in: context,
                text: "\(count)",
                fontSize: countFontSize,
                inTopDownRect: countRect,
                fillColor: makeCGColor(theme.countFillRGBA),
                strokeColor: strokeCG,
                strokeWidth: CGFloat(theme.countStrokeWidth),
                glowColor: glowCG,
                glowBlur: CGFloat(theme.textGlowBlur),
                maxWidthFit: cellRect.width - 8
            )
        }
    }

    @discardableResult
    static func drawHeaderTimerPill(
        in context: CGContext,
        canvasSize: CGSize,
        rightEdgeX: CGFloat? = nil,
        pillY: CGFloat = 3,
        pillHeight: CGFloat = 20,
        fontSize: CGFloat = 14,
        timerBanner: AutoCaptureTimerBanner
    ) -> CGFloat {
        guard timerBanner.phase != .idle, !timerBanner.text.isEmpty else {
            return 0
        }

        let isExpiring = timerBanner.phase == .expiringSoon
        let isStopped = timerBanner.phase == .stopped

        let pillFill: PiPRGBAColor = {
            if isStopped {
                return PiPRGBAColor(r: 0.94, g: 0.22, b: 0.19, a: 0.98)
            }
            if isExpiring {
                return PiPRGBAColor(r: 1.0, g: 0.84, b: 0.04, a: 0.98)
            }
            return PiPRGBAColor(r: 0.17, g: 0.20, b: 0.25, a: 0.96)
        }()

        let textColor: PiPRGBAColor = isExpiring
            ? PiPRGBAColor(r: 0.10, g: 0.08, b: 0.02, a: 1.0)
            : PiPRGBAColor(r: 1.0, g: 1.0, b: 1.0, a: 1.0)

        let dotColor: PiPRGBAColor? = {
            switch timerBanner.phase {
            case .running:
                return PiPRGBAColor(r: 0.19, g: 0.82, b: 0.35, a: 1.0)
            case .stopped:
                return PiPRGBAColor(r: 1.0, g: 0.92, b: 0.92, a: 1.0)
            case .expiringSoon, .idle:
                return nil
            }
        }()

        let approxTextWidth = CGFloat(max(timerBanner.text.count, 3)) * (fontSize * 0.78)
        let dotSpace: CGFloat = dotColor != nil ? 15 : 0
        let pillW = min(148, max(76, approxTextWidth + dotSpace + 22))
        let anchorRight = rightEdgeX ?? (canvasSize.width - 12)
        let pillX = anchorRight - pillW
        let pillRect = CGRect(x: pillX, y: pillY, width: pillW, height: pillHeight)
        let pillPath = CGPath(roundedRect: pillRect, cornerWidth: 6, cornerHeight: 6, transform: nil)

        context.saveGState()
        context.setFillColor(makeCGColor(pillFill))
        context.addPath(pillPath)
        context.fillPath()

        if let dotColor {
            let dotRect = CGRect(x: pillRect.minX + 7, y: pillRect.midY - 3.5, width: 7, height: 7)
            context.setFillColor(makeCGColor(dotColor))
            context.fillEllipse(in: dotRect)
        }
        context.restoreGState()

        let textRect = CGRect(
            x: pillRect.minX + (dotColor != nil ? 14 : 4),
            y: pillRect.minY,
            width: pillRect.width - (dotColor != nil ? 16 : 8),
            height: pillRect.height
        )
        drawTwoPassCenteredText(
            in: context,
            text: timerBanner.text,
            fontSize: fontSize,
            inTopDownRect: textRect,
            fillColor: makeCGColor(textColor),
            strokeColor: nil,
            strokeWidth: 0,
            glowColor: nil,
            glowBlur: 0,
            maxWidthFit: textRect.width - 4
        )
        return pillW + 12
    }

    @discardableResult
    static func drawHeaderCenterPill(
        in context: CGContext,
        canvasSize: CGSize,
        safeRange: ClosedRange<CGFloat> = headerCenterSafeRange,
        pillY: CGFloat = 3,
        pillHeight: CGFloat = 20,
        fontSize: CGFloat = 14,
        alertBanner: String?,
        recommendation: DouZeroRecommendation?
    ) -> CGRect? {
        let centerZoneMidX = (safeRange.lowerBound + safeRange.upperBound) * 0.5
        let maxCenterWidth: CGFloat = safeRange.upperBound - safeRange.lowerBound

        // Priority 1: Ledger alert pill.
        if let alert = alertBanner, !alert.isEmpty {
            let isOverDeduct = alert.contains("多扣")
            let fill = isOverDeduct
                ? PiPRGBAColor(r: 0.90, g: 0.22, b: 0.21, a: 0.98)
                : PiPRGBAColor(r: 0.98, g: 0.68, b: 0.14, a: 0.98)
            let textColor = isOverDeduct
                ? PiPRGBAColor(r: 1.0, g: 1.0, b: 1.0, a: 1.0)
                : PiPRGBAColor(r: 0.10, g: 0.07, b: 0.02, a: 1.0)
            let approxW = CGFloat(max(alert.count, 3)) * 13.5 + 24
            let pillW = min(maxCenterWidth, max(92, approxW))
            let pillX = max(safeRange.lowerBound, min(safeRange.upperBound - pillW, centerZoneMidX - pillW * 0.5))
            let pillRect = CGRect(x: pillX, y: pillY, width: pillW, height: pillHeight)
            let pillPath = CGPath(roundedRect: pillRect, cornerWidth: 6, cornerHeight: 6, transform: nil)

            context.saveGState()
            context.setFillColor(makeCGColor(fill))
            context.addPath(pillPath)
            context.fillPath()
            context.restoreGState()

            drawTwoPassCenteredText(
                in: context,
                text: alert,
                fontSize: fontSize,
                inTopDownRect: pillRect,
                fillColor: makeCGColor(textColor),
                strokeColor: nil,
                strokeWidth: 0,
                glowColor: nil,
                glowBlur: 0,
                maxWidthFit: pillW - 8
            )
            return pillRect
        }

        // Priority 2 (legacy 1600px header only): compact AI pill when recommendation != nil.
        guard let rec = recommendation else { return nil }
        let compactText = rec.pipCompactText
        guard !compactText.isEmpty else { return nil }

        let isPassive = (rec.kind == .pass || rec.primaryLabel == "不叫")
        let fillRGBA = isPassive
            ? PiPRGBAColor(r: 0.149, g: 0.165, b: 0.204, a: 0.96)
            : PiPRGBAColor(r: 0.106, g: 0.227, b: 0.294, a: 0.98)
        let borderRGBA = isPassive
            ? PiPRGBAColor(r: 0.58, g: 0.64, b: 0.72, a: 0.75)
            : PiPRGBAColor(r: 0.220, g: 0.741, b: 0.973, a: 0.95)
        let textRGBA = isPassive
            ? PiPRGBAColor(r: 0.90, g: 0.92, b: 0.95, a: 1.0)
            : PiPRGBAColor(r: 0.88, g: 0.97, b: 1.0, a: 1.0)

        let approxW = CGFloat(max(compactText.count, 4)) * 12.5 + 24
        let pillW = min(maxCenterWidth, max(108, approxW))
        let pillX = max(safeRange.lowerBound, min(safeRange.upperBound - pillW, centerZoneMidX - pillW * 0.5))
        let pillRect = CGRect(x: pillX, y: pillY, width: pillW, height: pillHeight)
        let pillPath = CGPath(roundedRect: pillRect, cornerWidth: 6, cornerHeight: 6, transform: nil)

        context.saveGState()
        context.setFillColor(makeCGColor(fillRGBA))
        context.addPath(pillPath)
        context.fillPath()
        context.setStrokeColor(makeCGColor(borderRGBA))
        context.setLineWidth(1.2)
        context.addPath(pillPath)
        context.strokePath()
        context.restoreGState()

        drawTwoPassCenteredText(
            in: context,
            text: compactText,
            fontSize: 13.5,
            inTopDownRect: pillRect,
            fillColor: makeCGColor(textRGBA),
            strokeColor: nil,
            strokeWidth: 0,
            glowColor: nil,
            glowBlur: 0
        )
        return pillRect
    }

    static func drawRightDouZeroPanel(
        in context: CGContext,
        canvasSize: CGSize,
        recommendation: DouZeroRecommendation?,
        style: DouZeroPlayStyle,
        alertBanner: String?,
        isHardFuse: Bool,
        rightPlayConfirmationText: String? = nil
    ) {
        let panelX = rightPanelStartX
        let panelW = canvasSize.width - panelX
        guard panelW >= 240 else { return }

        let spec = DouZeroRightPanelFormatter.format(
            recommendation: recommendation,
            style: style,
            alertBanner: alertBanner,
            isHardFuse: isHardFuse,
            rightPlayConfirmationText: rightPlayConfirmationText
        )

        // Vertical subtle divider at x = 1298
        context.saveGState()
        context.setFillColor(CGColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 0.16))
        context.fill(CGRect(x: dividerXWithAI - 1, y: 8, width: 2, height: canvasSize.height - 16))

        // Dedicated full-height 300x200 panel background
        let bgRGBA: PiPRGBAColor = spec.isHardFuse
            ? PiPThreatStyleResolver.rightPanelHardFuseBackdropRGBA
            : (spec.isStandby
                ? PiPThreatStyleResolver.rightPanelStandbyBackdropRGBA
                : PiPThreatStyleResolver.rightPanelBackdropRGBA)
        let panelRect = CGRect(x: panelX, y: 0, width: panelW, height: canvasSize.height)
        context.setFillColor(makeCGColor(bgRGBA))
        context.fill(panelRect)

        // Crisp 4px accent strip at top of right DouZero panel
        let stripColor: PiPRGBAColor = spec.isHardFuse
            ? PiPRGBAColor(r: 0.96, g: 0.34, b: 0.24, a: 1.0)
            : ((recommendation?.missingCardWarningCount ?? 0) > 0
                ? PiPRGBAColor(r: 1.0, g: 0.58, b: 0.0, a: 1.0)
                : (spec.isStandby
                    ? PiPRGBAColor(r: 0.30, g: 0.34, b: 0.42, a: 0.60)
                    : PiPRGBAColor(r: 0.22, g: 0.74, b: 0.97, a: 0.98)))
        context.setFillColor(makeCGColor(stripColor))
        context.fill(CGRect(x: panelX, y: 0, width: panelW, height: 4))
        context.restoreGState()

        let innerWidth = panelW - 16
        let microRect = CGRect(x: panelX + 8, y: 8, width: innerWidth, height: 34)
        drawTwoPassCenteredText(
            in: context,
            text: spec.microTag,
            fontSize: 23,
            inTopDownRect: microRect,
            fillColor: makeCGColor(spec.microTagColor),
            strokeColor: makeCGColor(PiPRGBAColor(r: 0.03, g: 0.04, b: 0.06, a: 0.92)),
            strokeWidth: 2.0,
            glowColor: nil,
            glowBlur: 0,
            maxWidthFit: innerWidth - 8
        )

        let darkOutline = makeCGColor(PiPRGBAColor(r: 0.02, g: 0.03, b: 0.05, a: 0.96))
        if let line2 = spec.line2, !line2.isEmpty {
            let topMainRect = CGRect(x: panelX + 8, y: 46, width: innerWidth, height: 74)
            let botMainRect = CGRect(x: panelX + 8, y: 118, width: innerWidth, height: 70)
            drawTwoPassCenteredText(
                in: context,
                text: spec.line1,
                fontSize: spec.line1FontSize,
                inTopDownRect: topMainRect,
                fillColor: makeCGColor(spec.mainColor),
                strokeColor: darkOutline,
                strokeWidth: 3.4,
                glowColor: nil,
                glowBlur: 0,
                maxWidthFit: innerWidth - 8
            )
            drawTwoPassCenteredText(
                in: context,
                text: line2,
                fontSize: spec.line2FontSize,
                inTopDownRect: botMainRect,
                fillColor: makeCGColor(spec.mainColor),
                strokeColor: darkOutline,
                strokeWidth: 3.0,
                glowColor: nil,
                glowBlur: 0,
                maxWidthFit: innerWidth - 8
            )
        } else {
            let mainRect = CGRect(x: panelX + 8, y: 44, width: innerWidth, height: 148)
            drawTwoPassCenteredText(
                in: context,
                text: spec.line1,
                fontSize: spec.line1FontSize,
                inTopDownRect: mainRect,
                fillColor: makeCGColor(spec.mainColor),
                strokeColor: darkOutline,
                strokeWidth: 3.8,
                glowColor: nil,
                glowBlur: 0,
                maxWidthFit: innerWidth - 8
            )
        }
    }

    static func renderSingleRowBoardBuffer(
        counts: [CardRank: Int],
        hasSelfHand: Bool,
        headerText: String? = nil,
        alertBanner: String? = nil,
        timerBanner: AutoCaptureTimerBanner = .idle,
        recommendation: DouZeroRecommendation? = nil,
        showRightDouZeroPanel: Bool = false,
        playStyle: DouZeroPlayStyle = .balanced,
        isHardFuse: Bool = false,
        isDisguiseMode: Bool = false,
        rightPlayConfirmationText: String? = nil,
        visibleRanks: [CardRank] = CardRank.allCases,
        variant: GameVariant = .doudizhu,
        gameContext: PiPGameContext? = nil
    ) -> CVPixelBuffer? {
        let canvasSize = singleRowCanvasSize
        guard let buffer = makePixelBuffer(size: canvasSize) else { return nil }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let context = CGContext(
            data: CVPixelBufferGetBaseAddress(buffer),
            width: Int(canvasSize.width),
            height: Int(canvasSize.height),
            bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        ) else { return nil }

        if isDisguiseMode {
            context.translateBy(x: 0, y: canvasSize.height)
            context.scaleBy(x: 1, y: -1)
            drawDisguiseCalculatorFrame(in: context, canvasSize: canvasSize)
            return buffer
        }

        fillCharcoalBackdrop(in: context, canvasSize: canvasSize)
        context.translateBy(x: 0, y: canvasSize.height)
        context.scaleBy(x: 1, y: -1)

        if showRightDouZeroPanel {
            let hasAlert = (alertBanner != nil && !(alertBanner?.isEmpty ?? true))
            let isOverDeduct = alertBanner?.contains("多扣") ?? false
            let stripColor: PiPRGBAColor = isOverDeduct
                ? PiPRGBAColor(r: 0.92, g: 0.22, b: 0.20, a: 1.0)
                : (hasAlert
                    ? PiPRGBAColor(r: 0.97, g: 0.66, b: 0.16, a: 1.0)
                    : PiPRGBAColor(r: 0.34, g: 0.66, b: 0.48, a: 0.92))
            context.saveGState()
            context.setFillColor(makeCGColor(stripColor))
            context.fill(CGRect(x: 0, y: 0, width: leftBoardWidthWithAI, height: 4))
            context.restoreGState()

            if let headerText, !headerText.isEmpty {
                drawTwoPassCenteredText(
                    in: context,
                    text: headerText,
                    fontSize: 19,
                    inTopDownRect: CGRect(x: 12, y: 4, width: 320, height: 24),
                    fillColor: makeCGColor(PiPRGBAColor(r: 0.95, g: 0.95, b: 0.97, a: 1.0)),
                    strokeColor: makeCGColor(PiPRGBAColor(r: 0.03, g: 0.03, b: 0.04, a: 0.90)),
                    strokeWidth: 2.0,
                    glowColor: nil,
                    glowBlur: 0,
                    maxWidthFit: 312
                )
            }

            // Center-left header alert only (never AI pill here in v0.9.1)
            _ = drawHeaderCenterPill(
                in: context,
                canvasSize: canvasSize,
                safeRange: 520...900,
                pillY: 5,
                pillHeight: 22,
                fontSize: 15,
                alertBanner: alertBanner,
                recommendation: nil
            )

            _ = drawHeaderTimerPill(
                in: context,
                canvasSize: canvasSize,
                rightEdgeX: leftBoardWidthWithAI - 12,
                pillY: 5,
                pillHeight: 22,
                fontSize: 15,
                timerBanner: timerBanner
            )

            drawSingleRowCells(
                in: context,
                counts: counts,
                hasSelfHand: hasSelfHand,
                canvasSize: canvasSize,
                areaWidth: leftBoardWidthWithAI,
                topOffset: headerHeightWithAI,
                boardHeight: canvasSize.height - headerHeightWithAI,
                titleFontSize: 35,
                countFontSize: 42
            )

            drawRightDouZeroPanel(
                in: context,
                canvasSize: canvasSize,
                recommendation: recommendation,
                style: playStyle,
                alertBanner: alertBanner,
                isHardFuse: isHardFuse,
                rightPlayConfirmationText: rightPlayConfirmationText
            )
        } else {
            if let headerText, !headerText.isEmpty {
                let headerMaxW: CGFloat = (alertBanner == nil && recommendation == nil) ? 980 : 620
                drawTwoPassCenteredText(
                    in: context,
                    text: headerText,
                    fontSize: 15,
                    inTopDownRect: CGRect(x: 12, y: 3, width: min(headerMaxW, canvasSize.width - 180), height: 20),
                    fillColor: makeCGColor(PiPRGBAColor(r: 0.95, g: 0.95, b: 0.97, a: 1.0)),
                    strokeColor: makeCGColor(PiPRGBAColor(r: 0.03, g: 0.03, b: 0.04, a: 0.90)),
                    strokeWidth: 2.0,
                    glowColor: nil,
                    glowBlur: 0,
                    maxWidthFit: min(headerMaxW, canvasSize.width - 188)
                )
            }

            _ = drawHeaderCenterPill(
                in: context,
                canvasSize: canvasSize,
                alertBanner: alertBanner,
                recommendation: recommendation
            )

            _ = drawHeaderTimerPill(
                in: context,
                canvasSize: canvasSize,
                timerBanner: timerBanner
            )

            drawSingleRowCells(
                in: context,
                counts: counts,
                hasSelfHand: hasSelfHand,
                canvasSize: canvasSize,
                ranks: gameContext?.displayRanks ?? visibleRanks,
                variant: gameContext?.variant ?? variant,
                gameContext: gameContext
            )
        }
        return buffer
    }

    static func samplePixelBGRA(in buffer: CVPixelBuffer, x: Int, y: Int) -> (b: UInt8, g: UInt8, r: UInt8, a: UInt8)? {
        let width = CVPixelBufferGetWidth(buffer)
        let height = CVPixelBufferGetHeight(buffer)
        guard x >= 0, x < width, y >= 0, y < height else { return nil }
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
        let ptr = base.assumingMemoryBound(to: UInt8.self)
        let offset = y * bytesPerRow + x * 4
        return (ptr[offset], ptr[offset + 1], ptr[offset + 2], ptr[offset + 3])
    }
}
#endif

#if canImport(CoreMedia)
struct PiPMonotonicPTSGenerator: Sendable {
    private(set) var lastPTSSeconds: Double = 0

    mutating func nextPTS() -> CMTime {
        let hostNow = CMClockGetTime(CMClockGetHostTimeClock()).seconds
        let safeSec = max(hostNow, lastPTSSeconds + 0.002)
        lastPTSSeconds = safeSec
        return CMTime(seconds: safeSec, preferredTimescale: 1_000_000)
    }
}
#endif
