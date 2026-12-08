//
// PiPCardBoardRenderer.swift
// DoudizhuCounter (Alpha v0.9.1 - 8:1 left-compressed 15-col board + full-height 300x200 right DouZero big-font zone)
//
#if canImport(UIKit) && canImport(CoreMedia)
import CoreGraphics
import CoreMedia
import CoreVideo
import UIKit

enum PiPCardBoardRenderer {
    static func renderSampleBuffer(
        counts: [CardRank: Int],
        preset: PiPAspectPreset = .slim7to1,
        isPaused: Bool = false,
        roundSequence: Int = 1,
        viewMode: CountingViewMode = .unknownOutsideHand,
        landlordSeat: LandlordSeat = .unknown,
        hasSelfHand: Bool = false,
        remainingKitty: [CardRank] = [],
        timerBanner: AutoCaptureTimerBanner = .idle,
        recommendation: DouZeroRecommendation? = nil,
        isDouZeroEnabled: Bool = true,
        playStyle: DouZeroPlayStyle = .balanced,
        isHardFuse: Bool = false,
        isDisguiseMode: Bool = false,
        rightPlayConfirmationText: String? = nil,
        subtitle: String? = nil,
        alertBanner: String? = nil,
        gameVariant: GameVariant = .doudizhu,
        gameContext: PiPGameContext? = nil,
        timestamp: CMTime
    ) -> CMSampleBuffer? {
        _ = remainingKitty
        let canvasSize = preset.canvasSize
        guard let buffer = PiPCoreGraphicsBackdropRenderer.makePixelBuffer(size: canvasSize) else { return nil }

        CVPixelBufferLockBaseAddress(buffer, [])
        let drew = drawBoard(
            into: buffer,
            canvasSize: canvasSize,
            counts: counts,
            preset: preset,
            isPaused: isPaused,
            roundSequence: roundSequence,
            viewMode: viewMode,
            landlordSeat: landlordSeat,
            hasSelfHand: hasSelfHand,
            timerBanner: timerBanner,
            recommendation: recommendation,
            isDouZeroEnabled: isDouZeroEnabled,
            playStyle: playStyle,
            isHardFuse: isHardFuse,
            isDisguiseMode: isDisguiseMode,
            rightPlayConfirmationText: rightPlayConfirmationText,
            subtitle: subtitle,
            alertBanner: alertBanner,
            gameVariant: gameVariant,
            gameContext: gameContext
        )
        CVPixelBufferUnlockBaseAddress(buffer, [])
        guard drew else { return nil }

        var formatDesc: CMVideoFormatDescription?
        guard CMVideoFormatDescriptionCreateForImageBuffer(
            allocator: kCFAllocatorDefault,
            imageBuffer: buffer,
            formatDescriptionOut: &formatDesc
        ) == noErr, let desc = formatDesc else { return nil }

        var timing = CMSampleTimingInfo(
            duration: .invalid,
            presentationTimeStamp: timestamp,
            decodeTimeStamp: .invalid
        )
        var sampleBuffer: CMSampleBuffer?
        guard CMSampleBufferCreateReadyWithImageBuffer(
            allocator: kCFAllocatorDefault,
            imageBuffer: buffer,
            formatDescription: desc,
            sampleTiming: &timing,
            sampleBufferOut: &sampleBuffer
        ) == noErr, let sampleBuffer else { return nil }

        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: true) {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(
                dict,
                Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                Unmanaged.passUnretained(kCFBooleanTrue).toOpaque()
            )
        }
        return sampleBuffer
    }

    private static func drawBoard(
        into buffer: CVPixelBuffer,
        canvasSize: CGSize,
        counts: [CardRank: Int],
        preset: PiPAspectPreset,
        isPaused: Bool,
        roundSequence: Int,
        viewMode: CountingViewMode,
        landlordSeat: LandlordSeat,
        hasSelfHand: Bool,
        timerBanner: AutoCaptureTimerBanner,
        recommendation: DouZeroRecommendation?,
        isDouZeroEnabled: Bool,
        playStyle: DouZeroPlayStyle,
        isHardFuse: Bool,
        isDisguiseMode: Bool,
        rightPlayConfirmationText: String?,
        subtitle: String?,
        alertBanner: String?,
        gameVariant: GameVariant = .doudizhu,
        gameContext: PiPGameContext? = nil
    ) -> Bool {
        _ = viewMode
        guard let context = CGContext(
            data: CVPixelBufferGetBaseAddress(buffer),
            width: Int(canvasSize.width),
            height: Int(canvasSize.height),
            bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        ) else { return false }

        if isDisguiseMode {
            context.translateBy(x: 0, y: canvasSize.height)
            context.scaleBy(x: 1, y: -1)
            PiPCoreGraphicsBackdropRenderer.drawDisguiseCalculatorFrame(in: context, canvasSize: canvasSize)
            return true
        }

        PiPCoreGraphicsBackdropRenderer.fillCharcoalBackdrop(in: context, canvasSize: canvasSize)

        context.translateBy(x: 0, y: canvasSize.height)
        context.scaleBy(x: 1, y: -1)
        UIGraphicsPushContext(context)
        defer { UIGraphicsPopContext() }

        let ruleProfile = GameRuleProfile.profile(for: gameContext?.variant ?? gameVariant)
        let allowsAIForBoard = gameContext?.allowsAI ?? ruleProfile.allowsAI
        let showSplitAI = (preset == .slim7to1 && isDouZeroEnabled && allowsAIForBoard)
        let leftZoneWidth = showSplitAI ? PiPCoreGraphicsBackdropRenderer.leftBoardWidthWithAI : canvasSize.width

        // 4px top status strip over counter area
        let hasAlert = (alertBanner != nil && !(alertBanner?.isEmpty ?? true))
        let isOverDeductAlert = alertBanner?.contains("多扣") ?? false
        let statusColor: UIColor = {
            if isOverDeductAlert { return UIColor(red: 0.92, green: 0.22, blue: 0.20, alpha: 1.0) }
            if hasAlert { return UIColor(red: 0.97, green: 0.66, blue: 0.16, alpha: 1.0) }
            if isPaused { return UIColor(red: 0.85, green: 0.60, blue: 0.22, alpha: 0.95) }
            return UIColor(red: 0.34, green: 0.66, blue: 0.48, alpha: 0.92)
        }()
        statusColor.setFill()
        UIBezierPath(rect: CGRect(x: 0, y: 0, width: leftZoneWidth, height: 4)).fill()

        let activeRanks = gameContext?.displayRanks ?? ruleProfile.displayRanks
        let headerBandH: CGFloat = showSplitAI ? PiPCoreGraphicsBackdropRenderer.headerHeightWithAI : 24
        let boardHeight: CGFloat = preset == .standard16to9 ? 220 : (canvasSize.height - headerBandH)
        let topOffset: CGFloat = preset == .standard16to9 ? (canvasSize.height - boardHeight) / 2 : headerBandH
        let baseRemaining = activeRanks.reduce(0) { $0 + (counts[$1] ?? 0) }
        let totalRemaining = baseRemaining + ((gameContext == nil) ? 0 : 0)
        let headerText = PiPBoardHeaderFormatter.format(
            roundSequence: roundSequence,
            landlordSeat: landlordSeat,
            totalRemaining: totalRemaining,
            isPaused: isPaused,
            variant: gameVariant,
            gameContext: gameContext
        )

        let outlineColor = UIColor(white: 0.03, alpha: 0.96)
        let textShadow = NSShadow()
        textShadow.shadowColor = UIColor(white: 0.0, alpha: 0.90)
        textShadow.shadowOffset = CGSize(width: 0, height: 1.5)
        textShadow.shadowBlurRadius = 2.5

        let nonAIHeaderMaxW: CGFloat = hasAlert
            ? max(320, PiPCoreGraphicsBackdropRenderer.headerCenterSafeRange.lowerBound - 24)
            : max(360, canvasSize.width - 190)
        let leftHeaderBoxW: CGFloat = showSplitAI ? 360 : nonAIHeaderMaxW
        let baseHeaderFontSize: CGFloat = showSplitAI ? 19 : 16
        let headerColor: UIColor = isOverDeductAlert
            ? UIColor(red: 0.99, green: 0.50, blue: 0.48, alpha: 1.0)
            : ((hasAlert || isPaused)
                ? UIColor(red: 0.99, green: 0.78, blue: 0.34, alpha: 1.0)
                : UIColor(white: 0.95, alpha: 0.98))

        // 自适应缩放超长顶栏文字，确保 4 人余牌与级牌/逢人配信息绝不截断
        var resolvedHeaderFontSize = baseHeaderFontSize
        while resolvedHeaderFontSize > 11.5 {
            let probeAttr: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: resolvedHeaderFontSize, weight: .bold)]
            let measuredW = (headerText as NSString).size(withAttributes: probeAttr).width
            if measuredW <= leftHeaderBoxW - 6 { break }
            resolvedHeaderFontSize -= 0.5
        }
        let headerFont = UIFont.systemFont(ofSize: resolvedHeaderFontSize, weight: .bold)
        let headerAttr: [NSAttributedString.Key: Any] = [
            .font: headerFont,
            .foregroundColor: headerColor,
            .strokeColor: outlineColor,
            .strokeWidth: -2.2,
            .shadow: textShadow,
        ]
        let leftZoneRect = CGRect(
            x: 12,
            y: showSplitAI ? 5 : 3,
            width: leftHeaderBoxW,
            height: showSplitAI ? 24 : 20
        )
        (headerText as NSString).draw(in: leftZoneRect, withAttributes: headerAttr)

        // Alert badge inside top header bar (AI pill is NEVER placed here in v0.9.1)
        _ = PiPCoreGraphicsBackdropRenderer.drawHeaderCenterPill(
            in: context,
            canvasSize: canvasSize,
            safeRange: showSplitAI ? (520...900) : PiPCoreGraphicsBackdropRenderer.headerCenterSafeRange,
            pillY: showSplitAI ? 5 : 3,
            pillHeight: showSplitAI ? 22 : 20,
            fontSize: showSplitAI ? 15 : 14,
            alertBanner: alertBanner,
            recommendation: nil
        )

        _ = PiPCoreGraphicsBackdropRenderer.drawHeaderTimerPill(
            in: context,
            canvasSize: canvasSize,
            rightEdgeX: showSplitAI ? (leftZoneWidth - 12) : nil,
            pillY: showSplitAI ? 5 : 3,
            pillHeight: showSplitAI ? 22 : 20,
            fontSize: showSplitAI ? 15 : 14,
            timerBanner: timerBanner
        )

        PiPCoreGraphicsBackdropRenderer.drawSingleRowCells(
            in: context,
            counts: counts,
            hasSelfHand: hasSelfHand,
            canvasSize: canvasSize,
            areaWidth: leftZoneWidth,
            topOffset: topOffset,
            boardHeight: boardHeight,
            titleFontSize: preset == .slim7to1 ? (showSplitAI ? 35 : 38) : 44,
            countFontSize: preset == .slim7to1 ? (showSplitAI ? 42 : 44) : 50,
            ranks: activeRanks,
            variant: gameContext?.variant ?? gameVariant,
            gameContext: gameContext
        )

        if showSplitAI {
            PiPCoreGraphicsBackdropRenderer.drawRightDouZeroPanel(
                in: context,
                canvasSize: canvasSize,
                recommendation: recommendation,
                style: playStyle,
                alertBanner: alertBanner,
                isHardFuse: isHardFuse,
                rightPlayConfirmationText: rightPlayConfirmationText
            )
        }

        if let subtitle, preset == .standard16to9 {
            let subAttr: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 28, weight: .medium),
                .foregroundColor: UIColor(white: 0.85, alpha: 0.90),
            ]
            (subtitle as NSString).draw(at: CGPoint(x: 24, y: 34), withAttributes: subAttr)
        }
        return true
    }
}
#endif
