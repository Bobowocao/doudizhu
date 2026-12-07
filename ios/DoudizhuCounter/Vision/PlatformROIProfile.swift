//
// PlatformROIProfile.swift
// DoudizhuCounterCore (v2.1.0 - 数据驱动的归一化 ROI 坐标配置表：微乐老版App / 微乐小程序)
//
import Foundation

enum PlatformPreset: String, CaseIterable, Codable, Identifiable, Sendable {
    case weileLegacyApp = "weile_legacy_app"
    case weileMiniProgram = "weile_mini_program"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .weileLegacyApp: return "微乐老版 App"
        case .weileMiniProgram: return "微乐小程序"
        }
    }

    var shortLabel: String {
        switch self {
        case .weileLegacyApp: return "微乐App"
        case .weileMiniProgram: return "微乐小程序"
        }
    }
}

struct NormalizedROIRect: Equatable, Codable, Sendable {
    let x: Double
    let y: Double
    let width: Double
    let height: Double

    func toPixelRect(width imageWidth: Int, height imageHeight: Int) -> IntRect {
        let clampedX = max(0.0, min(1.0, x))
        let clampedY = max(0.0, min(1.0, y))
        let clampedW = max(0.001, min(1.0 - clampedX, width))
        let clampedH = max(0.001, min(1.0 - clampedY, height))

        let px = max(0, min(imageWidth - 1, Int((clampedX * Double(imageWidth)).rounded())))
        let py = max(0, min(imageHeight - 1, Int((clampedY * Double(imageHeight)).rounded())))
        let pw = max(1, min(imageWidth - px, Int((clampedW * Double(imageWidth)).rounded())))
        let ph = max(1, min(imageHeight - py, Int((clampedH * Double(imageHeight)).rounded())))
        return IntRect(x: px, y: py, width: pw, height: ph)
    }

    static func fromPixelRect(_ rect: IntRect, imageWidth: Int = 2556, imageHeight: Int = 1179) -> NormalizedROIRect {
        NormalizedROIRect(
            x: Double(rect.x) / Double(imageWidth),
            y: Double(rect.y) / Double(imageHeight),
            width: Double(rect.width) / Double(imageWidth),
            height: Double(rect.height) / Double(imageHeight)
        )
    }
}

struct PlatformROIProfile: Equatable, Codable, Sendable {
    let preset: PlatformPreset
    let referenceWidth: Int
    let referenceHeight: Int
    let handArea: NormalizedROIRect
    let tableArea: NormalizedROIRect
    let settlementArea: NormalizedROIRect
    let leftBadgeArea: NormalizedROIRect
    let rightBadgeArea: NormalizedROIRect
    let leftTablePlayArea: NormalizedROIRect
    let rightTablePlayArea: NormalizedROIRect
    let selfTablePlayArea: NormalizedROIRect
    let leftSeatMaxXRatio: Double
    let rightSeatMinXRatio: Double

    enum CodingKeys: String, CodingKey {
        case preset
        case referenceWidth
        case referenceHeight
        case handArea
        case tableArea
        case settlementArea
        case leftBadgeArea
        case rightBadgeArea
        case leftTablePlayArea
        case rightTablePlayArea
        case selfTablePlayArea
        case leftSeatMaxXRatio
        case rightSeatMinXRatio
    }

    init(
        preset: PlatformPreset,
        referenceWidth: Int,
        referenceHeight: Int,
        handArea: NormalizedROIRect,
        tableArea: NormalizedROIRect,
        settlementArea: NormalizedROIRect,
        leftBadgeArea: NormalizedROIRect,
        rightBadgeArea: NormalizedROIRect,
        leftTablePlayArea: NormalizedROIRect? = nil,
        rightTablePlayArea: NormalizedROIRect? = nil,
        selfTablePlayArea: NormalizedROIRect? = nil,
        leftSeatMaxXRatio: Double,
        rightSeatMinXRatio: Double
    ) {
        let fallback = Self.defaultSeatAreas(for: preset)
        self.preset = preset
        self.referenceWidth = referenceWidth
        self.referenceHeight = referenceHeight
        self.handArea = handArea
        self.tableArea = tableArea
        self.settlementArea = settlementArea
        self.leftBadgeArea = leftBadgeArea
        self.rightBadgeArea = rightBadgeArea
        self.leftTablePlayArea = leftTablePlayArea ?? fallback.left
        self.rightTablePlayArea = rightTablePlayArea ?? fallback.right
        self.selfTablePlayArea = selfTablePlayArea ?? fallback.selfSeat
        self.leftSeatMaxXRatio = leftSeatMaxXRatio
        self.rightSeatMinXRatio = rightSeatMinXRatio
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let preset = try c.decode(PlatformPreset.self, forKey: .preset)
        let fallback = Self.defaultSeatAreas(for: preset)
        self.preset = preset
        self.referenceWidth = try c.decode(Int.self, forKey: .referenceWidth)
        self.referenceHeight = try c.decode(Int.self, forKey: .referenceHeight)
        self.handArea = try c.decode(NormalizedROIRect.self, forKey: .handArea)
        self.tableArea = try c.decode(NormalizedROIRect.self, forKey: .tableArea)
        self.settlementArea = try c.decode(NormalizedROIRect.self, forKey: .settlementArea)
        self.leftBadgeArea = try c.decode(NormalizedROIRect.self, forKey: .leftBadgeArea)
        self.rightBadgeArea = try c.decode(NormalizedROIRect.self, forKey: .rightBadgeArea)
        self.leftTablePlayArea = try c.decodeIfPresent(NormalizedROIRect.self, forKey: .leftTablePlayArea) ?? fallback.left
        self.rightTablePlayArea = try c.decodeIfPresent(NormalizedROIRect.self, forKey: .rightTablePlayArea) ?? fallback.right
        self.selfTablePlayArea = try c.decodeIfPresent(NormalizedROIRect.self, forKey: .selfTablePlayArea) ?? fallback.selfSeat
        self.leftSeatMaxXRatio = try c.decode(Double.self, forKey: .leftSeatMaxXRatio)
        self.rightSeatMinXRatio = try c.decode(Double.self, forKey: .rightSeatMinXRatio)
    }

    private static func defaultSeatAreas(
        for preset: PlatformPreset
    ) -> (left: NormalizedROIRect, right: NormalizedROIRect, selfSeat: NormalizedROIRect) {
        switch preset {
        case .weileLegacyApp:
            return (
                left: NormalizedROIRect(x: 0.140, y: 0.175, width: 0.375, height: 0.350),
                right: NormalizedROIRect(x: 0.485, y: 0.175, width: 0.385, height: 0.350),
                selfSeat: NormalizedROIRect(x: 0.240, y: 0.210, width: 0.520, height: 0.325)
            )
        case .weileMiniProgram:
            return (
                left: NormalizedROIRect(x: 0.130, y: 0.170, width: 0.385, height: 0.360),
                right: NormalizedROIRect(x: 0.485, y: 0.170, width: 0.390, height: 0.360),
                selfSeat: NormalizedROIRect(x: 0.230, y: 0.200, width: 0.540, height: 0.335)
            )
        }
    }

    /// 精确像素级直返保障：`.weileLegacyApp` 命中标定分辨率时返回历史标定整型坐标，确保 0 像素误差
    func resolvedHandRect(width: Int = 2556, height: Int = 1179) -> IntRect {
        if preset == .weileLegacyApp && width == 2556 && height == 1179 {
            return IntRect(x: 80, y: 622, width: 2420, height: 441)
        }
        return handArea.toPixelRect(width: width, height: height)
    }

    func resolvedTableRect(width: Int = 2556, height: Int = 1179) -> IntRect {
        if preset == .weileLegacyApp && width == 2556 && height == 1179 {
            return IntRect(x: 350, y: 195, width: 1870, height: 423)
        }
        return tableArea.toPixelRect(width: width, height: height)
    }

    func resolvedSettlementRect(width: Int = 2556, height: Int = 1179) -> IntRect {
        if preset == .weileLegacyApp && width == 2556 && height == 1179 {
            return IntRect(x: 850, y: 30, width: 840, height: 145)
        }
        return settlementArea.toPixelRect(width: width, height: height)
    }

    func resolvedLeftBadgeRect(width: Int = 2556, height: Int = 1179) -> IntRect {
        if preset == .weileLegacyApp && width == 2556 && height == 1179 {
            return IntRect(x: 305, y: 258, width: 70, height: 98)
        }
        return leftBadgeArea.toPixelRect(width: width, height: height)
    }

    func resolvedRightBadgeRect(width: Int = 2556, height: Int = 1179) -> IntRect {
        if preset == .weileLegacyApp && width == 2556 && height == 1179 {
            return IntRect(x: 2180, y: 258, width: 70, height: 98)
        }
        return rightBadgeArea.toPixelRect(width: width, height: height)
    }

    /// 双排大牌/超长牌专用分座位 ROI（覆盖 10~12+ 张折成两排的出牌区）
    func resolvedSeatTablePlayRect(for seat: PlayerSeat, width: Int = 2556, height: Int = 1179) -> IntRect {
        switch seat {
        case .left:
            return leftTablePlayArea.toPixelRect(width: width, height: height)
        case .right:
            return rightTablePlayArea.toPixelRect(width: width, height: height)
        case .selfSeat:
            return selfTablePlayArea.toPixelRect(width: width, height: height)
        }
    }

    func resolvedExpandedTableRect(width: Int = 2556, height: Int = 1179) -> IntRect {
        let l = leftTablePlayArea.toPixelRect(width: width, height: height)
        let r = rightTablePlayArea.toPixelRect(width: width, height: height)
        let s = selfTablePlayArea.toPixelRect(width: width, height: height)
        let minX = min(l.x, min(r.x, s.x))
        let minY = min(l.y, min(r.y, s.y))
        let maxX = max(l.x + l.width, max(r.x + r.width, s.x + s.width))
        let maxY = max(l.y + l.height, max(r.y + r.height, s.y + s.height))
        return IntRect(x: minX, y: minY, width: max(1, maxX - minX), height: max(1, maxY - minY))
    }

    func classifySeat(x: Int, width boxWidth: Int, frameWidth: Int = 2556) -> PlayerSeat {
        if preset == .weileLegacyApp && frameWidth == 2556 {
            let midX = Double(x) + Double(boxWidth) / 2.0
            if x <= 560 || midX < 920.0 {
                return .left
            }
            if x + boxWidth >= 2000 || midX > 1640.0 {
                return .right
            }
            return .selfSeat
        }
        let midRatio = (Double(x) + Double(boxWidth) * 0.5) / Double(max(1, frameWidth))
        if midRatio <= leftSeatMaxXRatio {
            return .left
        }
        if midRatio >= rightSeatMinXRatio {
            return .right
        }
        return .selfSeat
    }

    static func decode(from jsonData: Data) throws -> PlatformROIProfile {
        try JSONDecoder().decode(PlatformROIProfile.self, from: jsonData)
    }

    func encodeJSON() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(self)
    }

    static func defaultProfile(for preset: PlatformPreset) -> PlatformROIProfile {
        switch preset {
        case .weileLegacyApp:
            return PlatformROIProfile(
                preset: .weileLegacyApp,
                referenceWidth: 2556,
                referenceHeight: 1179,
                handArea: NormalizedROIRect.fromPixelRect(IntRect(x: 80, y: 622, width: 2420, height: 441)),
                tableArea: NormalizedROIRect.fromPixelRect(IntRect(x: 350, y: 195, width: 1870, height: 423)),
                settlementArea: NormalizedROIRect.fromPixelRect(IntRect(x: 850, y: 30, width: 840, height: 145)),
                leftBadgeArea: NormalizedROIRect.fromPixelRect(IntRect(x: 305, y: 258, width: 70, height: 98)),
                rightBadgeArea: NormalizedROIRect.fromPixelRect(IntRect(x: 2180, y: 258, width: 70, height: 98)),
                leftSeatMaxXRatio: 920.0 / 2556.0,
                rightSeatMinXRatio: 1640.0 / 2556.0
            )
        case .weileMiniProgram:
            // 微信小程序横屏界面受右上胶囊与安全区微调影响，手牌略微上收、出牌区与角标对应微调
            return PlatformROIProfile(
                preset: .weileMiniProgram,
                referenceWidth: 2556,
                referenceHeight: 1179,
                handArea: NormalizedROIRect(x: 0.035, y: 0.540, width: 0.930, height: 0.370),
                tableArea: NormalizedROIRect(x: 0.130, y: 0.165, width: 0.740, height: 0.365),
                settlementArea: NormalizedROIRect(x: 0.330, y: 0.030, width: 0.330, height: 0.125),
                leftBadgeArea: NormalizedROIRect(x: 0.115, y: 0.215, width: 0.032, height: 0.088),
                rightBadgeArea: NormalizedROIRect(x: 0.848, y: 0.215, width: 0.032, height: 0.088),
                leftSeatMaxXRatio: 0.365,
                rightSeatMinXRatio: 0.635
            )
        }
    }
}
