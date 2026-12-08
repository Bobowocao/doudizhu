//
// KnownLayoutCardRecognizer.swift
// DoudizhuCounterCore (Pure Swift Vision Core - Pending macOS/Xcode build)
// 1:1 native Swift port of vision/known_layout.py::KnownLayoutRecognizer.recognize_compatible.
//
import CryptoKit
import Foundation
#if canImport(UIKit)
import UIKit
#endif

struct RawGlyphDetection: Sendable {
    let box: IntRect
    let rank: CardRank?
    let bestCode: String?
    let score: Double
    let margin: Double
}

struct RawTableSeatPlay: Sendable {
    let seat: PlayerSeat
    let status: String
    let cards: [CardRank]
    let glyphs: [RawGlyphDetection]
    let box: IntRect
    let fingerprint: String?
    var isCoreMLRescued: Bool = false
    var detectedRows: Int = 1
}

struct RawTableReading: Sendable {
    let status: String
    let cards: [CardRank]
    let glyphs: [RawGlyphDetection]
    let box: IntRect?
    let fingerprint: String?
    let plays: [RawTableSeatPlay]
    let publicKittyDetected: [CardRank]
    var didCoreMLRescue: Bool = false
    var rescueElapsedMs: Double = 0.0
    var rescueMinConfidence: Double? = nil
    var coreMLAttemptedZones: Int = 0
    var coreMLAttemptedMs: Double = 0.0
    var detectedTableRows: Int = 0
    var badgeDeltaRescueLogs: [String] = []

    init(
        status: String,
        cards: [CardRank],
        glyphs: [RawGlyphDetection],
        box: IntRect?,
        fingerprint: String?,
        plays: [RawTableSeatPlay],
        publicKittyDetected: [CardRank] = [],
        didCoreMLRescue: Bool = false,
        rescueElapsedMs: Double = 0.0,
        rescueMinConfidence: Double? = nil,
        coreMLAttemptedZones: Int = 0,
        coreMLAttemptedMs: Double = 0.0,
        detectedTableRows: Int = 0,
        badgeDeltaRescueLogs: [String] = []
    ) {
        self.status = status
        self.cards = cards
        self.glyphs = glyphs
        self.box = box
        self.fingerprint = fingerprint
        self.plays = plays
        self.publicKittyDetected = publicKittyDetected
        self.didCoreMLRescue = didCoreMLRescue
        self.rescueElapsedMs = rescueElapsedMs
        self.rescueMinConfidence = rescueMinConfidence
        self.coreMLAttemptedZones = coreMLAttemptedZones
        self.coreMLAttemptedMs = coreMLAttemptedMs
        self.detectedTableRows = detectedTableRows
        self.badgeDeltaRescueLogs = badgeDeltaRescueLogs
    }
}

struct RawLayoutResult: Sendable {
    let hand: [RawGlyphDetection]
    let table: RawTableReading
    let opponentCounts: OpponentCountsResult
    let landlordHat: LandlordHatDetectionResult
    var publicKittyResult: PublicKittyDetectionResult? = nil
    var isBiddingOrDoublingStage: Bool = false
    var isSelfActionTurnVisible: Bool = false
    var isFreeLeadTurn: Bool = false
    var isCannotBeatVisible: Bool = false
    var selfTurnHitFeatures: [String] = []
    var biddingUIMode: BiddingUIMode = .waitingPreview
    let normalized: Bool
    let sourceWidth: Int
    let sourceHeight: Int
    let tableGuide: IntRect
    var visionSourceTag: String = "[Vision:Template]"
    var coreMLRescueElapsedMs: Double? = nil
    var coreMLRescueMinConfidence: Double? = nil
    var detectedTableRows: Int = 0
    var badgeDeltaRescueLogs: [String] = []
}

final class KnownLayoutCardRecognizer: @unchecked Sendable {
    #if EXTENSION_LIGHTWEIGHT_VISION
    let engineVersion = "known-layout-v2-ext-lightweight"
    private let bank: TemplateBank
    private let minMargin = 0.10

    init(templateBank: TemplateBank) {
        self.bank = templateBank
    }

    convenience init(bundle: Bundle = .main) throws {
        self.init(templateBank: try TemplateBank.loadFromBundle(bundle))
    }
    #else
    let engineVersion = "known-layout-v2-dual-coreml"
    private let bank: TemplateBank
    private let coreMLEngine: CoreMLCardVisionEngine?
    private let minMargin = 0.10

    init(templateBank: TemplateBank, coreMLEngine: CoreMLCardVisionEngine? = .shared) {
        self.bank = templateBank
        self.coreMLEngine = coreMLEngine
    }

    convenience init(bundle: Bundle = .main, coreMLEngine: CoreMLCardVisionEngine? = .shared) throws {
        self.init(templateBank: try TemplateBank.loadFromBundle(bundle), coreMLEngine: coreMLEngine)
    }
    #endif

    func recognizeCompatible(
        buffer: BGRImageBuffer,
        skipCoreMLWhenBothBadgesMissing: Bool = true,
        ruleProfile: GameRuleProfile = .profile(for: .doudizhu),
        roiProfile: PlatformROIProfile = .defaultProfile(for: .weileLegacyApp),
        skipActionButtonsScan: Bool = false,
        previousOpponentBadges: (left: Int?, right: Int?)? = nil,
        previousTopBadge: Int? = nil,
        explicitBadgeDropOverride: [PlayerSeat: Int] = [:]
    ) throws -> RawLayoutResult {
        guard buffer.isCompatibleLayout else {
            throw NSError(
                domain: "KnownLayoutCardRecognizer",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "当前自动识别仅适配 2556×1179 及同比例截图（>=800×360）"]
            )
        }

        let srcW = buffer.width
        let srcH = buffer.height
        let normalized = !(srcW == BGRImageBuffer.calibratedWidth && srcH == BGRImageBuffer.calibratedHeight)
        let calibrated = normalized
            ? buffer.resized(toWidth: BGRImageBuffer.calibratedWidth, height: BGRImageBuffer.calibratedHeight)
            : buffer

        let topBadgeROI = (roiProfile.seatLayoutCount == 2 || roiProfile.seatLayoutCount == 4)
            ? roiProfile.resolvedTopBadgeRect()
            : nil
        let maxBadge = max(20, ruleProfile.maxSelfHandCount)
        let opponentCounts = OpponentCountRecognizer.recognize(
            calibratedBuffer: calibrated,
            leftROI: roiProfile.resolvedLeftBadgeRect(),
            rightROI: roiProfile.resolvedRightBadgeRect(),
            topROI: topBadgeROI,
            maxValidBadgeCount: maxBadge
        )
        var expectedBadgeDropBySeat = explicitBadgeDropOverride
        if expectedBadgeDropBySeat[.left] == nil,
           let prevL = previousOpponentBadges?.left,
           let currL = opponentCounts.left.count,
           prevL > currL,
           (1...maxBadge).contains(prevL - currL) {
            expectedBadgeDropBySeat[.left] = prevL - currL
        }
        if expectedBadgeDropBySeat[.top] == nil,
           let prevT = previousTopBadge,
           let currT = opponentCounts.top?.count,
           prevT > currT,
           (1...maxBadge).contains(prevT - currT) {
            expectedBadgeDropBySeat[.top] = prevT - currT
        }
        if expectedBadgeDropBySeat[.right] == nil,
           let prevR = previousOpponentBadges?.right,
           let currR = opponentCounts.right.count,
           prevR > currR,
           (1...maxBadge).contains(prevR - currR) {
            expectedBadgeDropBySeat[.right] = prevR - currR
        }
        #if EXTENSION_LIGHTWEIGHT_VISION
        let allowCoreML = false
        #else
        let suppressCoreMLForMissingBadges = skipCoreMLWhenBothBadgesMissing
            && opponentCounts.left.count == nil
            && opponentCounts.right.count == nil
            && opponentCounts.top?.count == nil
            && expectedBadgeDropBySeat.isEmpty
        let allowCoreML = !suppressCoreMLForMissingBadges
        #endif

        let handRect = roiProfile.resolvedHandRect()
        let handROI = calibrated.crop(x: handRect.x, y: handRect.y, width: handRect.width, height: handRect.height)
        let tplHand = detectGlyphs(roi: handROI, offsetX: handRect.x, offsetY: handRect.y, allowJokers: ruleProfile.hasJokers)
        let rawTable = detectTable(
            image: calibrated,
            allowCoreML: allowCoreML,
            ruleProfile: ruleProfile,
            roiProfile: roiProfile,
            expectedBadgeDropBySeat: expectedBadgeDropBySeat
        )
        let handOutcome = applyHandDualEngineRescueIfNeeded(
            tplHand: tplHand,
            handROI: handROI,
            calibrated: calibrated,
            isSettlement: rawTable.status == "settlement",
            allowCoreML: allowCoreML
        )
        let rawHand = (!ruleProfile.hasJokers || ruleProfile.variant != .doudizhu || ruleProfile.rankCapsOverride != nil)
            ? Self.enforceRuleProfileHandLimits(handOutcome.hand, ruleProfile: ruleProfile)
            : handOutcome.hand
        let handRescued = handOutcome.rescued
        let handRescueMs = handOutcome.elapsedMs
        let handRescueMinConf = handOutcome.minConf
        let didAnyRescue = handRescued || rawTable.didCoreMLRescue
        let totalRescueMs = (handRescued ? handRescueMs : 0.0) + (rawTable.didCoreMLRescue ? rawTable.rescueElapsedMs : 0.0)
        let combinedRescueMinConf: Double? = [handRescueMinConf, rawTable.rescueMinConfidence].compactMap { $0 }.min()
        let totalAttemptedZones = rawTable.coreMLAttemptedZones + handOutcome.attemptedZones
        let totalAttemptedMs = rawTable.coreMLAttemptedMs + handOutcome.attemptedMs
        let visionTag: String = {
            if didAnyRescue {
                let confStr = combinedRescueMinConf.map { String(format: "%.2f", $0) } ?? "-"
                return String(format: "[Vision:CoreML-Rescue,耗时=%.1fms,minConf=%@]", totalRescueMs, confStr)
            }
            if totalAttemptedZones > 0 {
                return String(format: "[Vision:Template(CoreML空扫=%d区,耗时=%.1fms)]", totalAttemptedZones, totalAttemptedMs)
            }
            return "[Vision:Template]"
        }()

        let shouldSkipDouZeroVisualMeta = skipActionButtonsScan || !ruleProfile.allowsAI
        let landlordHat: LandlordHatDetectionResult
        let publicKittyResult: PublicKittyDetectionResult?
        let isBiddingOrDoubling: Bool
        let isSelfActionTurn: Bool
        let isFreeLeadTurn: Bool
        let isCannotBeatVisible: Bool
        let selfTurnHitFeatures: [String]
        let biddingUIMode: BiddingUIMode

        if shouldSkipDouZeroVisualMeta {
            landlordHat = LandlordHatDetectionResult(detectedSeat: .unknown, confidence: 0, selfScore: 0, leftScore: 0, rightScore: 0)
            publicKittyResult = nil
            isBiddingOrDoubling = false
            isSelfActionTurn = false
            isFreeLeadTurn = false
            isCannotBeatVisible = false
            selfTurnHitFeatures = []
            biddingUIMode = .waitingPreview
        } else {
            landlordHat = LandlordIdentityRecognizer.detectHat(in: calibrated)
            publicKittyResult = PublicKittyRecognizer.recognize(
                in: calibrated,
                templateBank: bank,
                doublingStageCards: rawTable.publicKittyDetected
            )
            let hasOppTable = rawTable.plays.contains {
                ($0.seat == .left || $0.seat == .right) && $0.status == "visible" && !$0.cards.isEmpty
            }
            let hasSelfTable = rawTable.plays.contains {
                $0.seat == .selfSeat && $0.status == "visible" && !$0.cards.isEmpty
            }
            let validHandCount = rawHand.compactMap(\.rank).count
            let leftNilOr17 = (opponentCounts.left.count == nil || opponentCounts.left.count == 17)
            let rightNilOr17 = (opponentCounts.right.count == nil || opponentCounts.right.count == 17)
            let isStrictSeventeenOpening = (validHandCount == 17)
                && (opponentCounts.left.count == 17)
                && (opponentCounts.right.count == 17)
            let allowScoreModeContext = (validHandCount == 17 || validHandCount == 0) && leftNilOr17 && rightNilOr17

            let buttonSignals = scanActionButtonSignals(
                in: calibrated,
                hasOpponentTablePlay: hasOppTable,
                hasSelfTablePlay: hasSelfTable,
                isSettlement: rawTable.status == "settlement",
                isDoublingKittyEnlarged: (publicKittyResult?.source == .doublingCenterEnlarged),
                isStrictSeventeenOpening: isStrictSeventeenOpening,
                allowScoreModeContext: allowScoreModeContext
            )
            isBiddingOrDoubling = (publicKittyResult?.source == .doublingCenterEnlarged) || buttonSignals.isBiddingOrDoubling
            isSelfActionTurn = !isBiddingOrDoubling && buttonSignals.isSelfActionTurn
            isFreeLeadTurn = isSelfActionTurn && buttonSignals.isFreeLead
            isCannotBeatVisible = buttonSignals.isCannotBeat
            selfTurnHitFeatures = isBiddingOrDoubling ? [] : buttonSignals.hitFeatures
            biddingUIMode = buttonSignals.biddingUIMode
        }

        let calibratedGuide = roiProfile.resolvedTableRect()
        if !normalized {
            return RawLayoutResult(
                hand: rawHand,
                table: rawTable,
                opponentCounts: opponentCounts,
                landlordHat: landlordHat,
                publicKittyResult: publicKittyResult,
                isBiddingOrDoublingStage: isBiddingOrDoubling,
                isSelfActionTurnVisible: isSelfActionTurn,
                isFreeLeadTurn: isFreeLeadTurn,
                isCannotBeatVisible: isCannotBeatVisible,
                selfTurnHitFeatures: selfTurnHitFeatures,
                biddingUIMode: biddingUIMode,
                normalized: false,
                sourceWidth: srcW,
                sourceHeight: srcH,
                tableGuide: calibratedGuide,
                visionSourceTag: visionTag,
                coreMLRescueElapsedMs: didAnyRescue ? totalRescueMs : nil,
                coreMLRescueMinConfidence: combinedRescueMinConf,
                detectedTableRows: rawTable.detectedTableRows,
                badgeDeltaRescueLogs: rawTable.badgeDeltaRescueLogs
            )
        }

        let sx = Double(srcW) / Double(BGRImageBuffer.calibratedWidth)
        let sy = Double(srcH) / Double(BGRImageBuffer.calibratedHeight)
        let cg = calibratedGuide
        let gx0 = max(0, min(srcW - 1, Int(floor(Double(cg.x) * sx))))
        let gy0 = max(0, min(srcH - 1, Int(floor(Double(cg.y) * sy))))
        let gx1 = max(gx0 + 1, min(srcW, Int(ceil(Double(cg.x + cg.width) * sx))))
        let gy1 = max(gy0 + 1, min(srcH, Int(ceil(Double(cg.y + cg.height) * sy))))
        let guide = IntRect(x: gx0, y: gy0, width: gx1 - gx0, height: gy1 - gy0)

        let mappedHand = rawHand.map {
            RawGlyphDetection(
                box: scaleBox($0.box, sx: sx, sy: sy, maxW: srcW, maxH: srcH),
                rank: $0.rank,
                bestCode: $0.bestCode,
                score: $0.score,
                margin: $0.margin
            )
        }
        let mappedGlyphs = rawTable.glyphs.map {
            RawGlyphDetection(
                box: scaleBox($0.box, sx: sx, sy: sy, maxW: srcW, maxH: srcH),
                rank: $0.rank,
                bestCode: $0.bestCode,
                score: $0.score,
                margin: $0.margin
            )
        }
        let mappedPlays = rawTable.plays.map { play in
            RawTableSeatPlay(
                seat: play.seat,
                status: play.status,
                cards: play.cards,
                glyphs: play.glyphs.map {
                    RawGlyphDetection(
                        box: scaleBox($0.box, sx: sx, sy: sy, maxW: srcW, maxH: srcH),
                        rank: $0.rank,
                        bestCode: $0.bestCode,
                        score: $0.score,
                        margin: $0.margin
                    )
                },
                box: scaleBox(play.box, sx: sx, sy: sy, maxW: srcW, maxH: srcH, bounds: guide),
                fingerprint: play.fingerprint,
                isCoreMLRescued: play.isCoreMLRescued
            )
        }
        let mappedTableBox = rawTable.box.map {
            scaleBox($0, sx: sx, sy: sy, maxW: srcW, maxH: srcH, bounds: guide)
        }
        let mappedTable = RawTableReading(
            status: rawTable.status,
            cards: rawTable.cards,
            glyphs: mappedGlyphs,
            box: mappedTableBox,
            fingerprint: rawTable.fingerprint,
            plays: mappedPlays,
            publicKittyDetected: rawTable.publicKittyDetected,
            didCoreMLRescue: rawTable.didCoreMLRescue,
            rescueElapsedMs: rawTable.rescueElapsedMs,
            rescueMinConfidence: rawTable.rescueMinConfidence,
            coreMLAttemptedZones: rawTable.coreMLAttemptedZones,
            coreMLAttemptedMs: rawTable.coreMLAttemptedMs
        )

        return RawLayoutResult(
            hand: mappedHand,
            table: mappedTable,
            opponentCounts: opponentCounts,
            landlordHat: landlordHat,
            publicKittyResult: publicKittyResult,
            isBiddingOrDoublingStage: isBiddingOrDoubling,
            isSelfActionTurnVisible: isSelfActionTurn,
            isFreeLeadTurn: isFreeLeadTurn,
            isCannotBeatVisible: isCannotBeatVisible,
            selfTurnHitFeatures: selfTurnHitFeatures,
            biddingUIMode: biddingUIMode,
            normalized: true,
            sourceWidth: srcW,
            sourceHeight: srcH,
            tableGuide: guide,
            visionSourceTag: visionTag,
            coreMLRescueElapsedMs: didAnyRescue ? totalRescueMs : nil,
            coreMLRescueMinConfidence: combinedRescueMinConf,
            detectedTableRows: mappedTable.detectedTableRows,
            badgeDeltaRescueLogs: mappedTable.badgeDeltaRescueLogs
        )
    }

    private func scaleBox(
        _ box: IntRect,
        sx: Double,
        sy: Double,
        maxW: Int,
        maxH: Int,
        bounds: IntRect? = nil
    ) -> IntRect {
        var x0 = max(0, min(maxW - 1, Int((Double(box.x) * sx).rounded())))
        var y0 = max(0, min(maxH - 1, Int((Double(box.y) * sy).rounded())))
        var x1 = max(x0 + 1, min(maxW, Int((Double(box.x + box.width) * sx).rounded())))
        var y1 = max(y0 + 1, min(maxH, Int((Double(box.y + box.height) * sy).rounded())))
        if let b = bounds {
            x0 = max(b.x, min(b.x + b.width - 1, x0))
            y0 = max(b.y, min(b.y + b.height - 1, y0))
            x1 = max(x0 + 1, min(b.x + b.width, x1))
            y1 = max(y0 + 1, min(b.y + b.height, y1))
        }
        return IntRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
    }

    private static func scaledPx(_ base: Int, scale: Double, minValue: Int = 1) -> Int {
        if abs(scale - 1.0) < 1e-6 { return base }
        return max(minValue, Int((Double(base) * scale).rounded()))
    }

    private static func scaledOddKernel(_ base: Int, scale: Double) -> Int {
        if abs(scale - 1.0) < 1e-6 { return base }
        let scaled = max(3, Int((Double(base) * scale).rounded()))
        return (scaled % 2 == 0) ? (scaled + 1) : scaled
    }

    private static func scaledArea(_ base: Int, scale: Double, minValue: Int = 1) -> Int {
        if abs(scale - 1.0) < 1e-6 { return base }
        return max(minValue, Int((Double(base) * scale * scale).rounded()))
    }

    private func detectGlyphs(roi: BGRImageBuffer, offsetX: Int, offsetY: Int, allowJokers: Bool = true, scale: Double = 1.0) -> [RawGlyphDetection] {
        let candidates = HandGlyphLocator.locateWithoutWarmOverlays(roi: roi)
        var detections: [RawGlyphDetection] = []
        detections.reserveCapacity(candidates.count)
        let excludedCodes: Set<String> = allowJokers ? [] : ["BJ", "SJ"]
        let maxNarrowHeight = Self.scaledPx(45, scale: scale)
        let maxNarrowWidth = Self.scaledPx(26, scale: scale)

        for cand in candidates {
            let box = cand.box
            let outBox = IntRect(x: box.x + offsetX, y: box.y + offsetY, width: box.width, height: box.height)
            let crop = roi.crop(x: box.x, y: box.y, width: box.width, height: box.height)
            guard let feat = TemplateBank.extractFeature(crop: crop),
                  let match = bank.match(feature: feat, excludingCodes: excludedCodes) else {
                detections.append(RawGlyphDetection(box: outBox, rank: nil, bestCode: nil, score: 0, margin: 0))
                continue
            }

            var resolvedRank: CardRank?
            if allowJokers && (match.bestCode == "BJ" || match.bestCode == "SJ") {
                resolvedRank = JokerEvidenceInspector.inspect(roi: roi, box: box).rank
            } else if allowJokers && match.bestCode == "J" && box.height <= maxNarrowHeight && box.width <= maxNarrowWidth {
                // Resized smaller screenshots can shrink red/black JOKER 'J' stem so it hits "J"; probe stacked O-K-E-R below it.
                if let detectedJoker = probeStackedLettersBelowNarrowJoker(roi: roi, stemBox: box, scale: scale) {
                    resolvedRank = detectedJoker
                } else if match.margin >= minMargin {
                    resolvedRank = CardRank(rawValue: match.bestCode)
                }
            } else if match.margin >= minMargin {
                let candidateRank = CardRank(rawValue: match.bestCode)
                if allowJokers || (candidateRank != .bigJoker && candidateRank != .smallJoker) {
                    resolvedRank = candidateRank
                }
            }
            detections.append(RawGlyphDetection(
                box: outBox,
                rank: resolvedRank,
                bestCode: match.bestCode,
                score: match.score,
                margin: match.margin
            ))
        }
        return detections
    }

    private func isPalePixel(b: Int, g: Int, r: Int) -> Bool {
        let minC = min(b, min(g, r))
        let maxC = max(b, max(g, r))
        return minC > 145 && (maxC - minC) < 43
    }

    private func classifyTableSeat(x: Int, width: Int, frameWidth: Int = BGRImageBuffer.calibratedWidth) -> PlayerSeat {
        let scale = Double(max(1, frameWidth)) / Double(BGRImageBuffer.calibratedWidth)
        let midX = Double(x) + Double(width) / 2.0
        let leftEdge = Self.scaledPx(560, scale: scale)
        let leftMid = (abs(scale - 1.0) < 1e-6) ? 920.0 : 920.0 * scale
        let rightEdge = Self.scaledPx(2000, scale: scale)
        let rightMid = (abs(scale - 1.0) < 1e-6) ? 1640.0 : 1640.0 * scale
        if x <= leftEdge || midX < leftMid {
            return .left
        }
        if x + width >= rightEdge || midX > rightMid {
            return .right
        }
        return .selfSeat
    }

    private func filterTableGlyphs(
        _ glyphs: [RawGlyphDetection],
        groupBox: IntRect,
        scale: Double = 1.0,
        maxRelYOverride: Int? = nil
    ) -> [RawGlyphDetection] {
        let minRelCap = Self.scaledPx(60, scale: scale)
        let rightTrim = Self.scaledPx(115, scale: scale)
        let maxRelY = maxRelYOverride ?? Self.scaledPx(30, scale: scale)
        let maxRelX = max(minRelCap, groupBox.width - rightTrim)
        return glyphs.filter { item in
            let relX = item.box.x - groupBox.x
            let relY = item.box.y - groupBox.y
            return relX >= 0 && relX <= maxRelX && relY >= 0 && relY <= maxRelY
        }
    }

    internal static func clusterGlyphRows(
        _ glyphs: [RawGlyphDetection],
        rowGapThreshold: Double = 46.0
    ) -> [[RawGlyphDetection]] {
        guard !glyphs.isEmpty else { return [] }
        let sortedByY = glyphs.sorted {
            let cy0 = Double($0.box.y) + Double($0.box.height) * 0.5
            let cy1 = Double($1.box.y) + Double($1.box.height) * 0.5
            if abs(cy0 - cy1) > rowGapThreshold { return cy0 < cy1 }
            return $0.box.x < $1.box.x
        }
        var rows: [[RawGlyphDetection]] = []
        var rowMeanY: [Double] = []
        for g in sortedByY {
            let cy = Double(g.box.y) + Double(g.box.height) * 0.5
            if let lastY = rowMeanY.last, abs(cy - lastY) <= rowGapThreshold, !rows.isEmpty {
                let idx = rows.count - 1
                rows[idx].append(g)
                let cnt = Double(rows[idx].count)
                rowMeanY[idx] = (rowMeanY[idx] * (cnt - 1.0) + cy) / cnt
            } else {
                rows.append([g])
                rowMeanY.append(cy)
            }
        }
        return rows.map { row in
            row.sorted { $0.box.x < $1.box.x }
        }
    }

    private func scanSecondaryRowsInsideGroupBox(
        image: BGRImageBuffer,
        tblRect: IntRect,
        tblROIWidth: Int,
        tblROIHeight: Int,
        paleMask: [UInt8],
        gBox: IntRect,
        existingGlyphs: [RawGlyphDetection],
        allowJokers: Bool,
        scale: Double
    ) -> [RawGlyphDetection] {
        let minMultiRowHeight = Self.scaledPx(275, scale: scale)
        guard gBox.height >= minMultiRowHeight else { return existingGlyphs }

        let padX = Self.scaledPx(4, scale: scale)
        let padY = Self.scaledPx(9, scale: scale)
        let gROIHeight = Self.scaledPx(260, scale: scale)
        let startOffset = Self.scaledPx(80, scale: scale)
        let endOffset = max(startOffset + 1, gBox.height - Self.scaledPx(130, scale: scale))
        let stepY = Self.scaledPx(24, scale: scale)
        let bandProbeH = Self.scaledPx(45, scale: scale)
        let maxRelY = Self.scaledPx(45, scale: scale)
        let dupTolX = 22.0 * scale
        let dupTolY = 28.0 * scale
        let suitFilterTolX = 14.0 * scale
        let suitFilterMaxDy = 55.0 * scale

        var merged = existingGlyphs
        let localStartX = max(0, gBox.x - tblRect.x)
        let localEndX = min(tblROIWidth, (gBox.x + gBox.width) - tblRect.x)

        for dy in stride(from: startOffset, to: endOffset, by: stepY) {
            let sliceTopGlobal = gBox.y + dy
            let relTop = max(0, sliceTopGlobal - tblRect.y)
            let relBottom = min(tblROIHeight, relTop + bandProbeH)
            var rowMinLocalX = tblROIWidth
            var rowMaxLocalX = -1
            if localStartX < localEndX && relTop < relBottom {
                for py in relTop..<relBottom {
                    let rowOff = py * tblROIWidth
                    for px in localStartX..<localEndX where paleMask[rowOff + px] != 0 {
                        if px < rowMinLocalX { rowMinLocalX = px }
                        if px > rowMaxLocalX { rowMaxLocalX = px }
                    }
                }
            }
            let sliceBoxX: Int
            let sliceBoxW: Int
            if rowMaxLocalX > rowMinLocalX + Self.scaledPx(40, scale: scale) {
                sliceBoxX = tblRect.x + rowMinLocalX
                sliceBoxW = rowMaxLocalX - rowMinLocalX + 1
            } else {
                sliceBoxX = gBox.x
                sliceBoxW = gBox.width
            }
            let sliceGroupBox = IntRect(x: sliceBoxX, y: sliceTopGlobal, width: sliceBoxW, height: gBox.height - dy)
            let sx = max(0, sliceGroupBox.x - padX)
            let sy = max(0, sliceGroupBox.y - padY)
            let sw = min(image.width - sx, sliceGroupBox.width + padX * 2)
            let sh = min(image.height - sy, gROIHeight)
            guard sw > Self.scaledPx(30, scale: scale), sh > Self.scaledPx(60, scale: scale) else { continue }

            let sliceROI = image.crop(x: sx, y: sy, width: sw, height: sh)
            let sliceRaw = detectGlyphs(roi: sliceROI, offsetX: sx, offsetY: sy, allowJokers: allowJokers, scale: scale)
            let sliceFiltered = filterTableGlyphs(sliceRaw, groupBox: sliceGroupBox, scale: scale, maxRelYOverride: maxRelY)

            for cand in sliceFiltered where cand.rank != nil {
                let cCx = Double(cand.box.x) + Double(cand.box.width) * 0.5
                let cCy = Double(cand.box.y) + Double(cand.box.height) * 0.5
                let overlapsExisting = merged.contains { ex in
                    let exCx = Double(ex.box.x) + Double(ex.box.width) * 0.5
                    let exCy = Double(ex.box.y) + Double(ex.box.height) * 0.5
                    if abs(exCx - cCx) < dupTolX && abs(exCy - cCy) < dupTolY {
                        return true
                    }
                    // 过滤紧贴上排牌字形正下方的花色符号误检（花色位于上排主字形下方 ~35-55px，而下一排新牌位于 >=72px）
                    if abs(exCx - cCx) <= suitFilterTolX && cCy > exCy && (cCy - exCy) <= suitFilterMaxDy {
                        return true
                    }
                    return false
                }
                if !overlapsExisting {
                    merged.append(cand)
                }
            }
        }

        let rows = Self.clusterGlyphRows(merged, rowGapThreshold: 46.0 * scale)
        return rows.flatMap { $0 }
    }

    private func mergeSameSeatRowPlays(
        _ plays: [RawTableSeatPlay],
        image: BGRImageBuffer,
        fpMaxHeight: Int,
        scale: Double
    ) -> [RawTableSeatPlay] {
        guard plays.count >= 2 else { return plays }
        var grouped: [PlayerSeat: [RawTableSeatPlay]] = [:]
        var seatOrder: [PlayerSeat] = []
        for play in plays {
            if grouped[play.seat] == nil {
                seatOrder.append(play.seat)
            }
            grouped[play.seat, default: []].append(play)
        }
        var result: [RawTableSeatPlay] = []
        result.reserveCapacity(seatOrder.count)
        for seat in seatOrder {
            let group = grouped[seat] ?? []
            guard group.count >= 2 else {
                if let single = group.first { result.append(single) }
                continue
            }
            let sortedGroup = group.sorted { ($0.box.y, $0.box.x) < ($1.box.y, $1.box.x) }
            let minX = sortedGroup.map(\.box.x).min() ?? 0
            let minY = sortedGroup.map(\.box.y).min() ?? 0
            let maxX = sortedGroup.map { $0.box.x + $0.box.width }.max() ?? minX
            let maxY = sortedGroup.map { $0.box.y + $0.box.height }.max() ?? minY
            let unionBox = IntRect(x: minX, y: minY, width: max(1, maxX - minX), height: max(1, maxY - minY))
            let combinedGlyphs = Self.clusterGlyphRows(sortedGroup.flatMap(\.glyphs), rowGapThreshold: 46.0 * scale)
            let flatGlyphs = combinedGlyphs.flatMap { $0 }
            let cards = flatGlyphs.compactMap(\.rank)
            let allVisible = !flatGlyphs.isEmpty && cards.count == flatGlyphs.count
            var fp: String? = nil
            if allVisible {
                let fpROI = image.crop(x: unionBox.x, y: unionBox.y, width: unionBox.width, height: min(unionBox.height, fpMaxHeight))
                let digest = SHA256.hash(data: Data(fpROI.bytes))
                fp = digest.map { String(format: "%02x", $0) }.joined()
            }
            result.append(RawTableSeatPlay(
                seat: seat,
                status: allVisible ? "visible" : "obscured",
                cards: allVisible ? cards : [],
                glyphs: flatGlyphs,
                box: unionBox,
                fingerprint: fp,
                isCoreMLRescued: sortedGroup.contains(where: \.isCoreMLRescued),
                detectedRows: max(sortedGroup.count, max(1, combinedGlyphs.count))
            ))
        }
        return result.sorted { ($0.box.x, $0.box.y) < ($1.box.x, $1.box.y) }
    }

    private func fuseTemplateAndCoreMLGlyphs(
        existing: [RawGlyphDetection],
        rescued: [RawGlyphDetection],
        ruleProfile: GameRuleProfile,
        scale: Double
    ) -> [RawGlyphDetection] {
        var combined = existing.filter { $0.rank != nil }
        let tolX = 28.0 * scale
        let tolY = 40.0 * scale
        for cand in rescued where cand.rank != nil {
            let cCx = Double(cand.box.x) + Double(cand.box.width) * 0.5
            let cCy = Double(cand.box.y) + Double(cand.box.height) * 0.5
            let covered = combined.contains { ex in
                let exCx = Double(ex.box.x) + Double(ex.box.width) * 0.5
                let exCy = Double(ex.box.y) + Double(ex.box.height) * 0.5
                return abs(exCx - cCx) < tolX && abs(exCy - cCy) < tolY
            }
            if !covered {
                combined.append(cand)
            }
        }
        let ordered = Self.clusterGlyphRows(combined, rowGapThreshold: 46.0 * scale).flatMap { $0 }
        return Self.enforceRuleProfileHandLimits(ordered, ruleProfile: ruleProfile).filter { $0.rank != nil }
    }

    private func detectTable(
        image: BGRImageBuffer,
        allowCoreML: Bool = true,
        ruleProfile: GameRuleProfile = .profile(for: .doudizhu),
        roiProfile: PlatformROIProfile = .defaultProfile(for: .weileLegacyApp),
        expectedBadgeDropBySeat: [PlayerSeat: Int] = [:]
    ) -> RawTableReading {
        let scale = Double(image.width) / Double(BGRImageBuffer.calibratedWidth)
        // Settlement check: pale mean >= 0.30 inside dynamically resolved settlement ROI
        let settleRect = roiProfile.resolvedSettlementRect(width: image.width, height: image.height)
        let settleROI = image.crop(x: settleRect.x, y: settleRect.y, width: settleRect.width, height: settleRect.height)
        var settlePale = 0
        let settleTotal = settleROI.width * settleROI.height
        for i in 0..<settleTotal {
            let p = i * 3
            if isPalePixel(b: Int(settleROI.bytes[p]), g: Int(settleROI.bytes[p + 1]), r: Int(settleROI.bytes[p + 2])) {
                settlePale += 1
            }
        }
        if Double(settlePale) / Double(max(1, settleTotal)) >= 0.30 {
            return RawTableReading(status: "settlement", cards: [], glyphs: [], box: nil, fingerprint: nil, plays: [])
        }

        let tblRect = roiProfile.resolvedTableRect(width: image.width, height: image.height)
        let left = tblRect.x
        let top = tblRect.y
        let tblROI = image.crop(x: tblRect.x, y: tblRect.y, width: tblRect.width, height: tblRect.height)
        let pxCount = tblROI.width * tblROI.height
        var paleMask = [UInt8](repeating: 0, count: pxCount)
        for i in 0..<pxCount {
            let p = i * 3
            if isPalePixel(b: Int(tblROI.bytes[p]), g: Int(tblROI.bytes[p + 1]), r: Int(tblROI.bytes[p + 2])) {
                paleMask[i] = 1
            }
        }

        let kernelH = Self.scaledOddKernel(13, scale: scale)
        let kernelW = Self.scaledOddKernel(15, scale: scale)
        let closed = BGRImageBuffer.morphClose(mask: paleMask, width: tblROI.width, height: tblROI.height, kernelHeight: kernelH, kernelWidth: kernelW)
        let cc = BGRImageBuffer.connectedComponents(mask: closed, width: tblROI.width, height: tblROI.height)
        let minGroupWidth = Self.scaledPx(75, scale: scale)
        let minGroupHeight = Self.scaledPx(120, scale: scale)
        var groups: [IntRect] = []
        for stat in cc.stats {
            if stat.width >= minGroupWidth && stat.height >= minGroupHeight {
                let fill = Double(stat.area) / Double(stat.width * stat.height)
                if fill >= 0.40 {
                    groups.append(IntRect(x: stat.x + left, y: stat.y + top, width: stat.width, height: stat.height))
                }
            }
        }

        #if EXTENSION_LIGHTWEIGHT_VISION
        if groups.isEmpty {
            return RawTableReading(status: "empty", cards: [], glyphs: [], box: nil, fingerprint: nil, plays: [])
        }
        #else
        if groups.isEmpty && (!allowCoreML || coreMLEngine == nil) {
            return RawTableReading(status: "empty", cards: [], glyphs: [], box: nil, fingerprint: nil, plays: [])
        }
        #endif
        groups.sort { ($0.x, $0.y) < ($1.x, $1.y) }

        let padX = Self.scaledPx(4, scale: scale)
        let padY = Self.scaledPx(9, scale: scale)
        let gROIHeight = Self.scaledPx(260, scale: scale)
        let fpMaxHeight = Self.scaledPx(200, scale: scale)

        var plays: [RawTableSeatPlay] = []
        plays.reserveCapacity(groups.count)
        for gBox in groups {
            let gx = max(0, gBox.x - padX)
            let gy = max(0, gBox.y - padY)
            let gw = min(image.width - gx, gBox.width + padX * 2)
            let gh = min(image.height - gy, gROIHeight)
            let gROI = image.crop(x: gx, y: gy, width: gw, height: gh)
            let rawGlyphs = detectGlyphs(roi: gROI, offsetX: gx, offsetY: gy, allowJokers: ruleProfile.hasJokers, scale: scale)
            var glyphs = filterTableGlyphs(rawGlyphs, groupBox: gBox, scale: scale)
            glyphs = scanSecondaryRowsInsideGroupBox(
                image: image,
                tblRect: tblRect,
                tblROIWidth: tblROI.width,
                tblROIHeight: tblROI.height,
                paleMask: paleMask,
                gBox: gBox,
                existingGlyphs: glyphs,
                allowJokers: ruleProfile.hasJokers,
                scale: scale
            )
            let seat = roiProfile.classifySeat(
                x: gBox.x,
                y: gBox.y,
                width: gBox.width,
                height: gBox.height,
                frameWidth: image.width,
                frameHeight: image.height
            )
            if seat == .right && glyphs.contains(where: { $0.rank == nil }) && hasRightRedEnvelopeOverlay(image: image, groupBox: gBox, scale: scale) {
                glyphs = recoverRightRedEnvelopeGlyphs(glyphs, in: image, groupBox: gBox, scale: scale)
            }
            if !ruleProfile.hasJokers {
                glyphs = glyphs.map { g in
                    if g.rank == .bigJoker || g.rank == .smallJoker {
                        return RawGlyphDetection(box: g.box, rank: nil, bestCode: g.bestCode, score: g.score, margin: g.margin)
                    }
                    return g
                }
            }
            let cards = glyphs.compactMap(\.rank)
            let isVisible = !glyphs.isEmpty && cards.count == glyphs.count
            let rowCount = max(1, Self.clusterGlyphRows(glyphs, rowGapThreshold: 46.0 * scale).count)
            var fp: String? = nil
            if isVisible {
                let fpROI = image.crop(x: gBox.x, y: gBox.y, width: gBox.width, height: min(gBox.height, fpMaxHeight))
                let digest = SHA256.hash(data: Data(fpROI.bytes))
                fp = digest.map { String(format: "%02x", $0) }.joined()
            }
            plays.append(RawTableSeatPlay(
                seat: seat,
                status: isVisible ? "visible" : "obscured",
                cards: isVisible ? cards : [],
                glyphs: glyphs,
                box: gBox,
                fingerprint: fp,
                isCoreMLRescued: false,
                detectedRows: rowCount
            ))
        }

        if ruleProfile.allowsAI && isCenterEnlargedKittyDisplay(plays: plays, scale: scale) {
            let kitty = plays.flatMap(\.cards)
            return RawTableReading(
                status: "empty",
                cards: [],
                glyphs: [],
                box: nil,
                fingerprint: nil,
                plays: [],
                publicKittyDetected: kitty
            )
        }

        plays = mergeSameSeatRowPlays(plays, image: image, fpMaxHeight: fpMaxHeight, scale: scale)

        // CoreML dual-engine rescue for obscured / partial / VFX-broken table plays
        var didCoreMLRescue = false
        var rescueElapsedMs = 0.0
        var rescueMinConfs: [Double] = []
        var coreMLAttemptedZones = 0
        var coreMLAttemptedMs = 0.0
        var badgeDeltaRescueLogs: [String] = []
        #if !EXTENSION_LIGHTWEIGHT_VISION
        if allowCoreML, let cnn = coreMLEngine {
            for idx in plays.indices {
                let play = plays[idx]
                let isIllegalPartial = ruleProfile.allowsAI && !play.cards.isEmpty && (DoudizhuRules.classify(play.cards) == nil)
                guard play.status != "visible" || (isIllegalPartial && cnn.hasStrongVFXEnergy(in: image, seat: play.seat)) else { continue }
                let scanT0 = CFAbsoluteTimeGetCurrent()
                let rescued = cnn.rescueTableSeat(
                    in: image,
                    seat: play.seat,
                    groupBox: play.box,
                    roiProfile: roiProfile,
                    requireLegalDoudizhuPattern: ruleProfile.allowsAI
                )
                coreMLAttemptedZones += 1
                coreMLAttemptedMs += (CFAbsoluteTimeGetCurrent() - scanT0) * 1000.0
                if let rescued {
                    let filteredGlyphs = ruleProfile.hasJokers ? rescued.glyphs : rescued.glyphs.filter { $0.rank != .bigJoker && $0.rank != .smallJoker }
                    let filteredCards = filteredGlyphs.compactMap(\.rank)
                    guard !filteredCards.isEmpty else { continue }
                    let fpROI = image.crop(x: play.box.x, y: play.box.y, width: play.box.width, height: min(play.box.height, fpMaxHeight))
                    let digest = SHA256.hash(data: Data(fpROI.bytes))
                    let fp = digest.map { String(format: "%02x", $0) }.joined()
                    plays[idx] = RawTableSeatPlay(
                        seat: play.seat,
                        status: "visible",
                        cards: filteredCards,
                        glyphs: filteredGlyphs,
                        box: play.box,
                        fingerprint: fp,
                        isCoreMLRescued: true,
                        detectedRows: rescued.detectedRows
                    )
                    didCoreMLRescue = true
                    rescueElapsedMs += rescued.elapsedMs
                    rescueMinConfs.append(rescued.minConfidence)
                }
            }

            let coveredSeats = Set(plays.filter { $0.status == "visible" }.map(\.seat))
            let tableCandidateSeats: [PlayerSeat] = {
                switch roiProfile.seatLayoutCount {
                case 2: return [.top, .selfSeat]
                case 4: return [.left, .top, .right, .selfSeat]
                default: return [.left, .right, .selfSeat]
                }
            }()
            for seat in tableCandidateSeats where !coveredSeats.contains(seat) {
                guard cnn.hasStrongVFXEnergy(in: image, seat: seat) else { continue }
                let scanT0 = CFAbsoluteTimeGetCurrent()
                let rescued = cnn.rescueTableSeat(
                    in: image,
                    seat: seat,
                    groupBox: nil,
                    roiProfile: roiProfile,
                    requireLegalDoudizhuPattern: ruleProfile.allowsAI
                )
                coreMLAttemptedZones += 1
                coreMLAttemptedMs += (CFAbsoluteTimeGetCurrent() - scanT0) * 1000.0
                guard let rescued else { continue }
                let filteredGlyphs = ruleProfile.hasJokers ? rescued.glyphs : rescued.glyphs.filter { $0.rank != .bigJoker && $0.rank != .smallJoker }
                let filteredCards = filteredGlyphs.compactMap(\.rank)
                guard !filteredCards.isEmpty else { continue }
                let minXBound = Self.scaledPx(350, scale: scale)
                let fallbackX = Self.scaledPx(450, scale: scale)
                let minYBound = Self.scaledPx(195, scale: scale)
                let fallbackY = Self.scaledPx(265, scale: scale)
                let maxXBound = Self.scaledPx(2220, scale: scale)
                let maxYBound = Self.scaledPx(618, scale: scale)
                let padLeft = Self.scaledPx(6, scale: scale)
                let padRight = Self.scaledPx(40, scale: scale)
                let fallbackSpanW = Self.scaledPx(120, scale: scale)
                let fallbackSpanH = Self.scaledPx(165, scale: scale)
                let minX = max(minXBound, (filteredGlyphs.map(\.box.x).min() ?? fallbackX) - padLeft)
                let minY = max(minYBound, (filteredGlyphs.map(\.box.y).min() ?? fallbackY) - padLeft)
                let maxX = min(maxXBound, (filteredGlyphs.map { $0.box.x + $0.box.width }.max() ?? (minX + fallbackSpanW)) + padRight)
                let maxY = min(maxYBound, minY + fallbackSpanH)
                let gBox = IntRect(x: minX, y: minY, width: max(minGroupWidth, maxX - minX), height: max(minGroupHeight, maxY - minY))
                let fpROI = image.crop(x: gBox.x, y: gBox.y, width: gBox.width, height: min(gBox.height, fpMaxHeight))
                let digest = SHA256.hash(data: Data(fpROI.bytes))
                let fp = digest.map { String(format: "%02x", $0) }.joined()
                let rescuedSeatPlay = RawTableSeatPlay(
                    seat: seat,
                    status: "visible",
                    cards: filteredCards,
                    glyphs: filteredGlyphs,
                    box: gBox,
                    fingerprint: fp,
                    isCoreMLRescued: true,
                    detectedRows: rescued.detectedRows
                )
                if let existingIdx = plays.firstIndex(where: { $0.seat == seat && $0.status != "visible" }) {
                    plays[existingIdx] = rescuedSeatPlay
                } else {
                    plays.append(rescuedSeatPlay)
                }
                didCoreMLRescue = true
                rescueElapsedMs += rescued.elapsedMs
                rescueMinConfs.append(rescued.minConfidence)
            }

            // 角标差值驱动的「零漏牌强校验」：若角标降幅 > 当前可见出牌张数，触发扩框低阈值 CoreML 补扫
            for seat in PlayerSeat.activeOpponentSeats(forPlayerCount: roiProfile.seatLayoutCount) {
                guard let expectedDrop = expectedBadgeDropBySeat[seat], expectedDrop > 0 else { continue }
                let existingIdx = plays.firstIndex { $0.seat == seat }
                let existingPlay = existingIdx.map { plays[$0] }
                let beforeCount = (existingPlay?.status == "visible") ? (existingPlay?.cards.count ?? 0) : 0
                guard beforeCount < expectedDrop else { continue }

                let seatLabel = seat.chineseTitle
                let scanT0 = CFAbsoluteTimeGetCurrent()
                let rescued = cnn.rescueTableSeat(
                    in: image,
                    seat: seat,
                    groupBox: existingPlay?.box,
                    roiProfile: roiProfile,
                    expandedLowThreshold: true,
                    expectedCardCount: expectedDrop,
                    requireLegalDoudizhuPattern: false
                )
                let stepMs = (CFAbsoluteTimeGetCurrent() - scanT0) * 1000.0
                coreMLAttemptedZones += 1
                coreMLAttemptedMs += stepMs

                guard let rescued else {
                    badgeDeltaRescueLogs.append(
                        String(format: "[%@角标强校验] 角标差=%d张(原认%d张) -> CoreML扩框未命中(耗时=%.1fms)", seatLabel, expectedDrop, beforeCount, stepMs)
                    )
                    continue
                }

                let cnnFiltered = ruleProfile.hasJokers ? rescued.glyphs : rescued.glyphs.filter { $0.rank != .bigJoker && $0.rank != .smallJoker }
                let fusedGlyphs = fuseTemplateAndCoreMLGlyphs(
                    existing: existingPlay?.glyphs ?? [],
                    rescued: cnnFiltered,
                    ruleProfile: ruleProfile,
                    scale: scale
                )
                let fusedCards = fusedGlyphs.compactMap(\.rank)
                let fusedRows = max(1, Self.clusterGlyphRows(fusedGlyphs, rowGapThreshold: 46.0 * scale).count)

                if fusedCards.count > beforeCount {
                    let seatRect = roiProfile.resolvedSeatTablePlayRect(for: seat, width: image.width, height: image.height)
                    let minX = min(existingPlay?.box.x ?? seatRect.x, (fusedGlyphs.map(\.box.x).min() ?? seatRect.x))
                    let minY = min(existingPlay?.box.y ?? seatRect.y, (fusedGlyphs.map(\.box.y).min() ?? seatRect.y))
                    let maxX = max(existingPlay.map { $0.box.x + $0.box.width } ?? seatRect.x, (fusedGlyphs.map { $0.box.x + $0.box.width }.max() ?? seatRect.x + seatRect.width))
                    let maxY = max(existingPlay.map { $0.box.y + $0.box.height } ?? seatRect.y, (fusedGlyphs.map { $0.box.y + $0.box.height }.max() ?? seatRect.y + seatRect.height))
                    let unionBox = IntRect(x: max(0, minX), y: max(0, minY), width: max(1, min(image.width, maxX) - max(0, minX)), height: max(1, min(image.height, maxY) - max(0, minY)))
                    let fpROI = image.crop(x: unionBox.x, y: unionBox.y, width: unionBox.width, height: min(unionBox.height, fpMaxHeight))
                    let digest = SHA256.hash(data: Data(fpROI.bytes))
                    let fp = digest.map { String(format: "%02x", $0) }.joined()
                    let upgraded = RawTableSeatPlay(
                        seat: seat,
                        status: "visible",
                        cards: fusedCards,
                        glyphs: fusedGlyphs,
                        box: unionBox,
                        fingerprint: fp,
                        isCoreMLRescued: true,
                        detectedRows: fusedRows
                    )
                    if let existingIdx {
                        plays[existingIdx] = upgraded
                    } else {
                        plays.append(upgraded)
                    }
                    didCoreMLRescue = true
                    rescueElapsedMs += rescued.elapsedMs
                    rescueMinConfs.append(rescued.minConfidence)
                    badgeDeltaRescueLogs.append(
                        String(format: "[%@角标强校验] 角标差=%d张(补扫前=%d张 -> 补扫后=%d张, rows=%d, CoreML=%.1fms, minConf=%.2f)", seatLabel, expectedDrop, beforeCount, fusedCards.count, fusedRows, rescued.elapsedMs, rescued.minConfidence)
                    )
                } else {
                    badgeDeltaRescueLogs.append(
                        String(format: "[%@角标强校验] 角标差=%d张(补扫前=%d张 -> 保持=%d张, rows=%d, CoreML=%.1fms)", seatLabel, expectedDrop, beforeCount, beforeCount, fusedRows, rescued.elapsedMs)
                    )
                }
            }

            if didCoreMLRescue {
                plays.sort { ($0.box.x, $0.box.y) < ($1.box.x, $1.box.y) }
            }
        }
        #endif

        let totalDetectedRows = plays.map(\.detectedRows).max() ?? 0
        if plays.isEmpty {
            return RawTableReading(
                status: "empty",
                cards: [],
                glyphs: [],
                box: nil,
                fingerprint: nil,
                plays: [],
                coreMLAttemptedZones: coreMLAttemptedZones,
                coreMLAttemptedMs: coreMLAttemptedMs,
                detectedTableRows: 0,
                badgeDeltaRescueLogs: badgeDeltaRescueLogs
            )
        }
        let rescueMin = rescueMinConfs.min()

        if plays.count == 1, let only = plays.first {
            if only.status != "visible" {
                return RawTableReading(
                    status: "obscured",
                    cards: [],
                    glyphs: only.glyphs,
                    box: only.box,
                    fingerprint: nil,
                    plays: plays,
                    coreMLAttemptedZones: coreMLAttemptedZones,
                    coreMLAttemptedMs: coreMLAttemptedMs,
                    detectedTableRows: totalDetectedRows,
                    badgeDeltaRescueLogs: badgeDeltaRescueLogs
                )
            }
            return RawTableReading(
                status: "visible",
                cards: only.cards,
                glyphs: only.glyphs,
                box: only.box,
                fingerprint: only.fingerprint,
                plays: plays,
                didCoreMLRescue: didCoreMLRescue,
                rescueElapsedMs: rescueElapsedMs,
                rescueMinConfidence: rescueMin,
                coreMLAttemptedZones: coreMLAttemptedZones,
                coreMLAttemptedMs: coreMLAttemptedMs,
                detectedTableRows: totalDetectedRows,
                badgeDeltaRescueLogs: badgeDeltaRescueLogs
            )
        }

        let visiblePlays = plays.filter { $0.status == "visible" }
        guard !visiblePlays.isEmpty else {
            return RawTableReading(
                status: "obscured",
                cards: [],
                glyphs: [],
                box: nil,
                fingerprint: nil,
                plays: plays,
                coreMLAttemptedZones: coreMLAttemptedZones,
                coreMLAttemptedMs: coreMLAttemptedMs,
                detectedTableRows: totalDetectedRows,
                badgeDeltaRescueLogs: badgeDeltaRescueLogs
            )
        }
        let mergedCards = visiblePlays.flatMap(\.cards)
        let mergedGlyphs = visiblePlays.flatMap(\.glyphs)
        let combinedSeed = visiblePlays.map { "\($0.seat.rawValue):\($0.fingerprint ?? "")" }.joined(separator: "\n")
        let combinedDigest = SHA256.hash(data: Data(combinedSeed.utf8))
        let combinedHex = combinedDigest.map { String(format: "%02x", $0) }.joined()
        return RawTableReading(
            status: "visible",
            cards: mergedCards,
            glyphs: mergedGlyphs,
            box: visiblePlays.first?.box,
            fingerprint: combinedHex,
            plays: plays,
            didCoreMLRescue: didCoreMLRescue,
            rescueElapsedMs: rescueElapsedMs,
            rescueMinConfidence: rescueMin,
            coreMLAttemptedZones: coreMLAttemptedZones,
            coreMLAttemptedMs: coreMLAttemptedMs,
            detectedTableRows: totalDetectedRows,
            badgeDeltaRescueLogs: badgeDeltaRescueLogs
        )
    }

    private func isCenterEnlargedKittyDisplay(plays: [RawTableSeatPlay], scale: Double = 1.0) -> Bool {
        guard plays.count == 3 else { return false }
        let minBoxX = Self.scaledPx(850, scale: scale)
        let maxBoxRight = Self.scaledPx(1720, scale: scale)
        let maxBoxY = Self.scaledPx(235, scale: scale)
        let minW = Self.scaledPx(140, scale: scale)
        let maxW = Self.scaledPx(230, scale: scale)
        let minH = Self.scaledPx(200, scale: scale)
        let maxH = Self.scaledPx(290, scale: scale)
        let minGap = Self.scaledPx(15, scale: scale)
        let maxGap = Self.scaledPx(120, scale: scale)
        for play in plays {
            guard play.seat == .selfSeat,
                  play.box.x >= minBoxX,
                  (play.box.x + play.box.width) <= maxBoxRight,
                  play.box.y <= maxBoxY,
                  (minW...maxW).contains(play.box.width),
                  (minH...maxH).contains(play.box.height),
                  play.cards.count <= 1 else {
                return false
            }
        }
        let gap1 = plays[1].box.x - (plays[0].box.x + plays[0].box.width)
        let gap2 = plays[2].box.x - (plays[1].box.x + plays[1].box.width)
        return (minGap...maxGap).contains(gap1) && (minGap...maxGap).contains(gap2)
    }

    /// 原生分辨率直接识图入口（按 `buffer.width / 2556.0` 动态缩放全部阈值，供 1918×886 等非标定尺寸直通验证）。
    internal func detectTableAndHandAtNativeScale(
        buffer: BGRImageBuffer,
        ruleProfile: GameRuleProfile = .profile(for: .doudizhu),
        roiProfile: PlatformROIProfile = .defaultProfile(for: .weileLegacyApp)
    ) throws -> (hand: [RawGlyphDetection], table: RawTableReading, opponentCounts: OpponentCountsResult) {
        guard buffer.isCompatibleLayout else {
            throw NSError(
                domain: "KnownLayoutCardRecognizer",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "当前自动识别仅适配 2556×1179 及同比例截图（>=800×360）"]
            )
        }
        let scale = Double(buffer.width) / Double(BGRImageBuffer.calibratedWidth)
        let opponentCounts = OpponentCountRecognizer.recognize(
            calibratedBuffer: buffer,
            leftROI: roiProfile.resolvedLeftBadgeRect(width: buffer.width, height: buffer.height),
            rightROI: roiProfile.resolvedRightBadgeRect(width: buffer.width, height: buffer.height)
        )
        let handRect = roiProfile.resolvedHandRect(width: buffer.width, height: buffer.height)
        let handROI = buffer.crop(x: handRect.x, y: handRect.y, width: handRect.width, height: handRect.height)
        let rawHand = detectGlyphs(roi: handROI, offsetX: handRect.x, offsetY: handRect.y, allowJokers: ruleProfile.hasJokers, scale: scale)
        let finalHand = (!ruleProfile.hasJokers || ruleProfile.variant != .doudizhu)
            ? Self.enforceRuleProfileHandLimits(rawHand, ruleProfile: ruleProfile)
            : rawHand
        let table = detectTable(image: buffer, allowCoreML: false, ruleProfile: ruleProfile, roiProfile: roiProfile)
        return (finalHand, table, opponentCounts)
    }

    func buildReport(
        from buffer: BGRImageBuffer,
        sourceLabel: String,
        skipCoreMLWhenBothBadgesMissing: Bool = true,
        ruleProfile: GameRuleProfile = .profile(for: .doudizhu),
        roiProfile: PlatformROIProfile = .defaultProfile(for: .weileLegacyApp),
        skipActionButtonsScan: Bool = false,
        previousOpponentBadges: (left: Int?, right: Int?)? = nil,
        previousTopBadge: Int? = nil,
        roiResolutionSummary: String? = nil,
        explicitBadgeDropOverride: [PlayerSeat: Int] = [:]
    ) throws -> ScreenshotRecognitionReport {
        let startTime = CFAbsoluteTimeGetCurrent()
        let raw = try recognizeCompatible(
            buffer: buffer,
            skipCoreMLWhenBothBadgesMissing: skipCoreMLWhenBothBadgesMissing,
            ruleProfile: ruleProfile,
            roiProfile: roiProfile,
            skipActionButtonsScan: skipActionButtonsScan,
            previousOpponentBadges: previousOpponentBadges,
            previousTopBadge: previousTopBadge,
            explicitBadgeDropOverride: explicitBadgeDropOverride
        )
        let now = Date()
        var readings: [RecognizedCardReading] = []

        for item in raw.hand {
            let status: RecognitionOutcomeStatus = item.rank != nil
                ? (item.margin >= 0.10 ? .confirmed : .reviewRequired)
                : .failed
            readings.append(RecognizedCardReading(
                id: UUID(),
                rank: item.rank,
                count: 1,
                box: item.box,
                confidence: item.score,
                margin: item.margin,
                gameRegion: .hand,
                sourceLabel: sourceLabel,
                recognizedAt: now,
                status: status,
                anomalyNote: item.rank == nil ? "手牌字形待人工核对" : nil
            ))
        }
        for item in raw.table.glyphs {
            let status: RecognitionOutcomeStatus = item.rank != nil ? .reviewRequired : .failed
            readings.append(RecognizedCardReading(
                id: UUID(),
                rank: item.rank,
                count: 1,
                box: item.box,
                confidence: item.score,
                margin: item.margin,
                gameRegion: .table,
                sourceLabel: sourceLabel,
                recognizedAt: now,
                status: status,
                anomalyNote: item.rank == nil ? "桌面字形待人工核对" : nil
            ))
        }

        let tablePlays = raw.table.plays.map { play -> TableSeatPlay in
            let valid = play.glyphs.filter { $0.rank != nil }
            return TableSeatPlay(
                seat: play.seat,
                status: play.status,
                cards: play.cards,
                box: play.box,
                fingerprint: play.fingerprint,
                minConfidence: valid.map(\.score).min(),
                minMargin: valid.map(\.margin).min(),
                isCoreMLRescued: play.isCoreMLRescued,
                detectedRows: play.detectedRows
            )
        }

        var anomaly: String?
        if raw.hand.contains(where: { $0.rank == nil }) {
            anomaly = "部分手牌字形待人工核对，绝不自动扣牌"
        } else if raw.table.status == "obscured" {
            anomaly = "桌面出牌存在特效或遮挡，点数待人工核对"
        } else if raw.table.plays.contains(where: { $0.status != "visible" }) {
            let blockedSeats = raw.table.plays.filter { $0.status != "visible" }.map {
                $0.seat.chineseTitle
            }.joined(separator: "/")
            anomaly = "桌面\(blockedSeats)存在部分遮挡，其余清晰座位仍正常处理"
        }

        let elapsedMs = (CFAbsoluteTimeGetCurrent() - startTime) * 1000.0
        return ScreenshotRecognitionReport(
            engineVersion: engineVersion,
            readings: readings,
            handRanks: raw.hand.map(\.rank),
            tableStatus: raw.table.status,
            tableCards: raw.table.cards,
            tableBox: raw.table.box,
            tableGuide: raw.tableGuide,
            tableFingerprint: raw.table.fingerprint,
            tablePlays: tablePlays,
            leftRemainingCount: raw.opponentCounts.left.count,
            rightRemainingCount: raw.opponentCounts.right.count,
            topRemainingCount: raw.opponentCounts.top?.count,
            leftCountConfidence: raw.opponentCounts.left.confidence,
            rightCountConfidence: raw.opponentCounts.right.confidence,
            topCountConfidence: raw.opponentCounts.top?.confidence,
            leftCountRejectionReason: raw.opponentCounts.left.rejectionReason,
            rightCountRejectionReason: raw.opponentCounts.right.rejectionReason,
            topCountRejectionReason: raw.opponentCounts.top?.rejectionReason,
            roiResolutionSummary: roiResolutionSummary ?? roiProfile.sourceDescription,
            publicKittyDetected: raw.publicKittyResult?.cards ?? raw.table.publicKittyDetected,
            publicKittySource: raw.publicKittyResult?.source,
            normalized: raw.normalized,
            imageWidth: raw.sourceWidth,
            imageHeight: raw.sourceHeight,
            sourceLabel: sourceLabel,
            recognizedAt: now,
            processingTimeMs: elapsedMs,
            anomalyState: anomaly,
            landlordHatResult: raw.landlordHat,
            isBiddingOrDoublingStage: raw.isBiddingOrDoublingStage,
            isSelfActionTurnVisible: raw.isSelfActionTurnVisible,
            isFreeLeadTurn: raw.isFreeLeadTurn,
            isCannotBeatVisible: raw.isCannotBeatVisible,
            selfTurnHitFeatures: raw.selfTurnHitFeatures,
            biddingUIMode: raw.biddingUIMode,
            visionSourceTag: raw.visionSourceTag,
            coreMLRescueElapsedMs: raw.coreMLRescueElapsedMs,
            coreMLRescueMinConfidence: raw.coreMLRescueMinConfidence,
            detectedTableRows: raw.detectedTableRows,
            badgeDeltaRescueLogs: raw.badgeDeltaRescueLogs
        )
    }

    private func handHasStrongVFX(roi: BGRImageBuffer, scale: Double = 1.0) -> Bool {
        // Check strictly in calibrated rank band (y=700..820 in full image -> local y=78..198 inside handROI y=622).
        var warmFirePx = 0
        var brightFlashPx = 0
        let yStart = min(roi.height, Self.scaledPx(78, scale: scale))
        let yEnd = min(roi.height, Self.scaledPx(198, scale: scale))
        let xStart = min(roi.width, Self.scaledPx(70, scale: scale))
        let xEnd = min(roi.width, roi.width - Self.scaledPx(150, scale: scale))
        guard yStart < yEnd, xStart < xEnd else { return false }
        for y in stride(from: yStart, to: yEnd, by: 2) {
            let rowOff = y * roi.width
            for x in stride(from: xStart, to: xEnd, by: 2) {
                let p = (rowOff + x) * 3
                let b = Int(roi.bytes[p])
                let g = Int(roi.bytes[p + 1])
                let r = Int(roi.bytes[p + 2])
                if r >= 215 && (r - b) >= 120 && g >= 95 && r > g {
                    warmFirePx += 1
                }
                if r >= 235 && g >= 235 && b >= 225 {
                    brightFlashPx += 1
                }
            }
        }
        // Real clean screenshots max out at <= 777 warm pixels from static gold crown badge.
        let warmThreshold = Self.scaledArea(1500, scale: scale)
        let flashThreshold = Self.scaledArea(6000, scale: scale)
        let warmWithFlashThreshold = Self.scaledArea(950, scale: scale)
        return warmFirePx >= warmThreshold || (brightFlashPx >= flashThreshold && warmFirePx >= warmWithFlashThreshold)
    }

    internal static func enforceRuleProfileHandLimits(
        _ detections: [RawGlyphDetection],
        ruleProfile: GameRuleProfile
    ) -> [RawGlyphDetection] {
        var counts = CardRank.emptyCountMap()
        return detections.map { det in
            guard let rank = det.rank else { return det }
            let cap = ruleProfile.maxCount(for: rank)
            guard cap > 0 else {
                return RawGlyphDetection(box: det.box, rank: nil, bestCode: det.bestCode, score: det.score, margin: det.margin)
            }
            let cur = counts[rank] ?? 0
            if cur >= cap {
                return RawGlyphDetection(box: det.box, rank: nil, bestCode: det.bestCode, score: det.score, margin: det.margin)
            }
            counts[rank] = cur + 1
            return det
        }
    }

    private func applyHandDualEngineRescueIfNeeded(
        tplHand: [RawGlyphDetection],
        handROI: BGRImageBuffer,
        calibrated: BGRImageBuffer,
        isSettlement: Bool,
        allowCoreML: Bool = true
    ) -> (hand: [RawGlyphDetection], rescued: Bool, elapsedMs: Double, minConf: Double?, attemptedZones: Int, attemptedMs: Double) {
        #if EXTENSION_LIGHTWEIGHT_VISION
        return (tplHand, false, 0.0, nil, 0, 0.0)
        #else
        guard allowCoreML, !isSettlement, let cnn = coreMLEngine else {
            return (tplHand, false, 0.0, nil, 0, 0.0)
        }
        let scale = Double(calibrated.width) / Double(BGRImageBuffer.calibratedWidth)
        let wideGapLimit = Self.scaledPx(165, scale: scale)
        let hasUnrecognized = tplHand.contains { $0.rank == nil }
        let hasWideGap: Bool = {
            guard tplHand.count >= 2 else { return false }
            let sortedXs = tplHand.map(\.box.x).sorted()
            for idx in 0..<(sortedXs.count - 1) {
                if sortedXs[idx + 1] - sortedXs[idx] > wideGapLimit {
                    return true
                }
            }
            return false
        }()
        let needScan = hasUnrecognized || hasWideGap || (!tplHand.isEmpty && handHasStrongVFX(roi: handROI, scale: scale))
        guard needScan else {
            return (tplHand, false, 0.0, nil, 0, 0.0)
        }
        let scanT0 = CFAbsoluteTimeGetCurrent()
        let rescuedOpt = cnn.rescueHand(in: calibrated)
        let scanMs = (CFAbsoluteTimeGetCurrent() - scanT0) * 1000.0
        guard let rescued = rescuedOpt else {
            return (tplHand, false, 0.0, nil, 1, scanMs)
        }

        let outcome = Self.mergeHandDetections(tplHand: tplHand, rescuedDetections: rescued.detections)
        return (outcome.hand, outcome.rescued, rescued.elapsedMs, outcome.minConf, 1, scanMs)
        #endif
    }

    #if !EXTENSION_LIGHTWEIGHT_VISION
    internal static func mergeHandDetections(
        tplHand: [RawGlyphDetection],
        rescuedDetections: [RawGlyphDetection]
    ) -> (hand: [RawGlyphDetection], rescued: Bool, minConf: Double?) {
        let sanitizedRescued = CoreMLCardVisionEngine.enforceSingleDeckHandLimits(rescuedDetections)
        var recognized: [RawGlyphDetection] = []
        recognized.reserveCapacity(max(tplHand.count, sanitizedRescued.count))
        var unresolvedNilItems: [RawGlyphDetection] = []
        var upgradedConfs: [Double] = []
        var didRescue = false

        for item in tplHand {
            if item.rank != nil {
                recognized.append(item)
                continue
            }
            let itemCx = Double(item.box.x) + Double(item.box.width) * 0.5
            if let match = sanitizedRescued.min(by: {
                let cx0 = Double($0.box.x) + Double($0.box.width) * 0.5
                let cx1 = Double($1.box.x) + Double($1.box.width) * 0.5
                return abs(cx0 - itemCx) < abs(cx1 - itemCx)
            }), abs((Double(match.box.x) + Double(match.box.width) * 0.5) - itemCx) <= 56.0 {
                recognized.append(RawGlyphDetection(
                    box: item.box,
                    rank: match.rank,
                    bestCode: match.bestCode,
                    score: match.score,
                    margin: match.margin
                ))
                upgradedConfs.append(match.score)
                didRescue = true
            } else {
                unresolvedNilItems.append(item)
            }
        }

        // Recover any extra hand cards whose ink/backing contour was shattered by VFX
        for det in sanitizedRescued {
            let detCx = Double(det.box.x) + Double(det.box.width) * 0.5
            let covered = recognized.contains { existing in
                let exCx = Double(existing.box.x) + Double(existing.box.width) * 0.5
                return abs(exCx - detCx) < 72.0
            }
            if !covered {
                recognized.append(det)
                upgradedConfs.append(det.score)
                didRescue = true
            }
        }

        // Enforce single-deck physical limits across combined template + CoreML detections (stops BJ/SJ ghost duplicates)
        recognized = CoreMLCardVisionEngine.enforceSingleDeckHandLimits(recognized)

        // Drop stale template low-contrast nil placeholders once CoreML rescue has cleanly verified the hand
        var keptNils: [RawGlyphDetection] = []
        if !unresolvedNilItems.isEmpty {
            let allRescuedConfident = !sanitizedRescued.isEmpty && sanitizedRescued.allSatisfy {
                $0.score >= CoreMLCardVisionEngine.minTop1Confidence
            }
            let validHandCount = (1...20).contains(recognized.count)
            let isCleanFullHand = recognized.count == sanitizedRescued.count && (recognized.count == 17 || recognized.count == 20)
            let rescueCoveredHand = didRescue && recognized.count >= tplHand.count

            for nilItem in unresolvedNilItems {
                let nilCx = Double(nilItem.box.x) + Double(nilItem.box.width) * 0.5
                let nearConfirmed = recognized.contains { existing in
                    let exCx = Double(existing.box.x) + Double(existing.box.width) * 0.5
                    return abs(exCx - nilCx) <= 96.0
                }
                let shouldDropStaleNil = allRescuedConfident && validHandCount && (
                    rescueCoveredHand || isCleanFullHand || (didRescue && nearConfirmed)
                )
                if shouldDropStaleNil {
                    didRescue = true
                } else {
                    keptNils.append(nilItem)
                }
            }
        }

        var finalMerged = recognized + keptNils
        finalMerged.sort { $0.box.x < $1.box.x }
        let effectiveMinConf: Double? = upgradedConfs.min() ?? (didRescue ? sanitizedRescued.map(\.score).min() : nil)
        return (finalMerged, didRescue, effectiveMinConf)
    }
    #endif

    private struct ActionZoneCounts {
        var brightBlue = 0
        var dimBlue = 0
        var blueHint = 0
        var greenHint = 0
        var brightYellowOrange = 0
        var orangeAll = 0
        var grayPlay = 0
        var redSuper = 0
        var crispWhite = 0
        var greenFelt = 0
        var alarmGold = 0
    }

    private static func scanActionZone(in calibrated: BGRImageBuffer, x0: Int, y0: Int, w: Int, h: Int) -> ActionZoneCounts {
        var counts = ActionZoneCounts()
        let maxY = min(calibrated.height, y0 + h)
        let maxX = min(calibrated.width, x0 + w)
        guard x0 < maxX, y0 < maxY else { return counts }
        for y in stride(from: y0, to: maxY, by: 2) {
            let rowOff = y * calibrated.width
            for x in stride(from: x0, to: maxX, by: 2) {
                let p = (rowOff + x) * 3
                let b = Int(calibrated.bytes[p])
                let g = Int(calibrated.bytes[p + 1])
                let r = Int(calibrated.bytes[p + 2])
                let maxC = max(r, max(g, b))
                let minC = min(r, min(g, b))

                if b >= 180 && (b - r) >= 60 && g <= 185 {
                    counts.brightBlue += 1
                } else if b >= 115 && b < 185 && (b - r) >= 22 && (b - g) >= 12 && r >= 60 && r <= 145 {
                    counts.dimBlue += 1
                } else if g >= 125 && (g - r) >= 35 && (g - b) >= 15 && r <= 110 {
                    counts.greenHint += 1
                }

                if b >= 175 && g >= 125 && (b - r) >= 50 && (b - g) <= 75 {
                    counts.blueHint += 1
                }

                if (r >= 185 && g >= 145 && b <= 110 && (r - b) >= 75)
                    || (r >= 195 && g >= 115 && (r - b) >= 95) {
                    counts.brightYellowOrange += 1
                    counts.orangeAll += 1
                } else if r >= 125 && r < 205 && g >= 75 && g <= 155 && b <= 95 && (r - b) >= 45 && (r - g) >= 20 {
                    counts.orangeAll += 1
                }

                if r >= 95 && r <= 188 && g >= 95 && g <= 188 && b >= 95 && b <= 188 && (maxC - minC) <= 35 {
                    counts.grayPlay += 1
                }

                if r >= 165 && (r - g) >= 60 && (r - b) >= 65 && g <= 125 {
                    counts.redSuper += 1
                }

                if r >= 210 && g >= 210 && b >= 210 {
                    counts.crispWhite += 1
                }
                if g >= 90 && (g - r) >= 15 && r < 100 {
                    counts.greenFelt += 1
                }
                if r >= 175 && g >= 140 && b <= 115 && (r - b) >= 55 {
                    counts.alarmGold += 1
                }
            }
        }
        return counts
    }

    /// 独立检测亲友房 4 键叫分胶囊栏 `[不叫] [1分] [2分] [3分]` 与置灰状态（供生产与单测共用）。
    internal static func detectBiddingUIMode(in calibrated: BGRImageBuffer) -> BiddingUIMode {
        let center = scanActionZone(in: calibrated, x0: 1120, y0: 495, w: 360, h: 115)
        let midGreen = scanActionZone(in: calibrated, x0: 1180, y0: 495, w: 370, h: 115)
        let left = scanActionZone(in: calibrated, x0: 590, y0: 495, w: 385, h: 115)
        let right = scanActionZone(in: calibrated, x0: 1585, y0: 495, w: 380, h: 115)

        if center.redSuper < 1200 && midGreen.greenHint < 1200 {
            let slot0 = scanActionZone(in: calibrated, x0: 545, y0: 495, w: 320, h: 115)
            let slot1 = scanActionZone(in: calibrated, x0: 915, y0: 495, w: 320, h: 115)
            let slot2 = scanActionZone(in: calibrated, x0: 1285, y0: 495, w: 320, h: 115)
            let slot3 = scanActionZone(in: calibrated, x0: 1655, y0: 495, w: 320, h: 115)

            let s0Blue = (slot0.brightBlue + slot0.dimBlue) >= 1400
            let s3Orange = (slot3.orangeAll + slot3.alarmGold) >= 1200
            let s1Orange = slot1.orangeAll + slot1.alarmGold
            let s2Orange = slot2.orangeAll + slot2.alarmGold
            let s1Capsule = s1Orange >= 1100 || slot1.grayPlay >= 1400
            let s2Capsule = s2Orange >= 1100 || slot2.grayPlay >= 1400

            if s0Blue && s3Orange && s1Capsule && s2Capsule {
                if s1Orange >= 1100 && s1Orange > slot1.grayPlay {
                    return .scoreMode(minCallableScore: 1)
                } else if s2Orange >= 1100 && s2Orange > slot2.grayPlay {
                    return .scoreMode(minCallableScore: 2)
                } else {
                    return .scoreMode(minCallableScore: 3)
                }
            }
        }

        let leftBlueTotal = left.brightBlue + left.dimBlue
        let rightOrangeTotal = right.orangeAll + right.redSuper
        if leftBlueTotal >= 2000 && rightOrangeTotal >= 1500 && midGreen.greenHint < 1200 {
            if center.redSuper >= 1500 || (midGreen.blueHint < 900 && center.grayPlay < 900 && center.greenFelt >= 1200) {
                return .grabMode
            }
        }
        return .waitingPreview
    }

    /// Multi-feature parallel turn-state detector calibrated on 2556x1179 iPhone 15 screenshots across 4 turn states
    /// and 3 Wélé action-bar layouts:
    /// - 3-button layout (不出 + 提示 + 出牌[亮黄/亮橙/暗橙褐/置灰])
    /// - 2-button centered free-lead layout (提示[绿/蓝] + 出牌[灰/黄/暗橙] shifted toward center)
    /// - Single large center button (要不起)
    /// - Auxiliary fallback: self countdown digits / alarm clock icon on green table felt
    private func scanActionButtonSignals(
        in calibrated: BGRImageBuffer,
        hasOpponentTablePlay: Bool,
        hasSelfTablePlay: Bool,
        isSettlement: Bool,
        isDoublingKittyEnlarged: Bool,
        isStrictSeventeenOpening: Bool = false,
        allowScoreModeContext: Bool = false
    ) -> (isBiddingOrDoubling: Bool, isSelfActionTurn: Bool, isFreeLead: Bool, isCannotBeat: Bool, hitFeatures: [String], biddingUIMode: BiddingUIMode) {
        func scanZone(x0: Int, y0: Int, w: Int, h: Int) -> ActionZoneCounts {
            Self.scanActionZone(in: calibrated, x0: x0, y0: y0, w: w, h: h)
        }

        // Standard 3-button / bidding / cannot-beat calibrated zones
        let left = scanZone(x0: 590, y0: 495, w: 385, h: 115)
        let center = scanZone(x0: 1120, y0: 495, w: 360, h: 115)
        let midGreen = scanZone(x0: 1180, y0: 495, w: 370, h: 115)
        let right = scanZone(x0: 1585, y0: 495, w: 380, h: 115)

        // 2-button centered free-lead shifted zones + self countdown / alarm clock zones
        let centeredHintZone = scanZone(x0: 800, y0: 495, w: 420, h: 115)
        let centeredPlayZone = scanZone(x0: 1320, y0: 495, w: 440, h: 115)
        let selfClockZone = scanZone(x0: 975, y0: 495, w: 200, h: 115)
        let centerClockZone = scanZone(x0: 1170, y0: 485, w: 220, h: 120)

        let leftBlueTotal = left.brightBlue + left.dimBlue
        let rightOrangeTotal = right.orangeAll + right.redSuper
        let rightPlayTotal = rightOrangeTotal + right.grayPlay

        let isCannotBeat = (center.brightBlue >= 2500)
            && (leftBlueTotal < 800)
            && (midGreen.greenHint < 400)
            && (rightPlayTotal < 800)

        // 亲友房 4 键叫分制检测（严格限定开局 0/17 张且对手角标未落到非 17 局中）
        var scoreModeDetected: BiddingUIMode? = nil
        if allowScoreModeContext && !isCannotBeat && !isSettlement && !hasOpponentTablePlay && !hasSelfTablePlay && !isDoublingKittyEnlarged {
            let ui = Self.detectBiddingUIMode(in: calibrated)
            if case .scoreMode = ui {
                scoreModeDetected = ui
            }
        }

        let isClassicBiddingOrDoubling = isDoublingKittyEnlarged || (
            !isCannotBeat
            && !isSettlement
            && !hasOpponentTablePlay
            && (leftBlueTotal >= 2000)
            && (rightOrangeTotal >= 1500)
            && (midGreen.greenHint < 1200)
            && (center.redSuper >= 1500)
        )
        let isCasualTwoButtonGrab = isStrictSeventeenOpening
            && !isCannotBeat
            && !isSettlement
            && !hasOpponentTablePlay
            && !hasSelfTablePlay
            && (leftBlueTotal >= 2000)
            && (rightOrangeTotal >= 1500)
            && (midGreen.greenHint < 900)
            && (midGreen.blueHint < 900)
            && (center.grayPlay < 900)
            && (center.greenFelt >= 1200)
        let isBidding = (scoreModeDetected != nil) || isClassicBiddingOrDoubling || isCasualTwoButtonGrab
        let detectedBiddingMode: BiddingUIMode = {
            if let scoreModeDetected {
                return scoreModeDetected
            }
            if isClassicBiddingOrDoubling || isCasualTwoButtonGrab {
                return .grabMode
            }
            return .waitingPreview
        }()

        if isSettlement || isCannotBeat || isBidding {
            return (isBidding, false, false, isCannotBeat, [], detectedBiddingMode)
        }

        // Parallel self-turn feature evaluation across all 3 button layouts + gray/yellow play + clock fallback
        var hitFeatures: [String] = []

        if right.grayPlay >= 2200 {
            hitFeatures.append("灰色出牌键")
        }
        if right.brightYellowOrange >= 1500 || (rightOrangeTotal >= 1500) {
            hitFeatures.append(right.brightYellowOrange >= 1500 ? "亮黄橙出牌键" : "暗橙出牌键")
        }
        if midGreen.greenHint >= 2600 {
            hitFeatures.append("亮绿提示键")
        } else if midGreen.blueHint >= 2600 {
            hitFeatures.append("蓝色提示键")
        }

        // Shifted 2-button centered layout (free lead without "不出")
        let hasCenteredHint = (centeredHintZone.greenHint >= 2200) || (centeredHintZone.blueHint >= 2200)
        let hasCenteredPlay = (centeredPlayZone.grayPlay >= 2200)
            || (centeredPlayZone.brightYellowOrange >= 1500)
            || (centeredPlayZone.orangeAll >= 1500)
        if hasCenteredHint && hasCenteredPlay {
            hitFeatures.append("居中双键自由先手")
        } else if leftBlueTotal < 800 && centeredPlayZone.grayPlay >= 2400 {
            hitFeatures.append("居中灰出牌键")
        } else if leftBlueTotal < 800 && centeredHintZone.blueHint >= 2600 {
            hitFeatures.append("居中蓝提示键")
        }

        // Self-side countdown digits / alarm clock parallel fallback (strictly guarded on clean green table felt & no center self card dump)
        let hasSelfClockIconOrDigits = !hasSelfTablePlay && (
            (selfClockZone.greenFelt >= 3800 && (selfClockZone.crispWhite >= 150 && selfClockZone.crispWhite <= 950) && (selfClockZone.alarmGold >= 250 || leftBlueTotal >= 2000 || rightPlayTotal >= 1500 || midGreen.greenHint >= 2000 || hasCenteredHint || hasCenteredPlay))
            || (centerClockZone.greenFelt >= 3800 && centerClockZone.alarmGold >= 350 && centerClockZone.crispWhite >= 80 && centerClockZone.crispWhite <= 950)
        )
        if hasSelfClockIconOrDigits {
            hitFeatures.append("己方倒计时闹钟")
        }

        let isIsolatedGreenHintOnly = (hitFeatures.count == 1 && hitFeatures[0] == "亮绿提示键")
        let isSelfTurn = !hitFeatures.isEmpty && !isIsolatedGreenHintOnly
        let isLeftPassDisabled = (left.dimBlue >= 2000) && (left.dimBlue > left.brightBlue * 2)
        let isCenteredFreeLead = (leftBlueTotal < 800)
            && ((hasCenteredHint && hasCenteredPlay) || centeredPlayZone.grayPlay >= 2400 || centeredHintZone.blueHint >= 2600)
        // 孤立单一黄橙/暗橙/亮绿按钮（既无倒计时闹钟，也无双键完整组合）严禁单独判定为自由先手。
        let isIsolatedWeakSingleButton = (hitFeatures.count == 1) && (
            hitFeatures[0] == "亮黄橙出牌键"
            || hitFeatures[0] == "暗橙出牌键"
            || hitFeatures[0] == "亮绿提示键"
        )
        let isFreeLead = isSelfTurn
            && !hasOpponentTablePlay
            && !isIsolatedWeakSingleButton
            && (isLeftPassDisabled || isCenteredFreeLead || hitFeatures.count >= 2)

        return (false, isSelfTurn, isFreeLead, false, hitFeatures, .waitingPreview)
    }

    private func hasRightRedEnvelopeOverlay(image: BGRImageBuffer, groupBox: IntRect, scale: Double = 1.0) -> Bool {
        let subX = max(0, groupBox.x)
        let subY = max(0, groupBox.y + Self.scaledPx(60, scale: scale))
        let subW = min(image.width - subX, min(groupBox.width, Self.scaledPx(140, scale: scale)))
        let subH = min(image.height - subY, Self.scaledPx(110, scale: scale))
        let minEdge = Self.scaledPx(10, scale: scale)
        guard subW > minEdge && subH > minEdge else { return false }
        let sub = image.crop(x: subX, y: subY, width: subW, height: subH)
        var redBagPx = 0
        var whiteHaloPx = 0
        let count = sub.width * sub.height
        for i in 0..<count {
            let p = i * 3
            let b = Int(sub.bytes[p])
            let g = Int(sub.bytes[p + 1])
            let r = Int(sub.bytes[p + 2])
            if r >= 200 && g <= 95 && b <= 95 && (r - g) >= 120 {
                redBagPx += 1
            } else if r >= 242 && g >= 242 && b >= 242 {
                whiteHaloPx += 1
            }
        }
        let minRedBag = Self.scaledArea(250, scale: scale)
        let minWhiteHalo = Self.scaledArea(1500, scale: scale)
        return redBagPx >= minRedBag && whiteHaloPx >= minWhiteHalo
    }

    private func recoverRightRedEnvelopeGlyphs(
        _ glyphs: [RawGlyphDetection],
        in image: BGRImageBuffer,
        groupBox: IntRect,
        scale: Double = 1.0
    ) -> [RawGlyphDetection] {
        let maxRelY = Self.scaledPx(25, scale: scale)
        return glyphs.map { item in
            guard item.rank == nil, (item.box.y - groupBox.y) <= maxRelY else {
                return item
            }
            let crop = image.crop(x: item.box.x, y: item.box.y, width: item.box.width, height: item.box.height)
            guard let canvas = TemplateBank.extractFeatureCanvas(crop: crop),
                  let upper = bank.matchUpperRows(canvas: canvas, topRows: 30) else {
                return item
            }
            // Only recover when the unoccluded top 75% agrees with full-box bestCode at high confidence & margin.
            guard let prevBest = item.bestCode,
                  upper.bestCode == prevBest,
                  upper.bestCode != "BJ",
                  upper.bestCode != "SJ",
                  upper.score >= 0.86,
                  upper.margin >= 0.13,
                  let recoveredRank = CardRank(rawValue: upper.bestCode) else {
                return item
            }
            return RawGlyphDetection(
                box: item.box,
                rank: recoveredRank,
                bestCode: upper.bestCode,
                score: upper.score,
                margin: upper.margin
            )
        }
    }

    private func probeStackedLettersBelowNarrowJoker(roi: BGRImageBuffer, stemBox box: IntRect, scale: Double = 1.0) -> CardRank? {
        guard box.x >= 0, box.y >= 0, box.width > 0, box.height > 0,
              box.x + box.width <= roi.width, box.y + box.height <= roi.height else {
            return nil
        }

        let leftPad = Self.scaledPx(24, scale: scale)
        let rightPad = Self.scaledPx(14, scale: scale)
        let left = max(0, box.x - leftPad)
        let right = min(roi.width, box.x + box.width + rightPad)
        let bottom = min(roi.height, box.y + Int((6.25 * Double(box.height)).rounded()))
        let tileW = right - left
        let tileH = bottom - box.y
        guard tileW > 0, tileH > 0, box.y + tileH <= roi.height else {
            return nil
        }

        var redMask = [UInt8](repeating: 0, count: tileW * tileH)
        var inkMask = [UInt8](repeating: 0, count: tileW * tileH)
        for ty in 0..<tileH {
            for tx in 0..<tileW {
                let srcIdx = ((box.y + ty) * roi.width + (left + tx)) * 3
                let b = Int(roi.bytes[srcIdx])
                let g = Int(roi.bytes[srcIdx + 1])
                let r = Int(roi.bytes[srcIdx + 2])
                let maxC = max(b, max(g, r))
                let minC = min(b, min(g, r))
                let isDark = (maxC <= 115) && (maxC - minC <= 55)
                let isRed = (r >= 60) && (r - g >= 28) && (r - b >= 22) && (g <= 135)
                let dstIdx = ty * tileW + tx
                if isRed { redMask[dstIdx] = 1 }
                if isDark || isRed { inkMask[dstIdx] = 1 }
            }
        }

        let cc = BGRImageBuffer.connectedComponents(mask: inkMask, width: tileW, height: tileH)
        let centerShiftX = (abs(scale - 1.0) < 1e-6) ? 6.0 : (6.0 * scale)
        let centerX = Double(box.x - left) + Double(box.width) / 2.0 - centerShiftX
        let inkH = Double(box.height)
        let inkCenterY = 0.50 * inkH
        var hits: [Double] = []

        for index in 1...4 {
            let expY = inkCenterY + 1.18 * Double(index) * inkH
            var bestDist = Double.infinity
            var bestStat: ConnectedComponentStat?

            for stat in cc.stats {
                if abs(stat.centroidX - centerX) <= 0.45 * inkH
                    && abs(stat.centroidY - expY) <= 0.29 * inkH
                    && Double(stat.width) >= 0.55 * inkH
                    && Double(stat.width) <= 1.35 * inkH
                    && Double(stat.height) >= 0.67 * inkH
                    && Double(stat.height) <= 1.30 * inkH
                    && Double(stat.area) >= 0.14 * Double(stat.width * stat.height)
                    && stat.y + stat.height <= tileH {
                    let dist = abs(stat.centroidY - expY)
                    if dist < bestDist {
                        bestDist = dist
                        bestStat = stat
                    }
                }
            }

            guard let matched = bestStat else {
                continue
            }
            var redPixels = 0
            for py in matched.y..<(matched.y + matched.height) {
                for px in matched.x..<(matched.x + matched.width) {
                    let idx = py * tileW + px
                    if Int(cc.labels[idx]) == matched.label && redMask[idx] != 0 {
                        redPixels += 1
                    }
                }
            }
            hits.append(Double(redPixels) / Double(matched.area))
        }

        guard hits.count >= 3 else {
            return nil
        }
        if (hits.min() ?? 0.0) >= 0.75 {
            return .bigJoker
        }
        if (hits.max() ?? 1.0) <= 0.18 {
            return .smallJoker
        }
        return nil
    }
}

#if canImport(UIKit)
extension KnownLayoutCardRecognizer: CardRecognizing {
    func recognize(image: UIImage, sourceLabel: String) async throws -> ScreenshotRecognitionReport {
        guard let buffer = BGRImageBuffer.from(uiImage: image) else {
            throw NSError(
                domain: "KnownLayoutCardRecognizer",
                code: 2,
                userInfo: [NSLocalizedDescriptionKey: "无法将截图解码为像素缓冲"]
            )
        }
        return try buildReport(from: buffer, sourceLabel: sourceLabel)
    }
}
#endif
